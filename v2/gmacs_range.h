// SPDX-License-Identifier: Apache-2.0
#ifndef SPATZ_GMACS_RANGE_H
#define SPATZ_GMACS_RANGE_H

#include <stdint.h>
#include <stddef.h>
#if !defined(__riscv_vector) || __riscv_xlen != 32 || __riscv_flen < 64
#error "GMACS.RANGE requires the RV32 Spatz S3 V2 cluster"
#endif

// All three addresses are four-byte offsets relative to the S3 TCDM.
// Only the register operands are encoded. Li/Lx remain in their original
// arrays and there is no memory descriptor, packing pass or persistent CSR.
#define GMACS_V2_BASE 0x00100000u
#define GMACS_V2_BYTES 0x00020000u
#define GMACS_V2_INLINE static __inline__ __attribute__((__always_inline__))

GMACS_V2_INLINE uint32_t gmacs_v2_offset(const void *p) {
    return ((uintptr_t)p - GMACS_V2_BASE) >> 2;
}

// The fixed R4 rd field selects precision, never writes an integer register.
// rs1, rs2 and fs3 are compiler-allocated. Hardware clips each batch, waits
// for every store ACK, then advances. No change to architectural vl/vtype.
#define GMACS_V2_ISSUE(width) do { \
    uint32_t in = gmacs_v2_offset(li) | (gmacs_v2_offset(lx) << 16); \
    uint32_t out = n | (gmacs_v2_offset(x) << 16); \
    __asm__ volatile (".insn r4 0x7b, 4, 3, " width ", %0, %1, %2" \
                      :: "r"(in), "r"(out), "f"(alpha) : "memory"); \
} while (0)

// Trusted hot path: inputs are already valid TCDM spans, count fits 16
// bits, and all referenced X rows are valid and distinct within one batch.
// The caller owns cross-hart synchronization and avoids X/input aliasing.
GMACS_V2_INLINE void gmacs_range_f32_unchecked(float *x, const uint32_t *li,
                                             const float *lx, float alpha, size_t n) {
    GMACS_V2_ISSUE("x0");
}
GMACS_V2_INLINE void gmacs_range_f64_unchecked(double *x, const uint32_t *li,
                                             const double *lx, double alpha, size_t n) {
    GMACS_V2_ISSUE("x1");
}

// Validate full-width pointers BEFORE narrowing. No scan of Li is required.
// X row bounds, index uniqueness within a batch and aliasing remain caller
// guarantees. For n=0 even one-past or null pointers are allowed.
GMACS_V2_INLINE int gmacs_v2_valid(const void *x, const uint32_t *li,
                                  const void *lx, size_t size, size_t n) {
    uintptr_t i = (uintptr_t)li - GMACS_V2_BASE;
    uintptr_t v = (uintptr_t)lx - GMACS_V2_BASE;
    uintptr_t b = (uintptr_t)x  - GMACS_V2_BASE;
    return i < GMACS_V2_BYTES && v < GMACS_V2_BYTES && b < GMACS_V2_BYTES &&
           !(i & 3u) && !((v | b) & (size - 1)) &&
           n <= (GMACS_V2_BYTES - i) / 4 && n <= (GMACS_V2_BYTES - v) / size;
}

// Argument order matches V1's pointer interface. One nonempty call issues
// one Range instruction for the entire interval, including any short tail.
GMACS_V2_INLINE int __riscv_gmacs_range_f32(float *x, const uint32_t *li,
                                           const float *lx, float alpha, size_t n) {
    if (!n) return 0;
    if (!gmacs_v2_valid(x, li, lx, sizeof(*lx), n)) return -1;
    gmacs_range_f32_unchecked(x, li, lx, alpha, n);
    return 0;
}
GMACS_V2_INLINE int __riscv_gmacs_range_f64(double *x, const uint32_t *li,
                                           const double *lx, double alpha, size_t n) {
    if (!n) return 0;
    if (!gmacs_v2_valid(x, li, lx, sizeof(*lx), n)) return -1;
    gmacs_range_f64_unchecked(x, li, lx, alpha, n);
    return 0;
}
#undef GMACS_V2_INLINE
#undef GMACS_V2_ISSUE
#endif
