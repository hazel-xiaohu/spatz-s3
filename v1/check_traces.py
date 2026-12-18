"""Validate the S3 monitor logs and optionally run fresh V1 cluster simulations."""
import csv
from collections import Counter
from pathlib import Path
import re
import struct
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
work = Path(sys.argv[1]).resolve()
pair = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
cases = {'fp32': 34, 'fp64': 18, 'fp32-banks': 34, 'fp64-banks': 18,
         'mixed': 16, 'kernel32': 3, 'kernel64': 5,
         'illegal-ew16': 0, 'illegal-odd-coeff': 0, 'illegal-fractional': 0, 'illegal-unaligned': 0,
         'illegal-idx32': 0, 'illegal-idx64': 0, 'illegal-coeff64': 0}
mask, match = 0x0600707f, 0x0400407b


def require(ok, info):
    if not ok:
        raise RuntimeError(info)


def check_decode():
    # Two masks overlap iff all bits fixed by both agree. Also catch a lost
    # custom definition if the upstream generated package gets regenerated.
    package = (root / 'hw/ip/snitch/src/riscv_instr.sv').read_text()
    patterns = re.findall(r"(\w+)\s*=\s*32'b([01?]{32});", package)
    hits = []
    for name, pat in patterns:
        bits = int(pat.replace('?', '0'), 2)
        fixed = int(''.join('0' if c == '?' else '1' for c in pat), 2)
        if ((bits ^ match) & fixed & mask) == 0:
            hits.append((name, fixed, bits))
    require(hits == [('GMACS_V1', mask, match)], hits)
    print('Decode masks checked:', len(patterns))


def audit_batch(name, req, writes):
    # Fixture offsets are relative to TCDM. Native Li/Lx reads lie below
    # 0xc0. Count multiplicities so repeated commands cannot hide lost stores.
    width = 4 if '32' in name else 8
    n = 64 // width
    li = struct.unpack_from('<' + 'I' * n, (work / 'elf' / name / 'vectors.bin').read_bytes())
    expected = Counter()
    for vl in range(1, n + 1):
        for k in range(vl):
            addr = 192 + width * li[k]
            be = 255 if width == 8 else (240 if addr & 4 else 15)
            for we in (0, 1):
                expected[k % 4, addr, we, be] += 2
    actual = Counter((int(p), int(a, 16), int(we), int(be, 16))
                     for _, p, a, we, be, _ in req if int(a, 16) >= 192)
    require(actual == expected, (name, actual - expected, expected - actual))
    require(all(int(a, 16) >= 192 or we == '0' for _, _, a, we, _, _ in req), name)
    # One VRF word is 256 bits. The only producers are the two input loads.
    idx, coeff = (13, 16) if 'banks' in name else (8, 9)
    dest = Counter(int(row[2], 16) >> 1 for row in writes)
    require(dest == {idx: n + max(n - 8, 0), coeff: n + n // 2}, (name, dest))
    return sum(actual.values()) // 2


def verify(name, count):
    d = work / 'runs' / name / 'v1'
    if pair:
        (d / 'logs').mkdir(parents=True, exist_ok=True)
        with (d / 'sim.log').open('w') as stream:
            rc = subprocess.run([pair, '+permissive', '+max_tick=250000', '+permissive-off',
                                 work / 'elf' / (name + '.elf')], cwd=d, stdout=stream,
                                stderr=subprocess.STDOUT, timeout=210).returncode
        require(rc == (0 if count else 99), (name, rc))
    log = (d / 'sim.log').read_text()
    req = [s.split() for s in (d / 'requests.log').read_text().splitlines()]
    writes = [s.split() for s in (d / 'writes.log').read_text().splitlines()]
    checked = ''
    if count:
        require('[SUCCESS]' in log and 'Illegal Instruction' not in log, (name, log))
        ops = [int(s.split()[2], 16) for s in (d / 'h1.ticks').read_text().splitlines()]
        require(sum((op & mask) == match for op in ops) == count, name)
        # RVV vsll.vv/vx/vi use funct6=100101. Scalar pointer increments are fine.
        shifts = sum((op & 0xfc00007f) == 0x94000057 and
                        ((op >> 12) & 7) in (0, 3, 4) for op in ops)
        # The mixed reference deliberately uses a native offset vector once per VL.
        require(shifts == (16 if name == "mixed" else 0), (name, shifts))
        if name.startswith('fp'):
            checked = audit_batch(name, req, writes)
    else:
        idx, coeff = {'illegal-idx32': (12,16), 'illegal-idx64': (10,16),
                      'illegal-coeff64': (12,20)}.get(name,(8,9))
        word = match | (15 << 27) | (idx << 20) | (17 << 15) | (coeff << 7)
        require('[Illegal Instruction Core 1]' in log and f'Data: {word:08x}' in log
                and not req and not writes, (name, log))
    return [name, 'success' if count else 'expected illegal', count, checked, len(writes)]


check_decode()
rows = []
for case, num in cases.items():
    rows.append(verify(case, num))
    print(*rows[-1])
with (work / 'v1_custom.csv').open('w', newline='') as f:
    writer = csv.writer(f)
    writer.writerow(['case', 'status', 'legal_gmacs', 'audited_address_pairs', 'vrf_writes'])
    writer.writerows(rows)
