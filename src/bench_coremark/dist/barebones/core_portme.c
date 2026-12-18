/*
Copyright 2018 Embedded Microprocessor Benchmark Consortium (EEMBC)

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.

Original Author: Shay Gal-on
*/
#include "coremark.h"
#include "core_portme.h"

#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
/* Porting : Timing functions
        How to capture time and convert to seconds must be ported to whatever is
   supported by the platform. e.g. Read value from on board RTC, read value from
   cpu clock cycles performance counter etc. Sample implementation for standard
   time.h and windows.h definitions included.
*/

#define read_csr(csrname) ({ \
  uint32_t __csr_tmp_u32; \
  __asm__ volatile ("csrr %0, " #csrname : "=r" (__csr_tmp_u32)); \
  __csr_tmp_u32; \
})

#include "io.h"

/* Optional hardware profile counters exposed as read-only CSRs:
 *   mcycle, minstret, mhpmcounter3..9 (see rv32_csrs.sv).
 * Snapshot them around the timed region and print the deltas from
 * report_perf(). */
typedef struct {
    unsigned int cycle;
    unsigned int instret;
    unsigned int load_use;
    unsigned int data_wait;
    unsigned int instr_wait;
    unsigned int branch_mispredict;
    unsigned int alu_busy;
    unsigned int jalr_hold;
    unsigned int decode_hazard;
} perf_counters_t;

static perf_counters_t perf_start_val, perf_stop_val;

static void
sample_perf(perf_counters_t *p)
{
    p->cycle             = read_csr(mcycle);
    p->instret           = read_csr(minstret);
    p->load_use          = read_csr(mhpmcounter3);
    p->data_wait         = read_csr(mhpmcounter4);
    p->instr_wait        = read_csr(mhpmcounter5);
    p->branch_mispredict = read_csr(mhpmcounter6);
    p->alu_busy          = read_csr(mhpmcounter7);
    p->jalr_hold         = read_csr(mhpmcounter8);
    p->decode_hazard     = read_csr(mhpmcounter9);
}

CORETIMETYPE
barebones_clock()
{
    return MEM_READ(TIMER);
// #error \
//     "You must implement a method to measure time in barebones_clock()! This function should return current time.\n"
}
/* Define : TIMER_RES_DIVIDER
        Divider to trade off timer resolution and total time that can be
   measured.

        Use lower values to increase resolution, but make sure that overflow
   does not occur. If there are issues with the return value overflowing,
   increase this value.
        */
#define GETMYTIME(_t)              (*_t = barebones_clock())
#define MYTIMEDIFF(fin, ini)       ((fin) - (ini))
#define TIMER_RES_DIVIDER          1
#define SAMPLE_TIME_IMPLEMENTATION 1
// #define EE_TICKS_PER_SEC           (CLOCKS_PER_SEC / TIMER_RES_DIVIDER)
#define EE_TICKS_PER_SEC           (1000)

/** Define Host specific (POSIX), or target specific global time variables. */
static CORETIMETYPE start_time_val, stop_time_val;

/* Function : start_time
        This function will be called right before starting the timed portion of
   the benchmark.

        Implementation may be capturing a system timer (as implemented in the
   example code) or zeroing some system parameters - e.g. setting the cpu clocks
   cycles to 0.
*/
void
start_time(void)
{
    sample_perf(&perf_start_val);
    GETMYTIME(&start_time_val);
}
/* Function : stop_time
        This function will be called right after ending the timed portion of the
   benchmark.

        Implementation may be capturing a system timer (as implemented in the
   example code) or other system parameters - e.g. reading the current value of
   cpu cycles counter.
*/
void
stop_time(void)
{
    sample_perf(&perf_stop_val);
    GETMYTIME(&stop_time_val);
}

/* Print the cycle/stall deltas captured around the last start_time/stop_time
 * pair. The hardware counters are 32-bit and wrap; keep a measured run under
 * 2^32 cycles. */
void
report_perf(void)
{
    unsigned int cycles   = perf_stop_val.cycle - perf_start_val.cycle;
    unsigned int instret  = perf_stop_val.instret - perf_start_val.instret;

    ee_printf("Perf cycles      : %u\n", cycles);
    ee_printf("Perf instructions: %u\n", instret);
    if (instret && cycles < 4000000u)
    {
        unsigned int cpi_milli = (cycles * 1000u) / instret;
        ee_printf("Perf CPI         : %u.%03u\n", cpi_milli / 1000u,
                  cpi_milli % 1000u);
    }
    ee_printf("Perf load_use    : %u\n",
              perf_stop_val.load_use - perf_start_val.load_use);
    ee_printf("Perf data_wait   : %u\n",
              perf_stop_val.data_wait - perf_start_val.data_wait);
    ee_printf("Perf instr_wait  : %u\n",
              perf_stop_val.instr_wait - perf_start_val.instr_wait);
    ee_printf("Perf branch_miss : %u\n",
              perf_stop_val.branch_mispredict - perf_start_val.branch_mispredict);
    ee_printf("Perf alu_busy    : %u\n",
              perf_stop_val.alu_busy - perf_start_val.alu_busy);
    ee_printf("Perf jalr_hold   : %u\n",
              perf_stop_val.jalr_hold - perf_start_val.jalr_hold);
    ee_printf("Perf decode_haz  : %u\n",
              perf_stop_val.decode_hazard - perf_start_val.decode_hazard);
}
/* Function : get_time
        Return an abstract "ticks" number that signifies time on the system.

        Actual value returned may be cpu cycles, milliseconds or any other
   value, as long as it can be converted to seconds by <time_in_secs>. This
   methodology is taken to accommodate any hardware or simulated platform. The
   sample implementation returns millisecs by default, and the resolution is
   controlled by <TIMER_RES_DIVIDER>
*/
CORE_TICKS
get_time(void)
{
    CORE_TICKS elapsed
        = (CORE_TICKS)(MYTIMEDIFF(stop_time_val, start_time_val));
    return elapsed;
}
/* Function : time_in_secs
        Convert the value returned by get_time to seconds.

        The <secs_ret> type is used to accommodate systems with no support for
   floating point. Default implementation implemented by the EE_TICKS_PER_SEC
   macro above.
*/
secs_ret
time_in_secs(CORE_TICKS ticks)
{
    secs_ret retval = ((secs_ret)ticks) / (secs_ret)EE_TICKS_PER_SEC;
    return retval;
}

ee_u32 default_num_contexts = 1;

/* Function : portable_init
        Target specific initialization code
        Test for some common mistakes.
*/
void
portable_init(core_portable *p, int *argc, char *argv[])
{
    (void)argc; // prevent unused warning
    (void)argv; // prevent unused warning

    if (sizeof(ee_ptr_int) != sizeof(ee_u8 *))
    {
        ee_printf(
            "ERROR! Please define ee_ptr_int to a type that holds a "
            "pointer!\n");
    }
    if (sizeof(ee_u32) != 4)
    {
        ee_printf("ERROR! Please define ee_u32 to a 32b unsigned type!\n");
    }
    p->portable_id = 1;
}
/* Function : portable_fini
        Target specific final code
*/
void
portable_fini(core_portable *p)
{
    p->portable_id = 0;
}
