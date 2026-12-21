// icepi_zero_top.sv
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Based on the Oberon ULX3S design

module icepi_zero_top(
    // System clock and reset
    input  wire logic clk, // main clock input from external clock source

    // On-board user buttons and status LEDs
    input  wire logic [1:0] button,
    output      logic [4:0] led,

    // USB connectors. Without USB, connector 0 is the PS/2 keyboard and
    // connector 1 is the PS/2 mouse. USB host takes connector 0, and
    // USB_DUAL also takes connector 1.
    output      logic [1:0] usb_pull_dp, usb_pull_dn,
`ifdef USB
    inout       logic  \usb_dp[0] ,
    inout       logic  \usb_dn[0] ,
`else
    input wire  logic  \usb_dp[0] ,  // ps/2 keyboard clock
    input wire  logic  \usb_dn[0] ,  // ps/2 keyboard data
`endif
    inout       logic  \usb_dp[1] ,  // ps/2 mouse clock, or USB host port 1
    inout       logic  \usb_dn[1] ,  // ps/2 mouse data, or USB host port 1

    // USB Slave (FT231x) interface 
    output      logic usb_tx,
    input  wire logic usb_rx,
     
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
    inout       logic [15:0] sdram_dq,	 // data bus to/from SDRAM	

`ifdef VIDEO
    // DVI interface
    output      logic [3:0] gpdi_dp,
    output      logic [3:0] gpdi_dn,
`endif // VIDEO
     
    // SD/MMC Interface (Support either SPI or nibble-mode)
    // Escaped names must end with whitespace so the brackets match the LPF.
    output      logic       sd_clk, sd_cmd,
    input  wire logic  \sd_dat[0] ,
    output      logic  \sd_dat[1] ,
    output      logic  \sd_dat[2] ,
    output      logic  \sd_dat[3]
);

    assign \sd_dat[1] = 1'b1;
    assign \sd_dat[2] = 1'b1;

`ifdef USB_DUAL
    // Both pull pairs are driven by the host PHYs.
`elsif USB
    // Port 0 pull pins are driven by the host PHY. Port 1 stays a device pull-up.
    assign usb_pull_dp[1] = 1'b1;
    assign usb_pull_dn[1] = 1'b1;
`else
    assign usb_pull_dp = 2'b11; // pull USB D+ to +3.3V through 1.5K resistor
    assign usb_pull_dn = 2'b11; // pull USB D- to +3.3V through 1.5K resistor
`endif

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
    // Board oscillator is 50 MHz. CPU stays at 25 MHz on pll_main.
    pll_video #(.IN_HZ(50_000_000)) pll_video_inst (
        .clkin(clk),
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
        .clkin(clk),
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

    logic [7:0] led8;
    assign led = led8[4:0];

    soc_top #(
        .FREQ_HZ(cpu_hz),
        .BAUD_RATE(1_000_000)
`ifdef USB_DUAL
        , .USB_PORTS(2)
        , .USB_DIFF_RX(0)
`elsif USB
        , .USB_PORTS(1)
        , .USB_DIFF_RX(0)
`endif
    ) soc_top(
        .clk_cpu(clk_cpu),
        .clk_sdram(clk_sdram),
        .clk_usb(clk_usb),
`ifdef VIDEO
        .clk_pixel(clk_pixel),
`endif // VIDEO
        .reset_i(!pll_locked | ~button[0]), // reset

        // UART
        .rx_i(usb_rx),
        .tx_o(usb_tx),
        // LED
        .led_o(led8),
        // SD card
        .sd_do_i(\sd_dat[0] ),
        .sd_di_o(sd_cmd),
        .sd_ck_o(sd_clk),
        .sd_cs_n_o(\sd_dat[3] ),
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
        .ps2clka_i(\usb_dp[0] ),  // keyboard clock
        .ps2data_i(\usb_dn[0] ),  // keyboard data
`endif // PS2_KBD
`ifdef PS2_MOUSE
        // PS/2 mouse
        .ps2clkb_io(\usb_dp[1] ), // mouse clock
        .ps2datb_io(\usb_dn[1] ), // mouse data
`endif // PS2_MOUSE
`ifdef USB_DUAL
        .usb_fpga_dp(2'b00),
        .usb_fpga_bd_dp({\usb_dp[1] , \usb_dp[0] }),
        .usb_fpga_bd_dn({\usb_dn[1] , \usb_dn[0] }),
        .usb_fpga_pu_dp(usb_pull_dp),
        .usb_fpga_pu_dn(usb_pull_dn),
`elsif USB
        .usb_fpga_dp(1'b0),
        .usb_fpga_bd_dp(\usb_dp[0] ),
        .usb_fpga_bd_dn(\usb_dn[0] ),
        .usb_fpga_pu_dp(usb_pull_dp[0]),
        .usb_fpga_pu_dn(usb_pull_dn[0]),
`endif // USB
        // SDRAM
        .sdram_cas_n_o(sdram_casn),
        .sdram_ras_n_o(sdram_rasn),
        .sdram_cs_n_o(sdram_csn),
        .sdram_we_n_o(sdram_wen),
        .sdram_ba_o(sdram_ba),
        .sdram_addr_o(sdram_a),
        .sdram_data_io(sdram_dq),
        .sdram_dqm_o(sdram_dqm)
    );

`ifdef VIDEO
    // Qualify lock on the board oscillator. Counting on clk_pixel can finish
    // during a lock glitch, and the sink then keeps that first bad mode.
    // 250 ms of continuous lock also gives it a real gap after configuration.
    logic [1:0] vlock_meta = 2'b00;
    logic [1:0] button_meta = 2'b00;
    logic [23:0] hdmi_arm = 24'd0;
    logic hdmi_run = 1'b0;
    always_ff @(posedge clk) begin
        vlock_meta <= {vlock_meta[0], pll_video_locked};
        button_meta <= {button_meta[0], button[0]};
        if (!vlock_meta[1] || !button_meta[1]) begin
            hdmi_arm <= 24'd0;
            hdmi_run <= 1'b0;
        end else if (hdmi_arm != 24'd12_500_000) begin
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
        .TMDS_DIFFERENTIAL(1'b1),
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
        .gpdi_dn(gpdi_dn),
        .cx(beam_x),
        .cy(beam_y)
    );
`endif // VIDEO

endmodule
