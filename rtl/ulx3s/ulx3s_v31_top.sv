// ulx3s_v31_top.sv
// Copyright (c) 2023-2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Based on the Oberon ULX3S design

module ulx3s_v31_top(
    // System clock and reset
    input  wire logic clk_25mhz, // main clock input from external clock source

    // On-board user buttons and status LEDs
    input  wire logic [6:0] btn,
    output      logic [7:0] led,
    output      logic       wifi_en,

    // User GPIO (56 I/O pins) Header
    input  wire logic       \gn[1] ,    // ps/2 keyboard clock
    input  wire logic       \gn[3] ,    // ps/2 keyboard data
    inout       logic       \gn[0] ,    // ps/2 mouse clock
    inout       logic       \gn[2] ,    // ps/2 mouse data

    // USB Slave (FT231x) interface 
    output      logic ftdi_rxd,
    input  wire logic ftdi_txd,
     
    // SDRAM interface (For use with 16Mx16bit or 32Mx16bit SDR DRAM, depending on version)
    output      logic        sdram_csn, 
    output      logic        sdram_clk,	 // clock to SDRAM
    output      logic        sdram_cke,  // clock enable to SDRAM	
    output      logic        sdram_rasn, // SDRAM RAS
    output      logic        sdram_casn, // SDRAM CAS
    output      logic        sdram_wen,	 // SDRAM write-enable
    output      logic [12:0] sdram_a,	 // SDRAM address bus
    output      logic [1:0]  sdram_ba,	 // SDRAM bank-address
    output      logic [1:0]  sdram_dqm,
    inout       logic [15:0] sdram_d,	 // data bus to/from SDRAM	

`ifdef VIDEO
    // DVI interface
    output      logic [3:0] gpdi_dp,
`endif // VIDEO
     
    // SD/MMC Interface (Support either SPI or nibble-mode)
    // Escaped names must end with whitespace so the brackets match the LPF.
    output       logic       sd_clk, sd_cmd,
    input  wire logic  \sd_d[0] ,
    output      logic  \sd_d[1] ,
    output      logic  \sd_d[2] ,
    output      logic  \sd_d[3]
`ifdef USB
    ,
    // USB
    input  wire logic        usb_fpga_dp,     // D differential in
    inout  wire logic        usb_fpga_bd_dp,  // D+
    inout  wire logic        usb_fpga_bd_dn,  // D-
    inout  wire logic        usb_fpga_pu_dp,  // 1 = 1.5K up, 0 = 15K down, z = float
    inout  wire logic        usb_fpga_pu_dn   // 1 = 1.5K up, 0 = 15K down, z = float
`endif // USB
);
    assign wifi_en = 1'b0;
    assign \sd_d[1] = 1'b1;
    assign \sd_d[2] = 1'b1;

`ifdef VIDEO
`ifdef VIDEO_720P
    localparam pixel_clock_hz = 74_285_714; // CEA 74.25 MHz; see pll_video
`elsif VIDEO_1080P
    localparam pixel_clock_hz = 74_285_714; // CEA 74.25 MHz; see pll_video
`else // VGA
    localparam pixel_clock_hz = 25_178_571; // CEA 25.175 MHz; see pll_video
`endif
`endif // VIDEO

    assign sdram_cke = 1'b1; // SDRAM clock enable
`ifdef VIDEO
    logic pll_video_locked;
    logic clk_pixel, clk_shift;
    // Board oscillator is 25 MHz. CPU stays at 25 MHz on pll_main.
    pll_video #(.IN_HZ(25_000_000)) pll_video_inst (
        .clkin(clk_25mhz),
        .clk_pixel(clk_pixel),
        .clk_shift(clk_shift),
        .locked(pll_video_locked)
    );
`endif // VIDEO

    logic clk_cpu, clk_sdram, clk_usb;
    logic pll_main_locked;
`ifdef FAST
    localparam cpu_hz = 50_000_000;
`else
    localparam cpu_hz = 25_000_000;
`endif

    pll_main pll_main(
        .clkin(clk_25mhz),
        .clkout0(clk_sdram),
        .clkout1(clk_cpu),
        .clkout2(clk_usb),
        .locked(pll_main_locked)
    );

    assign sdram_clk = ~clk_sdram;

`ifdef VIDEO
    logic vga_hsync, vga_vsync, vga_blank;
    logic [7:0] vga_r, vga_g, vga_b;
    logic [11:0] beam_x, beam_y;
`ifdef AUDIO
    logic        sample_strobe;
    logic [15:0] audio_l, audio_r;
`endif // AUDIO
`endif // VIDEO

    logic pll_locked;
`ifdef VIDEO
    assign pll_locked = pll_main_locked & pll_video_locked;
`else // VIDEO
    assign pll_locked = pll_main_locked;
`endif // VIDEO

    soc_top #(
        .FREQ_HZ(cpu_hz),
        .BAUD_RATE(1_000_000)
    ) soc_top(
        .clk_cpu(clk_cpu),
        .clk_sdram(clk_sdram),
        .clk_usb(clk_usb),
`ifdef VIDEO
        .clk_pixel(clk_pixel),
`endif // VIDEO
        .reset_i(!pll_locked | ~btn[0]), // reset

        // UART
        .rx_i(ftdi_txd),
        .tx_o(ftdi_rxd),
        // LED
        .led_o(led),
        // SD card
        .sd_do_i(\sd_d[0] ),
        .sd_di_o(sd_cmd),
        .sd_ck_o(sd_clk),
        .sd_cs_n_o(\sd_d[3] ),
`ifdef VIDEO
        // VGA video
        .vga_hsync_o(vga_hsync),
        .vga_vsync_o(vga_vsync),
        .vga_blank_o(vga_blank),
        .vga_r_o(vga_r),
        .vga_g_o(vga_g),
        .vga_b_o(vga_b),
        .beam_x_i(beam_x),
        .beam_y_i(beam_y),
`ifdef AUDIO
        .sample_strobe_i(sample_strobe),
        .audio_l_o(audio_l),
        .audio_r_o(audio_r),
`endif // AUDIO
`endif // VIDEO
`ifdef PS2_KBD
        // PS/2 keyboard
        .ps2clka_i(\gn[1] ),  // keyboard clock
        .ps2data_i(\gn[3] ),  // keyboard data
`endif // PS2_KBD
`ifdef PS2_MOUSE
        // PS/2 mouse
        .ps2clkb_io(\gn[0] ), // mouse clock
        .ps2datb_io(\gn[2] ), // mouse data
`endif // PS2_MOUSE
`ifdef USB
        // USB
        .usb_fpga_dp(usb_fpga_dp),
        .usb_fpga_bd_dp(usb_fpga_bd_dp),
        .usb_fpga_bd_dn(usb_fpga_bd_dn),
        .usb_fpga_pu_dp(usb_fpga_pu_dp),
        .usb_fpga_pu_dn(usb_fpga_pu_dn),
`endif // USB
        // SDRAM
        .sdram_cas_n_o(sdram_casn),
        .sdram_ras_n_o(sdram_rasn),
        .sdram_cs_n_o(sdram_csn),
        .sdram_we_n_o(sdram_wen),
        .sdram_ba_o(sdram_ba),
        .sdram_addr_o(sdram_a),
        .sdram_data_io(sdram_d),
        .sdram_dqm_o(sdram_dqm)
    );

`ifdef VIDEO
    // Qualify lock on the board oscillator. Counting on clk_pixel can finish
    // during a lock glitch, and the sink then keeps that first bad mode.
    logic [1:0] vlock_meta = 2'b00;
    logic [1:0] button_meta = 2'b00;
    logic [23:0] hdmi_arm = 24'd0;
    logic hdmi_run = 1'b0;
    always_ff @(posedge clk_25mhz) begin
        vlock_meta <= {vlock_meta[0], pll_video_locked};
        button_meta <= {button_meta[0], btn[0]};
        if (!vlock_meta[1] || !button_meta[1]) begin
            hdmi_arm <= 24'd0;
            hdmi_run <= 1'b0;
        end else if (hdmi_arm != 24'd6_250_000) begin
            hdmi_arm <= hdmi_arm + 24'd1;
        end else begin
            hdmi_run <= 1'b1;
        end
    end
    logic [1:0] hdmi_run_pix = 2'b00;
    always_ff @(posedge clk_pixel or negedge hdmi_run) begin
        if (!hdmi_run)
            hdmi_run_pix <= 2'b00;
        else
            hdmi_run_pix <= {hdmi_run_pix[0], 1'b1};
    end
    wire hdmi_reset = ~hdmi_run_pix[1];

    hdmi_av #(
        .CLK_HZ(pixel_clock_hz),
`ifdef AUDIO
        .DVI_OUTPUT(1'b0)
`else
        .DVI_OUTPUT(1'b1)
`endif
    ) hdmi_av_inst (
        .clk_pixel(clk_pixel),
        .clk_pixel_x5(clk_shift),
        .reset(hdmi_reset),
        .rgb({vga_r, vga_g, vga_b}),
`ifdef AUDIO
        .audio_left(audio_l),
        .audio_right(audio_r),
        .sample_strobe(sample_strobe),
`else
        .audio_left(16'd0),
        .audio_right(16'd0),
        .sample_strobe(),
`endif
        .gpdi_dp(gpdi_dp),
        .cx(beam_x),
        .cy(beam_y)
    );
`endif // VIDEO

endmodule
