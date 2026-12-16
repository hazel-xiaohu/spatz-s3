"""Build RV32 Range tests, run the S3 cluster and audit the TCDM trace."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import csv
import ctypes as ct
import os
from pathlib import Path
import random
import re
import struct
import subprocess as sp
import sys
import tempfile

src = Path(__file__).resolve().parent
root = src.parent
v1 = root / 'v1'
pair = Path(sys.argv[1]).resolve(strict=True)
(root / 'build').mkdir(exist_ok=True)
work = Path(tempfile.mkdtemp(prefix='range-tests.', dir=root / 'build'))
print('Test directory:', work, flush=True)
ccs = {'clang': ['clang', '--target=riscv32-unknown-elf'],
       'gcc': ['riscv64-unknown-elf-gcc']}
MASK, MATCH = 0x06007f7f, 0x0600407b


def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)


def patterns():
    source = (root / 'hw/ip/snitch/src/riscv_instr.sv').read_text()
    pats = re.findall(r"(\w+)\s*=\s*32'b([01?]{32});", source)
    matches = []
    for name, pat in pats:
        word = int(pat.replace('?', '0'), 2)
        fixed = int(''.join('0' if c == '?' else '1' for c in pat), 2)
        if ((word ^ MATCH) & fixed & MASK) == 0:
            matches.append((name, word, fixed))
    require(matches == [('GMACS_RANGE', MATCH, MASK)], matches)


def fixture(d, bits, shift):
    width = bits // 8
    m = 512 // bits
    ty = ct.c_float if bits == 32 else ct.c_double
    fma = getattr(ct.CDLL('libm.so.6'), 'fmaf' if bits == 32 else 'fma')
    fma.argtypes, fma.restype = [ty] * 3, ty
    rng = random.Random(100 + bits + shift)
    def val():
        return ty(rng.uniform(-2, 2)).value

    def pack(vals):
        return struct.pack('<' + ('f' if bits == 32 else 'd') * len(vals), *vals)

    # The strided pattern creates bank contention, including repeated
    # addresses across successive batches of one instruction.
    rows = ([16*(i % 8) + i//8 for i in range(m)] if shift
            else rng.sample(range(128), m))
    # Rotate repeated rows across lanes on alternate batches. In the
    # aligned case also mix independent rows with true dependencies.
    li = [rows[(i + i//m) % m] for i in range(37)]
    if not shift:
        fresh = [r for r in range(128) if r not in rows]
        for i in range(m, 37, 2):
            li[i] = fresh[(i//2) % len(fresh)]
    lx = [val() for _ in li]
    x, alpha = [val() for _ in range(128)], val()
    i0, v0, x0 = 4 * (shift & 1), 256 + (4 if bits == 32 and shift & 2 else 0), 640
    payload = {i0: ('indices', struct.pack('<37I', *li)), v0: ('values', pack(lx)),
               592: ('scale', pack([alpha])), x0: ('target', pack(x))}
    batches = []
    counts = list(range(1, m + 2)) + [37, 37]
    for n in counts:
        for offset in range(0, n, m):
            vl = min(m, n-offset)
            inputs, updates = Counter(), Counter()
            for start, step in ((i0, 4), (v0, width)):
                # Exactly the intersecting 64-bit words, with short edge masks.
                first = start + step * offset
                end = first + step * vl
                for b, base in enumerate(range(first & ~7, end, 8)):
                    addr = max(base, first)
                    be = sum(1 << (a - base) for a in range(addr, min(end, base+8)))
                    inputs[b % 4, addr, 0, be] += 1
            for k in range(vl):
                t = offset + k
                r = li[t]
                x[r] = fma(-alpha, lx[t], x[r])
                addr = x0 + width * r
                be = 255 if bits == 64 else (240 if addr & 4 else 15)
                for we in (0, 1):
                    updates[k % 4, addr, we, be] += 1
            batches.append((inputs, updates, offset == 0))
    payload[1792] = ('golden', pack(x))
    data = bytearray(3072)
    for off, (_, content) in payload.items():
        data[off:off+len(content)] = content
    (d / 'data.bin').write_bytes(data)
    # A dedicated input section is linked first within .rodata via object order.
    labels = ''.join(f'.global {name}\n.set {name},fixture+{off}\n'
                     for off, (name, _) in payload.items())
    (d / 'fixture.S').write_text('.section .rodata,"a"\n.balign 64\nfixture:\n'
                                 '.incbin "data.bin"\n' + labels)
    return counts, batches


def audit(d, requests, batches):
    # Each stream remains ordered by batch. Gather and Scatter must
    # be separated because the younger reads can precede older writes.
    streams = [[], [], []]
    for row in requests:
        kind = 0 if int(row[2], 16) < 640 else 1 + int(row[3])
        streams[kind].append(row)
    # Writes of different batches may interleave across physical ports,
    # so partition Gather and Scatter further by their owning lane.
    lanes = [[list(r for r in stream if int(r[1]) == p)
              for p in range(4)] for stream in streams]
    pos = [[0]*4 for _ in streams]
    first, last, overlap = -1, -1, 0
    older_stores = {}
    for index, (inputs, updates, new_cmd) in enumerate(batches):
        parts = [[], [], []]
        for kind in range(3):
            ref = inputs if not kind else Counter(
                {k: v for k, v in updates.items() if k[2] == kind-1})
            for p in range(4):
                length = sum(v for k,v in ref.items() if k[0] == p)
                start = pos[kind][p]
                parts[kind].extend(lanes[kind][p][start:start+length])
                pos[kind][p] += length
            actual = Counter((int(p), int(a,16), int(we), int(be,16))
                             for _,p,a,we,be,_ in parts[kind])
            require(actual == ref, (d, index, kind, actual-ref, ref-actual))
        lo, hi = min(int(r[0]) for r in parts[0]), max(int(r[0]) for r in parts[0])
        begin = min(int(r[0]) for r in parts[1])
        require(begin > hi, (d,index,'early Gather'))
        if new_cmd:
            require(lo > last, (d,index,'cross-command prefetch'))
            older_stores.clear()
        else:
            require(lo > first, (d,index,'prefetch too far ahead'))
            overlap += lo < last
        for r in parts[1]:
            require(int(r[0]) > older_stores.get(r[2],-1), (d,index,'RAW',r))
        older_stores.update({r[2]:int(r[0]) for r in parts[2]})
        first, last = begin, max(older_stores.values())
    require(pos == [[len(l) for l in stream] for stream in lanes], (d,pos))
    require(not batches or overlap > 0, (d,'no prefetch observed'))
    return overlap


def run(job):
    name, bits, shift, tool, invalid = job
    d = work / name
    (d / 'logs').mkdir(parents=True)
    env = dict(os.environ, TMPDIR=str(d))
    cc = ccs[tool] + ['-march=rv32imafdv', '-mabi=ilp32d', '-mcmodel=medany', '-mno-relax']

    def cmd(args):
        sp.run(args, cwd=d, env=env, check=True)

    cmd(cc + ['-c', v1 / 'start.S', '-o', 'start.o'])
    objects = ['start.o']
    if name == 'mixed':
        cmd(cc + ['-I', v1, '-c', src/'mixed.S', '-o', 'test.o'])
        counts, batches = [4], []
    elif invalid is None:
        counts, batches = fixture(d, bits, shift)
        cmd(cc + ['-c', 'fixture.S', '-o', 'fixture.o'])
        cmd(cc + ['-O2', '-std=c11', '-Wall', '-Wextra', '-Werror', '-ffreestanding',
                  '-fno-strict-aliasing', '-fno-tree-vectorize', '-DBITS='+str(bits),
                  '-c', src / 'test_range.c', '-o', 'test.o'])
        objects.append('fixture.o')
    else:
        # Bypass software validation to test decode, including a true zero op.
        a, b = invalid
        (d / 'test.S').write_text(f""".text
.global main
main:
 li a0,{a}
 li a1,{b}
 .insn r4 0x7b,4,3,x{int(bits == 64)},a0,a1,fa0
 li a0,0
 ret
""")
        cmd(cc + ['-c', 'test.S', '-o', 'test.o'])
        counts, batches = [0], []
    cmd(['riscv64-unknown-elf-ld', '-m', 'elf32lriscv', '--no-relax',
         '-T', v1/'check.ld', *objects, 'test.o', '-o', 'test.elf'])
    with (d / 'sim.log').open('w') as f:
        rc = sp.run([pair, '+permissive', '+max_tick=250000', '+permissive-off',
                     d / 'test.elf'], cwd=d, env=env, stdout=f, stderr=sp.STDOUT,
                    timeout=240).returncode
    log = (d / 'sim.log').read_text()
    if name != 'mixed':
        require(not (d / 'writes.log').read_text().strip(), (name, 'VRF write'))
    requests = [r.split() for r in (d/'requests.log').read_text().splitlines()]
    ops = [int(r.split()[2], 16) for r in (d/'h1.ticks').read_text().splitlines()]
    ops = [op for op in ops if (op & MASK) == MATCH]
    if name.startswith('illegal'):
        require(rc == 99 and '[Illegal Instruction Core 1]' in log and
                f'Data: {0x56b5407b | (128 if bits == 64 else 0):08x}' in log, (d, log))
    else:
        require(rc == 0 and '[SUCCESS]' in log and 'Illegal Instruction' not in log, (d, log))
        require(len(ops) == len(counts) and all((op >> 7 & 1) == (bits == 64)
                for op in ops), (d, len(ops), counts))
    overlap = audit(d, requests, batches) if name != 'mixed' else 0
    print(name, 'PASS', len(ops), len(batches), len(requests), flush=True)
    return [name, len(ops), len(batches), sum(counts), len(requests), overlap]


patterns()
jobs = [(f'{cc}-{w}-{s}', w, s, cc, None) for cc in ccs for w in (32, 64)
        for s in range(4 if w == 32 else 2)]
jobs += [('mixed', 32, 0, 'clang', None), ('zero', 32, 0, 'clang', (0, 0)),
         ('illegal-span', 32, 0, 'clang', (32767, 2)),
         ('illegal-wide', 64, 0, 'clang', (1 << 16, 1)),
         ('illegal-x', 64, 0, 'clang', (0, 65537)),
         ('illegal-reserved', 32, 0, 'clang', (32768, 1))]
with ThreadPoolExecutor(max_workers=8) as pool:
    results = list(pool.map(run, jobs))
with (work / 'range.csv').open('w', newline='') as f:
    writer = csv.writer(f)
    writer.writerow(['case', 'range_words', 'batches', 'updates', 'tcdm_requests', 'overlapped_fills'])
    writer.writerows(results)
print('All Range tests passed:', work / 'range.csv')
