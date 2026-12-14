#include <io.h>

#define MSTATUS_MIE (1u << 3)
#define MIE_MTIE    (1u << 7)
#define MCAUSE_MTI  0x80000007u

extern void trap_entry(void);

volatile unsigned int ticks;
static unsigned int interval;

static unsigned int csr_time(void)
{
    unsigned int value;
    __asm__ volatile ("csrr %0, time" : "=r"(value));
    return value;
}

static unsigned int csr_timeh(void)
{
    unsigned int value;
    __asm__ volatile ("csrr %0, timeh" : "=r"(value));
    return value;
}

static unsigned int csr_mcause(void)
{
    unsigned int value;
    __asm__ volatile ("csrr %0, mcause" : "=r"(value));
    return value;
}

static void read_mtime(unsigned int *lo, unsigned int *hi)
{
    unsigned int hi1, hi2, low;

    do {
        hi1 = csr_timeh();
        low = csr_time();
        hi2 = csr_timeh();
    } while (hi1 != hi2);

    *lo = low;
    *hi = hi2;
}

static void arm_timer(void)
{
    unsigned int lo, hi, next_lo, next_hi;

    read_mtime(&lo, &hi);
    next_lo = lo + interval;
    next_hi = hi + (next_lo < lo);
    /* All-ones in the high half keeps MTIP clear across the two writes. */
    MEM_WRITE(MTIMECMPH, 0xffffffffu);
    MEM_WRITE(MTIMECMP, next_lo);
    MEM_WRITE(MTIMECMPH, next_hi);
}

void trap_handler(void)
{
    if (csr_mcause() == MCAUSE_MTI) {
        ticks++;
        arm_timer();
    }
}

void main(void)
{
    char buf[16];
    unsigned int seen;

    interval = (MEM_READ(CONFIG4) & 0x80000000u) ? 500u : 2500000u;
    ticks = 0;

    __asm__ volatile ("csrw mtvec, %0" :: "r"((unsigned int)trap_entry));
    arm_timer();
    __asm__ volatile ("csrs mie, %0" :: "r"(MIE_MTIE));
    __asm__ volatile ("csrs mstatus, %0" :: "r"(MSTATUS_MIE));

    while (ticks < 3)
        ;

    __asm__ volatile ("csrc mstatus, %0" :: "r"(MSTATUS_MIE));
    seen = ticks;
    print("timer irq ");
    print(uitoa(seen, buf, 10));
    print("\r\n");
}
