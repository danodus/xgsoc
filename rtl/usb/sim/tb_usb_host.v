`timescale 1ns/1ps
// Self-checking testbench for the USB host (PHY + REGS + SIE).
//
// A behavioural device sits on the single-ended D+/D- lines. The host runs
// SET_ADDRESS the way lib/usb/req.c does: a root_config() write with TX_FLSH,
// the eight SETUP bytes, the SETUP token, then the IN status stage. The
// testbench checks the bytes the device receives, the handshake the host
// reports, and the zero-length DATA1 the host reports for the status stage.
// A third transaction has the device return an 8-byte DATA packet; the host
// reads it from the RX FIFO with the SoC bus timing (read data is registered
// at the end of the address cycle, the pop strobe comes in the ack cycle).
//
// Knobs (-D on the iverilog command line):
//   LSV     1 = low-speed device, 0 = full-speed            (default 0)
//   SKEWV   ns by which D- lags D+ when the device drives   (default 0)
//   NOISEV  1 = idle J level dips low now and then          (default 0)
//   FGAP    CPU clocks between the TX_FLSH write and the    (default 16)
//           first FIFO write; regs.v drops FIFO writes made
//           within about 11 clocks of a flush
//   DLY     device response delay in bit times              (default 2)
//   STRB    clocks the CPU write strobe stays high          (default 1)
//           soc_top must give REGS one pulse per access; 2 reproduces
//           the bare wr/rd bug, where every FIFO byte is pushed twice
`ifndef LSV
`define LSV 0
`endif
`ifndef SKEWV
`define SKEWV 0
`endif
`ifndef NOISEV
`define NOISEV 0
`endif
`ifndef FGAP
`define FGAP 16
`endif
`ifndef STRB
`define STRB 1
`endif
`ifndef DLY
`define DLY 2
`endif
module tb_usb_host;
  parameter LS   = `LSV;
  parameter SKEW = `SKEWV;
  parameter SOF  = 0;
  localparam real BIT = LS ? 666.6667 : 83.3333;

  reg clk_cpu = 0, clk_usb = 0;
  always #10     clk_cpu = ~clk_cpu;
  always #8.3333 clk_usb = ~clk_usb;

  reg rst = 1;
  wire rst_usb = rst;
  initial begin #200 rst = 0; end

  tri dp, dn;
  wire pu_dp, pu_dn;
  // differential receiver model, used only when the PHY is built with DIFF_RX=1
  reg dif = 1;
  always @(dp or dn) if (dp !== dn) dif = (dp === 1'b1);
  reg dev_oe = 0, dev_dp = 0, dev_dn = 0;
  assign dp = dev_oe ? dev_dp : 1'bz;
  assign dn = dev_oe ? dev_dn : 1'bz;
  // device pull-up on D- (LS) or D+ (FS), host pull-down on the other
  assign (weak1, weak0) dp = LS ? 1'b0 : 1'b1;
  assign (weak1, weak0) dn = LS ? 1'b1 : 1'b0;
  // idle J level sits near the input threshold: it dips low now and then
  reg noise_low = 0;
  assign (pull1, pull0) dp = (!LS && noise_low) ? 1'b0 : 1'bz;
  assign (pull1, pull0) dn = ( LS && noise_low) ? 1'b0 : 1'bz;
  integer seed = 7;
  initial if (`NOISEV) forever begin
    #($urandom(seed) % 400 + 50);
    noise_low = 1; #($urandom(seed) % 40 + 5); noise_low = 0;
  end

  wire [7:0] utmi_data_out, utmi_data_in;
  wire utmi_txvalid, utmi_txready, utmi_rxvalid, utmi_rxactive, utmi_rxerror;
  wire [1:0] utmi_linestate, utmi_op_mode, utmi_xcvrselect;
  wire utmi_termselect, utmi_dppulldown, utmi_dmpulldown;

  PHY phy (
    .clk_i(clk_usb), .rst_i(rst_usb),
    .utmi_data_out_i(utmi_data_out), .utmi_txvalid_i(utmi_txvalid), .utmi_txready_o(utmi_txready),
    .utmi_data_in_o(utmi_data_in), .utmi_rxvalid_o(utmi_rxvalid), .utmi_rxactive_o(utmi_rxactive),
    .utmi_rxerror_o(utmi_rxerror), .utmi_linestate_o(utmi_linestate),
    .utmi_op_mode_i(utmi_op_mode), .utmi_xcvrselect_i(utmi_xcvrselect),
    .utmi_termselect_i(utmi_termselect), .utmi_dppulldown_i(utmi_dppulldown),
    .utmi_dmpulldown_i(utmi_dmpulldown),
    .usb_fpga_dif(dif), .usb_fpga_dp(dp), .usb_fpga_dn(dn),
    .usb_fpga_pu_dp(pu_dp), .usb_fpga_pu_dn(pu_dn));

  reg m_sel = 0, m_rd = 0, m_wr = 0;
  reg [3:0] m_addr = 0;
  reg [31:0] m_data_i = 0;
  wire [31:0] m_data_o;
  wire m_intr;

  REGS regs (
    .clk_cpu(clk_cpu), .clk_usb(clk_usb), .rst_i(rst), .rst_usb_i(rst_usb), .led_o(),
    .m_sel(m_sel), .m_addr(m_addr), .m_data_i(m_data_i), .m_data_o(m_data_o),
    .m_rd(m_rd), .m_wr(m_wr), .m_intr_o(m_intr),
    .utmi_data_in_i(utmi_data_in), .utmi_rxvalid_i(utmi_rxvalid), .utmi_rxactive_i(utmi_rxactive),
    .utmi_rxerror_i(utmi_rxerror), .utmi_linestate_i(utmi_linestate),
    .utmi_data_out_o(utmi_data_out), .utmi_txvalid_o(utmi_txvalid), .utmi_txready_i(utmi_txready),
    .utmi_op_mode_o(utmi_op_mode), .utmi_xcvrselect_o(utmi_xcvrselect),
    .utmi_termselect_o(utmi_termselect), .utmi_dppulldown_o(utmi_dppulldown),
    .utmi_dmpulldown_o(utmi_dmpulldown));

  task wr(input [3:0] a, input [31:0] d);
    begin
      @(negedge clk_cpu); m_sel = 1; m_addr = a; m_data_i = d; m_wr = 1;
      repeat (`STRB) @(negedge clk_cpu);
      m_wr = 0; m_sel = 0;
      repeat (6) @(negedge clk_cpu);
    end
  endtask

  task rdr(input [3:0] a, output [31:0] d);
    begin
      @(negedge clk_cpu); m_sel = 1; m_addr = a; m_rd = 1; #1; d = m_data_o;
      @(negedge clk_cpu); m_rd = 0; m_sel = 0;
      repeat (2) @(negedge clk_cpu);
    end
  endtask

  integer i;
  reg [31:0] v;
  reg [7:0] setup_pkt [0:7];
  reg [7:0] setup_resp, status_resp;
  reg       setup_to, status_to;
  integer   payload_ok;
  integer   fifo_ok;
  reg [31:0] data_rxsts;
  reg       dev_data_mode;
  reg [7:0] dev_payload [0:7];
  reg [7:0] rd_byte;

  task wrf(input [3:0] a, input [31:0] d, input integer gap);
    begin
      @(negedge clk_cpu); m_sel = 1; m_addr = a; m_data_i = d; m_wr = 1;
      repeat (`STRB) @(negedge clk_cpu);
      m_wr = 0; m_sel = 0;
      repeat (gap) @(negedge clk_cpu);
    end
  endtask

  task setup_txn;
    begin
      // like do_txn(): root_config() with TX flush, then the data writes
      wrf(4'd0, (LS ? 32'h10 : 32'h08) | 32'h20 | 32'h40 | 32'h80 | 32'h100, `FGAP);
      for (i = 0; i < 8; i = i + 1) wrf(4'd8, {24'h0, setup_pkt[i]}, 2);
      wr(4'd5, 32'd8);
      wr(4'd6, 32'h8000_0000 | 32'h2000_0000 | (32'h2d << 16) | (32'd0 << 9));
      v = 32'h8000_0000;
      while (v[31]) rdr(4'd6, v);
      v = 0;
      while (!(v & 32'h1000_0000)) rdr(4'd7, v);
      setup_resp = v[23:16]; setup_to = v[29];
      $display("[%0t] host: SETUP RXSTS=%h resp=%h timeout=%b crc=%b", $time, v, (v >> 16) & 8'hff,
               (v & 32'h2000_0000) != 0, (v & 32'h4000_0000) != 0);
    end
  endtask

  task status_txn;
    begin
      wr(4'd5, 32'd0);
      wr(4'd6, 32'h8000_0000 | 32'h4000_0000 | 32'h2000_0000 | 32'h1000_0000 | (32'h69 << 16));
      v = 32'h8000_0000;
      while (v[31]) rdr(4'd6, v);
      v = 0;
      while (!(v & 32'h1000_0000)) rdr(4'd7, v);
      status_resp = v[23:16]; status_to = v[29];
      $display("[%0t] host: STATUS RXSTS=%h resp=%h timeout=%b crc=%b", $time, v, (v >> 16) & 8'hff,
               (v & 32'h2000_0000) != 0, (v & 32'h4000_0000) != 0);
    end
  endtask

  // CPU read of the RX FIFO as soc_top does it: the register value is taken
  // at the end of the address cycle, and the pop strobe is one cycle later.
  task rd_fifo(output [7:0] b);
    begin
      @(negedge clk_cpu); m_sel = 1; m_addr = 4'd8;
      #5; b = m_data_o[7:0];
      @(negedge clk_cpu); m_rd = 1;
      @(negedge clk_cpu); m_rd = 0; m_sel = 0;
      repeat (2) @(negedge clk_cpu);
    end
  endtask

  task data_txn;
    begin
      wr(4'd5, 32'd0);
      wr(4'd6, 32'h8000_0000 | 32'h4000_0000 | 32'h2000_0000 | (32'h69 << 16));
      v = 32'h8000_0000;
      while (v[31]) rdr(4'd6, v);
      v = 0;
      while (!(v & 32'h1000_0000)) rdr(4'd7, v);
      data_rxsts = v;
      $display("[%0t] host: DATA RXSTS=%h", $time, v);
      fifo_ok = (v[15:0] == 16'd8) && (v[23:16] == 8'hc3 || v[23:16] == 8'h4b);
      for (i = 0; i < 8; i = i + 1) begin
        rd_fifo(rd_byte);
        if (rd_byte !== dev_payload[i]) fifo_ok = 0;
      end
      $display("   FIFO read: expected %h %h %h %h %h %h %h %h, fifo_ok=%0d",
               dev_payload[0], dev_payload[1], dev_payload[2], dev_payload[3],
               dev_payload[4], dev_payload[5], dev_payload[6], dev_payload[7], fifo_ok);
    end
  endtask

  // -------------------------------------------------------------- device side
  function integer cur(input integer dummy);
    begin
      if (dp === 1'b0 && dn === 1'b0)      cur = 2;
      else if (dp === 1'b1 && dn === 1'b1) cur = 3;
      else if (LS)                         cur = (dp === 1'b1) ? 1 : 0;
      else                                 cur = (dn === 1'b1) ? 1 : 0;
    end
  endfunction

  task set_level(input integer k);
    reg ndp, ndn;
    begin
      case (k)
        2: begin ndp = 0;   ndn = 0;   end
        1: begin ndp = LS;  ndn = !LS; end
        default: begin ndp = !LS; ndn = LS; end
      endcase
      dev_dp = ndp;
      if (SKEW > 0) #(SKEW);
      dev_dn = ndn;
    end
  endtask

  task drive(input integer k);
    begin
      set_level(k);
      #(BIT - SKEW);
    end
  endtask

  integer lvl;
  // DATA packet with bit stuffing and CRC16, bits LSB first
  integer sb_ones;
  task send_bit(input b);
    begin
      if (!b) lvl = !lvl;
      drive(lvl);
      if (b) sb_ones = sb_ones + 1; else sb_ones = 0;
      if (sb_ones == 6) begin lvl = !lvl; drive(lvl); sb_ones = 0; end
    end
  endtask

  reg [15:0] crc16r;
  task send_data_packet(input [7:0] pidb);
    integer k, m;
    reg [7:0] by;
    begin
      dev_oe = 1;
      drive(1); drive(0); drive(1); drive(0); drive(1); drive(0); drive(1); drive(1);
      lvl = 1; sb_ones = 1;
      for (m = 0; m < 8; m = m + 1) send_bit(pidb[m]);
      crc16r = 16'hffff;
      for (k = 0; k < 8; k = k + 1) begin
        by = dev_payload[k];
        for (m = 0; m < 8; m = m + 1) begin
          crc16r = {1'b0, crc16r[15:1]} ^ ((by[m] ^ crc16r[0]) ? 16'ha001 : 16'h0);
          send_bit(by[m]);
        end
      end
      crc16r = ~crc16r;
      for (m = 0; m < 16; m = m + 1) send_bit(crc16r[m]);
      drive(2); drive(2); set_level(0); #(BIT); dev_oe = 0;
      $display("[%0t] device: DATA packet sent", $time);
    end
  endtask

  integer lvs [0:511];
  reg     bits [0:511];
  integer nb, c, prev, ones, nd, j, pkts;
  reg done;
  reg [7:0] pid;
  reg [7:0] pk [0:15];
  reg [7:0] ack;

  initial begin
    pkts = 0;
    forever begin
      @(dp or dn);
      if (!dev_oe && cur(0) == 1) begin
        nb = 1; lvs[0] = 1; done = 0;
        #(BIT / 2);
        while (!done) begin
          #(BIT);
          c = cur(0);
          if (c == 2) done = 1;
          else begin lvs[nb] = c; nb = nb + 1; end
          if (nb > 500) done = 1;
        end
        // NRZI decode
        prev = 0;
        for (j = 0; j < nb; j = j + 1) begin
          bits[j] = (lvs[j] == prev);
          prev = lvs[j];
        end
        // destuff, skip 8 sync bits
        ones = 1; nd = 0; pid = 0;
        for (j = 0; j < 16; j = j + 1) pk[j] = 0;
        for (j = 8; j < nb; j = j + 1) begin
          if (ones == 6) begin ones = 0; end
          else begin
            if (nd < 8) pid[nd] = bits[j];
            else if (nd < 8 + 8*12) pk[(nd-8)/8][(nd-8)%8] = bits[j];
            nd = nd + 1;
            ones = bits[j] ? ones + 1 : 0;
          end
        end
        pkts = pkts + 1;
        if (pid == 8'hc3) begin
          $display("   SETUP data: %h %h %h %h %h %h %h %h crc %h %h", pk[0],pk[1],pk[2],pk[3],pk[4],pk[5],pk[6],pk[7],pk[8],pk[9]);
          payload_ok = 1;
          for (j = 0; j < 8; j = j + 1) if (pk[j] !== setup_pkt[j]) payload_ok = 0;
        end
        $display("[%0t] device: pkt %0d pid=%h bits=%0d", $time, pkts, pid, nb);
        // wait for bus to return to J
        j = 0;
        while (cur(0) != 0 && j < 20) begin #(BIT / 4); j = j + 1; end
        if (pid == 8'h69 && dev_data_mode) begin
          #(BIT * `DLY);
          send_data_packet(8'h4b);
        end else if (pid == 8'h69) begin
          #(BIT * `DLY);
          dev_oe = 1;
          drive(1); drive(0); drive(1); drive(0); drive(1); drive(0); drive(1); drive(1);
          lvl = 1; ack = 8'h4b;
          for (j = 0; j < 8; j = j + 1) begin
            if (!ack[j]) lvl = !lvl;
            drive(lvl);
          end
          for (j = 0; j < 16; j = j + 1) begin lvl = !lvl; drive(lvl); end
          drive(2); drive(2); set_level(0); #(BIT); dev_oe = 0;
          $display("[%0t] device: DATA1 ZLP sent", $time);
        end
        if (pid == 8'hc3) begin
          #(BIT * `DLY);
          dev_oe = 1;
          drive(1); drive(0); drive(1); drive(0); drive(1); drive(0); drive(1); drive(1);
          lvl = 1; ack = 8'hd2;
          for (j = 0; j < 8; j = j + 1) begin
            if (!ack[j]) lvl = !lvl;
            drive(lvl);
          end
          drive(2); drive(2); set_level(0); #(BIT); dev_oe = 0;
          $display("[%0t] device: ACK sent", $time);
        end
      end
    end
  end

  initial begin
    dev_data_mode = 0; fifo_ok = 0;
    dev_payload[0] = 8'h12; dev_payload[1] = 8'h01; dev_payload[2] = 8'h10; dev_payload[3] = 8'h01;
    dev_payload[4] = 8'h00; dev_payload[5] = 8'h00; dev_payload[6] = 8'h00; dev_payload[7] = 8'h40;
    payload_ok = 0; setup_resp = 0; status_resp = 0; setup_to = 0; status_to = 0;
    setup_pkt[0] = 8'h00; setup_pkt[1] = 8'h05; setup_pkt[2] = 8'h01; setup_pkt[3] = 8'h00;
    setup_pkt[4] = 8'h00; setup_pkt[5] = 8'h00; setup_pkt[6] = 8'h00; setup_pkt[7] = 8'h00;
    #1000;
    // root_config: speed, term select, pull-downs, TX flush, optional SOF
    wr(4'd0, (LS ? 32'h10 : 32'h08) | 32'h20 | 32'h40 | 32'h80 | 32'h100 | (SOF ? 32'h1 : 32'h0));
    #50000;
    $display("[%0t] host: starting SET_ADDRESS", $time);
    setup_txn;
    status_txn;
    dev_data_mode = 1;
    data_txn;
    #20000;
    if (payload_ok == 1 && setup_resp == 8'hd2 && !setup_to &&
        status_resp == 8'h4b && !status_to && fifo_ok == 1 && pkts == 6)
      $display("PASS LS=%0d SKEW=%0d NOISE=%0d FGAP=%0d", LS, SKEW, `NOISEV, `FGAP);
    else
      $display("FAIL LS=%0d SKEW=%0d NOISE=%0d FGAP=%0d (payload_ok=%0d setup=%h status=%h fifo_ok=%0d pkts=%0d)",
               LS, SKEW, `NOISEV, `FGAP, payload_ok, setup_resp, status_resp, fifo_ok, pkts);
    $finish;
  end

  initial begin #20_000_000; $display("FAIL watchdog"); $finish; end
endmodule
