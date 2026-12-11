`ifndef RV32_BUS_ARBITER
`define RV32_BUS_ARBITER

module rv32_bus_arbiter (
    input clk,
    input ce_i,
    input reset,

    /* instruction memory bus */
    input [31:0] instr_address_in,
    input instr_read_in,
    output logic [31:0] instr_read_value_out,
    output logic instr_ready_out,
    output logic instr_fault_out,

    /* data memory bus */
    input [31:0] data_address_in,
    input data_read_in,
    input data_write_in,
    output logic [31:0] data_read_value_out,
    input [3:0] data_write_mask_in,
    input [31:0] data_write_value_in,
    output logic data_ready_out,
    output logic data_fault_out,

    /* common memory bus */
    output logic [31:0] address_out,
    output logic read_out,
    output logic write_out,
    input [31:0] read_value_in,
    output logic [3:0] write_mask_out,
    output logic [31:0] write_value_out,
    input ready_in,
    input fault_in
);
    logic data_read;

    assign data_read = data_read_in || data_write_in;

    /* A data access uses the only port for this cycle. Ready is the hit (or
     * registered-slave ack) for the address selected here, so the beat
     * completes in the request cycle. There is no following ready pulse. */
    always_comb begin
        if (data_read) begin
            address_out = data_address_in;
            read_out = data_read_in;
            write_out = data_write_in;
            instr_read_value_out = 32'h00000013;
            data_read_value_out = read_value_in;
            write_mask_out = data_write_mask_in;
            write_value_out = data_write_value_in;
            instr_ready_out = 1'b0;
            data_ready_out = ready_in;
            instr_fault_out = 1'b0;
            data_fault_out = fault_in;
        end else if (instr_read_in) begin
            address_out = instr_address_in;
            read_out = 1'b1;
            write_out = 1'b0;
            instr_read_value_out = read_value_in;
            data_read_value_out = 32'h00000013;
            write_mask_out = 4'b0;
            write_value_out = 32'b0;
            instr_ready_out = ready_in;
            data_ready_out = 1'b0;
            instr_fault_out = fault_in;
            data_fault_out = 1'b0;
        end else begin
            address_out = instr_address_in;
            read_out = 1'b0;
            write_out = 1'b0;
            instr_read_value_out = 32'h00000013;
            data_read_value_out = 32'h00000013;
            write_mask_out = 4'b0;
            write_value_out = 32'b0;
            instr_ready_out = 1'b0;
            data_ready_out = 1'b0;
            instr_fault_out = 1'b0;
            data_fault_out = 1'b0;
        end
    end

    wire _unused_ok = &{1'b0, clk, ce_i, reset, 1'b0};
endmodule

`endif
