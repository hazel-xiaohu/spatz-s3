// KLU samples use the same descriptor layout as the Range benchmark.
#include "gmacs_v1.h"
#if BITS == 32
typedef float Real;
#else
typedef double Real;
#endif
struct call { Real *x; const uint32_t *li; const Real *lx; uint32_t n; Real a; };
int main(void) {
    const struct call *p=(const struct call *)0x100008;
    unsigned count=*(volatile unsigned *)0x100000;
    if(!count || count>64) return 1;
    __asm__ volatile(".globl start_window\nstart_window: nop" ::: "memory");
    for(unsigned k=0;k<count;k++,p++) UPDATE(p->x,p->li,p->lx,p->a,p->n);
    // Wait for all pending stores before closing the measurement window.
    __asm__ volatile("lw zero,0(%0)\n.globl stop_window\nstop_window: nop"::"r"(p-1):"memory");
    return 0;
}
