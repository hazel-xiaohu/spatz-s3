// SPDX-License-Identifier: Apache-2.0
// Test both the array kernel and direct vector API on the S3 compute hart.
// Compile twice, for 32- and 64-bit coefficients. No fixed register variables.
#include "gmacs_v1.h"

#if GM_BITS == 32
typedef float real;
typedef vuint32m1_t indices;
typedef vfloat32m1_t values;
#define LOAD_I __riscv_vle32_v_u32m1
#define LOAD_X __riscv_vle32_v_f32m1
#define STORE_X __riscv_vse32_v_f32m1
#define GMACS __riscv_gmacs_vf_f32m1
#define UPDATE __riscv_gmacs_update_f32m1
#define KERNEL gmacs_v1_f32
#elif GM_BITS == 64
typedef double real;
typedef vuint32mf2_t indices;
typedef vfloat64m1_t values;
#define LOAD_I __riscv_vle32_v_u32mf2
#define LOAD_X __riscv_vle64_v_f64m1
#define STORE_X __riscv_vse64_v_f64m1
#define GMACS __riscv_gmacs_vf_f64m1
#define UPDATE __riscv_gmacs_update_f64m1
#define KERNEL gmacs_v1_f64
#else
#error "Define GM_BITS=32 or 64"
#endif

enum { LANES = 512 / GM_BITS, N = 37, SIZE = 40 };
// Nonzero initializers keep the test data in the loadable TCDM image.
static uint32_t i0[SIZE] = {1}, i1[SIZE] = {2};
static real x[SIZE] = {1}, y[SIZE] = {2}, a[SIZE] = {3}, b[SIZE] = {4};
static real saved[SIZE] = {5};

// Two independently allocated bases, scalars and pairs of vector sources.
// Keep all four vectors live across the first call. Vary the requested VL
// independently of the load VL, then require full-length native RVV again.
__attribute__((noinline))
void paired(real *p, real *q, real alpha, real beta, size_t vl) {
    indices l0 = LOAD_I(i0, LANES);
    indices l1 = LOAD_I(i1, LANES);
    values c0 = LOAD_X(a, LANES);
    values c1 = LOAD_X(b, LANES);
    GMACS(p, l0, c0, alpha, vl);
    GMACS(q, l1, c1, beta, vl);
    STORE_X(saved, c0, LANES);
    __asm__ volatile ("fence rw,rw" ::: "memory");
}

// Use the new pointer form on the same columns with opposite signs.
// The two calls have different base and scalar operands. Their temporary
// vector registers may be reused once the preceding batch has issued.
__attribute__((noinline))
void undo_pair(real *p, real *q, real alpha, real beta, size_t count) {
    UPDATE(p, i0, a, alpha, count);
    UPDATE(q, i1, b, beta, count);
    __asm__ volatile ("fence rw,rw" ::: "memory");
}

// Prevent the backend from combining adjacent fixture stores into vector
// constants (including vid.v, which traps on this S3 configuration). This
// compiler barrier emits no instructions and is never used in the kernels.
#define SCALAR_STEP() __asm__ volatile ("" ::: "memory")

int main(void) {
    // Strip mining: reversed sparse stream, two/four full batches and a
    // five-element tail. Index 37..39 must not change. Exercise n=0 too.
    for (unsigned k = 0; k < SIZE; k++) {
        SCALAR_STEP();
        i0[k] = k < N ? N - 1 - k : k;
        x[k] = 8;
        a[k] = (k & 1) ? 2 : 4;
    }
    KERNEL(x, i0, a, 0, 1.5);
    KERNEL(x, i0, a, N, 1.5);
    for (unsigned k = 0; k < SIZE; k++)
        if (x[k] != (k >= N ? 8 : ((k & 1) ? 5 : 2))) return 11;

    // The batches have disjoint even/odd target patterns and two signs.
    for (unsigned k = 0; k < LANES; k++) {
        SCALAR_STEP();
        i0[k] = 2 * k;
        i1[k] = 2 * (LANES - 1 - k) + 1;
        b[k] = (k & 1) ? 6 : 8;
    }
    for (size_t vl = 0; vl <= LANES; vl++) {
        for (unsigned k = 0; k < 2 * LANES; k++) {
            SCALAR_STEP();
            x[k] = 8;
            y[k] = 16;
            saved[k] = 0;
        }
        paired(x, y, 1.5, -0.5, vl);
        for (unsigned k = 0; k < LANES; k++) {
            if (x[2*k] != (k >= vl ? 8 : ((k & 1) ? 5 : 2))) return 21;
            if (y[2*(LANES-1-k)+1] != (k >= vl ? 16 : ((k & 1) ? 19 : 20))) return 22;
            if (x[2*k+1] != 8 || y[2*k] != 16) return 23;
            if (saved[k] != a[k]) return 24;
        }
        undo_pair(x, y, -1.5, 0.5, vl);
        for (unsigned k = 0; k < 2 * LANES; k++)
            if (x[k] != 8 || y[k] != 16) return 25;
    }
    return 0;
}
