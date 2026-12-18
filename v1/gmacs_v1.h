// SPDX-License-Identifier: Apache-2.0
#ifndef SPATZ_GMACS_V1_H
#define SPATZ_GMACS_V1_H

#include <stddef.h>
#include <stdint.h>
#include <riscv_vector.h>

#if !defined(__riscv_vector) || __riscv_xlen != 32 || __riscv_flen < 64
#error "GmacS V1 requires Spatz S3 (RV32 with V, F and D)"
#endif

// A header-level intrinsic for our custom instruction, not an upstream RVV
// builtin. All four inputs are compiler operands. The R4 rd *field* encodes
// a read-only vector coefficient, so this asm has no register outputs.
// R4 fields: rd = Lx, rs1 = X, rs2 = Li, rs3 = alpha.
#if defined(__clang__)
// LLVM's integrated assembler accepts vector names in .insn r4 directly.
#define SPATZ_GM_R4 \
    ".insn r4 0x7b, 4, 2, %[lx], %[x], %[li], %[alpha]\n\t"
#else
// GNU as accepts xN/fN in those R4 fields, but rejects vN. Translate the
// spelling *after* register allocation, entirely at assembly time. xN here
// denotes only the five encoding bits: no GPR read, move or hard binding.
// Exactly one pair of .ifc branches must match, or fail the build.
#define SPATZ_GM_NUMS \
    "0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15," \
    "16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31"
#define SPATZ_GM_R4 \
    ".set .Lgm_count%=, 0\n\t" \
    ".irp gi," SPATZ_GM_NUMS "\n\t" \
    ".ifc %[li],v\\gi\n\t" \
    ".irp gc," SPATZ_GM_NUMS "\n\t" \
    ".ifc %[lx],v\\gc\n\t" \
    ".insn r4 0x7b, 4, 2, x\\gc, %[x], x\\gi, %[alpha]\n\t" \
    ".set .Lgm_count%=, .Lgm_count%= + 1\n\t" \
    ".endif\n\t.endr\n\t.endif\n\t.endr\n\t" \
    ".if .Lgm_count%= != 1\n\t.error \"invalid GmacS vector operand\"\n\t.endif\n\t"
#endif

// Compute X[Li[k]] = fma(-alpha, Lx[k], X[Li[k]]) with fixed RNE.
// The caller supplies active, unscaled u32 indices and coefficients for
// min(vl, VLMAX) elements. Targets must be distinct within this batch,
// naturally aligned and inside TCDM. No masking or cross-hart atomicity.
//
// Configure SEW/LMUL and the actual AVL in the same asm as the operation.
// Earlier RVV loads may have used a different vtype, or been optimized away.
// Guard zero explicitly: x0 in the AVL field has special vsetvli semantics.
// 'memory' covers indirect reads and writes. vl/vtype clobbers force the
// compiler to re-establish state before any following native RVV operation.
#define SPATZ_GM_BATCH(sew, group) do { \
    if (vl != 0) { \
        __asm__ volatile ("vsetvli zero, %[vl], " sew ", " group ", ta, ma\n\t" \
                          SPATZ_GM_R4 \
                          : \
                          : [x] "r"(x), [li] "vr"(li), [lx] "vr"(lx), \
                            [alpha] "f"(alpha), [vl] "r"(vl) \
                          : "memory", "vl", "vtype"); \
    } \
} while (0)

// Pointer form for consecutive Li/Lx streams, as used by KLU. The loop
// owns the loads, so one vsetvli is sufficient for both loads and the MAC.
// Keep all four instructions together: otherwise the compiler may select
// an equivalent VL ratio with the wrong SEW, or move an unrelated RVV op
// between the load and the custom opcode. No prior vtype is assumed.
//
// n is the remaining element count. While n > 0, V1's supported e32/e64,m1..m8
// configurations always produce 0 < vl <= n. Advance by the actual hardware
// VL, including the final partial batch. No per-batch zero guard is needed.
// The early-clobber VL result must not overlap ANY live input address.
// Both vector temporaries are allocated by the compiler, never hard-wired.
// For e64 the 32-bit index load uses EMUL=LMUL/2 with the same vl and vtype.
#define SPATZ_GM_STREAM(sew, group, load, idx_t, val_t) do { \
    while (__builtin_expect(n != 0, 1)) { \
        size_t vl; \
        idx_t index; \
        val_t coeff; \
        __asm__ volatile ("vsetvli %[vl], %[n], " sew ", " group ", ta, ma\n\t" \
                          "vle32.v %[li], (%[indices])\n\t" \
                          load " %[lx], (%[values])\n\t" \
                          SPATZ_GM_R4 \
                          : [vl] "=&r"(vl), [li] "=&vr"(index), [lx] "=&vr"(coeff) \
                          : [n] "r"(n), [indices] "r"(li), [values] "r"(lx), \
                            [x] "r"(x), [alpha] "f"(alpha) \
                          : "memory", "vl", "vtype"); \
        li += vl; \
        lx += vl; \
        n -= vl; \
    } \
} while (0)

// Vector and strip-mined forms share the R4 encoding. The typed
// operands (including the smaller u32 group for doubles) let GCC/Clang
// allocate aligned register groups without binding any particular vN.
// As for m1, callers guarantee distinct, valid X targets within each VL.
#define SPATZ_GM_API(bits, group, scalar, idx_t, val_t)                       \
static __inline__ __attribute__((__always_inline__)) void                     \
__riscv_gmacs_vf_f##bits##group(scalar *x, idx_t li, val_t lx,                \
                                scalar alpha, size_t vl) {                    \
    SPATZ_GM_BATCH("e" #bits, #group);                                        \
}                                                                             \
static __inline__ __attribute__((__always_inline__)) void                     \
__riscv_gmacs_update_f##bits##group(scalar *x, const uint32_t *li,             \
                                    const scalar *lx, scalar alpha, size_t n) {\
    SPATZ_GM_STREAM("e" #bits, #group, "vle" #bits ".v", idx_t, val_t);       \
}

SPATZ_GM_API(32, m1, float,  vuint32m1_t,  vfloat32m1_t)
SPATZ_GM_API(32, m2, float,  vuint32m2_t,  vfloat32m2_t)
SPATZ_GM_API(32, m4, float,  vuint32m4_t,  vfloat32m4_t)
SPATZ_GM_API(32, m8, float,  vuint32m8_t,  vfloat32m8_t)
SPATZ_GM_API(64, m1, double, vuint32mf2_t, vfloat64m1_t)
SPATZ_GM_API(64, m2, double, vuint32m1_t,  vfloat64m2_t)
SPATZ_GM_API(64, m4, double, vuint32m2_t,  vfloat64m4_t)
SPATZ_GM_API(64, m8, double, vuint32m4_t,  vfloat64m8_t)
#undef SPATZ_GM_API
#undef SPATZ_GM_STREAM
#undef SPATZ_GM_BATCH
#undef SPATZ_GM_R4
#undef SPATZ_GM_NUMS

// Optional strip-mined C kernels. Link kernel.c OR the original kernel.S.
#ifdef __cplusplus
extern "C" {
#endif
void gmacs_v1_f32(float *, const uint32_t *, const float *, uint32_t, float);
void gmacs_v1_f64(double *, const uint32_t *, const double *, uint32_t, double);
#ifdef __cplusplus
}
#endif
#endif
