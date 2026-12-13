// Randomized test of sdram_controller against the checking SDRAM model.
//
// It plays the part of the SoC: a "video" client that asks for 16 word reads
// and a "cache" client that asks for 128 word reads and writes, with the same
// handshake rules as soc_top (a command is a level that is held until the
// ack rises; the cache drops it halfway through the burst; video wins when
// both want the bus). Every returned word is compared with a reference
// memory, written data is checked at the end, and the SDRAM model reports any
// protocol or timing violation.
//
// Build and run with: make test_sdram

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>

#include "Vsdram_controller.h"
#include "verilated.h"

#include "sdram_model.h"

static const size_t MEM_WORDS = (size_t)4 * 8192 * 512;

static uint64_t rng_state = 0x1234567887654321ull;
static uint32_t rnd() {
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 7;
    rng_state ^= rng_state << 17;
    return (uint32_t)(rng_state >> 16);
}
static bool chance(int percent) { return (int)(rnd() % 100) < percent; }

static size_t word_index(uint32_t addr23) {
    // {bank[1:0], row[12:0], col[8:1]}; a column unit is two words.
    uint32_t bank = addr23 >> 21, row = (addr23 >> 8) & 0x1FFF, col = addr23 & 0xFF;
    return ((size_t)bank * 8192 + row) * 512 + col * 2;
}

static int errors = 0;
#define FAIL(...)                                                              \
    do {                                                                       \
        if (errors < 20) {                                                     \
            printf("ERROR @%llu: ", (unsigned long long)cycle);                \
            printf(__VA_ARGS__);                                               \
            printf("\n");                                                      \
        }                                                                      \
        errors++;                                                              \
    } while (0)

enum Mode { VIDEO_ONLY, CACHE_ONLY, MIXED };

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    long total_cycles = 400000;
    for (int i = 1; i < argc; i++)
        if (!strcmp(argv[i], "--cycles") && i + 1 < argc)
            total_cycles = atol(argv[++i]);

    Vsdram_controller *top = new Vsdram_controller;

    std::vector<uint16_t> mem(MEM_WORDS), ref(MEM_WORDS);
    for (size_t i = 0; i < MEM_WORDS; i++)
        ref[i] = mem[i] = (uint16_t)((i * 2654435761u) >> 13);
    SdramModel model(mem.data());

    // A small set of rows per bank, so that there are hits and conflicts.
    const uint32_t rows[4][3] = {{5, 6, 700}, {5, 9, 8000}, {0, 1, 2}, {123, 124, 4000}};

    uint64_t cycle = 0;
    top->clk = 0;
    top->cmd = 0;
    top->addr = 0;
    top->din = 0;
    top->eval();

    // Video client.
    int vid_budget = 0;       // bursts it still wants
    bool vid_cmd = false;
    uint32_t vaddr = 0;       // 16 word units, 8 column units apiece
    int vaddr_update = 0;     // cycles until the address may change
    // Cache client.
    bool cache_active = false;  // command asserted
    int cache_cmd = 0;
    uint32_t caddr = 0;
    int cache_drop = -1;        // cycles until it drops the command
    bool cache_accepted = false;

    struct Write {
        uint32_t addr;
        std::vector<uint16_t> data;
        int done;
    };
    std::deque<uint16_t> expect_rd;
    std::deque<Write> writes;
    int hist[3] = {-1, -1, -1};     // strobe word index, newest first
    uint16_t hist_word[3] = {0, 0, 0};

    uint8_t prev_ack = 0;
    long accepted_vid = 0, accepted_rd = 0, accepted_wr = 0;
    long words_rd = 0, words_wr = 0;
    long phase_cycles[3] = {0, 0, 0}, phase_words[3] = {0, 0, 0};

    const long phase_len = total_cycles / 3;
    bool draining = false;
    long drain_left = 3000;

    for (long n = 0; n < total_cycles + 3000; n++) {
        Mode mode = n < phase_len ? VIDEO_ONLY : (n < 2 * phase_len ? CACHE_ONLY : MIXED);
        if (n >= total_cycles) draining = true;
        if (mode == CACHE_ONLY && vid_cmd) vid_cmd = false, vid_budget = 0;

        // ---- the clients decide what to drive for the coming edge ----
        if (!draining) {
            if (mode != CACHE_ONLY && vid_budget == 0 && !vid_cmd) {
                if (mode == VIDEO_ONLY ? true : chance(2)) {
                    vid_budget = mode == VIDEO_ONLY ? 1000000 : 1 + rnd() % 10;
                }
            }
            if (vid_budget > 0 && !vid_cmd)
                vid_cmd = true;
            // The video FIFO may stop being hungry before the command is taken.
            if (vid_cmd && mode == MIXED && chance(1) && vaddr_update == 0)
                vid_cmd = false, vid_budget = 0;

            if (mode != VIDEO_ONLY && !cache_active && chance(mode == CACHE_ONLY ? 30 : 4)) {
                cache_active = true;
                cache_accepted = false;
                cache_cmd = chance(40) ? 1 : 3;
                uint32_t bank = rnd() % 4;
                uint32_t row = rows[bank][rnd() % 3];
                uint32_t blk = rnd() % 4;
                caddr = (bank << 21) | (row << 8) | (blk << 6);
            }
        }
        if (vaddr_update > 0) vaddr_update--;

        int cmd_now = 0;
        uint32_t addr_now = 0;
        if (vid_cmd) {
            cmd_now = 2;
            addr_now = vaddr;
        } else if (cache_active) {
            cmd_now = cache_cmd;
            addr_now = caddr;
        }

        // The word for a strobe cycle is needed three edges later.
        top->din = hist[2] >= 0 ? hist_word[2] : (uint16_t)rnd();
        top->cmd = cmd_now;
        top->addr = addr_now;

        // ---- rising edge ----
        top->clk = 1;
        top->eval();
        cycle++;

        uint8_t ack = top->ack;
        if (ack != 0 && prev_ack == 0) {
            // A command was accepted at this edge.
            if (ack != cmd_now) FAIL("ack %d but cmd %d was driven", ack, cmd_now);
            if (ack == 2) {
                // Video: the address moves on a few cycles later.
                size_t w = word_index(addr_now);
                for (int i = 0; i < 16; i++) expect_rd.push_back(ref[w + i]);
                accepted_vid++;
                if (vid_budget > 0) vid_budget--;
                if (vid_budget == 0) vid_cmd = false;
                vaddr_update = 3 + rnd() % 4;
                // Next burst: sequential, now and then a jump.
                uint32_t bank = vaddr >> 21, row = (vaddr >> 8) & 0x1FFF, col = vaddr & 0xFF;
                if (chance(5)) {
                    bank = rnd() % 4;
                    row = rows[bank][rnd() % 3];
                    col = (rnd() % 32) * 8;
                } else {
                    col += 8;
                    if (col >= 256) { col = 0; row = (row + 1) & 0x1FFF; }
                }
                vaddr = (bank << 21) | (row << 8) | col;
            } else {
                if (!cache_active || cache_accepted)
                    FAIL("unexpected cache accept (active %d accepted %d)", cache_active, cache_accepted);
                cache_accepted = true;
                cache_drop = 20 + rnd() % 80;
                size_t w = word_index(addr_now);
                if (ack == 3) {
                    for (int i = 0; i < 128; i++) expect_rd.push_back(ref[w + i]);
                    accepted_rd++;
                } else {
                    Write wr;
                    wr.addr = addr_now;
                    wr.done = 0;
                    for (int i = 0; i < 128; i++) wr.data.push_back((uint16_t)rnd());
                    for (int i = 0; i < 128; i++) ref[w + i] = wr.data[i];
                    writes.push_back(wr);
                    accepted_wr++;
                }
            }
        }
        prev_ack = ack;
        if (cache_active && cache_accepted && cache_drop >= 0 && --cache_drop < 0) {
            cache_active = false;
        }

        // Read data.
        if (top->rd_valid) {
            if (expect_rd.empty()) {
                FAIL("rd_valid with no read outstanding");
            } else {
                uint16_t e = expect_rd.front();
                expect_rd.pop_front();
                if (top->dout != e) FAIL("read data 0x%04x, expected 0x%04x", top->dout, e);
                words_rd++;
                phase_words[mode]++;
            }
        }

        // Write strobe: remember which word of which write it is for.
        hist[2] = hist[1]; hist_word[2] = hist_word[1];
        hist[1] = hist[0]; hist_word[1] = hist_word[0];
        if (top->wr_valid) {
            if (writes.empty()) {
                FAIL("wr_valid with no write outstanding");
                hist[0] = -1;
            } else {
                Write &w = writes.front();
                hist[0] = w.done;
                hist_word[0] = w.data[w.done];
                size_t base = word_index(w.addr);
                (void)base;
                if (++w.done == 128) writes.pop_front();
                words_wr++;
                phase_words[mode]++;
            }
        } else {
            hist[0] = -1;
        }
        phase_cycles[mode]++;

        // ---- falling edge: the chip samples the pins ----
        top->clk = 0;
        top->eval();
        SdramPins p;
        p.cs_n = top->sdr_cs_n;
        p.ras_n = top->sdr_ras_n;
        p.cas_n = top->sdr_cas_n;
        p.we_n = top->sdr_we_n;
        p.ba = top->sdr_ba;
        p.a = top->sdr_a;
        p.dqm = top->sdr_dqm;
        p.dq = top->sdr_dq;
        int dq = model.step(p);
        if (dq >= 0) top->sdr_dq = (uint16_t)dq;
        top->eval();

        if (draining && --drain_left <= 0) break;
    }

    if (!expect_rd.empty()) FAIL("%zu read words never arrived", expect_rd.size());
    if (!writes.empty()) FAIL("%zu writes never finished", writes.size());
    for (size_t i = 0; i < MEM_WORDS; i++) {
        if (mem[i] != ref[i]) {
            FAIL("memory word %zu is 0x%04x, expected 0x%04x", i, mem[i], ref[i]);
            break;
        }
    }

    model.report(stdout);
    printf("video bursts %ld, cache reads %ld, cache writes %ld\n", accepted_vid, accepted_rd, accepted_wr);
    const char *names[3] = {"video only", "cache only", "mixed"};
    for (int m = 0; m < 3; m++)
        printf("  %-10s: %ld words in %ld cycles = %.1f%% of the bus\n", names[m], phase_words[m],
               phase_cycles[m], 100.0 * phase_words[m] / (phase_cycles[m] ? phase_cycles[m] : 1));

    int rc = (errors || model.violations()) ? 1 : 0;
    printf(rc ? "FAIL\n" : "PASS\n");
    top->final();
    delete top;
    return rc;
}
