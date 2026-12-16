# Run the program on compute hart 1 only. Copy the fixture from DRAM to
# TCDM, matching the load and run addresses in check.ld.
.section .text.init,"ax"
.global _start
_start:
 csrr a0,mhartid
 li a1,1
 bne a0,a1,park
 li sp,0x120000
 la t0,trap
 csrw mtvec,t0
 li t0,0x80040000
 li t1,0x100000
 la t2,end_data
 bgeu t1,t2,ready
copy:
 lw t3,0(t0)
 sw t3,0(t1)
 addi t0,t0,4
 addi t1,t1,4
 bltu t1,t2,copy
ready:
 fence
 call main
 # FESVR tohost format: (exit_status << 1) | 1. Trap uses encoded 99.
 slli a0,a0,1
 ori a0,a0,1
done:
 fence
 la t0,tohost
 sw a0,0(t0)
park:
 wfi
 j park
trap:
 li a0,199
 j done
.section .tohost,"aw"
.balign 64
.global tohost
tohost: .dword 0
.balign 64
.global fromhost
fromhost: .dword 0
