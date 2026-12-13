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
    localparam logic [1:0] OWN_NONE  = 2'd0;
    localparam logic [1:0] OWN_INSTR = 2'd1;
    localparam logic [1:0] OWN_DATA  = 2'd2;

    /* Who the response arriving this cycle belongs to. ready_in answers the
     * master selected on the previous edge, not the address driven now.
     * inflight_uncached remembers that the data response in flight is an I/O
     * or PROM access. A cache hit's ready must not also retire the I/O store
     * that replaces it on that cycle: the store would complete before the I/O
     * decode sees it, so the UART and the GPU command register never fire. */
    logic [1:0] owner = OWN_NONE;
    logic inflight_uncached = 1'b0;

    wire data_req = data_read_in || data_write_in;
    /* E is I/O and the palette, F is the PROM. Both complete by holding the
     * address until ack, so they must not be replaced on the ready cycle.
     * A cacheable load or store is dropped on its ready cycle and the port
     * carries the next request. */
    wire data_uncached = (data_address_in[31:28] == 4'hE) ||
                         (data_address_in[31:28] == 4'hF);

    wire data_completing = (owner == OWN_DATA) && ready_in;
    wire instr_completing = (owner == OWN_INSTR) && ready_in;
    wire instr_miss = (owner == OWN_INSTR) && !ready_in;
    /* Hold an outstanding miss only while that master still wants it. An I/O
     * or PROM access completes on one ack and is then dropped; the following
     * cycle ready is low again. Keeping the bus after the request has gone
     * waits for an acknowledge that will never come. */
    wire data_miss = (owner == OWN_DATA) && !ready_in && data_req;
    wire drop_cached = data_completing && !data_uncached;

    /* An I/O or PROM access waits out an instruction response, then takes the
     * port on a cycle with no instruction in flight so its ack is its own.
     * A cacheable access may start on the instruction-ready cycle; its data
     * comes back with the next ready. */
    wire same_uncached = data_completing && inflight_uncached;
    wire uncached_now = data_req && data_uncached && !instr_miss &&
                        (owner == OWN_NONE || (owner == OWN_DATA && !ready_in) ||
                         same_uncached);
    wire cached_now = data_req && !data_uncached && !drop_cached && !instr_miss;
    wire present_data = data_miss || uncached_now || cached_now;

    /* While an uncached access is waiting on an instruction response, do not
     * start another fetch. The instruction word is still delivered. */
    wire defer_fetch = data_req && data_uncached && instr_completing;
    wire present_instr = !present_data && instr_read_in && !defer_fetch;

    always_comb begin
        if (present_data) begin
            address_out = data_address_in;
            read_out = data_read_in;
            write_out = data_write_in;
            write_mask_out = data_write_mask_in;
            write_value_out = data_write_value_in;
        end else if (present_instr) begin
            address_out = instr_address_in;
            read_out = 1'b1;
            write_out = 1'b0;
            write_mask_out = 4'b0;
            write_value_out = 32'b0;
        end else begin
            address_out = instr_address_in;
            read_out = 1'b0;
            write_out = 1'b0;
            write_mask_out = 4'b0;
            write_value_out = 32'b0;
        end

        instr_read_value_out = read_value_in;
        data_read_value_out = read_value_in;

        /* ready_in is the previous cycle's slave. A request presented for the
         * first time this cycle must not retire on it: that ready still
         * belongs to the access before this one (often a cache hit), and the
         * I/O select has not caught up, so the store would complete without
         * the UART or the GPU command register ever seeing it. An uncached
         * access retires only after it has been the address for a cycle. */
        data_ready_out = data_completing && (!data_uncached || inflight_uncached);
        instr_ready_out = instr_completing;
        data_fault_out = data_ready_out && fault_in;
        instr_fault_out = instr_ready_out && fault_in;
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            owner <= OWN_NONE;
            inflight_uncached <= 1'b0;
        end else if (present_data) begin
            owner <= OWN_DATA;
            /* Drop the flag on the cycle the access retires, so the next
             * I/O operation is not retired by this one's acknowledge. */
            inflight_uncached <= data_uncached && !data_completing;
        end else if (present_instr) begin
            owner <= OWN_INSTR;
            inflight_uncached <= 1'b0;
        end else begin
            owner <= OWN_NONE;
            inflight_uncached <= 1'b0;
        end
    end

    wire _unused_ok = &{1'b0, ce_i, 1'b0};
endmodule

`endif
