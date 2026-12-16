// SPDX-License-Identifier: Apache-2.0
#include "gmacs_v1.h"

// Drop-in replacements for kernel.S. One configuration per batch covers
// both input loads and the fused operation. The compiler is free to choose every GmacS operand register.
void gmacs_v1_f32(float *x, const uint32_t *li, const float *lx,
                  uint32_t n, float alpha) {
    __riscv_gmacs_update_f32m1(x, li, lx, alpha, n);
    __asm__ volatile ("fence rw,rw" ::: "memory");
}

void gmacs_v1_f64(double *x, const uint32_t *li, const double *lx,
                  uint32_t n, double alpha) {
    __riscv_gmacs_update_f64m1(x, li, lx, alpha, n);
    __asm__ volatile ("fence rw,rw" ::: "memory");
}
