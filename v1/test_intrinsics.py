"""Compile C clients, check allocated fields in executed words, run S3 RTL."""
from concurrent.futures import ThreadPoolExecutor
import csv
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile

src = Path(__file__).resolve().parent
build = src.parent / "build"
build.mkdir(exist_ok=True)
out = Path(tempfile.mkdtemp(prefix="intrinsics.", dir=build))
print("Working directory:", out, flush=True)
pair = Path(sys.argv[1]).resolve(strict=True)
tools = {"clang": ["clang", "--target=riscv32-unknown-elf"],
         "gcc": ["riscv64-unknown-elf-gcc"]}
common = ["-march=rv32imafdv", "-mabi=ilp32d", "-mcmodel=medany", "-mno-relax"]
flags = ["-std=c11", "-ffreestanding", "-Wall", "-Wextra", "-Werror"]
# Keep scalar checks independent of the code under test. Explicit RVV
# intrinsics in the test file and normal optimization of kernel.c remain.
scalar = {"clang": ["-fno-vectorize", "-fno-slp-vectorize"],
          "gcc": ["-fno-tree-vectorize"]}


def run(job):
    name, width, opt = job
    d = out / f"{name}-{width}-{opt}"
    (d / "logs").mkdir(parents=True)
    env = dict(os.environ, TMPDIR=str(d))
    cc = tools[name] + common

    def cmd(args, **kw):
        return sp.run(args, cwd=d, env=env, check=True, **kw)

    cmd(cc + ["-c", src / "start.S", "-o", "start.o"])
    cmd(cc + flags + ["-" + opt, "-c", src / "kernel.c", "-o", "kernel.o"])
    cmd(cc + flags + ["-" + opt] + scalar[name] + [f"-DGM_BITS={width}", "-c",
                                     src / "test_intrinsics.c", "-o", "test.o"])
    cmd(["riscv64-unknown-elf-ld", "-m", "elf32lriscv", "--no-relax", "-T",
         src / "check.ld", "start.o", "test.o", "kernel.o", "-o", "test.elf"])
    with (d / "disassembly.txt").open("w") as f:
        cmd(["llvm-objdump", "-d", "--mattr=+v", "test.elf"], stdout=f)
    with (d / "sim.log").open("w") as f:
        rc = sp.run([pair, "+permissive", "+max_tick=250000", "+permissive-off",
                     d / "test.elf"], cwd=d, env=env, stdout=f, stderr=sp.STDOUT,
                    timeout=240).returncode
    log = (d / "sim.log").read_text()
    if rc or "[SUCCESS]" not in log or "Illegal Instruction" in log:
        raise RuntimeError(f"{d}: {log[:500]}")

    # Inspect executed instruction words, not register names in assembly text.
    calls, executed, prefixes = [], [], []
    for line in (d / "h1.ticks").read_text().splitlines():
        _, pc, bits, *_ = line.split()
        w = int(bits, 16)
        if (w & 0x0600707f) == 0x0400407b:
            regs = tuple((w >> shift) & 31 for shift in (15, 20, 7, 27))
            calls.append((pc, bits, *regs))
            prefixes.append(executed[-3:])
        executed.append(w)
    lanes = 512 // width
    head = (37 + lanes - 1) // lanes
    if len(calls) != head + 4 * lanes:
        raise RuntimeError(f"{d}: unexpected dynamic count {len(calls)}")
    # Each paired call site must have a different live value for every input.
    for a, b in zip(calls[head::4], calls[head+1::4]):
        if any(x == y for x, y in zip(a[2:], b[2:])):
            raise RuntimeError(f"{d}: allocation stress inconclusive: {a} {b}")
    # Check compiled register fields against the two actual load destinations.
    # The three preceding instructions must be exactly vsetvli, vle32, vleX.
    for j, call in enumerate(calls):
        if j >= head and (j - head) % 4 < 2:
            continue  # generic vector-argument pair
        cfg, li, lx = prefixes[j]
        idx, coeff = call[3:5]
        if ((cfg & 0xfff0707f) != (0x0d007057 if width == 32 else 0x0d807057)
                or ((cfg >> 15) & 31) == 0 or idx == coeff
                or (li & 0xfff07fff) != (0x02006007 | (idx << 7))
                or (lx & 0xfff07fff) != ((0x02006007 if width == 32 else 0x02007007)
                                          | (coeff << 7))):
            raise RuntimeError(f"{d}: invalid fast-path operands: {call}, {prefixes[j]}")
    rows = [[name, width, opt, *key, calls.count(key)] for key in dict.fromkeys(calls)]
    print(d.name, "PASS", len(calls), "dynamic GmacS", flush=True)
    return rows


jobs = [(cc, bits, opt) for cc in tools for bits in (32, 64) for opt in ("O2", "O3")]
with ThreadPoolExecutor(max_workers=8) as pool:
    results = list(pool.map(run, jobs))
with (out / "registers.csv").open("w", newline="") as f:
    writer = csv.writer(f)
    writer.writerow(["compiler", "sew", "opt", "pc", "instruction", "xBase",
                     "vIndex", "vCoeff", "fAlpha", "executions"])
    for rows in results:
        writer.writerows(rows)
print("Verified", len(results), "ELFs. Register report:", out / "registers.csv")
