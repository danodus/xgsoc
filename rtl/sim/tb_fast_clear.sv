// tb_fast_clear.sv
// Clear posts 32-bit pairs on accept, and a full line is installed without
// a SDRAM read. A later miss of a dirty line is written back and still not read.

module tb_fast_clear (
    input logic clk
);
    logic reset = 1'b1;

    localparam logic [15:0] COLOR = 16'h31A6;
    localparam logic [31:0] FB_CMD = {8'd24, 8'h00, COLOR};
    localparam logic [31:0] DEPTH_CMD = {8'd24, 8'h01, 16'h00AA};
    localparam int BACK = 32 * 32; // halfword address of the 32x32 back buffer
    localparam int WORDS = (32 * 32) / 2;

    logic fb_valid, fb_ready;
    logic [31:0] fb_data;
    logic fb_sel;
    logic [3:0] fb_mask;
    logic [31:0] fb_addr;
    logic fb_line;
    int fb_n;

    logic dep_valid, dep_ready;
    logic [31:0] dep_data;
    logic dep_sel;
    logic [3:0] dep_mask;
    logic [31:0] dep_addr;
    logic dep_line;
    int dep_n;

    logic ln_valid, ln_ready;
    logic [31:0] ln_data;
    logic ln_sel;
    logic [3:0] ln_mask;
    logic [31:0] ln_addr;
    logic ln_line;
    int ln_n;

    logic int_valid;
    logic [31:0] int_data;
    logic int_sel, int_wr;
    logic [3:0] int_mask;
    logic [31:0] int_addr;
    logic [15:0] int_dout;
    logic int_line;

    logic [25:0] tb_addr;
    logic [31:0] tb_din;
    logic [3:0] tb_wmask;
    logic tb_req, tb_line;

    wire gpu = int_sel;
    logic [25:0] c_addr;
    logic [31:0] c_din;
    logic [3:0] c_wmask;
    logic c_req, c_line;
    logic c_ready, c_accept;
    logic [31:0] c_dout;
    logic c_ddr_rd, c_ddr_wr;
    logic c_wr_data, c_rd_data;

    assign c_addr = gpu ? {int_addr[24:1], 2'b00} : tb_addr;
    assign c_din = gpu ? {int_dout, int_dout} : tb_din;
    assign c_wmask = gpu ? (int_wr ? int_mask : 4'b0) : tb_wmask;
    assign c_req = gpu ? int_sel : tb_req;
    assign c_line = gpu ? int_line : tb_line;

    cache_controller cache (
        .addr(c_addr),
        .dout(c_dout),
        .din(c_din),
        .clk(clk),
        .mreq(c_req),
        .wmask(c_wmask),
        .line_wr(c_line),
        .ready(c_ready),
        .accept(c_accept),
        .ddr_din(16'b0),
        .ddr_dout(),
        .ddr_clk(clk),
        .cache_write_data(c_wr_data),
        .cache_read_data(c_rd_data),
        .ddr_rd(c_ddr_rd),
        .ddr_wr(c_ddr_wr),
        .raddr(),
        .waddr(),
        .flush(1'b0)
    );

    // The cache resets its beat counter for a couple of cycles after the
    // burst command, then counts 128 strobes. Extra strobes cover that gap
    // and the done synchronizer. A reset of the counter wins over a strobe.
    logic beat_is_rd;
    logic [7:0] stim_left;
    logic stim_ok;

    always_ff @(posedge clk) begin
        if (reset || !stim_ok) begin
            stim_left <= 8'd0;
            beat_is_rd <= 1'b0;
        end else if (stim_left == 8'd0 && (c_ddr_rd || c_ddr_wr)) begin
            stim_left <= 8'd200;
            beat_is_rd <= c_ddr_rd;
        end else if (stim_left != 8'd0) begin
            stim_left <= stim_left - 8'd1;
        end
    end

    assign c_wr_data = stim_ok && beat_is_rd && stim_left != 8'd0;
    assign c_rd_data = stim_ok && !beat_is_rd && stim_left != 8'd0;

    graphite_command_processor #(.FB_WIDTH(5), .FB_HEIGHT(1)) fb5 (
        .clk(clk), .reset_i(reset), .ce_i(1'b1),
        .vram_ack_i(1'b1), .vram_accept_i(1'b1), .zoom_i(2'b0),
        .cmd_axis_tvalid_i(fb_valid), .cmd_axis_tready_o(fb_ready), .cmd_axis_tdata_i(fb_data),
        .vsync_i(1'b1), .raster_busy_i(1'b0),
        .core_vram_sel_o(fb_sel), .core_vram_mask_o(fb_mask),
        .core_vram_addr_o(fb_addr), .core_vram_line_o(fb_line)
    );

    graphite_command_processor #(.FB_WIDTH(5), .FB_HEIGHT(1)) dep5 (
        .clk(clk), .reset_i(reset), .ce_i(1'b1),
        .vram_ack_i(1'b1), .vram_accept_i(1'b1), .zoom_i(2'b0),
        .cmd_axis_tvalid_i(dep_valid), .cmd_axis_tready_o(dep_ready), .cmd_axis_tdata_i(dep_data),
        .vsync_i(1'b1), .raster_busy_i(1'b0),
        .core_vram_sel_o(dep_sel), .core_vram_mask_o(dep_mask),
        .core_vram_addr_o(dep_addr), .core_vram_line_o(dep_line)
    );

    graphite_command_processor #(.FB_WIDTH(128), .FB_HEIGHT(1)) line1 (
        .clk(clk), .reset_i(reset), .ce_i(1'b1),
        .vram_ack_i(1'b1), .vram_accept_i(1'b1), .zoom_i(2'b0),
        .cmd_axis_tvalid_i(ln_valid), .cmd_axis_tready_o(ln_ready), .cmd_axis_tdata_i(ln_data),
        .vsync_i(1'b1), .raster_busy_i(1'b0),
        .core_vram_sel_o(ln_sel), .core_vram_mask_o(ln_mask),
        .core_vram_addr_o(ln_addr), .core_vram_line_o(ln_line)
    );

    graphite_command_processor #(.FB_WIDTH(32), .FB_HEIGHT(32)) integ (
        .clk(clk), .reset_i(reset), .ce_i(1'b1),
        .vram_ack_i(gpu && c_ready), .vram_accept_i(gpu && c_accept), .zoom_i(2'b0),
        .cmd_axis_tvalid_i(int_valid), .cmd_axis_tready_o(), .cmd_axis_tdata_i(int_data),
        .vsync_i(1'b1), .raster_busy_i(1'b0),
        .core_vram_sel_o(int_sel), .core_vram_wr_o(int_wr), .core_vram_mask_o(int_mask),
        .core_vram_addr_o(int_addr), .core_vram_data_out_o(int_dout), .core_vram_line_o(int_line)
    );

    logic [31:0] fb_got_addr [0:3];
    logic [3:0] fb_got_mask [0:3];
    logic [31:0] dep_got_addr [0:3];
    logic [3:0] dep_got_mask [0:3];
    int ln_lines;

    always_ff @(posedge clk) begin
        if (reset) begin
            fb_n <= 0;
            dep_n <= 0;
            ln_n <= 0;
            ln_lines <= 0;
        end else begin
            if (fb_sel && fb_n < 4) begin
                fb_got_addr[fb_n] <= fb_addr;
                fb_got_mask[fb_n] <= fb_mask;
                if (fb_line)
                    fail("unaligned clear asked for a line install");
                fb_n <= fb_n + 1;
            end
            if (dep_sel && dep_n < 4) begin
                dep_got_addr[dep_n] <= dep_addr;
                dep_got_mask[dep_n] <= dep_mask;
                if (dep_line)
                    fail("short depth clear asked for a line install");
                dep_n <= dep_n + 1;
            end
            if (ln_sel) begin
                if (ln_addr !== 32'd128 + 32'(ln_n) * 32'd2 || ln_mask !== 4'hF)
                    fail("line clear beat");
                if (ln_line !== (ln_n == 0))
                    fail("line-clear flag");
                ln_n <= ln_n + 1;
                if (ln_line)
                    ln_lines <= ln_lines + 1;
            end
        end
    end

    typedef enum int {
        ST_RST, ST_SEND, ST_SENT, ST_RUN, ST_PROTO,
        ST_RD, ST_RD_ACC, ST_RD_RSP, ST_RD_GAP,
        ST_DW, ST_DW_WAIT, ST_PASS
    } state_t;
    state_t state = ST_RST;

    int cyc = 0;
    int sel_cyc;
    logic [9:0] n_acc;
    int n_line;
    int rd_i;
    int dw_i;
    int dw_wait;
    logic saw_low, saw_wb;
    logic clear_done;
    logic proto_ok;

    always_ff @(posedge clk) begin
        cyc <= cyc + 1;
        if (state != ST_RST && (c_ddr_rd || c_ddr_wr) && state != ST_DW && state != ST_DW_WAIT)
            fail("SDRAM cycle during the clear or readback");
        if (cyc > 20000)
            fail("timeout");

        if (int_sel && gpu && c_accept && state == ST_RUN) begin
            if (int_addr !== 32'(BACK) + 32'(n_acc) * 32'd2)
                fail("clear address skipped or repeated");
            if (int_mask !== 4'hF || int_dout !== COLOR)
                fail("clear beat is not a color pair");
            if (int_line !== (n_acc[5:0] == 6'd0))
                fail("full-line hint");
            n_acc <= n_acc + 1;
            if (int_line)
                n_line <= n_line + 1;
        end
        if (int_sel && state == ST_RUN)
            sel_cyc <= sel_cyc + 1;

        case (state)
            ST_RST: begin
                fb_valid <= 1'b0;
                dep_valid <= 1'b0;
                ln_valid <= 1'b0;
                int_valid <= 1'b0;
                tb_req <= 1'b0;
                tb_line <= 1'b0;
                tb_wmask <= 4'b0;
                stim_ok <= 1'b0;
                n_acc <= 0;
                n_line <= 0;
                sel_cyc <= 0;
                clear_done <= 1'b0;
                proto_ok <= 1'b0;
                if (cyc == 4) begin
                    reset <= 1'b0;
                    state <= ST_SEND;
                end
            end

            ST_SEND: begin
                if (fb_ready && dep_ready && ln_ready) begin
                    fb_data <= FB_CMD;
                    dep_data <= DEPTH_CMD;
                    ln_data <= {8'd24, 24'h0000BB};
                    int_data <= FB_CMD;
                    fb_valid <= 1'b1;
                    dep_valid <= 1'b1;
                    ln_valid <= 1'b1;
                    int_valid <= 1'b1;
                    state <= ST_SENT;
                end
            end

            ST_SENT: begin
                fb_valid <= 1'b0;
                dep_valid <= 1'b0;
                ln_valid <= 1'b0;
                int_valid <= 1'b0;
                state <= ST_RUN;
            end

            ST_RUN: begin
                if (fb_n > 3 || dep_n > 3 || ln_n > 64)
                    fail("clear ran past the region");
                if (fb_n == 3 && dep_n == 3 && ln_n == 64 && !proto_ok) begin
                    if (fb_got_addr[0] !== 32'd5 || fb_got_mask[0] !== 4'b1100 ||
                        fb_got_addr[1] !== 32'd6 || fb_got_mask[1] !== 4'hF ||
                        fb_got_addr[2] !== 32'd8 || fb_got_mask[2] !== 4'hF)
                        fail("unaligned framebuffer clear");
                    if (dep_got_addr[0] !== 32'd10 || dep_got_mask[0] !== 4'hF ||
                        dep_got_addr[1] !== 32'd12 || dep_got_mask[1] !== 4'hF ||
                        dep_got_addr[2] !== 32'd14 || dep_got_mask[2] !== 4'b0011)
                        fail("depth clear tail");
                    if (ln_lines != 1)
                        fail("128-pixel clear raised the line hint more than once");
                    proto_ok <= 1'b1;
                end
                if (n_acc == WORDS && !int_sel)
                    clear_done <= 1'b1;
                if (proto_ok && clear_done && !c_ready) begin
                    if (n_line != 8)
                        fail("expected 8 line installs");
                    if (sel_cyc < 500 || sel_cyc > 700)
                        fail("clear did not sustain one word per cycle");
                    rd_i <= 0;
                    state <= ST_RD;
                end
            end

            ST_RD: begin
                tb_addr <= 26'(2048 + rd_i * 4);
                tb_din <= 32'b0;
                tb_wmask <= 4'b0;
                tb_line <= 1'b0;
                tb_req <= 1'b1;
                state <= ST_RD_ACC;
            end

            ST_RD_ACC: begin
                if (c_accept)
                    state <= ST_RD_RSP;
            end

            ST_RD_RSP: begin
                if (c_ready) begin
                    if (c_dout !== {COLOR, COLOR})
                        fail("readback");
                    tb_req <= 1'b0;
                    state <= ST_RD_GAP;
                end
            end

            ST_RD_GAP: begin
                if (!c_ready) begin
                    if (rd_i == WORDS - 1) begin
                        dw_i <= 0;
                        stim_ok <= 1'b1;
                        state <= ST_DW;
                    end else begin
                        rd_i <= rd_i + 1;
                        state <= ST_RD;
                    end
                end
            end

            // Four new tags in the first cleared set. Three install with no
            // SDRAM. The fourth evicts a dirty line: write it back, do not read.
            ST_DW: begin
                tb_addr <= 26'h1800 + 26'(dw_i) * 26'h1000;
                tb_din <= 32'hA5A5_A5A5;
                tb_wmask <= 4'hF;
                tb_line <= 1'b1;
                tb_req <= 1'b1;
                saw_low <= 1'b0;
                saw_wb <= 1'b0;
                dw_wait <= 0;
                state <= ST_DW_WAIT;
            end

            ST_DW_WAIT: begin
                dw_wait <= dw_wait + 1;
                if (c_ddr_rd)
                    fail("full-line miss read SDRAM");
                if (dw_wait > 500)
                    fail("dirty-line miss did not finish");
                if (!c_ready)
                    saw_low <= 1'b1;
                if (c_ddr_wr)
                    saw_wb <= 1'b1;
                if (saw_low && c_ready && !c_ddr_wr && !c_ddr_rd) begin
                    tb_req <= 1'b0;
                    if (saw_wb) begin
                        state <= ST_PASS;
                    end else if (dw_i == 3) begin
                        fail("dirty victim was not written back");
                    end else begin
                        dw_i <= dw_i + 1;
                        state <= ST_DW;
                    end
                end
            end

            ST_PASS: begin
                $display("fast clear: %0d words in %0d cycles (%0d line installs)", n_acc, sel_cyc, n_line);
                $finish;
            end

            default: state <= ST_RST;
        endcase
    end

    function void fail(input string msg);
        $display("FAIL: %s (cyc %0d state %0d acc %0d sel %0d)", msg, cyc, state, n_acc, sel_cyc);
        $fatal(1);
    endfunction
endmodule
