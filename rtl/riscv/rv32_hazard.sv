`ifndef RV32_HAZARD
`define RV32_HAZARD

module rv32_hazard_unit #(
    parameter BYPASSING = 0
) (
    /* control in */
    input [4:0] decode_rs1_unreg_in,
    input decode_rs1_read_unreg_in,
    input decode_rs1_fp_unreg_in,
    input [4:0] decode_rs2_unreg_in,
    input decode_rs2_read_unreg_in,
    input decode_rs2_fp_unreg_in,
    input [4:0] decode_rs3_unreg_in,
    input decode_rs3_read_unreg_in,

    input decode_mem_read_in,
    input decode_csr_read_in,
    input [4:0] decode_rd_in,
    input decode_rd_write_in,
    input decode_rd_fp_in,
    /* Instruction sitting in decode, paired with the result register below. */
    input [4:0] decode_rs1_in,
    input decode_rs1_read_in,
    input decode_rs1_fp_in,
    input [4:0] decode_rs2_in,
    input decode_rs2_read_in,
    input decode_rs2_fp_in,

    input fetch_overwrite_pc_in,

    input [4:0] execute_rd_in,
    input execute_rd_write_in,
    input execute_rd_fp_in,
    input execute_mem_read_in,
    input execute_csr_read_in,
    input execute_alu_busy_in,

    input [4:0] mem_rd_in,
    input mem_rd_write_in,
    input mem_rd_fp_in,
    input mem_trap_in,
    input mem_branch_mispredicted_in,

    input instr_wait_in,

    /* FENCE.I cache maintenance: hold EX, flush the front-end, then redirect
     * fetch to the instruction after the fence when the cache reports done. */
    input fence_wait_in,
    input fence_done_in,

    input data_read_in,
    input data_write_in,
    input data_ready_in,

    /* control out */
    output logic pcgen_stall_out,

    /* performance counters */
    output logic load_use_hold_out,
    output logic decode_hazard_stall_out,

    output logic fetch_stall_out,
    output logic fetch_flush_out,

    output logic decode_stall_out,
    output logic decode_flush_out,

    output logic execute_stall_out,
    output logic execute_external_stall_out,
    output logic execute_flush_out,

    output logic mem_stall_out,
    output logic mem_flush_out,

    output logic writeback_flush_out
);
    logic rs1_matches;
    logic rs2_matches;
    logic rs3_matches;
    logic load_use_hold;
    logic pcgen_wait_for_bus;
    logic fetch_wait_for_rd_write;
    logic execute_wait_for_bus;

    /* Match only within the same register file. Integer x0 is not a real dest; f0 is. */
    function automatic logic rd_hazard(
        input [4:0] rs,
        input rs_fp,
        input [4:0] rd,
        input rd_write,
        input rd_fp
    );
        rd_hazard = rd_write && (rs_fp == rd_fp) && (rs == rd) && (rs_fp || |rd);
    endfunction

    generate
        if (BYPASSING) begin
            /* Integer ALU results are forwarded from memory and writeback.
             * A load or CSR read is not one of those results. Hold the
             * consumer while the producer is in decode, and again if the
             * consumer shows up while the address is still the execute
             * result. The memory stage then supplies the loaded value.
             * FP results are not forwarded. */
            logic rs1_fp_raw;
            logic rs2_fp_raw;

            assign rs1_matches = decode_rs1_read_unreg_in && !decode_rs1_fp_unreg_in &&
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) &&
                (decode_mem_read_in || decode_csr_read_in);
            assign rs2_matches = decode_rs2_read_unreg_in && !decode_rs2_fp_unreg_in &&
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) &&
                (decode_mem_read_in || decode_csr_read_in);
            assign rs1_fp_raw = decode_rs1_read_unreg_in && decode_rs1_fp_unreg_in && (
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) ||
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          execute_rd_in, execute_rd_write_in, execute_rd_fp_in) ||
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          mem_rd_in, mem_rd_write_in, mem_rd_fp_in)
            );
            assign rs2_fp_raw = decode_rs2_read_unreg_in && decode_rs2_fp_unreg_in && (
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) ||
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          execute_rd_in, execute_rd_write_in, execute_rd_fp_in) ||
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          mem_rd_in, mem_rd_write_in, mem_rd_fp_in)
            );
            /* rs3 is the FMA source, always an FP register. */
            assign rs3_matches = decode_rs3_read_unreg_in && (
                rd_hazard(decode_rs3_unreg_in, 1'b1,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) ||
                rd_hazard(decode_rs3_unreg_in, 1'b1,
                          execute_rd_in, execute_rd_write_in, execute_rd_fp_in) ||
                rd_hazard(decode_rs3_unreg_in, 1'b1,
                          mem_rd_in, mem_rd_write_in, mem_rd_fp_in)
            );
            assign fetch_wait_for_rd_write = rs1_matches || rs2_matches || rs3_matches ||
                rs1_fp_raw || rs2_fp_raw;
            /* result_out of a load or CSR read is the address, not the value.
             * A consumer that arrives while that address is still the execute
             * result must wait here; the memory stage then supplies the data.
             * Holding only while the producer is in decode misses when fetch
             * delays the consumer by a cycle. */
            assign load_use_hold = (execute_mem_read_in || execute_csr_read_in) && (
                (decode_rs1_read_in && rd_hazard(decode_rs1_in, decode_rs1_fp_in,
                    execute_rd_in, execute_rd_write_in, execute_rd_fp_in)) ||
                (decode_rs2_read_in && rd_hazard(decode_rs2_in, decode_rs2_fp_in,
                    execute_rd_in, execute_rd_write_in, execute_rd_fp_in))
            );
        end else begin
            assign rs1_matches = decode_rs1_read_unreg_in && (
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) ||
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          execute_rd_in, execute_rd_write_in, execute_rd_fp_in) ||
                rd_hazard(decode_rs1_unreg_in, decode_rs1_fp_unreg_in,
                          mem_rd_in, mem_rd_write_in, mem_rd_fp_in)
            );
            assign rs2_matches = decode_rs2_read_unreg_in && (
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) ||
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          execute_rd_in, execute_rd_write_in, execute_rd_fp_in) ||
                rd_hazard(decode_rs2_unreg_in, decode_rs2_fp_unreg_in,
                          mem_rd_in, mem_rd_write_in, mem_rd_fp_in)
            );
            assign rs3_matches = decode_rs3_read_unreg_in && (
                rd_hazard(decode_rs3_unreg_in, 1'b1,
                          decode_rd_in, decode_rd_write_in, decode_rd_fp_in) ||
                rd_hazard(decode_rs3_unreg_in, 1'b1,
                          execute_rd_in, execute_rd_write_in, execute_rd_fp_in) ||
                rd_hazard(decode_rs3_unreg_in, 1'b1,
                          mem_rd_in, mem_rd_write_in, mem_rd_fp_in)
            );
            assign fetch_wait_for_rd_write = rs1_matches || rs2_matches || rs3_matches;
            assign load_use_hold = 0;
        end
    endgenerate

    /* A fence redirect must be able to clear the stalled fetch state even
     * though the instruction bus never acknowledged the discarded request. */
    assign pcgen_wait_for_bus = instr_wait_in && !fence_wait_in && !fence_done_in;
    assign execute_wait_for_bus = (data_read_in || data_write_in) && !data_ready_in;

    assign pcgen_stall_out = fetch_stall_out || pcgen_wait_for_bus;

    assign load_use_hold_out = load_use_hold;
    assign decode_hazard_stall_out = fetch_wait_for_rd_write;

    assign fetch_stall_out = fence_wait_in ||
                             (decode_stall_out && !fence_wait_in) || fetch_wait_for_rd_write;
    assign fetch_flush_out = pcgen_stall_out || mem_trap_in || mem_branch_mispredicted_in ||
                             fetch_overwrite_pc_in || fence_done_in;

    /* load_use_hold stalls decode and fetch but not execute, so the load can
     * retire into the memory stage. The execute flush drops the consumer for
     * this cycle; it is still sitting in decode and retries once the data
     * is registered. During a fence wait decode is flushed instead of held,
     * so no younger instruction survives behind the fence. */
    assign decode_stall_out = fence_wait_in ? 1'b0 : (execute_stall_out || load_use_hold);
    assign decode_flush_out = fence_wait_in || fence_done_in ||
                              fetch_stall_out || mem_trap_in ||
                              mem_branch_mispredicted_in || fetch_overwrite_pc_in;

    assign execute_external_stall_out = fence_wait_in || mem_stall_out || execute_wait_for_bus;
    assign execute_stall_out = execute_external_stall_out || execute_alu_busy_in;
    assign execute_flush_out = (execute_alu_busy_in && !execute_external_stall_out) ||
        (load_use_hold && !execute_external_stall_out) ||
        mem_trap_in || mem_branch_mispredicted_in || fetch_overwrite_pc_in;

    assign mem_stall_out = 0;
    assign mem_flush_out = execute_external_stall_out;

    assign writeback_flush_out = mem_stall_out;
endmodule

`endif
