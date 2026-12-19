// cache_controller.sv
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT

// Write-back cache: 4 ways, 2^SET_BITS sets, 256-byte lines, true LRU.
// A line is 64 words, which is 128 halfword beats on the 16-bit SDRAM.
// SET_BITS=4 is 16 KB, SET_BITS=5 is 32 KB, SET_BITS=6 is 64 KB.
//
// One-cycle rule. The address taken on a clock edge produces ready and dout
// on the next edge. A hit can be accepted every cycle, so a stream of hits
// sustains one word per cycle with the data arriving one cycle late:
//
//   cycle 0: bus presents address A
//   cycle 1: ready and dout are A, and the bus may already present B
//   cycle 2: ready and dout are B
//
// A miss holds ready low until that line has been written into the array.
// The address is latched once; later bus addresses are ignored until the
// refill word is returned. The new tag is installed only after those beats
// are in the array (see the refill state). A full-line store is the one
// exception: line_wr skips the refill and installs the tag from the miss.

module cache_controller #(
    parameter SET_BITS = 4,
    // Drop every line's valid bit when a flush walk visits it. D-cache flush
    // is a write-back only; the I-cache uses this to invalidate stale code.
    parameter INVALIDATE = 0
) (
    input  logic [25:0] addr,
    output logic [31:0] dout,
    input  logic [31:0] din,
    input  logic        clk,
    input  logic        mreq,
    input  logic [3:0]  wmask,
    // Full-word store at the first byte of a line the master will overwrite.
    // A clean victim is installed without reading SDRAM. A dirty victim is
    // written back, then installed the same way. The master must store every
    // word of that line before it is read or evicted.
    input  logic        line_wr,
    // Registered. High for one cycle with dout for the address accepted
    // on the previous edge. Low for the whole miss.
    output logic        ready,
    // High while this controller owns a line transfer (or is about to start
    // one) with the shared SDRAM port, from ARM through REPLAY.
    output logic        mem_busy_out,
    // High from the flush request until the whole tag walk completes.
    output logic        flush_busy_out,
    // High when the bus request is the one being looked up this cycle.
    // The SoC uses it to keep the winning master until that lookup answers.
    output logic        accept,

    input  logic [15:0] ddr_din,
    output logic [15:0] ddr_dout,
    input  logic        ddr_clk,
    input  logic        cache_write_data, // SDRAM beat into the array
    input  logic        cache_read_data,  // array beat out to SDRAM
    output logic        ddr_rd,
    output logic        ddr_wr,
    // Line being refilled, latched with the miss. The live bus address is not
    // the read address: it may already be the next request.
    output logic [17:0] raddr,
    output logic [17:0] waddr,
    input  logic        flush
);

    localparam SETS = 1 << SET_BITS;
    localparam TAG_BITS = 18 - SET_BITS;

    localparam logic [2:0] ST_LOOKUP = 3'd0;
    localparam logic [2:0] ST_ARM    = 3'd1; // settle the beat counter, then start a burst
    localparam logic [2:0] ST_WB     = 3'd2; // dirty victim out to SDRAM
    localparam logic [2:0] ST_GAP    = 3'd3; // write burst finished; wait before the refill
    localparam logic [2:0] ST_FILL   = 3'd4; // line refill from SDRAM
    localparam logic [2:0] ST_REPLAY = 3'd5; // read (and merge) the word that missed
    localparam logic [2:0] ST_FLUSH  = 3'd6; // walk every line and write the dirty ones back

    logic [2:0] state = ST_LOOKUP;

    // Tags are flops with an asynchronous read. The compare is a plain
    // equality and it ends at the ready register, not at a CPU clock enable.
    // tag[TAG_BITS] is valid, tag[TAG_BITS-1:0] is addr[25:8+SET_BITS].
    logic [TAG_BITS:0] tag0 [0:SETS-1];
    logic [TAG_BITS:0] tag1 [0:SETS-1];
    logic [TAG_BITS:0] tag2 [0:SETS-1];
    logic [TAG_BITS:0] tag3 [0:SETS-1];
    logic [1:0]  lru0 [0:SETS-1];
    logic [1:0]  lru1 [0:SETS-1];
    logic [1:0]  lru2 [0:SETS-1];
    logic [1:0]  lru3 [0:SETS-1];
    logic [3:0]  dirty [0:SETS-1];

    integer tag_i;
    initial begin
        for (tag_i = 0; tag_i < SETS; tag_i = tag_i + 1) begin
            tag0[tag_i] = 0;
            tag1[tag_i] = 1;
            tag2[tag_i] = 2;
            tag3[tag_i] = 3;
            lru0[tag_i] = 2'd0;
            lru1[tag_i] = 2'd1;
            lru2[tag_i] = 2'd2;
            lru3[tag_i] = 2'd3;
            dirty[tag_i] = 4'd0;
        end
    end

    logic        flush_req = 1'b0;
    logic        flushing = 1'b0;
    logic        flush_skip = 1'b0;
    logic [SET_BITS-1:0] flush_set = 0;
    logic [1:0]  flush_way = 2'd0;

    logic        clear_beats = 1'b0;
    logic        do_write = 1'b0;
    logic        skip_fill = 1'b0;
    logic [2:0]  arm_cnt = 3'd0;
    logic        saw_idle = 1'b0;

    logic [25:0] miss_addr = 26'd0;
    logic [31:0] miss_din = 32'd0;
    logic [3:0]  miss_wmask = 4'd0;
    logic [1:0]  fill_way = 2'd0;
    logic [SET_BITS-1:0] burst_set = 0;
    logic [25:0] rsp_addr = 26'd0;

    logic [25:0] look_addr;
    assign look_addr = (state == ST_REPLAY) ? miss_addr : addr;

    wire [SET_BITS-1:0] set_idx = look_addr[8 +: SET_BITS];
    wire [SET_BITS-1:0] miss_set = miss_addr[8 +: SET_BITS];
    wire [TAG_BITS:0] want = {1'b1, look_addr[25 -: TAG_BITS]};
    wire [3:0] fit;
    assign fit[0] = tag0[set_idx] == want;
    assign fit[1] = tag1[set_idx] == want;
    assign fit[2] = tag2[set_idx] == want;
    assign fit[3] = tag3[set_idx] == want;
    wire hit = |fit;
    wire [1:0] hit_way = fit[0] ? 2'd0 : fit[1] ? 2'd1 : fit[2] ? 2'd2 : 2'd3;

    wire [1:0] cur0 = lru0[set_idx];
    wire [1:0] cur1 = lru1[set_idx];
    wire [1:0] cur2 = lru2[set_idx];
    wire [1:0] cur3 = lru3[set_idx];
    // LRU value 0 is the victim. Values stay unique in 0..3.
    wire [1:0] victim = (cur0 == 2'd0) ? 2'd0 :
                        (cur1 == 2'd0) ? 2'd1 :
                        (cur2 == 2'd0) ? 2'd2 : 2'd3;
    wire victim_dirty = dirty[set_idx][victim];
    wire [1:0] hit_lru = fit[0] ? cur0 : fit[1] ? cur1 : fit[2] ? cur2 : cur3;
    wire [1:0] fill_lru = (fill_way == 2'd0) ? cur0 :
                          (fill_way == 2'd1) ? cur1 :
                          (fill_way == 2'd2) ? cur2 : cur3;

    // Idle, or the cycle ready is high, takes the bus address as the next
    // lookup. The same address on a ready cycle is the master that has not
    // moved yet (the GPU); it is not a new request. A flush waits until the
    // response already in flight has been delivered.
    wire req_take = (state == ST_LOOKUP) && mreq && !flush_req && !flush &&
                    (!ready || (addr != rsp_addr));
    assign accept = req_take;
    assign mem_busy_out = (state != ST_LOOKUP) && (state != ST_FLUSH);
    assign flush_busy_out = flushing || flush_req;
    // {addr[25:8]} of the miss, so the SDRAM read stays on that line.
    assign raddr = miss_addr[25:8];

    wire [1:0] ram_way = (state == ST_REPLAY) ? fill_way : hit_way;
    wire [3:0] ram_we = (state == ST_REPLAY) ? miss_wmask :
                        (req_take && hit) ? wmask : 4'b0;
    wire       ram_en = req_take || (state == ST_REPLAY);
    wire [31:0] ram_din = (state == ST_REPLAY) ? miss_din : din;

    logic beat_half_ddr = 1'b0;
    logic beat_done_ddr = 1'b0;
    logic [1:0] half_sync = 2'b0;
    logic [1:0] done_sync = 2'b0;
    wire half_c = half_sync[1];
    wire done_c = done_sync[1];

    logic [6:0] phase = 7'd0;
    logic [7:0] beat = 8'd0;
    logic [1:0] clear_sync = 2'b0;
    wire [31:0] ram_qa;

    // A full-line store skips the refill. ST_FILL then installs the tag from
    // the latched miss, the same way and set a refill would use, so the tag
    // flops keep one write port.
    wire line_store = line_wr && wmask == 4'hF && addr[7:0] == 8'h0;
    wire fill_tag_install = (state == ST_FILL) && (skip_fill || (!ddr_rd && done_c));

    logic [TAG_BITS:0] victim_tag;
    always_comb begin
        case (victim)
            2'd0: victim_tag = tag0[set_idx];
            2'd1: victim_tag = tag1[set_idx];
            2'd2: victim_tag = tag2[set_idx];
            default: victim_tag = tag3[set_idx];
        endcase
    end

    logic [TAG_BITS:0] flush_tag;
    always_comb begin
        case (flush_way)
            2'd0: flush_tag = tag0[flush_set];
            2'd1: flush_tag = tag1[flush_set];
            2'd2: flush_tag = tag2[flush_set];
            default: flush_tag = tag3[flush_set];
        endcase
    end

    // What each state waits for:
    //   LOOKUP     tag compare of the bus address; a hit answers next edge
    //   ARM        beat counter back at zero before a burst command
    //   WB         dirty victim, 128 halfword beats out to SDRAM
    //   GAP        that write burst finished, before the refill command
    //   FILL       128 halfword beats of the new line into the array
    //   REPLAY     the missed word, now a hit, returned with ready
    //   FLUSH      the next set/way, and a writeback if that line is dirty
    always_ff @(posedge clk) begin
        half_sync <= {half_sync[0], beat_half_ddr};
        done_sync <= {done_sync[0], beat_done_ddr};

        if (flush)
            flush_req <= 1'b1;

        if (fill_tag_install) begin
            case (fill_way)
                2'd0: tag0[miss_set] <= {1'b1, miss_addr[25 -: TAG_BITS]};
                2'd1: tag1[miss_set] <= {1'b1, miss_addr[25 -: TAG_BITS]};
                2'd2: tag2[miss_set] <= {1'b1, miss_addr[25 -: TAG_BITS]};
                default: tag3[miss_set] <= {1'b1, miss_addr[25 -: TAG_BITS]};
            endcase
            dirty[miss_set][fill_way] <= 1'b0;
        end

        case (state)
            ST_LOOKUP: begin
                if (flush_req && !ready) begin
                    flushing <= 1'b1;
                    flush_skip <= 1'b0;
                    flush_set <= 0;
                    flush_way <= 2'd0;
                    ready <= 1'b0;
                    state <= ST_FLUSH;
                    // A one-cycle flush pulse is consumed by starting the
                    // walk. A level re-arms on the following cycle.
                    flush_req <= 1'b0;
                end else if (req_take && hit) begin
                    ready <= 1'b1;
                    rsp_addr <= addr;
                    lru0[set_idx] <= fit[0] ? 2'd3 : cur0 - (cur0 > hit_lru);
                    lru1[set_idx] <= fit[1] ? 2'd3 : cur1 - (cur1 > hit_lru);
                    lru2[set_idx] <= fit[2] ? 2'd3 : cur2 - (cur2 > hit_lru);
                    lru3[set_idx] <= fit[3] ? 2'd3 : cur3 - (cur3 > hit_lru);
                    if (|wmask) begin
                        if (fit[0]) dirty[set_idx][0] <= 1'b1;
                        if (fit[1]) dirty[set_idx][1] <= 1'b1;
                        if (fit[2]) dirty[set_idx][2] <= 1'b1;
                        if (fit[3]) dirty[set_idx][3] <= 1'b1;
                    end
                end else if (req_take) begin
                    ready <= 1'b0;
                    rsp_addr <= addr;
                    miss_addr <= addr;
                    miss_din <= din;
                    miss_wmask <= wmask;
                    fill_way <= victim;
                    burst_set <= set_idx;
                    waddr <= {victim_tag[TAG_BITS-1:0], set_idx};
                    do_write <= victim_dirty;
                    ddr_rd <= 1'b0;
                    ddr_wr <= 1'b0;
                    arm_cnt <= 3'd0;
                    saw_idle <= 1'b0;
                    // The whole line will be stored. Skip the refill; ST_FILL
                    // installs the tag and REPLAY writes the missed word. A
                    // dirty victim is written back first.
                    skip_fill <= line_store;
                    if (line_store && !victim_dirty) begin
                        state <= ST_FILL;
                    end else begin
                        clear_beats <= 1'b1;
                        state <= ST_ARM;
                    end
                end else begin
                    ready <= 1'b0;
                end
            end

            ST_ARM: begin
                ready <= 1'b0;
                clear_beats <= 1'b1;
                ddr_rd <= 1'b0;
                ddr_wr <= 1'b0;
                if (arm_cnt != 3'd4)
                    arm_cnt <= arm_cnt + 3'd1;
                else if (!half_c && !done_c) begin
                    clear_beats <= 1'b0;
                    arm_cnt <= 3'd0;
                    saw_idle <= 1'b0;
                    if (do_write) begin
                        ddr_wr <= 1'b1;
                        state <= ST_WB;
                    end else begin
                        ddr_rd <= 1'b1;
                        state <= ST_FILL;
                    end
                end
            end

            // Drop the command once half of the 128 beats have been seen so
            // the SDRAM engine does not start a second burst when it goes
            // idle. ready stays low until the full count completes.
            ST_WB: begin
                ready <= 1'b0;
                if (!half_c)
                    saw_idle <= 1'b1;
                if (ddr_wr) begin
                    if (saw_idle && half_c)
                        ddr_wr <= 1'b0;
                end else if (done_c) begin
                    if (flushing)
                        dirty[flush_set][flush_way] <= 1'b0;
                    clear_beats <= 1'b1;
                    arm_cnt <= 3'd0;
                    saw_idle <= 1'b0;
                    state <= ST_GAP;
                end
            end

            ST_GAP: begin
                ready <= 1'b0;
                ddr_rd <= 1'b0;
                ddr_wr <= 1'b0;
                clear_beats <= 1'b1;
                if (arm_cnt != 3'd4)
                    arm_cnt <= arm_cnt + 3'd1;
                else if (!half_c && !done_c) begin
                    arm_cnt <= 3'd0;
                    saw_idle <= 1'b0;
                    if (flushing) begin
                        clear_beats <= 1'b0;
                        state <= ST_FLUSH;
                    end else begin
                        clear_beats <= 1'b0;
                        if (!skip_fill)
                            ddr_rd <= 1'b1;
                        state <= ST_FILL;
                    end
                end
            end

            ST_FILL: begin
                ready <= 1'b0;
                if (skip_fill) begin
                    skip_fill <= 1'b0;
                    state <= ST_REPLAY;
                end else begin
                    if (!half_c)
                        saw_idle <= 1'b1;
                    if (ddr_rd) begin
                        if (saw_idle && half_c)
                            ddr_rd <= 1'b0;
                    end else if (done_c) begin
                        // The new tag is installed only after the refill data
                        // is in the array. Installing it earlier would hit
                        // this way and return the victim's old line.
                        ddr_rd <= 1'b0;
                        state <= ST_REPLAY;
                    end
                end
            end

            ST_REPLAY: begin
                ready <= 1'b1;
                rsp_addr <= miss_addr;
                // The line just installed becomes most recently used.
                lru0[set_idx] <= (fill_way == 2'd0) ? 2'd3 : cur0 - (cur0 > fill_lru);
                lru1[set_idx] <= (fill_way == 2'd1) ? 2'd3 : cur1 - (cur1 > fill_lru);
                lru2[set_idx] <= (fill_way == 2'd2) ? 2'd3 : cur2 - (cur2 > fill_lru);
                lru3[set_idx] <= (fill_way == 2'd3) ? 2'd3 : cur3 - (cur3 > fill_lru);
                if (|miss_wmask)
                    dirty[set_idx][fill_way] <= 1'b1;
                state <= ST_LOOKUP;
            end

            ST_FLUSH: begin
                ready <= 1'b0;
                if (flush_skip) begin
                    flush_skip <= 1'b0;
                    if (flush_way == 2'd3) begin
                        flush_way <= 2'd0;
                        if (flush_set == {SET_BITS{1'b1}}) begin
                            if (!flush_req) begin
                                flushing <= 1'b0;
                                state <= ST_LOOKUP;
                            end else begin
                                // The request is still high (a swap holds it
                                // through vertical blank). Walk the lines again.
                                flush_req <= 1'b0;
                                flush_set <= 0;
                            end
                        end else begin
                            flush_set <= flush_set + 1'b1;
                        end
                    end else begin
                        flush_way <= flush_way + 2'd1;
                    end
                end else begin
                    if (INVALIDATE) begin
                        case (flush_way)
                            2'd0: tag0[flush_set][TAG_BITS] <= 1'b0;
                            2'd1: tag1[flush_set][TAG_BITS] <= 1'b0;
                            2'd2: tag2[flush_set][TAG_BITS] <= 1'b0;
                            default: tag3[flush_set][TAG_BITS] <= 1'b0;
                        endcase
                    end
                    if (dirty[flush_set][flush_way]) begin
                        waddr <= {flush_tag[TAG_BITS-1:0], flush_set};
                        fill_way <= flush_way;
                        burst_set <= flush_set;
                        do_write <= 1'b1;
                        flush_skip <= 1'b1;
                        clear_beats <= 1'b1;
                        ddr_rd <= 1'b0;
                        ddr_wr <= 1'b0;
                        arm_cnt <= 3'd0;
                        saw_idle <= 1'b0;
                        state <= ST_ARM;
                    end else begin
                        flush_skip <= 1'b1;
                    end
                end
            end

            default: begin
                ready <= 1'b0;
                state <= ST_LOOKUP;
            end
        endcase
    end

    // A line is 128 halfword beats. beat counts those strobes and sticks at
    // 128. ready stays low until that count finishes (done_c sampled above).
    // The command is dropped at 64 beats; holding it for the whole line would
    // start a second burst when the SDRAM engine returns to idle.
    // phase steers the same way the data RAM expects: bit 0 picks the halfword
    // inside the word addressed by phase[6:1]. ddr_dout is one beat behind the
    // RAM, because the RAM read is registered.
    always_ff @(posedge ddr_clk) begin
        clear_sync <= {clear_sync[0], clear_beats};
        ddr_dout <= phase[0] ? ram_qa[15:0] : ram_qa[31:16];
        if (clear_sync[1]) begin
            phase <= 7'd0;
            beat <= 8'd0;
            beat_half_ddr <= 1'b0;
            beat_done_ddr <= 1'b0;
        end else if (cache_write_data || cache_read_data) begin
            phase <= phase + 7'd1;
            if (beat != 8'd128)
                beat <= beat + 8'd1;
            if (beat >= 8'd63)
                beat_half_ddr <= 1'b1;
            if (beat == 8'd127)
                beat_done_ddr <= 1'b1;
        end
    end

    wire [SET_BITS+7:0] cpu_ram_addr = {ram_way, set_idx, look_addr[7:2]};
    wire [SET_BITS+7:0] ddr_ram_addr = {fill_way, burst_set, phase[6:1]};

    bram32bit #(
        .addr_width(SET_BITS + 8)
    ) data_ram (
        .clk_a(ddr_clk),
        .clken_a(cache_write_data | cache_read_data),
        .addr_a(ddr_ram_addr),
        .we_a({{2{phase[0]}}, {2{~phase[0]}}} & {4{cache_write_data}}),
        .data_in_a({ddr_din, ddr_din}),
        .data_out_a(ram_qa),
        .clk_b(clk),
        .clken_b(ram_en),
        .addr_b(cpu_ram_addr),
        .we_b(ram_we),
        .data_in_b(ram_din),
        .data_out_b(dout)
    );

endmodule
