// fb_expand.sv
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Turn framebuffer bursts into RGB565 pairs for the pixel FIFO.
// RGB565 is packed as it arrives: two 16-bit beats become {second, first},
// with the first pixel in [15:0]. Indexed modes expand one pixel per clock
// through the palette. Two burst buffers let the next 32-byte read arrive
// while the previous one is still expanding. Padding past fb_width is
// consumed and not displayed.

module fb_expand (
    input  logic        clk,
    input  logic        run,
    input  logic [1:0]  fmt,
    input  logic [11:0] fb_width,
    input  logic        beat_valid,
    input  logic [15:0] beat_data,
    input  logic        burst_line_start,
    output logic [6:0]  pal_addr,
    input  logic [31:0] pal_data,
    output logic        fifo_we,
    output logic [31:0] fifo_data,
    output logic        burst_done
);
    logic [15:0] pixbuf [0:1][0:15];
    logic [4:0]  got [0:1];
    logic        line_bit [0:1];
    logic        wr_sel, rd_sel;
    logic [4:0]  ri;
    logic [3:0]  slot;
    logic [11:0] pix_left;
    logic        pix_nz = 1'b0;
    logic        vd1;
    logic [15:0] held;
    logic        lookup_valid;
    logic        lookup_emit;
    logic        lookup_half;
    logic        pair;
    logic [15:0] pix_lo;
    logic        idx_we;
    logic [31:0] idx_data;

    function automatic [4:0] pixels_per_beat(input logic [1:0] f);
        case (f)
            2'd1:    pixels_per_beat = 5'd2;
            2'd2:    pixels_per_beat = 5'd4;
            default: pixels_per_beat = 5'd16;
        endcase
    endfunction

    // Low byte is the earlier address. Within a byte the high nibble, or bit 7,
    // is the left pixel.
    function automatic [7:0] pix_index(
        input logic [15:0] bits,
        input logic [3:0]  which,
        input logic [1:0]  f
    );
        case (f)
            2'd1: pix_index = which[0] ? bits[15:8] : bits[7:0];
            2'd2: begin
                case (which[1:0])
                    2'd0:    pix_index = {4'b0, bits[7:4]};
                    2'd1:    pix_index = {4'b0, bits[3:0]};
                    2'd2:    pix_index = {4'b0, bits[15:12]};
                    default: pix_index = {4'b0, bits[11:8]};
                endcase
            end
            default: begin
                if (!which[3])
                    pix_index = {7'b0, bits[7 - which[2:0]]};
                else
                    pix_index = {7'b0, bits[15 - which[2:0]]};
            end
        endcase
    endfunction

    wire        have = (ri < got[rd_sel]) && (ri < 5'd16);
    wire        line_now = line_bit[rd_sel];
    wire        at_origin = (ri == 5'd0) && (slot == 4'd0) && line_now;
    // pix_nz is pix_left != 0. The line reload uses fb_width, which is stable
    // for the frame, so the decision is not a 12-bit mux plus a wide OR.
    wire        emit = at_origin ? (fb_width != 12'd0) : pix_nz;
    wire [7:0]  index = pix_index(pixbuf[rd_sel][ri[3:0]], slot, fmt);
    wire [15:0] looked = lookup_half ? pal_data[31:16] : pal_data[15:0];

    assign pal_addr = index[7:1];
    assign fifo_we = (fmt == 2'd0) ? (run && beat_valid && vd1) : idx_we;
    assign fifo_data = (fmt == 2'd0) ? {beat_data, held} : idx_data;

    always_ff @(posedge clk) begin
        burst_done <= 1'b0;
        idx_we <= 1'b0;
        if (!run || (fmt == 2'd0)) begin
            got[0] <= 5'd0;
            got[1] <= 5'd0;
            wr_sel <= 1'b0;
            rd_sel <= 1'b0;
            ri <= 5'd0;
            slot <= 4'd0;
            lookup_valid <= 1'b0;
            lookup_emit <= 1'b0;
            if (!run) begin
                pix_left <= 12'd0;
                pix_nz <= 1'b0;
                vd1 <= 1'b0;
                pair <= 1'b0;
            end else if (beat_valid) begin
                vd1 <= !vd1;
                held <= beat_data;
            end
        end else begin
            if (beat_valid && (got[wr_sel] < 5'd16)) begin
                pixbuf[wr_sel][got[wr_sel][3:0]] <= beat_data;
                if (got[wr_sel] == 5'd0)
                    line_bit[wr_sel] <= burst_line_start;
                if (got[wr_sel] == 5'd15)
                    wr_sel <= ~wr_sel;
                got[wr_sel] <= got[wr_sel] + 5'd1;
            end

            if (lookup_valid && lookup_emit) begin
                if (!pair) begin
                    pix_lo <= looked;
                    pair <= 1'b1;
                end else begin
                    idx_data <= {looked, pix_lo};
                    idx_we <= 1'b1;
                    pair <= 1'b0;
                end
            end

            if ((ri == 5'd16) && !lookup_valid) begin
                burst_done <= 1'b1;
                got[rd_sel] <= 5'd0;
                ri <= 5'd0;
                slot <= 4'd0;
                rd_sel <= ~rd_sel;
            end else if (have) begin
                lookup_half <= index[0];
                lookup_emit <= emit;
                lookup_valid <= emit;
                if (emit) begin
                    if (at_origin) begin
                        pix_left <= fb_width - 12'd1;
                        pix_nz <= (fb_width > 12'd1);
                    end else begin
                        pix_left <= pix_left - 12'd1;
                        pix_nz <= (pix_left > 12'd1);
                    end
                end
                if ((ri == 5'd0) && (slot == 4'd0) && line_now)
                    pair <= 1'b0;
                if ((5'(slot) + 5'd1) == pixels_per_beat(fmt)) begin
                    slot <= 4'd0;
                    ri <= ri + 5'd1;
                end else begin
                    slot <= slot + 4'd1;
                end
            end else begin
                lookup_valid <= 1'b0;
            end
        end
    end
endmodule
