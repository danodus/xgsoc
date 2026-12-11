// rv32.sv
// Copyright (c) 2022-2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Based on Icicle available here: https://github.com/grahamedgecombe/icicle/tree/v1
// Copyright (c) 2017-2018 Graham Edgecombe

`include "rv32_core.sv"
`include "rv32_bus_arbiter.sv"

module rv32 #(
    parameter RESET_VEC_ADDR = 32'h00000000,
    parameter IRQ_VEC_ADDR = 32'h00000010
) (
    input wire logic       clk,
    input wire logic       ce_i,
    input wire logic       reset_i,

    // interrupts: irq_i[0] external, irq_i[1] software, mtip_i timer
    input wire logic  [1:0]  irq_i,
    input wire logic         mtip_i,
    output     logic  [1:0]  eoi_o,
    output     logic [63:0]  cycle_o,

    // memory
    output      logic        sel_o,
    output      logic [31:0] addr_o,
    output      logic        we_o,
    output      logic [3:0]  wr_mask_o,
    input  wire logic [31:0] data_in_i,
    output      logic [31:0] data_out_o,
    input  wire logic        ack_i
    );

    // instruction memory bus
    logic [31:0] instr_address;
    logic instr_read;
    logic [31:0] instr_read_value;
    logic instr_ready;
    logic instr_fault;

    // data memory bus
    logic [31:0] data_address;
    logic data_read;
    logic data_write;
    logic [31:0] data_read_value;
    logic [3:0] data_write_mask;
    logic [31:0] data_write_value;
    logic data_ready;
    logic data_fault;

    // memory bus
    logic [31:0] mem_address;
    logic mem_read;
    logic mem_write;
    logic [31:0] mem_read_value;
    logic [3:0] mem_write_mask;
    logic [31:0] mem_write_value;
    logic mem_ready;
    logic mem_fault;

    assign mem_read_value = data_in_i;
    assign eoi_o = 2'b00;

    assign addr_o = mem_address;
    assign we_o = mem_write;
    assign wr_mask_o = mem_write_mask;
    assign data_out_o = mem_write_value;

    /* The request is visible to the cache for this whole cycle. A hit reads
     * the word on the falling edge, so it is valid at the next rising edge.
     * ce_i stays low through a miss, which holds the pipeline on this address
     * until the line has been filled and this same request can complete.
     * ack_i withholds that edge for slaves whose data is registered (ROM). */
    assign sel_o = mem_read | mem_write;
    assign mem_ready = ce_i & ack_i;
    assign mem_fault = 1'b0;
    logic [63:0] cycle;
    assign cycle_o = cycle;

    rv32_bus_arbiter bus_arbiter(
        .clk(clk),
        .ce_i(ce_i),
        .reset(reset_i),

        // instruction memory bus
        .instr_address_in(instr_address),
        .instr_read_in(instr_read),
        .instr_read_value_out(instr_read_value),
        .instr_ready_out(instr_ready),
        .instr_fault_out(instr_fault),

        // data memory bus
        .data_address_in(data_address),
        .data_read_in(data_read),
        .data_write_in(data_write),
        .data_read_value_out(data_read_value),
        .data_write_mask_in(data_write_mask),
        .data_write_value_in(data_write_value),
        .data_ready_out(data_ready),
        .data_fault_out(data_fault),

        // common memory bus
        .address_out(mem_address),
        .read_out(mem_read),
        .write_out(mem_write),
        .read_value_in(mem_read_value),
        .write_mask_out(mem_write_mask),
        .write_value_out(mem_write_value),
        .ready_in(mem_ready),
        .fault_in(mem_fault)
    );

    rv32_core #(
        .RESET_VECTOR(RESET_VEC_ADDR),
        .BYPASSING(1),
        .BRANCH_PREDICTION(1)
    ) rv32(
        .clk(clk),
        .ce_i(ce_i),
        .reset(reset_i),

        // instruction memory bus
        .instr_address_out(instr_address),
        .instr_read_out(instr_read),
        .instr_read_value_in(instr_read_value),
        .instr_ready_in(instr_ready),
        .instr_fault_in(instr_fault),

        // data memory bus
        .data_address_out(data_address),
        .data_read_out(data_read),
        .data_write_out(data_write),
        .data_read_value_in(data_read_value),
        .data_write_mask_out(data_write_mask),
        .data_write_value_out(data_write_value),
        .data_ready_in(data_ready),
        .data_fault_in(data_fault),

        .meip_in(irq_i[0]),
        .msip_in(irq_i[1]),
        .mtip_in(mtip_i),

        // timer
        .cycle_out(cycle)
    );
/*
    always_ff @(posedge clk) begin
        if (ce_i) begin
            $display("cycle: %d, sel_o: %x, addr_o: %x, we_o: %x, wr_mask_o: %x, data_in_i: %x, data_out_o: %x, ack_i: %x, inst_address: %x", cycle, sel_o, addr_o, we_o, wr_mask_o, data_in_i, data_out_o, ack_i, instr_address);
            if (cycle > 1024)
                $finish;
        end
    end
*/
endmodule