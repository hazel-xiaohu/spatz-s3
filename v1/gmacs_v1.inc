# SPDX-License-Identifier: Apache-2.0
# Operands are register NUMBERS in separate files: xBase, vLi, vLx, fAlpha.
# Example: gmacs_v1 17, 8, 9, 15   # a7, v8, v9, fa5 -> 0x7c88c4fb
# The raw Li values must not be pre-shifted. VL and SEW come from vsetvli.
.macro gmacs_v1 base, idx, coeff, alpha
  .if (\base < 0) || (\base > 31) || (\idx < 0) || (\idx > 31) || (\coeff < 0) || (\coeff > 31) || (\alpha < 0) || (\alpha > 31)
    .error "GMACS.V1 register number outside 0..31"
  .endif
  .word ((\alpha << 27) | (2 << 25) | (\idx << 20) | (\base << 15) | (4 << 12) | (\coeff << 7) | 0x7b)
.endm
