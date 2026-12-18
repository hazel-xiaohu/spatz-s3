"""Build freestanding S3 cluster tests. The oracle uses host libm with one rounding."""
from pathlib import Path
import ctypes as ct, struct, random, sys, shutil, subprocess as sp, os
src=Path(__file__).resolve().parent
out=Path(sys.argv[1]).resolve()
out.mkdir(parents=True,exist_ok=True)
def build(name,body,payload=b''):
    d=out/name
    d.mkdir(exist_ok=True)
    os.environ['TMPDIR']=str(d)
    (d/'vectors.bin').write_bytes(payload)
    (d/'test.S').write_text('.include "gmacs_v1.inc"\n.section .text,"ax"\n.global main\nmain:\n'+body+'\n.section .rodata,"a"\n.balign 64\nvectors:\n.incbin "vectors.bin"\n')
    for f in ['start.S','check.ld','gmacs_v1.inc']:shutil.copyfile(src/f,d/f)
    for f in ['start','test']:
        sp.run(['clang','--target=riscv32-unknown-elf','-march=rv32imafdv','-mabi=ilp32d','-mcmodel=medany','-mno-relax','-c',f+'.S','-o',f+'.o'],cwd=d,check=True)
    sp.run(['riscv64-unknown-elf-ld','-m','elf32lriscv','--no-relax','-T','check.ld','start.o','test.o','-o',out/(name+'.elf')],cwd=d,check=True)
    with (d/'dump.txt').open('w') as f:sp.run(['llvm-objdump','-d','--mattr=+v',out/(name+'.elf')],stdout=f,check=True)

def positive(w,alternate):
    # All lengths, including zero. Reuse both source registers across two
    # immediately adjacent commands targeting the same backing array.
    n=512//w
    dtype=ct.c_float if w==32 else ct.c_double
    fma=getattr(ct.CDLL('libm.so.6'),'fmaf' if w==32 else 'fma')
    fma.argtypes=[dtype]*3
    fma.restype=dtype
    rng=random.Random(2718+w+alternate)
    def num():return dtype(rng.uniform(-2,2)).value
    def pack(xs):return struct.pack('<'+('f' if w==32 else 'd')*len(xs),*xs)
    # X has 128 elements. The second case targets a single bank for
    # eight rows and a second bank for the other eight FP32 rows.
    idx=([16*(i%8)+i//8 for i in range(n)] if alternate else rng.sample(range(128),n))
    xs=[num() for i in range(128)]
    vals=[num() for i in range(n)]
    alpha=num()
    data=struct.pack('<'+'I'*n,*idx).ljust(64,b'\0')+pack(vals)+pack([alpha]).ljust(64,b'\0')+pack(xs)
    for vl in range(n+1):
        for repeat in range(2):
            for i in range(vl):
                k=idx[i]
                xs[k]=fma(-alpha,vals[i],xs[k])
    data+=pack(xs)
    a,ix,b,f=(13,13,16,3) if alternate else (17,8,9,15)
    # Same RVV producer/consumer hazards as a KLU batch. A following
    # scalar load checks store visibility before any software fence.
    code=f"""
 la a1,vectors
 addi a2,a1,64
 addi x{a},a1,192
 li t1,0
 li t2,{n}
loop:
 vsetvli t0,t1,e32,m1,ta,ma
 bne t0,t1,fail
 beqz t1,empty
 vle32.v v{ix},(a1)
empty:
 vsetvli t0,t1,e{w},m1,ta,ma
 bne t0,t1,fail
 beqz t1,no_val
 vle{w}.v v{b},(a2)
no_val:
 {'flw' if w==32 else 'fld'} f{f},128(a1)
 gmacs_v1 {a},{ix},{b},{f}
 gmacs_v1 {a},{ix},{b},{f}
 lw t3,0(x{a})
 addi t1,t1,1
 bleu t1,t2,loop
 mv a4,x{a}
 addi a5,a4,{128*w//8}
 li a6,{128*w//32}
compare:
 lw a0,0(a4)
 lw t4,0(a5)
 bne a0,t4,fail
 addi a4,a4,4
 addi a5,a5,4
 addi a6,a6,-1
 bnez a6,compare
 li a0,0
 ret
fail:
 li a0,93
 ret
"""
    build('fp'+str(w)+('-banks' if alternate else ''),code,data)
for w in [32,64]:
    for alternate in [False,True]:positive(w,alternate)
# Isolate the two alignment checks. In e64,m8 Li needs four registers,
# whereas Lx needs eight. No test relies on uninitialized VRF data.
for name,mode,base,idx,coeff in [
    ('ew16','e16,m1',0,8,9),
    ('odd-coeff','e32,m2',0,8,9),
    ('fractional','e32,mf2',0,8,9),
    ('unaligned','e64,m1',4,8,9),
    ('idx32','e32,m8',0,12,16),
    ('idx64','e64,m8',0,10,16),
    ('coeff64','e64,m8',0,12,20),
]:
    build('illegal-'+name,f"""
 vsetivli t0,1,{mode},ta,ma
 li a7,{0x100000+base}
 gmacs_v1 17,{idx},{coeff},15
 li a0,99
 ret
""")
