// rgb565_to_rgb888.sv
// Copyright (c) 2024 Daniel Cliche
// SPDX-License-Identifier: MIT

// Ref.: https://github.com/agg23/openfpga-litex/blob/master/rtl/video/rgb565_to_rgb888.sv

module rgb565_to_rgb888 (
    input   wire logic [15:0] rgb565_i,
    output       logic [23:0] rgb888_o
);

    // Constants taken from https://stackoverflow.com/a/9069480
    // The scale factors are decomposed into shifts so they map to LUTs
    // instead of the scarce hard multipliers:
    //   527 = 512 + 16 - 1
    //   259 = 256 + 2 + 1
    wire [4:0] r5 = rgb565_i[15:11];
    wire [5:0] g6 = rgb565_i[10:5];
    wire [4:0] b5 = rgb565_i[4:0];

    wire [13:0] red   = ({9'd0, r5} << 9) + ({9'd0, r5} << 4) - {9'd0, r5} + 14'd23;
    wire [13:0] green = ({8'd0, g6} << 8) + ({8'd0, g6} << 1) + {8'd0, g6} + 14'd33;
    wire [13:0] blue  = ({9'd0, b5} << 9) + ({9'd0, b5} << 4) - {9'd0, b5} + 14'd23;

    assign rgb888_o[23:16] = red[13:6];
    assign rgb888_o[15:8]  = green[13:6];
    assign rgb888_o[7:0]   = blue[13:6];

endmodule
