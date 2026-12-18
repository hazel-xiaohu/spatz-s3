// Exercise the public vector and array APIs independently of KLU fixtures.
#include "gmacs_v1.h"

#define JOIN_(x,y) x##y
#define JOIN(x,y) JOIN_(x,y)
#define IDX JOIN(__riscv_vle32_v_u32, IGROUP)
#if BITS == 32
typedef float real;
#define VAL JOIN(__riscv_vle32_v_f32, GROUP)
#define VECTOR JOIN(__riscv_gmacs_vf_f32, GROUP)
#define UPDATE JOIN(__riscv_gmacs_update_f32, GROUP)
#else
typedef double real;
#define VAL JOIN(__riscv_vle64_v_f64, GROUP)
#define VECTOR JOIN(__riscv_gmacs_vf_f64, GROUP)
#define UPDATE JOIN(__riscv_gmacs_update_f64, GROUP)
#endif
enum { SLICE = 512/BITS, MAX = SLICE*LMUL, N = MAX+3 };
static uint32_t idx[N] = {1};
static real x[N] = {1}, coeff[N] = {1};

__attribute__((noinline)) static void apply(unsigned n) {
    // Keep source selection entirely up to the allocator. Load the full
    // group, but consume only n elements. Check zero and inactive tails.
    VECTOR(x, IDX(idx, MAX), VAL(coeff, MAX), 0.5, n);
    __asm__ volatile("fence rw,rw" ::: "memory");
}
int main(void) {
    for(unsigned k=0;k<N;k++) {
        // Prevent LLVM from synthesizing an unsupported vid.v while
        // initializing the scalar test fixture. No code in the timed path.
        __asm__ volatile ("" ::: "memory");
        idx[k]=N-1-k;
        x[k]=256;
        coeff[k]=2*(k+1);
    }
    const unsigned sizes[]={0,1,SLICE-1,SLICE,SLICE+1,MAX-1,MAX};
    for (unsigned j=0;j<sizeof(sizes)/sizeof(*sizes);j++) {
        unsigned n=sizes[j];
        if (n>MAX) continue;
        apply(n);
        for (unsigned k=0;k<N;k++)
            if (x[N-1-k]!=(real)(k<n?255-k:256)) return 10+j;
        UPDATE(x,idx,coeff,-0.5,n);
        __asm__ volatile("fence rw,rw" ::: "memory");
    }
    UPDATE(x,idx,coeff,0.5,N);
    __asm__ volatile("fence rw,rw" ::: "memory");
    for(unsigned k=0;k<N;k++) if(x[N-1-k]!=(real)(255-k)) return 30;
    return 0;
}
