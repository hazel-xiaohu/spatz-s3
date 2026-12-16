# SPDX-License-Identifier: Apache-2.0
# V1 reads four indices and coefficients from the VRF. Range reads DIFFERENT
# arrays, then V1 reuses the same live VRF values without a new vset or load.
.include "gmacs_v1.inc"
.text
.global main
main:
    la a0,x
    la a1,li_one
    la a2,lx_one
    li t0,0x3f800000
    fmv.w.x fa0,t0
    vsetivli zero,4,e32,m1,ta,ma
    vle32.v v8,(a1)
    vle32.v v9,(a2)
    gmacs_v1 10,8,9,10
    # TCDM offsets in units of 4 bytes. Li2=12, Lx2=16, X=0.
    li a3,0x0010000c
    li a4,4
    .insn r4 0x7b,4,3,x0,a3,a4,fa0
    gmacs_v1 10,8,9,10
    # Original four elements: 16-2*1. Second four: 16-1*3.
    vle32.v v12,(a0)
    la t0,saved
    vse32.v v12,(t0)
    fence rw,rw
    li t1,4
    li t2,0x41600000
    li t3,0x41500000
1:
    lw t4,0(t0)
    bne t4,t2,2f
    lw t4,16(a0)
    bne t4,t3,2f
    addi t0,t0,4
    addi a0,a0,4
    addi t1,t1,-1
    bnez t1,1b
    li a0,0
    ret
2:
    li a0,41
    ret
.section .rodata,"a"
.balign 64
x:       .fill 8,4,0x41800000
li_one:  .word 2,0,3,1
li_two:  .word 7,5,6,4
lx_two:  .fill 4,4,0x40400000
lx_one:  .fill 4,4,0x3f800000
saved:   .fill 4,4,0
