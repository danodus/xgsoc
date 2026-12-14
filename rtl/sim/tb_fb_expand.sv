// tb_fb_expand.sv
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Check RGB565 packing and 8/4/1 bpp palette expansion, including a line
// that spans two 32-byte bursts and a short line whose burst is padded.

module tb_fb_expand;
    logic clk = 0;
    logic run = 0;
    logic [1:0] fmt = 0;
    logic [11:0] fb_width = 0;
    logic beat_valid = 0;
    logic [15:0] beat_data = 0;
    logic burst_line_start = 0;
    logic [31:0] pal_data;
    logic [6:0] pal_addr;
    logic fifo_we;
    logic [31:0] fifo_data;
    logic burst_done;

    logic [31:0] pal_mem [0:127];
    logic [31:0] pal_q;

    fb_expand dut (
        .clk(clk),
        .run(run),
        .fmt(fmt),
        .fb_width(fb_width),
        .beat_valid(beat_valid),
        .beat_data(beat_data),
        .burst_line_start(burst_line_start),
        .pal_addr(pal_addr),
        .pal_data(pal_data),
        .fifo_we(fifo_we),
        .fifo_data(fifo_data),
        .burst_done(burst_done)
    );

    always @(posedge clk)
        pal_q <= pal_mem[pal_addr];
    assign pal_data = pal_q;

    int errors;
    int unsigned got_n;
    logic [31:0] got_q [0:63];
    int done_pulses;

    always @(posedge clk) begin
        if (fifo_we) begin
            if (got_n < 64)
                got_q[got_n] = fifo_data;
            got_n = got_n + 1;
        end
        if (burst_done)
            done_pulses = done_pulses + 1;
    end

    task automatic tick;
        begin
            #5 clk = 1;
            #5 clk = 0;
        end
    endtask

    task automatic settle(input int n);
        begin
            beat_valid = 0;
            for (int i = 0; i < n; i++)
                tick();
        end
    endtask

    task automatic reset_dut;
        begin
            run = 0;
            beat_valid = 0;
            burst_line_start = 0;
            got_n = 0;
            done_pulses = 0;
            repeat (4) tick();
            run = 1;
            tick();
        end
    endtask

    task automatic feed_beat(input logic [15:0] data, input logic line_start);
        begin
            burst_line_start = line_start;
            beat_data = data;
            beat_valid = 1;
            tick();
            beat_valid = 0;
        end
    endtask

    task automatic expect_words(input int n, input logic [31:0] exp [0:63], input string what);
        begin
            if (got_n != n) begin
                $display("FAIL %s: got %0d words, expected %0d", what, got_n, n);
                errors = errors + 1;
            end else begin
                for (int i = 0; i < n; i++) begin
                    if (got_q[i] != exp[i]) begin
                        $display("FAIL %s word %0d: %h != %h", what, i, got_q[i], exp[i]);
                        errors = errors + 1;
                    end
                end
            end
        end
    endtask

    function automatic logic [31:0] pair(input logic [15:0] first, input logic [15:0] second);
        pair = {second, first};
    endfunction

    logic [31:0] exp_q [0:63];
    logic [15:0] beat;

    initial begin
        errors = 0;
        for (int i = 0; i < 128; i++)
            pal_mem[i] = {16'(2 * i + 1), 16'(2 * i)};

        // RGB565: two beats become one FIFO word, first pixel in [15:0].
        fmt = 2'd0;
        fb_width = 12'd4;
        reset_dut();
        feed_beat(16'h1111, 0);
        feed_beat(16'h2222, 0);
        feed_beat(16'h3333, 0);
        feed_beat(16'h4444, 0);
        settle(8);
        exp_q[0] = pair(16'h1111, 16'h2222);
        exp_q[1] = pair(16'h3333, 16'h4444);
        expect_words(2, exp_q, "rgb565");
        if (done_pulses != 0) begin
            $display("FAIL rgb565 raised burst_done");
            errors = errors + 1;
        end

        // 8 bpp, 40 pixels: one full burst plus 8 pixels of the next.
        fmt = 2'd1;
        fb_width = 12'd40;
        reset_dut();
        burst_line_start = 1;
        for (int b = 0; b < 16; b++) begin
            beat = {8'(2 * b + 1), 8'(2 * b)};
            feed_beat(beat, 1);
        end
        settle(80);
        if (done_pulses != 1 || got_n != 16) begin
            $display("FAIL 8bpp burst0: words %0d done %0d", got_n, done_pulses);
            errors = errors + 1;
        end
        for (int i = 0; i < 16; i++)
            exp_q[i] = pair(16'(2 * i), 16'(2 * i + 1));
        expect_words(16, exp_q, "8bpp burst0");

        done_pulses = 0;
        for (int b = 0; b < 16; b++) begin
            if (b < 4)
                beat = {8'(32 + 2 * b + 1), 8'(32 + 2 * b)};
            else
                beat = 16'hFFFF;
            feed_beat(beat, 0);
        end
        settle(80);
        for (int i = 0; i < 4; i++)
            exp_q[16 + i] = pair(16'(32 + 2 * i), 16'(32 + 2 * i + 1));
        expect_words(20, exp_q, "8bpp 40px");
        if (done_pulses != 1) begin
            $display("FAIL 8bpp burst1 done %0d", done_pulses);
            errors = errors + 1;
        end

        // A new line reloads the pixel count instead of sticking at zero.
        fmt = 2'd1;
        fb_width = 12'd4;
        reset_dut();
        feed_beat(16'h0100, 1);
        feed_beat(16'h0302, 1);
        for (int b = 0; b < 14; b++)
            feed_beat(16'hEEEE, 1);
        settle(40);
        exp_q[0] = pair(16'd0, 16'd1);
        exp_q[1] = pair(16'd2, 16'd3);
        expect_words(2, exp_q, "8bpp line0");
        feed_beat(16'h0504, 1);
        feed_beat(16'h0706, 1);
        for (int b = 0; b < 14; b++)
            feed_beat(16'hEEEE, 1);
        settle(40);
        exp_q[2] = pair(16'd4, 16'd5);
        exp_q[3] = pair(16'd6, 16'd7);
        expect_words(4, exp_q, "8bpp line1");

        // 4 bpp: high nibble is the left pixel, low byte is first.
        fmt = 2'd2;
        fb_width = 12'd4;
        reset_dut();
        feed_beat(16'h3210, 1);
        for (int b = 0; b < 15; b++)
            feed_beat(16'hFFFF, 1);
        settle(80);
        exp_q[0] = pair(16'd1, 16'd0);
        exp_q[1] = pair(16'd3, 16'd2);
        expect_words(2, exp_q, "4bpp");

        // 4 bpp, 128 pixels, 32 beats with no idle cycle between them.
        // The second burst must be captured while the first is still expanding.
        fmt = 2'd2;
        fb_width = 12'd128;
        reset_dut();
        begin
            logic [3:0] p0, p1, p2, p3;
            for (int b = 0; b < 32; b++) begin
                p0 = 4'(4 * b);
                p1 = 4'(4 * b + 1);
                p2 = 4'(4 * b + 2);
                p3 = 4'(4 * b + 3);
                // High nibble of each byte is the left pixel. Low byte is first.
                burst_line_start = (b == 0);
                beat_data = {p2, p3, p0, p1};
                beat_valid = 1;
                tick();
            end
        end
        beat_valid = 0;
        settle(200);
        for (int i = 0; i < 64; i++)
            exp_q[i] = pair(16'((2 * i) & 15), 16'((2 * i + 1) & 15));
        expect_words(64, exp_q, "4bpp back-to-back");
        if (done_pulses != 2) begin
            $display("FAIL 4bpp back-to-back done %0d", done_pulses);
            errors = errors + 1;
        end

        // 1 bpp: bit 7 of the low byte is the left pixel.
        fmt = 2'd3;
        fb_width = 12'd8;
        reset_dut();
        feed_beat(16'h0081, 1);
        for (int b = 0; b < 15; b++)
            feed_beat(16'hFFFF, 1);
        settle(80);
        exp_q[0] = pair(16'd1, 16'd0);
        exp_q[1] = pair(16'd0, 16'd0);
        exp_q[2] = pair(16'd0, 16'd0);
        exp_q[3] = pair(16'd0, 16'd1);
        expect_words(4, exp_q, "1bpp");

        if (errors == 0)
            $display("fb_expand: all checks passed");
        else
            $display("fb_expand: %0d errors", errors);
        $finish;
    end
endmodule
