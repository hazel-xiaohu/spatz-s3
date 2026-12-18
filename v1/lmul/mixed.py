"""Test V1 -> FP32 Range -> V1 with live vector groups, including v31."""
import subprocess as sp
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import mkdtemp

v1 = Path(__file__).resolve().parents[1]
pair = Path(sys.argv[1]).resolve(strict=True)
out = Path(mkdtemp(prefix="mixed-lmul.", dir=v1.parent / "build"))
print(out, flush=True)


def run(job):
    b, m = job
    n = 512 * m // b
    d = out / f"e{b}m{m}"
    (d / "logs").mkdir(parents=True)
    # Lx starts at v24. Full e32,m8 also exercises the final word of v31.
    # FP64 Li uses half as many registers as Lx. The Range between the
    # two instructions spans three batches and must not disturb vl/vtype.
    real, load = ("float", "flw") if b == 32 else ("double", "fld")
    value = "0x41600000" if b == 32 else "0x402c0000"
    high = 0 if b == 32 else 4
    indices = ",".join(str(i) for i in reversed(range(n)))
    seq = ",".join(str(i) for i in range(35))
    (d / "mixed.S").write_text(f"""
.include "gmacs_v1.inc"
.text
.global main
main:
    la a0,x
    la a1,idx
    la a2,coeff
    {load} fa0,0(a2)
    li t0,0x3f800000
    fmv.w.x fa1,t0
    li t0,{n}
    vsetvli t1,t0,e{b},m{m},ta,ma
    bne t0,t1,bad
    vle32.v v16,(a1)
    vle{b}.v v24,(a2)
    gmacs_v1 10,16,24,10
    # X2, Li2 and Lx2 are placed at byte offsets 0x800/900/a00.
    li a3,0x02800240
    li a4,0x02000023
    .insn r4 0x7b,4,3,x0,a3,a4,fa1
    gmacs_v1 10,16,24,10
    fence rw,rw
    li t0,{n}
    li t1,{value}
1:
    lw t2,{high}(a0)
    bne t1,t2,bad
    .if {high}
    lw t2,0(a0)
    bnez t2,bad
    .endif
    addi a0,a0,{b//8}
    addi t0,t0,-1
    bnez t0,1b
    la a0,x2
    li t0,35
    li t1,0x41500000
2:
    lw t2,0(a0)
    bne t1,t2,bad
    addi a0,a0,4
    addi t0,t0,-1
    bnez t0,2b
    li a0,0
    ret
bad:
    li a0,41
    ret
.section .rodata,"a"
.balign 64
x:
    .rept {n}
    .{real} 16.0
    .endr
idx: .word {indices}
coeff:
    .rept {n}
    .{real} 1.0
    .endr
.org 0x800
x2: .fill 35,4,0x41800000
.org 0x900
.word {seq}
.org 0xa00
.fill 35,4,0x40400000
""")
    for src in (v1 / "start.S", d / "mixed.S"):
        sp.run(["clang", "--target=riscv32-unknown-elf", "-march=rv32imafdv",
                "-mabi=ilp32d", "-mcmodel=medany", "-mno-relax", "-I", v1,
                "-c", src], cwd=d, check=True)
    sp.run(["riscv64-unknown-elf-ld", "-melf32lriscv", "--no-relax", "-T",
            v1 / "check.ld", "start.o", "mixed.o", "-o", "test.elf"], cwd=d, check=True)
    with (d / "sim.log").open("w") as f:
        sp.run([pair, "+permissive", "+max_tick=250000", "+permissive-off",
                d / "test.elf"], cwd=d, stdout=f, stderr=sp.STDOUT, check=True, timeout=600)
    assert "[SUCCESS]" in (d / "sim.log").read_text()
    ops = [int(r.split()[2], 16) for r in (d / "h1.ticks").read_text().splitlines()]
    assert [(w >> 25) & 3 for w in ops if (w & 127) == 123] == [2, 3, 2]
    assert sum(w & 0x707f == 0x7057 for w in ops) == 1
    print(d.name, "PASS", flush=True)


with ThreadPoolExecutor(4) as pool:
    list(pool.map(run, [(b,m) for b in (32,64) for m in (1,2,4,8)]))
