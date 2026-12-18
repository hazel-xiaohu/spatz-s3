// SPDX-License-Identifier: Apache-2.0
#include "gmacs_v1.h"

// Drop-in replacements for kernel.S. One configuration per batch covers
// both input loads and the fused operation. The compiler is free to choose every GmacS operand register.
// Override at compile time with -DGM_LMUL=2, 4 or 8. Keep m1 as ABI default.
#ifndef GM_LMUL
#define GM_LMUL 1
#endif
#if GM_LMUL != 1 && GM_LMUL != 2 && GM_LMUL != 4 && GM_LMUL != 8
#error "GM_LMUL must be 1, 2, 4 or 8"
#endif
#define GM_SELECT_(bits, lmul) __riscv_gmacs_update_f##bits##m##lmul
#define GM_SELECT(bits, lmul) GM_SELECT_(bits, lmul)

void gmacs_v1_f32(float *x, const uint32_t *li, const float *lx,
                  uint32_t n, float alpha) {
    GM_SELECT(32, GM_LMUL)(x, li, lx, alpha, n);
    __asm__ volatile ("fence rw,rw" ::: "memory");
}

void gmacs_v1_f64(double *x, const uint32_t *li, const double *lx,
                  uint32_t n, double alpha) {
    GM_SELECT(64, GM_LMUL)(x, li, lx, alpha, n);
    __asm__ volatile ("fence rw,rw" ::: "memory");
}
