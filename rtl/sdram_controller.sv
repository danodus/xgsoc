// sdram_controller.sv
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// SDR SDRAM controller for a 16-bit, 4-bank, 13-row-bit, 9-column-bit part
// (32 MB). Written for speed: every pin is driven straight from a register,
// the state machine is one-hot with at most a few logic levels between flops,
// and the open row of each bank is tracked so a hit costs no activate.
//
// Interface contract (the SoC and the cache depend on it)
// -------------------------------------------------------
//   cmd   00 idle, 01 write 128 words, 10 read 16 words, 11 read 128 words.
//         A level, sampled only while the controller is idle.
//   addr  word address {bank[1:0], row[12:0], col[8:1]}. A 128 word transfer
//         is aligned to 128 words, a 16 word transfer to 16 words.
//   ack   Equals the command from the cycle it is accepted until the last
//         column command is issued. It is low for at least one cycle between
//         two commands, so a rising ack is an accept pulse.
//   rd_valid / dout   128 (or 16) consecutive cycles, one word each, the
//         first one 4 cycles after the READ command is on the pins.
//   wr_valid  A strobe, high for 128 consecutive cycles, that LEADS the data
//         on the pins by 3 cycles. The word for strobe cycle t must be on din
//         at cycle t+2; the controller registers it and drives it at t+3, the
//         same cycle as the WRITE command for the first word.
//
// How a transfer runs
// -------------------
// The mode register selects burst length 8 and CAS latency 3. A transfer is a
// chain of READ or WRITE commands 8 cycles apart, so the data is gapless and
// no burst-stop is needed. A row that is already open is used as is; a
// different row in the bank is precharged and the new one activated.
//
//   accept (IDLE) -> DEC1 -> DEC2 -> [PRE -> wait] [ACT -> wait] -> column
//
// A write starts its strobe on the same cycle as the activate (or as the
// decision when the row is open), so the 3-cycle data lead is hidden behind
// tRCD.
//
// Video chaining. A 16 word video read is only two READ commands, so the
// per-command overhead would otherwise cost more than the data. While one
// video read is in its last burst, the next video read is accepted and, when
// it targets the open row, its first READ is issued on the very next command
// slot. Cache transfers are never chained: their command stays asserted for
// half the burst, which would be taken as a second request.
//
// Refresh. One AUTO REFRESH every REFRESH_CYCLES clocks (up to 3 pending),
// done between transfers. Power-up runs the standard PRECHARGE, AUTO REFRESH
// x2, MODE REGISTER SET sequence after a 200 us wait.

module sdram_controller #(
    parameter int T_RP   = 3,  // PRECHARGE to ACTIVATE, cycles
    parameter int T_RCD  = 3,  // ACTIVATE to READ/WRITE, cycles (2 or 3)
    parameter int T_RC   = 9,  // AUTO REFRESH to the next command, cycles
    parameter int T_MRD  = 2,  // MODE REGISTER SET to the next command, cycles
    // 64 ms / 8192 rows = 7.8 us = 781 cycles at 100 MHz. A margin is left
    // for a transfer that delays the refresh.
    parameter int REFRESH_CYCLES = 700
) (
    input  logic        clk,

    input  logic [1:0]  cmd,
    input  logic [22:0] addr,
    input  logic [15:0] din,
    output logic [15:0] dout,
    output logic        rd_valid,
    output logic        wr_valid,
    output logic [1:0]  ack = 2'd0,

    output logic        sdr_cs_n,
    output logic        sdr_ras_n,
    output logic        sdr_cas_n,
    output logic        sdr_we_n,
    output logic [1:0]  sdr_ba,
    output logic [12:0] sdr_a,
    inout  wire  [15:0] sdr_dq,
    output logic [1:0]  sdr_dqm
);

    // {cs_n, ras_n, cas_n, we_n}
    localparam logic [3:0] CMD_NOP = 4'b1111;
    localparam logic [3:0] CMD_ACT = 4'b0011;
    localparam logic [3:0] CMD_RD  = 4'b0101;
    localparam logic [3:0] CMD_WR  = 4'b0100;
    localparam logic [3:0] CMD_PRE = 4'b0010;
    localparam logic [3:0] CMD_AR  = 4'b0001;
    localparam logic [3:0] CMD_MRS = 4'b0000;

    // MRS: burst length 8, sequential, CAS latency 3, burst writes.
    localparam logic [12:0] MODE_VALUE = 13'h0033;

    // One-hot state.
    localparam int S_PU    = 0;  // power-up wait
    localparam int S_IDLE  = 1;
    localparam int S_DEC1  = 2;  // address registered, row compare in flight
    localparam int S_DEC2  = 3;  // decide: column, precharge or activate
    localparam int S_PREW  = 4;  // waiting tRP, then activate
    localparam int S_COLW  = 5;  // waiting for the first column command
    localparam int S_COL   = 6;  // issuing a chain of column commands
    localparam int S_TAIL  = 7;  // read data still arriving
    localparam int S_MAINT = 8;  // refresh or power-up sequence
    logic [8:0] st = 9'b000000001;

    function automatic logic [8:0] go(input int s);
        go = 9'b1 << s;
    endfunction

    // ------------------------------------------------------------------
    // Pin registers
    // ------------------------------------------------------------------
    logic [3:0]  c_cmd = CMD_NOP;
    logic [1:0]  c_ba = 2'd0;
    logic [12:0] c_a = 13'd0;
    logic [1:0]  c_dqm = 2'b11;  // masked until power-up finishes

    assign {sdr_cs_n, sdr_ras_n, sdr_cas_n, sdr_we_n} = c_cmd;
    assign sdr_ba = c_ba;
    assign sdr_a = c_a;
    assign sdr_dqm = c_dqm;

    // ------------------------------------------------------------------
    // The command being served
    // ------------------------------------------------------------------
    logic [1:0]  cmd_q = 2'd0;
    logic [22:0] addr_q = 23'd0;
    logic [8:0]  col = 9'd0;     // next column to issue
    logic [4:0]  nleft = 5'd0;   // column commands still to issue
    logic [3:0]  tmr = 4'd0;
    logic [2:0]  bc = 3'd0;      // position inside the current burst of 8

    wire [1:0]  bank_q = addr_q[22:21];
    wire [12:0] row_q = addr_q[20:8];
    wire is_wr = (cmd_q == 2'b01);
    wire is_vid = (cmd_q == 2'b10);

    // A video read accepted during the last burst of the previous one.
    logic        pend = 1'b0;
    logic [22:0] p_addr = 23'd0;
    wire [1:0]   p_bank = p_addr[22:21];
    wire [12:0]  p_row = p_addr[20:8];

    // ------------------------------------------------------------------
    // Open row tracking. Plain flops, one set per bank.
    // ------------------------------------------------------------------
    logic act_go, pre_go, maint_pre_all;
    wire [3:0] ov_w;   // bank has an open row
    wire [3:0] eq_w;   // that row is the one of addr_q
    wire [3:0] peq_w;  // that row is the one of p_addr

    for (genvar b = 0; b < 4; b++) begin : g_bank
        logic        ov = 1'b0;
        logic [12:0] orow = 13'd0;
        logic        eq = 1'b0;
        logic        peq = 1'b0;

        always_ff @(posedge clk) begin
            if (act_go && bank_q == 2'(b)) begin
                ov <= 1'b1;
                orow <= row_q;
            end else if ((pre_go && bank_q == 2'(b)) || maint_pre_all) begin
                ov <= 1'b0;
            end
            // Free running: valid one cycle after addr_q / p_addr is.
            eq <= (orow == row_q);
            peq <= (orow == p_row);
        end

        assign ov_w[b] = ov;
        assign eq_w[b] = eq;
        assign peq_w[b] = peq;
    end

    wire isopen = ov_w[bank_q];
    wire hit = ov_w[bank_q] & eq_w[bank_q];
    wire p_hit = ov_w[p_bank] & peq_w[p_bank];

    // ------------------------------------------------------------------
    // Data path
    // ------------------------------------------------------------------
    logic [15:0] dq_in = 16'd0;
    logic [15:0] dq_out = 16'd0;
    logic [2:0]  wsh = 3'd0;     // write strobe, delayed to the pin enable
    logic [3:0]  rsh = 4'd0;     // read window, delayed to the data
    logic        swin = 1'b0;    // write strobe
    logic        rwin = 1'b0;    // READ commands are on the pins

    always_ff @(posedge clk) begin
        dq_in <= sdr_dq;
        dq_out <= din;
        wsh <= {wsh[1:0], swin};
        rsh <= {rsh[2:0], rwin};
    end

    assign sdr_dq = wsh[2] ? dq_out : 16'hzzzz;
    assign dout = dq_in;
    assign rd_valid = rsh[3];
    assign wr_valid = swin;

    // ------------------------------------------------------------------
    // Refresh timer
    // ------------------------------------------------------------------
    logic [10:0] rcnt = 11'(REFRESH_CYCLES - 2);
    logic [1:0]  ref_pend = 2'd0;
    logic        init_done = 1'b0;
    logic        init_mode = 1'b0;
    wire rtick = rcnt[10];
    wire ref_due = (ref_pend != 2'd0);
    wire enter_ref = st[S_IDLE] & ref_due;

    always_ff @(posedge clk) begin
        rcnt <= rtick ? 11'(REFRESH_CYCLES - 2) : rcnt - 11'd1;
        if (!init_done) begin
            ref_pend <= 2'd0;
        end else begin
            case ({rtick, enter_ref})
                2'b10: if (ref_pend != 2'd3) ref_pend <= ref_pend + 2'd1;
                2'b01: ref_pend <= ref_pend - 2'd1;
                default: ;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // State machine
    // ------------------------------------------------------------------
    logic [15:0] pu = 16'd0;
`ifdef SYNTHESIS
    wire pu_done = pu[15];  // 32768 cycles, 327 us at 100 MHz
`else
    wire pu_done = pu[3];   // skip the wait in simulation
`endif
    logic [2:0] ms = 3'd0;  // maintenance step

    wire tmr_z = (tmr == 4'd0);
    wire bc_z = (bc == 3'd0);
    wire more = (nleft != 5'd0);

    // End of the last burst of a transfer, and what follows it.
    wire end_col = st[S_COL] & bc_z & ~more;
    wire chain_go = end_col & pend & p_hit;
    wire pend_miss = end_col & pend & ~p_hit;

    assign act_go = (st[S_DEC2] & ~isopen) | (st[S_PREW] & tmr_z);
    assign pre_go = st[S_DEC2] & isopen & ~hit;
    wire hit_wr = st[S_DEC2] & hit & is_wr;
    wire col_go = (st[S_DEC2] & hit & ~is_wr) | (st[S_COLW] & tmr_z) |
                  (st[S_COL] & bc_z & more) | chain_go;
    wire maint_go = st[S_MAINT] & tmr_z;
    assign maint_pre_all = maint_go & (ms == 3'd0);

    // Column + 8, and the chained video column, are registered a cycle ahead.
    // A pending video read is captured while bc <= 6, and the next column
    // command is issued on bc == 0, so the add is finished before the
    // chain decision selects it.
    logic [8:0] col_plus = 9'd0;
    logic [8:0] p_col0 = 9'd0;
    logic [8:0] p_col8 = 9'd0;
    always_ff @(posedge clk) begin
        col_plus <= col + 9'd8;
        p_col0 <= {p_addr[7:0], 1'b0};
        p_col8 <= {p_addr[7:0], 1'b0} + 9'd8;
    end

    // What the next column command is.
    wire [1:0] i_bank = chain_go ? p_bank : bank_q;
    wire [8:0] i_col = chain_go ? p_col0 : col;
    wire i_wr = is_wr & ~chain_go;

    // A video read may be taken during the last burst of a video read.
    wire can_pend = st[S_COL] & is_vid & ~more & ~pend & ~ref_due &
                    (bc != 3'd0) & (bc <= 3'd6) & (cmd == 2'b10);

    always_ff @(posedge clk) begin
        c_cmd <= CMD_NOP;
        if (!tmr_z)
            tmr <= tmr - 4'd1;
        if (st[S_COL])
            bc <= bc + 3'd1;

        // The command is captured every idle cycle; acceptance is below.
        if (st[S_IDLE]) begin
            cmd_q <= cmd;
            addr_q <= addr;
            col <= {addr[7:0], 1'b0};
            nleft <= (cmd == 2'b10) ? 5'd2 : 5'd16;
        end

        // ---- command bus ----
        if (act_go) begin
            c_cmd <= CMD_ACT;
            c_ba <= bank_q;
            c_a <= row_q;
        end else if (pre_go) begin
            c_cmd <= CMD_PRE;
            c_ba <= bank_q;
            c_a <= 13'd0;
        end else if (col_go) begin
            c_cmd <= i_wr ? CMD_WR : CMD_RD;
            c_ba <= i_bank;
            c_a <= {4'd0, i_col};
        end else if (maint_go) begin
            c_ba <= 2'd0;
            case (ms)
                3'd0: begin c_cmd <= CMD_PRE; c_a <= 13'h0400; end
                3'd1, 3'd2: c_cmd <= CMD_AR;
                3'd3: begin c_cmd <= CMD_MRS; c_a <= MODE_VALUE; end
                default: ;
            endcase
        end

        // ---- column sequencing ----
        if (col_go) begin
            if (chain_go) begin
                cmd_q <= 2'b10;
                addr_q <= p_addr;
                col <= p_col8;
                nleft <= 5'd1;
            end else begin
                col <= col_plus;
                nleft <= nleft - 5'd1;
                // The last column command of the transfer: no longer busy.
                if (nleft == 5'd1)
                    ack <= 2'b00;
            end
            if (!st[S_COL])
                bc <= 3'd1;
        end

        if (col_go && !i_wr && !st[S_COL])
            rwin <= 1'b1;
        else if (end_col && !chain_go)
            rwin <= 1'b0;

        if (hit_wr || (act_go && is_wr))
            swin <= 1'b1;
        else if (is_wr && st[S_COL] && !more && bc == 3'd5)
            swin <= 1'b0;

        // ---- a video read taken while the previous one finishes ----
        if (can_pend) begin
            pend <= 1'b1;
            p_addr <= addr;
            ack <= 2'b10;
        end
        if (end_col && pend)
            pend <= 1'b0;

        // ---- state ----
        if (st[S_PU]) begin
            pu <= pu + 16'd1;
            if (pu_done) begin
                st <= go(S_MAINT);
                init_mode <= 1'b1;
                ms <= 3'd0;
                tmr <= 4'd0;
            end
        end

        if (st[S_IDLE]) begin
            if (ref_due) begin
                st <= go(S_MAINT);
                ms <= 3'd0;
                tmr <= 4'd0;
            end else if (|cmd) begin
                ack <= cmd;
                st <= go(S_DEC1);
            end
        end

        if (st[S_DEC1])
            st <= go(S_DEC2);

        if (st[S_DEC2]) begin
            if (hit && !is_wr) begin
                st <= go(S_COL);
            end else if (hit) begin
                tmr <= 4'd2;
                st <= go(S_COLW);
            end else if (isopen) begin
                tmr <= 4'(T_RP - 1);
                st <= go(S_PREW);
            end else begin
                tmr <= is_wr ? 4'd2 : 4'(T_RCD - 1);
                st <= go(S_COLW);
            end
        end

        if (st[S_PREW] && tmr_z) begin
            tmr <= is_wr ? 4'd2 : 4'(T_RCD - 1);
            st <= go(S_COLW);
        end

        if (st[S_COLW] && tmr_z)
            st <= go(S_COL);

        if (end_col) begin
            if (chain_go) begin
                // stay in COL: the next video read follows without a gap
            end else if (pend_miss) begin
                cmd_q <= 2'b10;
                addr_q <= p_addr;
                col <= p_col0;
                nleft <= 5'd2;
                st <= go(S_DEC1);
            end else if (is_wr) begin
                st <= go(S_IDLE);
            end else begin
                tmr <= 4'd1;
                st <= go(S_TAIL);
            end
        end

        if (st[S_TAIL] && tmr_z)
            st <= go(S_IDLE);

        if (maint_go) begin
            case (ms)
                3'd0: begin tmr <= 4'(T_RP - 1); ms <= 3'd1; end
                3'd1: begin tmr <= 4'(T_RC - 1); ms <= init_mode ? 3'd2 : 3'd4; end
                3'd2: begin tmr <= 4'(T_RC - 1); ms <= 3'd3; end
                3'd3: begin tmr <= 4'(T_MRD - 1); ms <= 3'd4; end
                default: begin
                    st <= go(S_IDLE);
                    if (init_mode) begin
                        init_mode <= 1'b0;
                        init_done <= 1'b1;
                        c_dqm <= 2'b00;
                    end
                end
            endcase
        end
    end

endmodule
