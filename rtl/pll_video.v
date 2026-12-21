// pll_video.v
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Pixel clock and the 5x TMDS serial clock, from the board oscillator.
// The CPU, SDRAM, and USB clocks stay on pll_main.
//
// ECP5 cannot generate the CEA pixel clocks exactly. These dividers are the
// closest pair that stays inside the PLL range (PFD >= 3.125 MHz, feedback
// divider <= 80, VCO 400-800 MHz) and keeps serial = 5 * pixel.
//
// 720p / 1080p, CEA 74.25 MHz. Achieved 74.285714 MHz (+481 ppm).
//   25 MHz in: /7 * 52 * 4 = 742.857 MHz VCO, serial /2, pixel /10
//   50 MHz in: /7 * 26 * 4 = 742.857 MHz VCO, serial /2, pixel /10
// VGA, CEA 25.175 MHz. Achieved 25.178571 MHz (+142 ppm).
//   25 MHz in: /7 * 47 * 3 = 503.571 MHz VCO, serial /4, pixel /20
//   50 MHz in: /14 * 47 * 3 = 503.571 MHz VCO, serial /4, pixel /20
//
// CLKOP is the feedback clock only. CLKOS and CLKOS2 are both 0 degrees
// (CPHASE = DIV-1), so the serial clock stays aligned with the pixel clock.

module pll_video #(
    parameter IN_HZ = 25_000_000
) (
    input  wire clkin,
    output wire clk_pixel,
    output wire clk_shift,
    output wire locked
);
`ifdef VIDEO_720P
    localparam HD = 1;
`elsif VIDEO_1080P
    localparam HD = 1;
`else
    localparam HD = 0;
`endif

    localparam CLKI_DIV  = (!HD && IN_HZ == 50_000_000) ? 14 : 7;
    localparam CLKFB_DIV = HD ? ((IN_HZ == 50_000_000) ? 26 : 52) : 47;
    localparam CLKOP_DIV = HD ? 4 : 3;
    localparam SHIFT_DIV = HD ? 2 : 4;
    localparam PIX_DIV   = HD ? 10 : 20;

    // Primary (feedback) static phase. Same expression as ecp5pll at 0 deg.
    localparam PHASE_X8     = ((CLKOP_DIV + 1) / 2) * 8 - 8 + (CLKOP_DIV / 2) * 8;
    localparam CLKOP_CPHASE = PHASE_X8 / 8;
    localparam CLKOP_FPHASE = PHASE_X8 % 8;

    wire clkop;

    if (IN_HZ != 25_000_000 && IN_HZ != 50_000_000)
        $error("pll_video IN_HZ must be 25000000 or 50000000");

(* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *) (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
EHXPLLL #(
        .PLLRST_ENA("DISABLED"),
        .INTFB_WAKE("DISABLED"),
        .STDBY_ENABLE("DISABLED"),
        .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"),
        .OUTDIVIDER_MUXB("DIVB"),
        .OUTDIVIDER_MUXC("DIVC"),
        .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(CLKI_DIV),
        .CLKOP_ENABLE("ENABLED"),
        .CLKOP_DIV(CLKOP_DIV),
        .CLKOP_CPHASE(CLKOP_CPHASE),
        .CLKOP_FPHASE(CLKOP_FPHASE),
        .CLKOS_ENABLE("ENABLED"),
        .CLKOS_DIV(SHIFT_DIV),
        .CLKOS_CPHASE(SHIFT_DIV - 1),
        .CLKOS_FPHASE(0),
        .CLKOS2_ENABLE("ENABLED"),
        .CLKOS2_DIV(PIX_DIV),
        .CLKOS2_CPHASE(PIX_DIV - 1),
        .CLKOS2_FPHASE(0),
        .FEEDBK_PATH("CLKOP"),
        .CLKFB_DIV(CLKFB_DIV)
    ) pll_i (
        .RST(1'b0),
        .STDBY(1'b0),
        .CLKI(clkin),
        .CLKOP(clkop),
        .CLKOS(clk_shift),
        .CLKOS2(clk_pixel),
        .CLKFB(clkop),
        .CLKINTFB(),
        .PHASESEL0(1'b0),
        .PHASESEL1(1'b0),
        .PHASEDIR(1'b1),
        .PHASESTEP(1'b1),
        .PHASELOADREG(1'b1),
        .PLLWAKESYNC(1'b0),
        .ENCLKOP(1'b0),
        .LOCK(locked)
    );
endmodule
