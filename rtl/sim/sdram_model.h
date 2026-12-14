// sdram_model.h
// Copyright (c) 2026 Daniel Cliche
// SPDX-License-Identifier: MIT
//
// Behavioral 16-bit SDR SDRAM (4 banks, 8192 rows, 512 columns) with the
// protocol and timing checks a real chip would enforce. It is used by the
// SoC simulation and by the controller test bench.
//
// Call step() once per rising edge of the clock seen by the chip. The SoC
// drives the chip with the inverted controller clock, so that is the falling
// edge of clk_sdram: the pins have settled half a cycle after the controller
// launched them. step() returns the word the chip drives on DQ for this edge,
// or -1 when it drives nothing. The controller captures it on the next rising
// edge of its own clock.
//
// Read data appears CL edges after the READ command, one word per edge.
// Write data is sampled on the same edge as the WRITE command, then one word
// per edge. Violations are counted and the first few are printed.

#ifndef SDRAM_MODEL_H
#define SDRAM_MODEL_H

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <vector>

struct SdramPins {
    bool cs_n;
    bool ras_n;
    bool cas_n;
    bool we_n;
    uint8_t ba;   // 2 bits
    uint16_t a;   // 13 bits
    uint8_t dqm;  // 2 bits, a set bit masks that byte lane
    uint16_t dq;  // what the controller drives (meaningful during writes)
};

class SdramModel {
public:
    // Minimum timings of a 100 MHz part, in clock cycles. A controller that
    // meets these is safe on the common -6/-7/-75 devices.
    struct Timing {
        int rcd = 2;  // ACT to READ/WRITE
        int rp = 2;   // PRE to ACT
        int ras = 5;  // ACT to PRE
        int rc = 7;   // ACT to ACT, same bank
        int rfc = 7;  // AR to the next command
        int mrd = 2;  // MRS to the next command
        int wr = 2;   // last write data to PRE
        int rrd = 2;  // ACT to ACT, different banks
    };

    explicit SdramModel(uint16_t *mem, bool verbose = false) : mem_(mem), verbose_(verbose) {}

    Timing t;

    int step(const SdramPins &p)
    {
        const int64_t n = n_++;
        int out = -1;

        if (!p.cs_n) {
            const unsigned cmd = (p.ras_n ? 4u : 0u) | (p.cas_n ? 2u : 0u) | (p.we_n ? 1u : 0u);
            switch (cmd) {
            case 0b011: activate(n, p); break;
            case 0b101: column(n, p, false); break;
            case 0b100: column(n, p, true); break;
            case 0b010: precharge(n, p); break;
            case 0b001: refresh(n); break;
            case 0b000: mode_register(n, p); break;
            case 0b110: burst_stop(n); break;
            default: break; // NOP
            }
        }

        // Write data sampled on this edge.
        if (wr_.active && n >= wr_.first && n < wr_.stop) {
            const uint32_t i = (uint32_t)(n - wr_.first);
            const uint32_t addr = word_addr(wr_.bank, bank_[wr_.bank].row, beat_col(wr_.col, i));
            if (!bank_[wr_.bank].active)
                violation(n, "write data to a precharged bank");
            else if (addr < kWords) {
                const uint8_t mask = (~p.dqm) & 0x3;
                uint16_t v = mem_[addr];
                if (mask & 1) v = (v & 0xFF00) | (p.dq & 0x00FF);
                if (mask & 2) v = (v & 0x00FF) | (p.dq & 0xFF00);
                mem_[addr] = v;
                bank_[wr_.bank].t_wr = n;
                ++wr_words_;
            }
        }
        if (wr_.active && n >= wr_.stop)
            wr_.active = false;

        // Read data driven on this edge: the latest burst that covers it.
        int best = -1;
        for (size_t k = 0; k < rd_.size(); ++k) {
            const Rd &r = rd_[k];
            if (n >= r.first && n < r.stop && (best < 0 || r.first > rd_[best].first))
                best = (int)k;
        }
        if (best >= 0) {
            const Rd &r = rd_[best];
            const uint32_t i = (uint32_t)(n - r.first);
            const uint32_t addr = word_addr(r.bank, r.row, beat_col(r.col, i));
            out = addr < kWords ? mem_[addr] : 0;
            ++rd_words_;
        }
        for (size_t k = 0; k < rd_.size();) {
            if (rd_[k].stop <= n) rd_.erase(rd_.begin() + k); else ++k;
        }
        return out;
    }

    uint64_t violations() const { return violations_; }

    void report(FILE *f) const
    {
        std::fprintf(f,
            "SDRAM model: %lld edges, ACT %llu, RD cmds %llu (%llu words), WR cmds %llu (%llu words), "
            "PRE %llu, AR %llu (max gap %lld edges), violations %llu\n",
            (long long)n_, (unsigned long long)acts_, (unsigned long long)rds_,
            (unsigned long long)rd_words_, (unsigned long long)wrs_, (unsigned long long)wr_words_,
            (unsigned long long)pres_, (unsigned long long)ars_, (long long)max_ar_gap_,
            (unsigned long long)violations_);
    }

private:
    static constexpr uint32_t kWords = 4u * 8192u * 512u;

    struct Bank {
        bool active = false;
        uint32_t row = 0;
        int64_t t_act = -1000000, t_pre = -1000000, t_wr = -1000000;
    };
    struct Rd {
        int64_t first, stop;
        uint32_t bank, row, col;
    };
    struct Wr {
        bool active = false;
        int64_t first = 0, stop = 0;
        uint32_t bank = 0, col = 0;
    };

    uint16_t *mem_;
    bool verbose_;
    int64_t n_ = 0;
    Bank bank_[4];
    std::vector<Rd> rd_;
    Wr wr_;

    bool mrs_done_ = false;
    int cl_ = 3;
    uint32_t bl_ = 1;
    int64_t t_mrs_ = -1000000, t_ar_ = -1000000, t_act_any_ = -1000000;
    int64_t last_ar_ = -1;
    int64_t max_ar_gap_ = 0;

    uint64_t violations_ = 0;
    uint64_t acts_ = 0, rds_ = 0, wrs_ = 0, pres_ = 0, ars_ = 0, rd_words_ = 0, wr_words_ = 0;

    static uint32_t word_addr(uint32_t bank, uint32_t row, uint32_t col)
    {
        return (bank * 8192u + row) * 512u + col;
    }

    // Sequential burst: wraps inside the burst length. Full page wraps at 512.
    uint32_t beat_col(uint32_t col, uint32_t i) const
    {
        if (bl_ >= 512u) return (col + i) & 511u;
        return (col & ~(bl_ - 1u)) | ((col + i) & (bl_ - 1u));
    }

    void violation(int64_t n, const char *msg)
    {
        ++violations_;
        if (violations_ <= 20)
            std::fprintf(stderr, "SDRAM VIOLATION at edge %lld: %s\n", (long long)n, msg);
    }

    void check_mrd(int64_t n)
    {
        if (n - t_mrs_ < t.mrd) violation(n, "command within tMRD of the mode register set");
    }

    void activate(int64_t n, const SdramPins &p)
    {
        ++acts_;
        Bank &b = bank_[p.ba];
        check_mrd(n);
        if (!mrs_done_) violation(n, "ACT before the mode register was set");
        if (b.active) violation(n, "ACT to a bank that is already active");
        if (n - b.t_pre < t.rp) violation(n, "ACT before tRP");
        if (n - b.t_act < t.rc) violation(n, "ACT before tRC");
        if (n - t_ar_ < t.rfc) violation(n, "ACT before tRFC");
        if (n - t_act_any_ < t.rrd) violation(n, "ACT before tRRD");
        b.active = true;
        b.row = p.a & 0x1FFF;
        b.t_act = n;
        t_act_any_ = n;
    }

    void column(int64_t n, const SdramPins &p, bool write)
    {
        Bank &b = bank_[p.ba];
        check_mrd(n);
        if (!mrs_done_) violation(n, "column command before the mode register was set");
        if (!b.active) {
            violation(n, write ? "WRITE to a precharged bank" : "READ from a precharged bank");
            return;
        }
        if (n - b.t_act < t.rcd) violation(n, write ? "WRITE before tRCD" : "READ before tRCD");
        if (p.a & 0x400) violation(n, "auto precharge is not supported by this model");
        const uint32_t col = p.a & 0x1FF;
        if (write) {
            ++wrs_;
            // A write cannot start while read data is still being driven.
            for (const Rd &r : rd_)
                if (r.stop > n) violation(n, "WRITE while the chip is still driving read data");
            wr_.active = true;
            wr_.first = n;
            wr_.stop = n + (bl_ >= 512u ? 1000000 : bl_);
            wr_.bank = p.ba;
            wr_.col = col;
        } else {
            ++rds_;
            // A READ ends any write burst.
            if (wr_.active && wr_.stop > n) wr_.stop = n;
            Rd r;
            r.first = n + cl_;
            r.stop = r.first + (bl_ >= 512u ? 1000000 : bl_);
            r.bank = p.ba;
            r.row = b.row;
            r.col = col;
            rd_.push_back(r);
        }
    }

    void precharge(int64_t n, const SdramPins &p)
    {
        ++pres_;
        check_mrd(n);
        const bool all = (p.a & 0x400) != 0;
        for (int i = 0; i < 4; ++i) {
            if (!all && i != p.ba) continue;
            Bank &b = bank_[i];
            if (b.active) {
                if (n - b.t_act < t.ras) violation(n, "PRE before tRAS");
                if (n - b.t_wr < t.wr) violation(n, "PRE before write recovery (tWR)");
                for (const Rd &r : rd_)
                    if ((uint32_t)i == r.bank && r.stop - 1 > n + cl_ - 1)
                        violation(n, "PRE truncates read data that was still due");
                if (wr_.active && wr_.bank == (uint32_t)i && wr_.stop > n) {
                    violation(n, "PRE during a write burst");
                    wr_.stop = n;
                }
            }
            b.active = false;
            b.t_pre = n;
        }
    }

    void refresh(int64_t n)
    {
        ++ars_;
        check_mrd(n);
        for (int i = 0; i < 4; ++i) {
            if (bank_[i].active) violation(n, "AUTO REFRESH with a bank active");
            if (n - bank_[i].t_pre < t.rp) violation(n, "AUTO REFRESH before tRP");
        }
        if (n - t_ar_ < t.rfc) violation(n, "AUTO REFRESH before tRFC");
        if (last_ar_ >= 0 && n - last_ar_ > max_ar_gap_) max_ar_gap_ = n - last_ar_;
        last_ar_ = n;
        t_ar_ = n;
    }

    void mode_register(int64_t n, const SdramPins &p)
    {
        for (int i = 0; i < 4; ++i) {
            if (bank_[i].active) violation(n, "MODE REGISTER SET with a bank active");
            if (n - bank_[i].t_pre < t.rp) violation(n, "MODE REGISTER SET before tRP");
        }
        if (n - t_ar_ < t.rfc) violation(n, "MODE REGISTER SET before tRFC");
        cl_ = (p.a >> 4) & 7;
        const unsigned bl_code = p.a & 7;
        bl_ = bl_code == 7 ? 512u : (1u << bl_code);
        if (cl_ < 2 || cl_ > 3) violation(n, "unsupported CAS latency");
        if (bl_code > 3 && bl_code != 7) violation(n, "unsupported burst length");
        if (p.a & 0x200) violation(n, "single location write mode is not supported");
        mrs_done_ = true;
        t_mrs_ = n;
        if (verbose_) std::fprintf(stderr, "SDRAM MRS: CL=%d BL=%u\n", cl_, bl_);
    }

    void burst_stop(int64_t n)
    {
        if (wr_.active && wr_.stop > n) wr_.stop = n;
        for (Rd &r : rd_)
            if (r.stop > n + cl_) r.stop = std::max<int64_t>(r.first, n + cl_);
    }
};

#endif // SDRAM_MODEL_H
