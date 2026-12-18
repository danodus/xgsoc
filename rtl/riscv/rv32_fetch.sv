`ifndef RV32_FETCH
`define RV32_FETCH

`include "rv32_csrs.sv"
`include "rv32_opcodes.sv"
`ifndef NO_RVC
`include "rv32_decompress.sv"
`endif

module rv32_fetch #(
    parameter RESET_VECTOR = 32'b0,
    parameter BRANCH_PREDICTION = 0
) (
    input clk,
    input ce_i,
    input reset,

`ifdef RISCV_FORMAL
    /* debug control out */
    output logic intr_out,

    /* debug data out */
    output logic [31:0] next_pc_out,
`endif

    /* control in (from hazard) */
    input pcgen_stall_in,
    input stall_in,
    input flush_in,

    /* control in (from mem) */
    input trap_in,
    input branch_mispredicted_in,

    /* control in (from fence completion) */
    input fence_redirect_in,
    input [31:0] fence_pc_in,

    /* control in (from memory bus) */
    input instr_ready_in,
    input instr_fault_in,

    /* branch history update (from mem) */
    input        bht_update_in,
    input [31:0] bht_update_pc_in,
    input        bht_update_taken_in,

    /* data in (from mem) */
    input [31:0] trap_pc_in,
    input [31:0] branch_pc_in,

    /* data in (from memory bus) */
    input [31:0] instr_read_value_in,

    /* control out (to hazard) */
    output logic overwrite_pc_out,

    /* fetch is waiting for the instruction bus (no captured word to use) */
    output logic instr_wait_out,

    /* performance counter: fetch is parked on an indirect jump */
    output logic xfer_hold_out,

    /* control out (to memory bus) */
    output logic instr_read_out,

    /* control out */
    output logic valid_out,
    output logic exception_out,
    output logic [3:0] exception_cause_out,
    output logic branch_predicted_taken_out,

    /* data out */
    output logic [31:0] pc_out,
    output logic [31:0] instr_out,
    output logic [31:0] pc_incr_out,

    /* data out (to memory bus) */
    output logic [31:0] instr_address_out
);
    logic [31:0] pc;
    logic [31:0] next_pc;

    logic overwrite_pc;
    logic trap;
    logic [31:0] overwritten_pc;

`ifndef NO_RVC
    /* Halfword left over from the previous word. Valid when pc[1] is set and
     * the instruction at pc starts with these bits. */
    logic residue_valid;
    logic [15:0] residue;
    logic [15:0] comp_half;
    logic [31:0] comp_instr;
`endif

    logic need_fetch;
    logic absorb;
    logic [31:0] fetch_addr;
    logic [31:0] issued_instr;
    logic [31:0] issued_len;

    logic sign;
    logic [31:0] imm_j;
    logic [31:0] imm_b;
    logic [6:0] opcode;

    logic branch_predicted_taken;
    logic [31:0] branch_offset;

    logic redirect;

    /* jal/jalr are predicted not-taken, so the sequential word is never
     * executed. Holding fetch keeps that word from becoming a cache demand
     * while ce is still high enough for the redirect to retire. */
    logic xfer_hold;
    wire arm_xfer_hold;
    /* Dout belongs to the address requested last cycle. A redirect (or the
     * cycle fetch is held for one) must not issue until that request's word
     * has come back, or the previous master's data is executed. */
    logic fetch_warm;

    /* One-word skid buffer. A load/store wait stalls decode for a cycle while
     * the instruction cache has already returned the next word. Capture that
     * word instead of dropping it and re-fetching after the stall. */
    logic        skid_valid;
    logic [31:0] skid_word;
    wire  [31:0] fetch_word = skid_valid ? skid_word : instr_read_value_in;
    wire         word_valid = skid_valid || instr_ready_in;
    wire         skid_capture = stall_in && !skid_valid && !redirect && !xfer_hold &&
                                fetch_warm && instr_read_out && instr_ready_in;

    assign overwrite_pc_out = overwrite_pc;
    assign instr_wait_out = instr_read_out && !skid_valid && !instr_ready_in;
    assign xfer_hold_out = xfer_hold;
    assign redirect = overwrite_pc || trap_in || branch_mispredicted_in || fence_redirect_in;
    assign arm_xfer_hold = !branch_predicted_taken && !(need_fetch && instr_fault_in) &&
                           (opcode == `RV32_OPCODE_JAL || opcode == 7'b1100111);

`ifdef NO_RVC
    /* IALIGN=32. Every instruction is the word at pc, and pc advances by 4. */
    always_comb begin
        need_fetch = 1'b1;
        fetch_addr = {pc[31:2], 2'b00};
        absorb = 1'b0;
        issued_instr = fetch_word;
        issued_len = 32'd4;
    end
`else
    rv32_decompress decompress (
        .instr_in(comp_half),
        .instr_out(comp_instr)
    );

    always_comb begin
        if (residue_valid && residue[1:0] != 2'b11)
            comp_half = residue;
        else if (!residue_valid && pc[1])
            comp_half = fetch_word[31:16];
        else
            comp_half = fetch_word[15:0];
    end

    /* Assemble one instruction. Memory is word-addressed, so a PC with bit 1
     * set is built from halfwords. A 32-bit instruction that starts on a
     * halfword boundary needs the next word; until that word is in hand, absorb
     * stores the first half and does not issue. */
    always_comb begin
        need_fetch = 1'b1;
        fetch_addr = {pc[31:2], 2'b00};
        absorb = 1'b0;
        issued_instr = `RV32_INSTR_NOP;
        issued_len = 32'd4;

        if (residue_valid && residue[1:0] != 2'b11) begin
            need_fetch = 1'b0;
            issued_instr = comp_instr;
            issued_len = 32'd2;
        end else if (residue_valid) begin
            fetch_addr = {pc[31:2], 2'b00} + 32'd4;
            issued_instr = {fetch_word[15:0], residue};
            issued_len = 32'd4;
        end else if (!pc[1]) begin
            if (fetch_word[1:0] != 2'b11) begin
                issued_instr = comp_instr;
                issued_len = 32'd2;
            end else begin
                issued_instr = fetch_word;
                issued_len = 32'd4;
            end
        end else if (fetch_word[17:16] != 2'b11) begin
            issued_instr = comp_instr;
            issued_len = 32'd2;
        end else begin
            absorb = !instr_fault_in;
        end
    end
`endif

    /* Residue supplies the saved halfword next cycle, so the request stays
     * high for the whole hit. Gating it on the returned data would loop ready
     * back into the request. */
    assign instr_read_out = need_fetch && !xfer_hold;

    assign sign = issued_instr[31];
    assign imm_j = {{12{sign}}, issued_instr[19:12], issued_instr[20],    issued_instr[30:25], issued_instr[24:21], 1'b0};
    assign imm_b = {{20{sign}}, issued_instr[7],     issued_instr[30:25], issued_instr[11:8],  1'b0};
    assign opcode = issued_instr[6:0];

    generate
        if (BRANCH_PREDICTION) begin : branch_prediction
            /* Two-bit branch history table for conditional branches. The
             * static predictor catches backward loops and jal; this learns
             * the forward branches that are usually taken. Indexed by the
             * fetch PC so the lookup overlaps instruction-word decode. */
            localparam BHT_INDEX_BITS = 7;
            localparam BHT_ENTRIES = 1 << BHT_INDEX_BITS;
            logic [1:0] bht [0:BHT_ENTRIES-1];
`ifdef NO_RVC
            wire [BHT_INDEX_BITS-1:0] bht_index = pc[BHT_INDEX_BITS+1:2];
            wire [BHT_INDEX_BITS-1:0] bht_update_index =
                bht_update_pc_in[BHT_INDEX_BITS+1:2];
`else
            wire [BHT_INDEX_BITS-1:0] bht_index = pc[BHT_INDEX_BITS:1];
            wire [BHT_INDEX_BITS-1:0] bht_update_index =
                bht_update_pc_in[BHT_INDEX_BITS:1];
`endif
            wire bht_predicted_taken = bht[bht_index][1];

            initial begin
                for (int i = 0; i < BHT_ENTRIES; i = i + 1)
                    bht[i] = 2'b01;
            end

            /* The table contents do not affect architectural correctness, so
             * they are not reset; this lets synthesis map the table to
             * distributed RAM. Simulation initializes it above. */
            always_ff @(posedge clk) begin
                if (ce_i && bht_update_in) begin
                    if (bht_update_taken_in) begin
                        if (bht[bht_update_index] != 2'b11)
                            bht[bht_update_index] <= bht[bht_update_index] + 1'b1;
                    end else begin
                        if (bht[bht_update_index] != 2'b00)
                            bht[bht_update_index] <= bht[bht_update_index] - 1'b1;
                    end
                end
            end

            always_comb begin
                casez ({opcode, sign})
                    {`RV32_OPCODE_JAL, 1'b?}: begin
                        branch_predicted_taken = 1;
                        branch_offset = imm_j;
                    end
                    {`RV32_OPCODE_BRANCH, 1'b?}: begin
                        branch_predicted_taken = bht_predicted_taken;
                        branch_offset = bht_predicted_taken ? imm_b : issued_len;
                    end
                    default: begin
                        branch_predicted_taken = 0;
                        branch_offset = issued_len;
                    end
                endcase
            end
        end else begin
            assign branch_predicted_taken = 0;
            assign branch_offset = issued_len;
        end
    endgenerate

    always_comb begin
        if (overwrite_pc)
            next_pc = overwritten_pc;
        else if (trap_in)
            next_pc = trap_pc_in;
        else if (branch_mispredicted_in)
            next_pc = branch_pc_in;
        else if (fence_redirect_in)
            next_pc = fence_pc_in;
        else
            next_pc = pc + branch_offset;
    end

    /* On the cycle instr_ready is high, dout belongs to pc and the cache is
     * accepting another lookup. Drive the word the updated PC will need,
     * including a predicted branch, while pc still names the word being
     * consumed. ready and dout are registers, so this mux does not loop back
     * into the tag compare. A redirect, a miss, or any other stall keeps the
     * current word's address until the cache is accepting again. */
    wire accept_word = fetch_warm && word_valid && !redirect && !stall_in &&
                       !pcgen_stall_in && !xfer_hold;

    /* The word the updated PC needs. This is on the critical path (returned
     * word -> decode -> address -> tag compare), so it avoids chaining two
     * carries: the sequential candidates are plain increments of pc (ready
     * early) and only a predicted-taken branch needs the target adder. */
    wire [29:0] seq_w0 = pc[31:2];
    wire [29:0] seq_w1 = pc[31:2] + 30'd1;
    wire [29:0] seq_w2 = pc[31:2] + 30'd2;
    wire [31:0] branch_target = pc + branch_offset;

`ifdef NO_RVC
    wire next_in_same_word = 1'b0;
    wire seq_res_32 = 1'b0;
`else
    // Word where the instruction after this one starts.
    wire next_in_same_word = (issued_len == 32'd2) && !pc[1];
    // The instruction after this one starts at the high halfword; if that
    // is a 32-bit instruction its second half is in the following word.
    wire seq_res_valid = (residue_valid && residue[1:0] == 2'b11) ||
                         (!residue_valid && !pc[1] && fetch_word[1:0] != 2'b11);
    wire seq_res_32 = seq_res_valid && (fetch_word[17:16] == 2'b11) &&
                      opcode != 7'b0001111;
`endif

    logic [29:0] adv_w;
    always_comb begin
        if (absorb)
            adv_w = (fetch_word[17:16] == 2'b11) ? seq_w1 : seq_w0;
        else if (arm_xfer_hold)
            adv_w = seq_w0;
        else if (branch_predicted_taken)
            adv_w = branch_target[31:2];
        else if (next_in_same_word)
            adv_w = seq_res_32 ? seq_w1 : seq_w0;
        else
            adv_w = seq_res_32 ? seq_w2 : seq_w1;
    end
    wire [31:0] adv_fetch = {adv_w, 2'b00};

    assign instr_address_out = accept_word ? adv_fetch : fetch_addr;

    initial begin
        pc = RESET_VECTOR;
        instr_out = `RV32_INSTR_NOP;
`ifndef NO_RVC
        residue_valid = 1'b0;
        residue = 16'b0;
`endif
        xfer_hold = 1'b0;
        fetch_warm = 1'b0;
        skid_valid = 1'b0;
        skid_word = 32'b0;
    end

    always_ff @(posedge clk) begin
        if (ce_i) begin
            if (skid_capture) begin
                skid_word <= instr_read_value_in;
                skid_valid <= 1'b1;
            end else if (redirect || xfer_hold || (!stall_in && !pcgen_stall_in)) begin
                skid_valid <= 1'b0;
            end

            if (pcgen_stall_in) begin
                if (!overwrite_pc && (trap_in || branch_mispredicted_in)) begin
                    overwrite_pc <= 1;
                    trap <= trap_in;
                    overwritten_pc <= trap_in ? trap_pc_in : branch_pc_in;
                end
            end else if (redirect) begin
                xfer_hold <= 0;
                overwrite_pc <= 0;
                trap <= 0;
                pc <= next_pc;
`ifndef NO_RVC
                residue_valid <= 1'b0;
`endif
                fetch_warm <= 1'b0;
            end else if (xfer_hold) begin
                /* Park on the jump until its redirect (or an older one) arrives. */
                fetch_warm <= 1'b0;
            end else if (!fetch_warm) begin
                fetch_warm <= instr_read_out;
`ifndef NO_RVC
            end else if (absorb) begin
                residue <= fetch_word[31:16];
                residue_valid <= 1'b1;
`endif
            end else begin
                overwrite_pc <= 0;
                trap <= 0;
                if (arm_xfer_hold) begin
                    xfer_hold <= 1;
`ifndef NO_RVC
                    residue_valid <= 1'b0;
`endif
                end else begin
                    pc <= next_pc;
`ifndef NO_RVC
                    /* A taken prediction or a fence leaves the other halfword on the
                     * wrong path, or requires the next fetch to observe stores. */
                    if (branch_predicted_taken || issued_instr[6:0] == 7'b0001111) begin
                        residue_valid <= 1'b0;
                    end else if (residue_valid && residue[1:0] == 2'b11) begin
                        residue <= fetch_word[31:16];
                        residue_valid <= 1'b1;
                    end else if (!residue_valid && !pc[1] && fetch_word[1:0] != 2'b11) begin
                        residue <= fetch_word[31:16];
                        residue_valid <= 1'b1;
                    end else begin
                        residue_valid <= 1'b0;
                    end
`endif
                end
            end

            if (!stall_in) begin
                if (xfer_hold && !redirect) begin
                    valid_out <= 0;
                    exception_out <= 0;
                    branch_predicted_taken_out <= 0;
                    instr_out <= `RV32_INSTR_NOP;
                    pc_out <= 0;
                    pc_incr_out <= 32'd4;
                end else begin
                    valid_out <= 1;
                    exception_out <= 0;
                    branch_predicted_taken_out <= branch_predicted_taken;
                    instr_out <= issued_instr;
                    pc_out <= pc;
                    pc_incr_out <= issued_len;
    `ifdef RISCV_FORMAL
                    intr_out <= trap || trap_in;
                    next_pc_out <= next_pc;
    `endif

                    if (need_fetch && instr_fault_in) begin
                        valid_out <= 0;
                        exception_out <= 1;
                        exception_cause_out <= `RV32_MCAUSE_INSTR_FAULT_EXCEPTION;
                        branch_predicted_taken_out <= 0;
    `ifdef RISCV_FORMAL
                        instr_out <= 0;
    `else
                        instr_out <= `RV32_INSTR_NOP;
    `endif
                    end

`ifdef NO_RVC
                    /* IALIGN=32. A halfword PC is an instruction-address exception.
                     * A 16-bit encoding is left intact and the decoder rejects it. */
                    if (pc[1:0] != 2'b00) begin
                        valid_out <= 0;
                        exception_out <= 1;
                        exception_cause_out <= `RV32_MCAUSE_INSTR_MISALIGNED_EXCEPTION;
                        branch_predicted_taken_out <= 0;
                        instr_out <= `RV32_INSTR_NOP;
                    end
`endif

                    if (flush_in || absorb || !fetch_warm) begin
                        valid_out <= 0;
                        exception_out <= 0;
                        branch_predicted_taken_out <= 0;
                        instr_out <= `RV32_INSTR_NOP;
                        pc_out <= 0;
                        pc_incr_out <= 32'd4;
                    end
                end
            end
        end

        if (reset) begin
            overwrite_pc <= 0;
            xfer_hold <= 0;
            fetch_warm <= 1'b0;
            skid_valid <= 1'b0;
            skid_word <= 32'b0;
            valid_out <= 0;
            exception_out <= 0;
            branch_predicted_taken_out <= 0;
            instr_out <= `RV32_INSTR_NOP;
            pc <= RESET_VECTOR;
            pc_out <= 0;
            pc_incr_out <= 32'd4;
`ifndef NO_RVC
            residue_valid <= 1'b0;
            residue <= 16'b0;
`endif
        end
    end
endmodule

`endif
