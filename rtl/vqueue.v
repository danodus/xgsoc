// Video FIFO between the SDRAM clock and the pixel clock.
// Pointers are gray coded and synchronized both ways, then registered again
// as binary. The gray decode is a long XOR chain; leaving it combinational
// made the 100 MHz SDRAM path and the pixel-clock path miss timing.
// AlmostEmpty and Empty are valid in the read (pixel) domain. AlmostEmpty2
// is valid in the write (SDRAM) domain. Each flag lags the other clock by
// three cycles, which the refill and scanout thresholds absorb.

module vqueue
#(
  parameter almost_empty = 8, // when less than this numer of elements left
  parameter almost_empty2 = 16, // when less than this numer of elements left
  parameter addr_width = 5 // queue length: 2**n elements
)
(
  input WrClock,
  input RdClock,
  input WrEn,
  input RdEn,
  input Reset,
  input RPReset,
  input [31:0] Data,
  output [31:0] Q,
  output Empty,
  output Full, // unused
  output AlmostEmpty,
  output AlmostEmpty2,
  output AlmostFull // unused
);
  localparam PW = addr_width + 1;

  reg [PW-1:0] wr_bin = 0;
  reg [PW-1:0] rd_bin = 0;
  reg [PW-1:0] wr_gray = 0;
  reg [PW-1:0] rd_gray = 0;
  reg [PW-1:0] rd_gray_w1 = 0, rd_gray_w2 = 0, rd_bin_w = 0;
  reg [PW-1:0] wr_gray_r1 = 0, wr_gray_r2 = 0, wr_bin_r = 0;

  function [PW-1:0] bin2gray(input [PW-1:0] b);
    bin2gray = (b >> 1) ^ b;
  endfunction

  function [PW-1:0] gray2bin(input [PW-1:0] g);
    integer i;
    begin
      gray2bin[PW-1] = g[PW-1];
      for (i = PW-2; i >= 0; i = i - 1)
        gray2bin[i] = gray2bin[i+1] ^ g[i];
    end
  endfunction

  // Write clock. rd_bin_w is the read pointer after a 2-flop gray sync
  // and a registered binary conversion.
  always @(posedge WrClock)
  begin
    if (Reset) begin
      wr_bin <= 0;
      wr_gray <= 0;
      rd_gray_w1 <= 0;
      rd_gray_w2 <= 0;
      rd_bin_w <= 0;
    end else begin
      rd_gray_w1 <= rd_gray;
      rd_gray_w2 <= rd_gray_w1;
      rd_bin_w <= gray2bin(rd_gray_w2);
      if (WrEn == 1'b1) begin
        wr_bin <= wr_bin + 1'b1;
        wr_gray <= bin2gray(wr_bin + 1'b1);
      end
    end
  end

  wire [PW-1:0] wr_fill = wr_bin - rd_bin_w;
  wire [PW-1:0] rd_fill = wr_bin_r - rd_bin;

  // Read clock. wr_bin_r is the write pointer after a 2-flop gray sync
  // and a registered binary conversion.
  always @(posedge RdClock)
  begin
    if (RPReset) begin
      rd_bin <= 0;
      rd_gray <= 0;
      wr_gray_r1 <= 0;
      wr_gray_r2 <= 0;
      wr_bin_r <= 0;
    end else begin
      wr_gray_r1 <= wr_gray;
      wr_gray_r2 <= wr_gray_r1;
      wr_bin_r <= gray2bin(wr_gray_r2);
      if (RdEn == 1'b1 && rd_fill != 0) begin
        rd_bin <= rd_bin + 1'b1;
        rd_gray <= bin2gray(rd_bin + 1'b1);
      end
    end
  end
  assign Empty = rd_fill == 0;
  assign AlmostEmpty = rd_fill < almost_empty;
  assign AlmostEmpty2 = wr_fill < almost_empty2;
  assign Full = 1'b0;
  assign AlmostFull = 1'b0;

  bram_true2p_2clk
  #(
        .dual_port(1'b1),
        .data_width(32),
        .pass_thru_a(1'b1),
        .pass_thru_b(1'b1),
        .addr_width(addr_width)
  )
  bram_true2p_2clk_inst
  (
        .clk_a(WrClock),
        .clk_b(RdClock),
        .clken_a(1'b1),
        .clken_b(1'b1),
        .we_a(WrEn),
        .we_b(1'b0),
        .addr_a(wr_bin[addr_width-1:0]),
        .addr_b(rd_bin[addr_width-1:0]),
        .data_in_a(Data),
        .data_in_b(),
        .data_out_a(),
        .data_out_b(Q)
  );

endmodule
