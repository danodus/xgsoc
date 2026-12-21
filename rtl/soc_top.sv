// soc_top.sv
// Copyright (c) 2023-2025 Daniel Cliche
// SPDX-License-Identifier: MIT

/*
Project Oberon, Revised Edition 2013

Book copyright (C)2013 Niklaus Wirth and Juerg Gutknecht;
software copyright (C)2013 Niklaus Wirth (NW), Juerg Gutknecht (JG), Paul
Reed (PR/PDR).

Permission to use, copy, modify, and/or distribute this software and its
accompanying documentation (the "Software") for any purpose with or
without fee is hereby granted, provided that the above copyright notice
and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHORS DISCLAIM ALL WARRANTIES
WITH REGARD TO THE SOFTWARE, INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY, FITNESS AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS BE LIABLE FOR ANY CLAIM, SPECIAL, DIRECT, INDIRECT, OR
CONSEQUENTIAL DAMAGES OR ANY DAMAGES OR LIABILITY WHATSOEVER, WHETHER IN
AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE DEALINGS IN OR USE OR PERFORMANCE OF THE SOFTWARE.
*/

// NW 22.9.2015 / OberonStation ver 3.10.15 PDR
// with SRAM, byte access, flt.-pt., and gpio
// PS/2 mouse and network 7.1.2014 PDR
// Modified for SDRAM - Nicolae Dumitrache 2016: +cache (16KB, 4-way 8-set), +SDRAM interface (100Mhz)

module soc_top #(
    parameter FREQ_HZ = 25_000_000,
    parameter BAUD_RATE = 115_200,
    parameter DEFAULT_FB_ADDRESS = 32'h1000000,
    parameter USB_PORTS = 1,
    parameter USB_DIFF_RX = 1,
    // Each cache (I and D): 4 = 16 KB, 5 = 32 KB, 6 = 64 KB.
    parameter CACHE_SET_BITS = 4
) (
    input  wire logic        clk_cpu,
    input  wire logic        clk_sdram,
    input  wire logic        clk_usb,
`ifdef VIDEO
    input  wire logic        clk_pixel,
`ifdef HDMI
    input  wire logic [11:0] beam_x_i,
    input  wire logic [11:0] beam_y_i,
`endif // HDMI
`ifdef AUDIO
    input  wire logic        sample_strobe_i,
    output      logic [15:0] audio_l_o,
    output      logic [15:0] audio_r_o,
`endif // AUDIO
`endif // VIDEO
    input  wire logic        reset_i,
    // UART
    input  wire logic        rx_i,
    output      logic        tx_o,
    // LED
    output      logic [7:0]  led_o,
    // SD card
    input  wire logic        sd_do_i,
    output      logic        sd_di_o,
    output      logic        sd_ck_o,
    output      logic        sd_cs_n_o,
`ifdef VIDEO
    // VGA video
    output      logic        vga_hsync_o,
    output      logic        vga_vsync_o,
    output      logic        vga_blank_o,
    output      logic [7:0]  vga_r_o,
    output      logic [7:0]  vga_g_o,
    output      logic [7:0]  vga_b_o,
`endif
`ifdef PS2_KBD
    // PS/2 keyboard
    input  wire logic        ps2clka_i,
    input  wire logic        ps2data_i,
`endif // PS2_KBD
`ifdef PS2_MOUSE
    // PS/2 mouse
    inout       logic        ps2clkb_io,
    inout       logic        ps2datb_io,
`endif // PS/2 mouse
`ifdef USB
    // USB host, one bit per root port. Port 0 is at 0xE0000040.
    input  wire logic [USB_PORTS-1:0] usb_fpga_dp,     // D differential in
    inout  wire logic [USB_PORTS-1:0] usb_fpga_bd_dp,  // D+
    inout  wire logic [USB_PORTS-1:0] usb_fpga_bd_dn,  // D-
    inout  wire logic [USB_PORTS-1:0] usb_fpga_pu_dp,  // 1 = 1.5K up, 0 = 15K down, z = float
    inout  wire logic [USB_PORTS-1:0] usb_fpga_pu_dn,  // 1 = 1.5K up, 0 = 15K down, z = float
`endif // USB
    // SDRAM
    output      logic        sdram_cas_n_o,
    output      logic        sdram_ras_n_o,
    output      logic        sdram_cs_n_o,
    output      logic        sdram_we_n_o,
    output      logic [1:0]  sdram_ba_o,
    output      logic [12:0] sdram_addr_o,
    inout       logic [15:0] sdram_data_io,
    output wire logic [1:0]  sdram_dqm_o
);

    // IO addresses for read / write
    // 0  milliseconds / --
    // 1  -- / LEDs
    // 2  RS-232 data / RS-232 data (start)
    // 3  RS-232 status / RS-232 control
    // 4  SPI data / SPI data (start)
    // 5  SPI status / SPI control
    // 6  PS2 keyboard data / --
    // 7  PS2 keyboard status / --
    // 8  graphite
    // 9  -- / H resolution, V resolution
    // 10
    // 11
    // 12 PS2 mouse data / --
    // 13 PS2 mouse status / --
    // 14 hw configuration / --
    //    [0] video [1] ps2 kbd [2] ps2 mouse [3] usb [4] graphite [5] audio
    //    [7:6] usb host port count [31] simulation
    // 15 PCM sample / PCM status
    // 16-31 USB host port 0 (0xE0000040)
    // 48-63 USB host port 1 (0xE00000C0), present when USB_PORTS > 1
    // 32 zoom / zoom ([1:0]: 0 native, 1 half, 2 quarter)
    // 33 mtimecmp[31:0] / mtimecmp[31:0]
    // 34 mtimecmp[63:32] / mtimecmp[63:32]
    // 35 msip / msip (bit 0). time/timeh CSRs are mtime. MTIP is mtime >= mtimecmp.
    // 36 pixfmt / pixfmt ([1:0]: 0 RGB565, 1 8bpp, 2 4bpp, 3 1bpp). Latched at vertical blank.
    // Palette RAM is 256 RGB565 halfwords at 0xE0010000, not in this register file.

    logic is_simulation, is_graphite_avail, is_usb_avail, is_ps2_mouse_avail, is_ps2_kbd_avail, is_video_avail, is_audio_avail;
    logic [1:0] usb_port_count;
`ifndef SYNTHESIS
    assign is_simulation = 1;
`else
    assign is_simulation = 0;
`endif
`ifdef VIDEO_GRAPHITE
    assign is_graphite_avail = 1;
`else
    assign is_graphite_avail = 0;
`endif
`ifdef USB
    assign is_usb_avail = 1;
    assign usb_port_count = USB_PORTS[1:0];
`else
    assign is_usb_avail = 0;
    assign usb_port_count = 2'd0;
`endif
`ifdef PS2_KBD
    assign is_ps2_kbd_avail = 1;
`else
    assign is_ps2_kbd_avail = 0;
`endif
`ifdef PS2_MOUSE
    assign is_ps2_mouse_avail = 1;
`else
    assign is_ps2_mouse_avail = 0;
`endif
`ifdef VIDEO_FB
    assign is_video_avail = 1;
`else
    assign is_video_avail = 0;
`endif
`ifdef AUDIO
    assign is_audio_avail = 1;
`else
    assign is_audio_avail = 0;
`endif

`ifdef VIDEO_FB    
`ifdef VIDEO_720P
    localparam H_RES = 1280;
    localparam V_RES = 720;
    localparam H_POL = 1;
    localparam V_POL = 1;
`elsif VIDEO_1080P
    localparam H_RES = 1920;
    localparam V_RES = 1080;
    localparam H_POL = 1;
    localparam V_POL = 1;
`else // VGA
    localparam H_RES = 640;
    localparam V_RES = 480;
    localparam H_POL = 0;
    localparam V_POL = 0;
`endif
`endif // VIDEO

    logic rst_n = 1'b0;

`ifdef VIDEO
    // rst_n is released on clk_cpu. Synchronize that release into the pixel clock.
    logic [1:0] pix_rst_sync = 2'b00;
    always_ff @(posedge clk_pixel or negedge rst_n) begin
        if (!rst_n)
            pix_rst_sync <= 2'b00;
        else
            pix_rst_sync <= {pix_rst_sync[0], 1'b1};
    end
    wire rst_pix_n = pix_rst_sync[1];
`endif

`ifdef VIDEO_FB
    logic vga_hsync, vga_vsync;
    logic de;
    logic [15:0] RGB565;
    logic [23:0] RGB888;
    // zoom_req is the CPU write (0 native, 1 half, 2 quarter). zoom_active
    // is what scanout is using, copied at the next vertical blank.
    logic [1:0]     zoom_req = 2'd0;
    logic [1:0]     zoom_sdram_meta = 2'd0, zoom_sdram = 2'd0;
    logic [1:0]     zoom_active = 2'd0;
    logic [1:0]     zoom_cpu_meta = 2'd0, zoom_cpu = 2'd0;
    logic [1:0]     zoom_pix_meta = 2'd0, zoom_pix = 2'd0;
    // pixfmt_req is the CPU write. pixfmt_active is what scanout is using,
    // copied with zoom at the next vertical blank. burst_fmt is the format of
    // the read already handed to the SDRAM, so its beats are not reinterpreted
    // when the blank switches the mode.
    logic [1:0]     pixfmt_req = 2'd0;
    logic [1:0]     pixfmt_sdram_meta = 2'd0, pixfmt_sdram = 2'd0;
    logic [1:0]     pixfmt_active = 2'd0;
    logic [1:0]     burst_fmt = 2'd0;
    // Indexed bursts in flight. Two may overlap: one expanding, one still
    // being read from SDRAM. RGB565 leaves this at 0 and is not held.
    logic [1:0]     vid_inflight = 2'd0;
    logic [1:0]     vid_inflight_next;
    logic           line_start_hold = 1'b0;
    // While the FIFO is low, a cache line must not start between video
    // bursts. An indexed burst takes longer to expand than it takes to read,
    // and a 256-byte cache op in that gap underruns 720p.
    wire            vid_block = (vid_inflight >= 2'd2)
        || ((vid_inflight != 2'd0) && (pixfmt_active != burst_fmt));
    wire [15:0]     fb_hres = (zoom_cpu == 2'd2) ? 16'(H_RES/4) :
                              (zoom_cpu == 2'd1) ? 16'(H_RES/2) : 16'(H_RES);
    wire [15:0]     fb_vres = (zoom_cpu == 2'd2) ? 16'(V_RES/4) :
                              (zoom_cpu == 2'd1) ? 16'(V_RES/2) : 16'(V_RES);

    always_ff @(posedge clk_sdram) begin
        zoom_sdram_meta <= zoom_req;
        zoom_sdram <= zoom_sdram_meta;
        pixfmt_sdram_meta <= pixfmt_req;
        pixfmt_sdram <= pixfmt_sdram_meta;
    end
    always_ff @(posedge clk_cpu) begin
        zoom_cpu_meta <= zoom_active;
        zoom_cpu <= zoom_cpu_meta;
    end
    always_ff @(posedge clk_pixel) begin
        zoom_pix_meta <= zoom_active;
        zoom_pix <= zoom_pix_meta;
    end

    // vga_vsync is produced on clk_pixel. Sample it on clk_cpu for the
    // status register and for Graphite, which waits on this level.
    logic vga_vsync_meta = 1'b0, vga_vsync_cpu = 1'b0;
    always_ff @(posedge clk_cpu) begin
        vga_vsync_meta <= vga_vsync;
        vga_vsync_cpu <= vga_vsync_meta;
    end

    assign vga_r_o = RGB888[23:16];
    assign vga_g_o = RGB888[15:8];
    assign vga_b_o = RGB888[7:0];

    assign vga_hsync_o = H_POL ? vga_hsync : ~vga_hsync;
    assign vga_vsync_o = V_POL ? vga_vsync : ~vga_vsync;
    assign vga_blank_o = ~de;

    rgb565_to_rgb888 rgb565_to_rgb888(
        .rgb565_i(RGB565),
        .rgb888_o(RGB888)
    );
`endif // VIDEO

    logic [1:0]  MISO = {1'b1, sd_do_i};
    logic [1:0]  SCLK, MOSI;
    logic [1:0]  SS;
    logic cpu_ce;
    logic gpu_ce;
    logic cache_ready;
    logic cache_accept;
    logic cache_ctrl_mreq;
    logic gpu_active;
    logic cpu_active;
    // 0 = free, 1 = CPU owns the in-flight lookup, 2 = GPU owns it.
    logic [1:0] cache_hold = 2'd0;
    logic empty;
    logic qready = 1'b0;
    logic req_flush_cache;

    assign sd_di_o   = MOSI[0];
    assign sd_ck_o   = SCLK[0];
    assign sd_cs_n_o = SS[0];

    logic [31:0] adr;
    logic [5:0]  iowadr; // word address
    logic [31:0] inbus, inbus0;  // data to RISC core
    logic [31:0] inbusvid;
    logic [31:0] outbus;  // data from RISC core
    logic rd, wr, ioenb, dspreq;
    logic [3:0]  wmask;

    logic [7:0] dataTx, dataRx;
    logic rdyTx, rdyRx;
    logic startTx;
    logic doneRx;
`ifdef PS2_KBD
    logic [7:0] dataKbd;
    logic rdyKbd;
    logic doneKbd;
`endif // PS2_KBD
`ifdef PS2_MOUSE
    logic rdyMs;
    logic doneMs;
    logic [26:0] dataMs;
`endif // PS2_MOUSE
    logic limit;  // of cnt0

    logic [16:0] cnt0 = 0;
    logic [31:0] cnt1 = 0; // milliseconds

    logic [31:0] spiRx;
    logic spiStart, spiRdy;
    logic [3:0] spiCtrl;
    logic [19:0] vidadr = 0;

    assign iowadr = adr[7:2];
    assign ioenb = (adr[31:28] == 4'hE);
    // Devices occupy the documented 256-byte page. The rest of 0xE....... is
    // not SDRAM; the palette window below has its own select so it cannot
    // alias LED, UART, or the other registers through adr[7:2].
    wire io_page = (adr[31:8] == 24'hE00000);
`ifdef VIDEO_FB
    wire palette_sel = (adr[31:9] == 23'h700080);
    logic [31:0] pal_rdata;
    logic [31:0] pal_scan;
    logic [6:0]  pal_raddr;
`else
    wire palette_sel = 1'b0;
    wire [31:0] pal_rdata = 32'b0;
`endif
    wire mreq = !ioenb && !pm_sel;

    logic cpu_we, cpu_sel;
    assign rd = cpu_sel && !pm_sel && !cpu_we;
    assign wr = cpu_sel && !pm_sel && cpu_we;

    logic [31:0] pmout;
    prom prom(.adr(adr[11:2]), .data(pmout), .clk(clk_cpu), .ce(cpu_ce));

    logic pm_sel;
    assign pm_sel = adr[31:28] == 4'hF;

    /* Instruction fetch has its own bus and cache. Only the boot PROM at
     * 0xF0000000 bypasses it. PROM output is registered like the cache, so
     * remember whether the previous request was a PROM read. */
    logic [31:0] cpu_i_adr;
    logic        cpu_i_read;
    logic [31:0] cpu_i_rdata;
    logic        cpu_i_ack;
    logic [31:0] pmout_i;
    logic        i_req_pm_q = 1'b0;
    wire         i_pm_sel = (cpu_i_adr[31:28] == 4'hF);

    prom prom_instr(.adr(cpu_i_adr[11:2]), .data(pmout_i), .clk(clk_cpu), .ce(cpu_ce));

    logic        icache_ready;
    logic        icache_accept;
    logic        icache_mreq;
    logic [31:0] icache_dout;
    logic        icache_ddr_rd;
    logic        icache_ddr_wr;
    logic [17:0] icache_raddr;
    logic [17:0] icache_waddr;
    logic        icache_busy;
    logic        icache_write_data;
    logic        icache_flush_busy;
    logic        dcache_flush_busy;

    /* FENCE.I: clean the D-cache (so newly stored code reaches SDRAM) and
     * invalidate the I-cache, then tell the CPU it may refetch. */
    localparam logic [1:0] FENCE_IDLE = 2'd0;
    localparam logic [1:0] FENCE_WAIT = 2'd1;
    localparam logic [1:0] FENCE_DONE = 2'd2;
    logic [1:0]  fence_state = FENCE_IDLE;
    logic        fence_i_req;
    logic        fence_i_done;
    wire         fence_i_active = (fence_state != FENCE_IDLE) || fence_i_req;

    /* Hold instruction fetch off the SDRAM while the data cache is flushing
     * dirty lines or a fence is in progress, so a refill cannot read a stale
     * copy of freshly written code. */
    assign icache_mreq = cpu_i_read && !i_pm_sel && !dcache_flush_busy && !fence_i_active;
    assign cpu_i_ack = i_req_pm_q ? 1'b1 : icache_ready;
    assign cpu_i_rdata = i_req_pm_q ? pmout_i : icache_dout;

    always_ff @(posedge clk_cpu) begin
        if (!rst_n)
            i_req_pm_q <= 1'b0;
        else
            i_req_pm_q <= cpu_i_read && i_pm_sel;
    end

    /* The PROM and the cache return the word for the address of the previous
     * cycle, so the data mux must use that cycle's select. Using the live
     * address makes a combinational loop: the next fetch address is computed
     * from the word, and the word is chosen by that address. */
    logic pm_sel_q = 1'b0;
    always_ff @(posedge clk_cpu)
        pm_sel_q <= pm_sel;

    /* PROM, the palette, and the cache are posedge memories: the word is the
     * one captured for the address that was stable in the previous cycle.
     * I/O data is registered the same way, so its ack is one cycle after the
     * address. The CPU still holds that address on the ack cycle; a level
     * would stay high and retire the load or store that follows, with the
     * I/O register value in place of the memory word. One pulse per access. */
    wire slow_read = cpu_sel && !cpu_we && (pm_sel || palette_sel);
    wire io_req = cpu_sel && !mreq && !slow_read;
    logic slow_read_q = 1'b0;
    logic io_ack_q = 1'b0;
    // Which slave the previous cycle's address belonged to. The select is
    // registered so the ack that releases the pipeline does not depend on the
    // address being presented for the next lookup.
    logic use_cache_ack = 1'b0;
    logic use_slow_ack = 1'b0;
    logic use_io_ack = 1'b0;
    logic cpu_wait = 1'b0;
    always_ff @(posedge clk_cpu) begin
        if (!rst_n) begin
            slow_read_q <= 1'b0;
            io_ack_q <= 1'b0;
            use_cache_ack <= 1'b0;
            use_slow_ack <= 1'b0;
            use_io_ack <= 1'b0;
            cpu_wait <= 1'b0;
        end else begin
            if (cpu_ce) begin
                slow_read_q <= slow_read && !slow_read_q;
                io_ack_q <= io_req && !io_ack_q;
            end
            use_cache_ack <= cpu_active && cache_ctrl_mreq;
            use_slow_ack <= slow_read;
            use_io_ack <= io_req;
            cpu_wait <= mreq && !cpu_active;
        end
    end
    wire cpu_ack = cpu_wait ? 1'b0 :
                   use_cache_ack ? cache_ready :
                   use_slow_ack ? slow_read_q :
                   use_io_ack ? io_ack_q : 1'b0;
    // Retire cycle of an I/O or palette access. Cache responses keep
    // use_cache_ack set, so they do not pulse this.
    wire io_beat = cpu_ack && !use_cache_ack;

    logic [63:0] cpu_cycle;
    logic [63:0] mtimecmp = 64'hFFFFFFFFFFFFFFFF;
    logic msip = 1'b0;
    logic usb_intr;
    logic mtip;
    // The 64-bit compare is registered: it would otherwise sit at the start of
    // the interrupt -> trap -> pipeline flush path. The interrupt is one
    // cycle late, which is not observable.
    logic mtip_d = 1'b0;
    always_ff @(posedge clk_cpu)
        mtip_d <= cpu_cycle >= mtimecmp;
    assign mtip = mtip_d;
`ifndef USB
    assign usb_intr = 1'b0;
`endif

    rv32 #(
        .RESET_VEC_ADDR(32'hF0000000)
    ) cpu(
        .clk(clk_cpu),
        .reset_i(~rst_n),
        .ce_i(cpu_ce),

        // irq_i[0] external, irq_i[1] software
        .irq_i({msip, usb_intr}),
        .mtip_i(mtip),
        .eoi_o(),
        .cycle_o(cpu_cycle),

        // instruction memory bus
        .instr_read_o(cpu_i_read),
        .instr_addr_o(cpu_i_adr),
        .instr_data_i(cpu_i_rdata),
        .instr_ack_i(cpu_i_ack),

        // data memory bus
        .sel_o(cpu_sel),
        .addr_o(adr),
        .we_o(cpu_we),
        .wr_mask_o(wmask),
        .data_in_i(pm_sel_q ? pmout : inbus),
        .data_out_o(outbus),
        .ack_i(cpu_ack),

        // FENCE.I cache maintenance handshake
        .fence_i_o(fence_i_req),
        .fence_i_done_i(fence_i_done)
    );

    uart_rx #(.FREQ_HZ(FREQ_HZ), .BAUD_RATE(BAUD_RATE)) uart_rx(.clk(clk_cpu), .rst(rst_n), .RxD(rx_i), .fsel(1'b0), .done(doneRx),
    .data(dataRx), .rdy(rdyRx));
    uart_tx #(.FREQ_HZ(FREQ_HZ), .BAUD_RATE(BAUD_RATE)) uart_tx(.clk(clk_cpu), .rst(rst_n), .start(startTx), .fsel(1'b0),
    .data(dataTx), .TxD(tx_o), .rdy(rdyTx));
    spi #(.FREQ_HZ(FREQ_HZ)) spi(.clk(clk_cpu), .rst(rst_n), .start(spiStart), .dataTx(outbus),
    .fast(spiCtrl[2]), .dataRx(spiRx), .rdy(spiRdy),
        .SCLK(SCLK[0]), .MOSI(MOSI[0]), .MISO(MISO[0] & MISO[1]));


`ifdef VIDEO_FB
    video #(
        .H_RES(H_RES),  // horizontal resolution (pixels)
        .V_RES(V_RES),  // vertical resolution (lines)
`ifdef VIDEO_720P
        .CORDW(11),   // signed coordinate width (bits)
        .H_FP(110),   // horizontal front porch
        .H_SYNC(40),  // horizontal sync
        .H_BP(220),   // horizontal back porch
        .V_FP(5),     // vertical front porch
        .V_SYNC(5),   // vertical sync
        .V_BP(20)     // vertical back porch
`elsif VIDEO_1080P
        .CORDW(12),   // signed coordinate width (bits)
        .H_FP(88),    // horizontal front porch
        .H_SYNC(44),  // horizontal sync
        .H_BP(148),   // horizontal back porch
        .V_FP(4),     // vertical front porch
        .V_SYNC(5),   // vertical sync
        .V_BP(36)     // vertical back porch
`else
        .CORDW(11),   // signed coordinate width (bits)
        .H_FP(16),    // horizontal front porch
        .H_SYNC(96),  // horizontal sync
        .H_BP(48),    // horizontal back porch
        .V_FP(10),    // vertical front porch
        .V_SYNC(2),   // vertical sync
        .V_BP(33)     // vertical back porch
`endif
    )video(.clk(clk_cpu), .ce(qready), .pclk(clk_pixel), .req(dspreq),
    .viddata(inbusvid),
`ifdef HDMI
`ifdef VIDEO_1080P
    .cx(beam_x_i), .cy(beam_y_i),
`else
    .cx(beam_x_i[10:0]), .cy(beam_y_i[10:0]),
`endif
    .vid_ready(!empty),
`endif // HDMI
    .zoom(zoom_pix),
    .de(de), .RGB(RGB565), .hsync(vga_hsync), .vsync(vga_vsync));
`endif // VIDEO

`ifdef PS2_KBD
    ps2kbd ps2kbd(.clk(clk_cpu), .rst(rst_n), .done(doneKbd), .rdy(rdyKbd), .shift(),
    .data(dataKbd), .PS2C(ps2clka_i), .PS2D(ps2data_i));
`endif // PS2_KBD

`ifdef PS2_MOUSE
    ps2mouse
    #(.c_z_ena(1))
    ps2mouse
    (
    .clk(clk_cpu), .ps2m_reset(~rst_n), .ps2m_clk(ps2clkb_io), .ps2m_dat(ps2datb_io),
    .done(doneMs), .rdy(rdyMs), .data(dataMs)   
    );
`endif // PS2_MOUSE

`ifdef USB
    // One PHY and one register/SIE block per root port. Both share clk_usb.
    logic [31:0] sie_di [0:USB_PORTS-1];
    logic [31:0] sie_di_mux;
    logic [USB_PORTS-1:0] usb_intr_p;

    // Release reset in the USB clock domain. rst_n is synchronous to clk_cpu.
    logic [1:0] usb_rst_sync;
    always_ff @(posedge clk_usb or negedge rst_n) begin
        if (!rst_n)
            usb_rst_sync <= 2'b00;
        else
            usb_rst_sync <= {usb_rst_sync[0], 1'b1};
    end
    wire rst_usb = ~usb_rst_sync[1];

    generate
        for (genvar gi = 0; gi < USB_PORTS; gi = gi + 1) begin : usb_host
            logic utmi_txvalid, utmi_txready, utmi_rxvalid, utmi_rxactive, utmi_rxerror;
            logic utmi_termselect, utmi_dppulldown, utmi_dmpulldown;
            logic [1:0] utmi_linestate, utmi_op_mode, utmi_xcvrselect;
            logic [7:0] utmi_data_out, utmi_data_in;
            // Port 0: adr[7:6] == 01 (words 16-31). Port 1: adr[7:6] == 11 (words 48-63).
            wire port_sel = io_page & adr[6] & ((gi == 0) ? ~adr[7] : adr[7]);

            PHY #(
                .DIFF_RX(USB_DIFF_RX)
            ) utmi_phy (
                .clk_i(clk_usb),
                .rst_i(rst_usb),

                .utmi_data_out_i(utmi_data_out),
                .utmi_txvalid_i(utmi_txvalid),
                .utmi_txready_o(utmi_txready),

                .utmi_data_in_o(utmi_data_in),
                .utmi_rxvalid_o(utmi_rxvalid),
                .utmi_rxactive_o(utmi_rxactive),
                .utmi_rxerror_o(utmi_rxerror),
                .utmi_linestate_o(utmi_linestate),

                .utmi_op_mode_i(utmi_op_mode),
                .utmi_xcvrselect_i(utmi_xcvrselect),
                .utmi_termselect_i(utmi_termselect),
                .utmi_dppulldown_i(utmi_dppulldown),
                .utmi_dmpulldown_i(utmi_dmpulldown),

                .usb_fpga_dif(usb_fpga_dp[gi]),
                .usb_fpga_dp(usb_fpga_bd_dp[gi]),
                .usb_fpga_dn(usb_fpga_bd_dn[gi]),
                .usb_fpga_pu_dp(usb_fpga_pu_dp[gi]),
                .usb_fpga_pu_dn(usb_fpga_pu_dn[gi])
            );

            REGS usb_regs (
                .clk_cpu(clk_cpu),
                .clk_usb(clk_usb),
                .rst_i(~rst_n),
                .rst_usb_i(rst_usb),
                .led_o(),

                .m_sel(port_sel),
                .m_addr(adr[5:2]),
                .m_data_i(outbus),
                .m_data_o(sie_di[gi]),
                // One pulse per access. The CPU holds the address through the
                // ack cycle, so a bare rd/wr would push and pop twice.
                .m_rd(rd & io_beat),
                .m_wr(wr & io_beat),
                .m_intr_o(usb_intr_p[gi]),

                .utmi_data_in_i(utmi_data_in),
                .utmi_rxvalid_i(utmi_rxvalid),
                .utmi_rxactive_i(utmi_rxactive),
                .utmi_rxerror_i(utmi_rxerror),
                .utmi_linestate_i(utmi_linestate),

                .utmi_data_out_o(utmi_data_out),
                .utmi_txvalid_o(utmi_txvalid),
                .utmi_txready_i(utmi_txready),

                .utmi_op_mode_o(utmi_op_mode),
                .utmi_xcvrselect_o(utmi_xcvrselect),
                .utmi_termselect_o(utmi_termselect),
                .utmi_dppulldown_o(utmi_dppulldown),
                .utmi_dmpulldown_o(utmi_dmpulldown)
            );
        end
    endgenerate

    generate
        if (USB_PORTS > 1) begin : usb_rdata_mux
            assign sie_di_mux = adr[7] ? sie_di[1] : sie_di[0];
        end else begin : usb_rdata_mux
            assign sie_di_mux = sie_di[0];
        end
    endgenerate

    assign usb_intr = |usb_intr_p;
`endif // USB

`ifdef VIDEO_FB
    logic [31:0]    fb_addr;

`ifdef VIDEO_GRAPHITE
    // Graphite
    logic           graphite_cmd_axis_tvalid;
    logic           graphite_cmd_axis_tready;
    logic [31:0]    graphite_cmd_axis_tdata;

    logic graphite_vram_sel;
    logic graphite_vram_wr;
    logic [3:0] graphite_vram_mask;
    logic [31:0] graphite_vram_addr;
    logic [15:0] graphite_vram_data_in, graphite_vram_data_out;
    logic [31:0] graphite_front_addr;
    logic graphite_swap;
    logic graphite_vram_line;
    logic use_graphite_front_addr;

    graphite #(
        .FB_ADDRESS(DEFAULT_FB_ADDRESS >> 'd1),
        .FB_WIDTH(H_RES),
        .FB_HEIGHT(V_RES)
    ) graphite(
        .clk(clk_cpu),
        .reset_i(~rst_n),
        .ce_i(gpu_ce),

        // AXI stream command interface (slave)
        .cmd_axis_tvalid_i(graphite_cmd_axis_tvalid),
        .cmd_axis_tready_o(graphite_cmd_axis_tready),
        .cmd_axis_tdata_i(graphite_cmd_axis_tdata),

        // VRAM write
        .vram_sel_o(graphite_vram_sel),
        .vram_wr_o(graphite_vram_wr),
        .vram_mask_o(graphite_vram_mask),
        .vram_addr_o(graphite_vram_addr),
        .vram_data_in_i(graphite_vram_addr[0] ? inbus0[31:16] : inbus0[15:0]),
        .vram_data_out_o(graphite_vram_data_out),
        .vram_ack_i(gpu_active && cache_ready),
        .vram_accept_i(gpu_active && cache_accept),
        .vram_line_o(graphite_vram_line),

        .vsync_i(vga_vsync_cpu),
        .swap_o(graphite_swap),
        .front_addr_o(graphite_front_addr),
        .clear_o(),
        .zoom_i(zoom_cpu)
    );
`endif // VIDEO_GRAPHITE

`endif // VIDEO_FB

`ifdef AUDIO
    logic pcm_full;
    logic pcm_empty;
    logic [31:0] pcm_rd_data;
    wire pcm_wr = cpu_ce && wr && io_page && io_beat && (iowadr == 5'd15) && !pcm_full;
    wire pcm_rd = sample_strobe_i && !pcm_empty;

    pcm_fifo pcm_fifo_inst (
        .clk_wr(clk_cpu),
        .clk_rd(clk_pixel),
        .rst_n(rst_n),
        .wr_en(pcm_wr),
        .wr_data(outbus),
        .full(pcm_full),
        .rd_en(pcm_rd),
        .rd_data(pcm_rd_data),
        .empty(pcm_empty)
    );

    // sample_strobe captures the sample already on audio_* (same edge as hdmi).
    // Load the following sample, or silence when the FIFO is empty.
    always_ff @(posedge clk_pixel or negedge rst_pix_n) begin
        if (!rst_pix_n) begin
            audio_l_o <= 16'd0;
            audio_r_o <= 16'd0;
        end else if (sample_strobe_i) begin
            if (!pcm_empty) begin
                audio_l_o <= pcm_rd_data[15:0];
                audio_r_o <= pcm_rd_data[31:16];
            end else begin
                audio_l_o <= 16'd0;
                audio_r_o <= 16'd0;
            end
        end
    end
`endif // AUDIO

    /* Register-read mux, selected by the address on the bus. It is only
     * captured into io_rdata_q (below); the CPU never sees it in the same
     * cycle, which would form a combinational loop with the fetch address. */
    logic [31:0] io_rdata_d;
    assign io_rdata_d =
    ((iowadr == 0) ? cnt1 :
        (iowadr == 1) ? {32'b0 } :
        (iowadr == 2) ? {24'b0, dataRx} :
        (iowadr == 3) ? {30'b0, rdyTx, rdyRx} :
        (iowadr == 4) ? spiRx :
        (iowadr == 5) ? {31'b0, spiRdy} :
`ifdef PS2_KBD
        (iowadr == 6) ? {24'b0, dataKbd} :
        (iowadr == 7) ? {31'b0, rdyKbd} :
`else // PS2_KBD
        (iowadr == 6) ? {32'b0} :
        (iowadr == 7) ? {32'b0} :
`endif // PS2_KBD
`ifdef VIDEO_FB
`ifdef VIDEO_GRAPHITE
        (iowadr == 8) ? {31'b0, graphite_cmd_axis_tready && !graphite_cmd_axis_tvalid} :
`else
        (iowadr == 8) ? {32'b0} :
`endif
        (iowadr == 9) ? {fb_hres, fb_vres} :
        (iowadr == 10) ? fb_addr :
        (iowadr == 11) ? {31'b0, vga_vsync_cpu} :
`else // VIDEO
        (iowadr == 8) ? {32'b0} :
        (iowadr == 9) ? {32'b0} :
        (iowadr == 10) ? {32'b0} :
        (iowadr == 11) ? {32'b0} :
`endif // VIDEO
`ifdef PS2_MOUSE
        (iowadr == 12) ? {5'b0, dataMs} :
        (iowadr == 13) ? {31'b0, rdyMs} :
`else // PS2_MOUSE
        (iowadr == 12) ? {32'b0} :
        (iowadr == 13) ? {32'b0} :
`endif // PS2_MOUSE
`ifdef AUDIO
        (iowadr == 15) ? {31'b0, ~pcm_full} :
`endif // AUDIO
        (iowadr == 14) ? {is_simulation, 23'b0, usb_port_count, is_audio_avail, is_graphite_avail, is_usb_avail, is_ps2_mouse_avail, is_ps2_kbd_avail, is_video_avail} :
`ifdef USB
        ((iowadr >= 16 && iowadr < 32) || (USB_PORTS > 1 && iowadr >= 48)) ? sie_di_mux :
`endif // USB
`ifdef VIDEO_FB
        (iowadr == 6'd32) ? {30'b0, zoom_req} :
`endif // VIDEO_FB
        (iowadr == 6'd33) ? mtimecmp[31:0] :
        (iowadr == 6'd34) ? mtimecmp[63:32] :
        (iowadr == 6'd35) ? {31'b0, msip} :
`ifdef VIDEO_FB
        (iowadr == 6'd36) ? {30'b0, pixfmt_req} :
`endif
        32'd0);

    /* Every CPU response (cache, palette, I/O registers) is the answer for the
     * address of the previous cycle, like the PROM, and is chosen by selects
     * registered from that cycle. Nothing here depends on the live address. */
    logic        palette_sel_q = 1'b0;
    logic        io_page_q = 1'b0;
    logic        ioenb_q = 1'b0;
    logic [31:0] io_rdata_q = 32'b0;
    always_ff @(posedge clk_cpu) begin
        palette_sel_q <= palette_sel;
        io_page_q <= io_page;
        ioenb_q <= ioenb;
        io_rdata_q <= io_rdata_d;
    end

    assign inbus = palette_sel_q ? pal_rdata :
                   ~io_page_q ? (ioenb_q ? 32'b0 : inbus0) :
                   io_rdata_q;

    assign dataTx = outbus[7:0];
    assign startTx = wr & io_page & (iowadr == 2) & io_beat;
    assign limit = (cnt0 == FREQ_HZ / 1000 - 1);
    assign spiStart = wr & io_page & (iowadr == 4) & io_beat;
    assign SS = ~spiCtrl[1:0];  //active low slave select
    assign MOSI[1] = MOSI[0], SCLK[1] = SCLK[0];

    always @(posedge clk_cpu) begin
        doneRx <= 1'b0;
        if (rd & io_page & (iowadr == 2) & io_beat)
            doneRx <= 1'b1;
    end    

`ifdef PS2_KBD
    always @(posedge clk_cpu) begin
        doneKbd <= 1'b0;
        if (rd & io_page & (iowadr == 6) & io_beat)
            doneKbd <= 1'b1;
    end
`endif // PS2_KBD

`ifdef PS2_MOUSE
    always @(posedge clk_cpu) begin
        doneMs <= 1'b0;
        if (rd & io_page & (iowadr == 12) & io_beat)
            doneMs <= 1'b1;
    end
`endif // PS2_MOUSE

    // Auto reset and counter
    always_ff @(posedge clk_cpu) begin
    `ifdef SYNTHESIS
        rst_n <= ((cnt1[4:0] == 0) & limit) ? ~reset_i : rst_n;
    `else // SYNTHESIS
        rst_n <= ~reset_i;
    `endif // SYNTHESIS
        cnt0 <= limit ? 0 : cnt0 + 1;
        cnt1 <= cnt1 + limit;
    end

    // IO write
    always_ff @(posedge clk_cpu) begin
        if (~rst_n) begin
            led_o <= 8'd0;
            spiCtrl <= 4'd0;
            mtimecmp <= 64'hFFFFFFFFFFFFFFFF;
            msip <= 1'b0;
`ifdef VIDEO_FB
            fb_addr <= DEFAULT_FB_ADDRESS;
            zoom_req <= 2'd0;
            pixfmt_req <= 2'd0;
`ifdef VIDEO_GRAPHITE
            graphite_cmd_axis_tvalid <= 1'b0;
            use_graphite_front_addr <= 1'b0;
`endif // VIDEO_GRAPHITE
`endif // VIDEO
            req_flush_cache <= 1'b0;
        end else begin
`ifdef VIDEO_GRAPHITE
            graphite_cmd_axis_tvalid <= 1'b0;
`endif // VIDEO_GRAPHITE
            req_flush_cache <= 1'b0;
            // Ack low keeps a store on the bus for another cycle. The side
            // effect belongs to the cycle the CPU retires it, and not to a
            // cache response that is completing a different access.
            if(cpu_ce && wr && io_page && io_beat) begin
                if (iowadr == 1)
                    led_o <= outbus[7:0];
                else if (iowadr == 5)
                    spiCtrl <= outbus[3:0];
`ifdef VIDEO_GRAPHITE
                else if (iowadr == 8) begin
                    graphite_cmd_axis_tdata  <= outbus[31:0];
                    graphite_cmd_axis_tvalid <= 1'b1;
                    use_graphite_front_addr <= 1'b1;    // Graphite will handle the fb address
                end
`endif // VIDEO_GRAPHITE
                else if (iowadr == 9) begin
                    if (outbus[0])
                        req_flush_cache <= 1'b1;
                end
`ifdef VIDEO_FB
                else if (iowadr == 10) begin
                    fb_addr <= outbus[31:0];
`ifdef VIDEO_GRAPHITE
                    use_graphite_front_addr <= 1'b0;
`endif // VIDEO_GRAPHITE
                end
                else if (iowadr == 6'd32) begin
                    if (outbus[1:0] <= 2'd2)
                        zoom_req <= outbus[1:0];
                end
                else if (iowadr == 6'd36)
                    pixfmt_req <= outbus[1:0];
`endif // VIDEO
                else if (iowadr == 6'd33)
                    mtimecmp[31:0] <= outbus;
                else if (iowadr == 6'd34)
                    mtimecmp[63:32] <= outbus;
                else if (iowadr == 6'd35)
                    msip <= outbus[0];
            end
        end
    end

    logic [1:0]  cntrl0_user_command_register;
    logic [15:0] cntrl0_user_input_data;
    logic [15:0] sys_DOUT;
    logic        sys_rd_data_valid;
    logic        sys_wr_data_valid;
    logic [1:0]  sys_cmd_ack;
    logic        crw = 1'b0;
    logic [17:0] waddr;
    logic [17:0] raddr;

    /* Two cache controllers share the single SDRAM line port. The owner keeps
     * it from ARM through REPLAY so beats of one refill cannot go to the other
     * cache, and the other cache waits in ST_FILL until the owner finishes. */
    logic        dcache_ddr_rd;
    logic        dcache_ddr_wr;
    logic [17:0] dcache_raddr;
    logic [17:0] dcache_waddr;
    logic        dcache_busy;
    logic        dcache_write_data;
    logic        dcache_read_data;
    logic [1:0]  sdram_owner = 2'd0;

    always_ff @(posedge clk_cpu) begin
        if (!rst_n)
            sdram_owner <= 2'd0;
        else if (sdram_owner == 2'd0) begin
            if (icache_busy)
                sdram_owner <= 2'd1;
            else if (dcache_busy)
                sdram_owner <= 2'd2;
        end else if (sdram_owner == 2'd1) begin
            if (!icache_busy)
                sdram_owner <= dcache_busy ? 2'd2 : 2'd0;
        end else if (sdram_owner == 2'd2) begin
            if (!dcache_busy)
                sdram_owner <= icache_busy ? 2'd1 : 2'd0;
        end
    end

    wire [17:0] cache_waddr = dcache_waddr;
    wire [17:0] cache_raddr = (sdram_owner == 2'd1) ? icache_raddr : dcache_raddr;
    logic        ddr_rd;
    logic        ddr_wr;
    assign waddr = cache_waddr;
    assign raddr = cache_raddr;
    assign ddr_rd = (sdram_owner == 2'd1) ? icache_ddr_rd :
                    (sdram_owner == 2'd2) ? dcache_ddr_rd : 1'b0;
    assign ddr_wr = (sdram_owner == 2'd2) ? dcache_ddr_wr : 1'b0;

    wire line_read_data = crw && sys_rd_data_valid;
    wire line_write_data = crw && sys_wr_data_valid;
    assign icache_write_data = line_read_data && (sdram_owner == 2'd1);
    assign dcache_write_data = line_read_data && (sdram_owner == 2'd2);
    assign dcache_read_data = line_write_data && (sdram_owner == 2'd2);

    logic [22:0] sys_addr;
`ifdef VIDEO_FB
    logic [19:0] front_vidadr;
`ifdef VIDEO_GRAPHITE
    assign front_vidadr = (use_graphite_front_addr ? graphite_front_addr[23:4] : fb_addr[24:5]) + vidadr;
`else // VIDEO_GRAPHITE
    assign front_vidadr = fb_addr[24:5] + vidadr;
`endif // VIDEO_GRAPHITE
`endif // VIDEO
    always_comb begin
        sys_addr = 23'hxxxxx;
        case(cntrl0_user_command_register)
            2'b01: sys_addr = {waddr[16:0], 6'b000000}; // write 256bytes
`ifdef VIDEO_FB
            2'b10: sys_addr = {front_vidadr, 3'b000}; // read 32bytes video
`endif // VIDEO
            2'b11: sys_addr = {raddr[16:0], 6'b000000}; // read 256bytes, latched miss line
            default: begin
            end
        endcase
    end

    // Command: 00 idle, 01 write 128 words, 10 read 16 words, 11 read 128 words.
    sdram_controller sdram
    (
        .clk(clk_sdram),
        .cmd(cntrl0_user_command_register),
        .addr(sys_addr),                    // word address
        .din(cntrl0_user_input_data),
        .dout(sys_DOUT),
        .rd_valid(sys_rd_data_valid),
        .wr_valid(sys_wr_data_valid),
        .ack(sys_cmd_ack),

        .sdr_cs_n(sdram_cs_n_o),
        .sdr_ras_n(sdram_ras_n_o),
        .sdr_cas_n(sdram_cas_n_o),
        .sdr_we_n(sdram_we_n_o),
        .sdr_ba(sdram_ba_o),
        .sdr_a(sdram_addr_o),
        .sdr_dq(sdram_data_io),
        .sdr_dqm(sdram_dqm_o)
    );
    
    logic [31:0] cache_ctrl_adr;
    logic [31:0] cache_ctrl_din;
    logic [3:0] cache_ctrl_wmask;

`ifdef VIDEO_GRAPHITE
    // The master that was accepted keeps the cache until that lookup's ready.
    // A new request accepted on the ready cycle (the CPU's next address, or
    // another GPU word) keeps the same winner. Ready low is a miss: the
    // address stays put and the other master waits.
    always_ff @(posedge clk_cpu) begin
        if (~rst_n)
            cache_hold <= 2'd0;
        else if (cache_accept)
            cache_hold <= gpu_active ? 2'd2 : 2'd1;
        else if (cache_ready)
            cache_hold <= 2'd0;
    end

    always_comb begin
        if (cache_hold == 2'd2) begin
            gpu_active = 1'b1;
            cpu_active = 1'b0;
        end else if (cache_hold == 2'd1) begin
            gpu_active = 1'b0;
            cpu_active = 1'b1;
        end else if (graphite_vram_sel) begin
            gpu_active = 1'b1;
            cpu_active = 1'b0;
        end else if (mreq) begin
            gpu_active = 1'b0;
            cpu_active = 1'b1;
        end else begin
            gpu_active = 1'b0;
            cpu_active = 1'b0;
        end
    end

    // Graphite's VRAM port has an ack pin, so its clock enable stays high
    // like the CPU's. Drawing holds one address until ready, so a hit takes
    // two cycles. Clear posts the next word on accept, while ready is high.
    assign gpu_ce = 1'b1;
    // Miss cycles stay enabled so mcycle counts them. The pipeline waits on ack.
    assign cpu_ce = 1'b1;
`else
    assign gpu_active = 1'b0;
    assign cpu_active = 1'b1;
    assign cpu_ce = 1'b1;
    assign gpu_ce = 1'b1;
    wire _cache_hold_unused = &{1'b0, cache_accept, cache_hold, 1'b0};
`endif

    always_comb begin
`ifdef VIDEO_GRAPHITE
        if (gpu_active) begin
            cache_ctrl_adr = {graphite_vram_addr[31:1], 2'b0};
            cache_ctrl_din = {graphite_vram_data_out, graphite_vram_data_out};
            cache_ctrl_mreq = graphite_vram_sel;
            // Clear pairs set the mask to all four bytes. A draw covers the
            // halfword selected by addr[0], which is what the mask carries.
            cache_ctrl_wmask = graphite_vram_wr ? graphite_vram_mask : 4'b0;
        end else
`endif // VIDEO_GRAPHITE
        begin
            cache_ctrl_adr = adr;
            cache_ctrl_din = outbus;
`ifdef VIDEO_GRAPHITE
            cache_ctrl_mreq = cpu_active && cpu_sel && mreq;
`else
            cache_ctrl_mreq = cpu_sel && mreq;
`endif
            cache_ctrl_wmask = wmask & {4{wr}};
        end
    end

    wire fence_i_flush = (fence_state == FENCE_IDLE) && fence_i_req;

    always_ff @(posedge clk_cpu) begin
        if (!rst_n) begin
            fence_state <= FENCE_IDLE;
            fence_i_done <= 1'b0;
        end else begin
            case (fence_state)
                FENCE_IDLE: begin
                    fence_i_done <= 1'b0;
                    if (fence_i_req)
                        fence_state <= FENCE_WAIT;
                end
                FENCE_WAIT: begin
                    fence_i_done <= 1'b0;
                    if (!dcache_flush_busy && !icache_flush_busy) begin
                        fence_i_done <= 1'b1;
                        fence_state <= FENCE_DONE;
                    end
                end
                FENCE_DONE: begin
                    fence_i_done <= 1'b1;
                    if (!fence_i_req) begin
                        fence_i_done <= 1'b0;
                        fence_state <= FENCE_IDLE;
                    end
                end
                default: begin
                    fence_i_done <= 1'b0;
                    fence_state <= FENCE_IDLE;
                end
            endcase
        end
    end

    cache_controller #(
        .SET_BITS(CACHE_SET_BITS)
    ) cache_ctrl 
    (
         .addr(cache_ctrl_adr[25:0]), 
         .dout(inbus0), 
         .din(cache_ctrl_din), 
         .clk(clk_cpu),
         .mreq(cache_ctrl_mreq), 
         .wmask(cache_ctrl_wmask),
`ifdef VIDEO_GRAPHITE
         .line_wr(gpu_active && graphite_vram_line),
`else
         .line_wr(1'b0),
`endif
         .ready(cache_ready),
         .accept(cache_accept), 
         .mem_busy_out(dcache_busy),
         .flush_busy_out(dcache_flush_busy),
         .ddr_din(sys_DOUT), 
         .ddr_dout(cntrl0_user_input_data), 
         .ddr_clk(clk_sdram), 
         .ddr_rd(dcache_ddr_rd), 
         .ddr_wr(dcache_ddr_wr),
         .raddr(dcache_raddr),
         .waddr(dcache_waddr),
         .cache_write_data(dcache_write_data), // read DDR, write to cache
         .cache_read_data(dcache_read_data),
`ifdef VIDEO_GRAPHITE
         .flush(graphite_swap | req_flush_cache | fence_i_flush)
`else
         .flush(req_flush_cache | fence_i_flush)
`endif
    );

    cache_controller #(
        .SET_BITS(CACHE_SET_BITS),
        .INVALIDATE(1)
    ) icache_ctrl
    (
         .addr(cpu_i_adr[25:0]),
         .dout(icache_dout),
         .din(32'b0),
         .clk(clk_cpu),
         .mreq(icache_mreq),
         .wmask(4'b0),
         .line_wr(1'b0),
         .ready(icache_ready),
         .accept(icache_accept),
         .mem_busy_out(icache_busy),
         .flush_busy_out(icache_flush_busy),
         .ddr_din(sys_DOUT),
         .ddr_dout(),
         .ddr_clk(clk_sdram),
         .ddr_rd(icache_ddr_rd),
         .ddr_wr(icache_ddr_wr),
         .raddr(icache_raddr),
         .waddr(icache_waddr),
         .cache_write_data(icache_write_data),
         .cache_read_data(1'b0),
         .flush(fence_i_flush)
    );

`ifdef VIDEO_FB
    logic        almost_empty, almost_empty2;
    logic        exp_we;
    logic [31:0] exp_data;
    logic        exp_burst_done;
`ifdef HDMI
    // The transmitter restarts at (0,0) on reset while this FIFO keeps its
    // phase, so the picture origin changed every time reset was released.
    // Once per frame, at the start of vertical blank, discard the FIFO and
    // read the framebuffer from address 0 again before active video.
    localparam logic [1:0] VID_RUN   = 2'd0;
    localparam logic [1:0] VID_DRAIN = 2'd1;
    localparam logic [1:0] VID_RESET = 2'd2;
    localparam logic [1:0] VID_HOLD  = 2'd3;
    logic [1:0] vid_phase = VID_RUN;
    logic [1:0] vid_flush_sync;
    logic [1:0] vid_quiet;
    logic       vid_flush_req = 1'b0;
    logic       vid_flush_hold = 1'b0;
    logic       vid_wr_reset = 1'b0;
    logic       vid_rd_reset = 1'b0;
    logic       vid_hold_meta, vid_hold_sync;
    logic [1:0] vid_rd_rst_cnt = 2'd0;
    wire         exp_run = (vid_phase == VID_RUN);
`else
    wire         exp_run = 1'b1;
`endif
    wire         exp_beat = exp_run && !crw && sys_rd_data_valid;

    // 128 words: two RGB565 colors each, so 256 entries at 0xE0010000.
    bram32bit #(.addr_width(7)) palette_ram (
        .clk_a(clk_cpu),
        .clk_b(clk_sdram),
        .clken_a(1'b1),
        .clken_b(1'b1),
        .addr_a(adr[8:2]),
        .addr_b(pal_raddr),
        .we_a((palette_sel && wr && cpu_ce && io_beat) ? wmask : 4'b0),
        .we_b(4'b0),
        .data_in_a(outbus),
        .data_in_b(32'b0),
        .data_out_a(pal_rdata),
        .data_out_b(pal_scan)
    );

    fb_expand fb_expand_inst (
        .clk(clk_sdram),
        .run(exp_run),
        .fmt(burst_fmt),
        .fb_width(fb_src_w),
        .beat_valid(exp_beat),
        .beat_data(sys_DOUT),
        .burst_line_start(line_start_hold),
        .pal_addr(pal_raddr),
        .pal_data(pal_scan),
        .fifo_we(exp_we),
        .fifo_data(exp_data),
        .burst_done(exp_burst_done)
    );

    vqueue #(
       .almost_empty(128),
       .almost_empty2(512),
       .addr_width(10)
    ) vqueue_inst(
      .WrClock(clk_sdram), // input wr_clk
      .RdClock(clk_pixel), // input rd_clk
      .Data(exp_data), // input [31 : 0] din
      .WrEn(exp_we), // input wr_en
      .RdEn(dspreq), // input rd_en
      .Q(inbusvid), // output [31 : 0] dout
      .Full(), // output full
      .Empty(empty), // output empty
      .AlmostFull(),
      .AlmostEmpty(almost_empty), // output prog_empty
      .AlmostEmpty2(almost_empty2),
`ifdef HDMI
      .Reset(vid_wr_reset),
      .RPReset(vid_rd_reset)
`else
      .Reset(1'b0),
      .RPReset(1'b0)
`endif
    );

`ifdef HDMI
    always_ff @(posedge clk_pixel) begin
        vid_hold_meta <= vid_flush_hold;
        vid_hold_sync <= vid_hold_meta;
        if (!vid_hold_sync) begin
            vid_rd_rst_cnt <= 2'd0;
            vid_rd_reset <= 1'b0;
        end else if (vid_rd_rst_cnt != 2'd2) begin
            vid_rd_reset <= 1'b1;
            vid_rd_rst_cnt <= vid_rd_rst_cnt + 2'd1;
        end else begin
            vid_rd_reset <= 1'b0;
        end
        if (beam_y_i == 12'(V_RES) && beam_x_i == 12'd0)
            vid_flush_req <= 1'b1;
        else if (vid_hold_sync && vid_rd_rst_cnt == 2'd2)
            vid_flush_req <= 1'b0;
    end
`endif

    logic [10:0] col_counter = 11'd0;
    logic [10:0] line_counter = 11'd0;
    logic [19:0] line_vidadr = 20'd0;
    logic        line_dup;

    logic end_of_frame, end_of_line;
    // Source width after zoom, then the bytes of one line in the active format.
    // A line is fetched in 32-byte bursts, so a short line is padded and the
    // expander drops the extra bytes.
    wire [11:0] fb_src_w = (zoom_active == 2'd2) ? 12'(H_RES/4) :
                           (zoom_active == 2'd1) ? 12'(H_RES/2) : 12'(H_RES);
    wire [12:0] fb_row_bytes = (pixfmt_active == 2'd0) ? {fb_src_w, 1'b0} :
                               (pixfmt_active == 2'd1) ? {1'b0, fb_src_w} :
                               (pixfmt_active == 2'd2) ? {2'b0, fb_src_w[11:1]} :
                                                         {4'b0, fb_src_w[11:3]};
    wire [10:0] bursts_per_line = 11'((fb_row_bytes + 13'd31) >> 5);
    // Line length depends only on zoom and pixel format, which change at
    // vertical blank. Keep the compare value in a register so that add is not
    // on the same cycle as the vidadr and line-counter update. It lags the
    // mode latch by one cycle; the next video burst is much later.
    // Power-up is zoom 0, format 0: two bytes per pixel.
    logic [10:0] last_col = 11'((((H_RES * 2) + 31) >> 5) - 1);
    assign end_of_frame = line_counter == V_RES - 1;
    assign end_of_line = col_counter == last_col;
    // Repeat a source line until its last output copy. zoom 1 repeats twice,
    // zoom 2 repeats four times. Native scanout advances every line.
    assign line_dup = end_of_line && (zoom_active != 2'd0) &&
                      ((zoom_active == 2'd2) ? (line_counter[1:0] != 2'b11)
                                             : !line_counter[0]);

`endif // VIDEO_FB
    
    logic nop;
    always_ff @(posedge clk_sdram) begin
        nop <= sys_cmd_ack == 2'b00;
`ifdef VIDEO_FB
        last_col <= bursts_per_line - 11'd1;
`ifdef HDMI
        vid_flush_sync <= {vid_flush_sync[0], vid_flush_req};
        case (vid_phase)
            VID_RUN: begin
                vid_quiet <= 2'd0;
                vid_flush_hold <= 1'b0;
                vid_wr_reset <= 1'b0;
                if (vid_flush_sync[1])
                    vid_phase <= VID_DRAIN;
            end
            VID_DRAIN: begin
                vid_flush_hold <= 1'b0;
                vid_wr_reset <= 1'b0;
                if ((sys_cmd_ack == 2'b10) || (sys_rd_data_valid && !crw))
                    vid_quiet <= 2'd0;
                else if (vid_quiet != 2'd3)
                    vid_quiet <= vid_quiet + 2'd1;
                if (vid_quiet == 2'd3)
                    vid_phase <= VID_RESET;
            end
            VID_RESET: begin
                vid_phase <= VID_HOLD;
                vid_flush_hold <= 1'b1;
                vid_wr_reset <= 1'b1;
                vid_quiet <= 2'd0;
                vidadr <= 20'd0;
                col_counter <= 11'd0;
                line_counter <= 11'd0;
                line_vidadr <= 20'd0;
                zoom_active <= zoom_sdram;
                pixfmt_active <= pixfmt_sdram;
                line_start_hold <= 1'b0;
            end
            default: begin
                vid_wr_reset <= 1'b0;
                vid_quiet <= 2'd0;
                if (!vid_flush_sync[1]) begin
                    vid_phase <= VID_RUN;
                    vid_flush_hold <= 1'b0;
                end else begin
                    vid_flush_hold <= 1'b1;
                end
            end
        endcase
        if (vid_phase == VID_RUN && almost_empty2 && !vid_block)
`else
        if (almost_empty2 && !vid_block)
`endif
            cntrl0_user_command_register <= 2'b10;		// read 32 bytes VGA
`ifdef HDMI
        else if (vid_phase == VID_RUN && almost_empty2)
`else
        else if (almost_empty2)
`endif
            cntrl0_user_command_register <= 2'b00;		// hungry: do not start a cache burst
        else
`endif // VIDEO_FB
        if(ddr_wr) cntrl0_user_command_register <= 2'b01;		// write 256 bytes cache
        else if(ddr_rd) cntrl0_user_command_register <= 2'b11;		// read 256 bytes cache
        else cntrl0_user_command_register <= 2'b00;
        
        if(nop) case(sys_cmd_ack)
`ifdef VIDEO_FB
            2'b10: begin
                crw <= 1'b0;	// VGA read
`ifdef HDMI
                if (vid_phase == VID_RUN) begin
`endif
                if (col_counter == 11'd0)
                    line_vidadr <= vidadr;

                // Sample the mode of this burst before a frame-end latch
                // updates pixfmt_active for the next one.
                burst_fmt <= pixfmt_active;
                line_start_hold <= (col_counter == 11'd0);

                if (end_of_line) begin
                    col_counter <= 11'd0;
                    line_counter <= line_counter + 11'd1;
                end else begin
                    col_counter <= col_counter + 11'd1;
                end
                if (end_of_frame && end_of_line) begin
                    vidadr <= 20'd0;
                    col_counter <= 11'd0;
                    line_counter <= 11'd0;
`ifndef HDMI
                    zoom_active <= zoom_sdram;
                    pixfmt_active <= pixfmt_sdram;
`endif
                end else begin
                    vidadr <= line_dup ? line_vidadr : vidadr + 20'd1;
                end
`ifdef HDMI
                end
`endif
            end
`endif // VIDEO_FB
            2'b01, 2'b11: crw <= 1'b1;	// cache read/write			
            default: begin
            end
        endcase

`ifdef VIDEO_FB
        // Count indexed bursts from the ack until expansion finishes. A video
        // ack and a burst_done in the same cycle cancel. HDMI reset drops the
        // FIFO, so anything still counted is abandoned with it.
        vid_inflight_next = vid_inflight;
        if (exp_burst_done && (vid_inflight_next != 2'd0))
            vid_inflight_next = vid_inflight_next - 2'd1;
        if (nop && (sys_cmd_ack == 2'b10) && (pixfmt_active != 2'd0)
`ifdef HDMI
            && (vid_phase == VID_RUN)
`endif
        )
            vid_inflight_next = vid_inflight_next + 2'd1;
`ifdef HDMI
        if (vid_phase == VID_RESET)
            vid_inflight <= 2'd0;
        else
`endif
            vid_inflight <= vid_inflight_next;
`endif
    end
    
`ifdef VIDEO_FB
    logic video_ready = 1'b0;

    always_ff @(posedge clk_pixel) begin
        if (rst_pix_n)
            video_ready <= 1'b1;
        qready <= video_ready && !almost_empty;
    end
`endif

endmodule
