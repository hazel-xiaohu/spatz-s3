"""Integration tests: native RVV before/after V1 and actual strip-mining assembly."""
from pathlib import Path
import subprocess as sp,sys,os,shutil
src=Path(__file__).resolve().parent
out=Path(sys.argv[1]).resolve()
def make(name,body):
    d=out/name
    d.mkdir(exist_ok=True,parents=True)
    os.environ['TMPDIR']=str(d)
    for f in ['start.S','check.ld','gmacs_v1.inc','kernel.S']:shutil.copyfile(src/f,d/f)
    (d/'test.S').write_text('.include "gmacs_v1.inc"\n.section .text,"ax"\n.global main\nmain:\n'+body)
    for f in ('start','test','kernel'):
        sp.run(['clang','--target=riscv32-unknown-elf','-march=rv32imafdv','-mabi=ilp32d','-mcmodel=medany','-mno-relax','-c',f+'.S','-o',f+'.o'],cwd=d,check=True)
    sp.run(['riscv64-unknown-elf-ld','-m','elf32lriscv','--no-relax','-T','check.ld','start.o','test.o','kernel.o','-o',out/(name+'.elf')],cwd=d,check=True)
# The native add and fused subtract must cancel for all 16 FP32 lengths.
# Use v12 for scaled native offsets and retain v8 raw across the transition.
make('mixed',"""
 la a7,x
 la a3,idx
 la a4,coef
 li t0,0x3f800000
 fmv.w.x fa5,t0
 li t2,1
 li t3,16
loop:
 vsetvli zero,t2,e32,m1,ta,ma
 vle32.v v8,(a3)
 vle32.v v9,(a4)
 vsll.vi v12,v8,2
 vluxei32.v v10,(a7),v12
 vfmacc.vf v10,fa5,v9
 vsuxei32.v v10,(a7),v12
 gmacs_v1 17,8,9,15
 vluxei32.v v11,(a7),v12
 li a5,0x118000
 vse32.v v11,(a5)
 fence
 li t0,0
 li t1,0x40000000
check:
 lw t4,0(a5)
 bne t1,t4,fail
 addi a5,a5,4
 addi t0,t0,1
 bltu t0,t2,check
 addi t2,t2,1
 bleu t2,t3,loop
 li a0,0
 ret
fail:
 li a0,94
 ret
.section .rodata,"a"
.balign 64
idx: .word 8,7,14,13,10,15,11,1,3,9,2,6,12,4,0,5
coef: .fill 16,4,0x3f800000
x: .fill 16,4,0x40000000
""")
for w in (32,64):
    size=w//8
    ty='float' if w==32 else 'double'
    # 37 elements: two or four full commands plus a five-element tail.
    make('kernel'+str(w),f"""
 mv s0,ra
 la a0,x
 la a1,idx
 la a2,coef
 li a3,37
 la t0,constant
 {'flw' if w==32 else 'fld'} fa0,0(t0)
 call gmacs_v1_f{w}
 la t0,x
 la t1,expected
 li t2,{size*40//4}
check:
 lw t3,0(t0)
 lw t4,0(t1)
 bne t3,t4,fail
 addi t0,t0,4
 addi t1,t1,4
 addi t2,t2,-1
 bnez t2,check
 li a0,0
 jr s0
fail:
 li a0,95
 jr s0
.section .rodata,"a"
.balign 64
idx: .word {','.join(str(36-i) for i in range(37))}
.balign 64
constant: .{ty} 1.5
.balign 64
coef: .{ty} {','.join(str(i+1)+'.0' for i in range(37))}
.balign 64
x: .{ty} {','.join(['8.0']*40)}
expected: .{ty} {','.join(str(8-1.5*(37-i)) if i<37 else '8.0' for i in range(40))}
""")
