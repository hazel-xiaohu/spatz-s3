# SPDX-License-Identifier: Apache-2.0
# RV32 ILP32D. Dispatch a KLU-style sparse column update. Standard FP ABI:
# a0=X, a1=uint32_t Li[], a2=Lx[], a3=count, fa0=alpha. No packing.
# Li is unscaled and distinct within each vector batch. All operands must
# reside in the S3 TCDM. v8, v9, t0, t1 and vl/vtype are caller-saved.
.include "gmacs_v1.inc"
.section .text,"ax"
.macro sparse_update name, sew, step
.global \name
.type \name,@function
\name:
  beqz a3, 2f
1:
  # Set VL using the coefficient width. For doubles the 32-bit indices
  # occupy EMUL=1/2. Use an explicit e32,mf2 load to match that layout.
  .if \sew == 64
    vsetvli t0,a3,e32,mf2,ta,ma
    vle32.v v8,(a1)
    vsetvli zero,t0,e64,m1,ta,ma
    vle64.v v9,(a2)
  .else
    vsetvli t0,a3,e32,m1,ta,ma
    vle32.v v8,(a1)
    vle32.v v9,(a2)
  .endif

  # Only the scalar Li/Lx stream pointers advance here. Per-element address
  # scaling and both intermediate X values remain in the fused hardware.
  gmacs_v1 10,8,9,10
  sub a3,a3,t0
  slli t1,t0,2
  add a1,a1,t1
  slli t1,t0,\step
  add a2,a2,t1
  bnez a3,1b
  fence rw,rw
2:
  ret
.size \name,.-\name
.endm
sparse_update gmacs_v1_f32,32,2
sparse_update gmacs_v1_f64,64,3
