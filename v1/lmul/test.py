"""Compile both APIs with free register allocation, then inspect issued words."""
import os, sys, subprocess as sp, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
here = Path(__file__).resolve().parent
v1 = here.parent
pair = Path(sys.argv[1]).resolve(strict=True)
out = Path(tempfile.mkdtemp(prefix="lmul.",dir=v1.parent/"build"))
print(out,flush=True)

def run(job):
    name,b,m=job
    idx=max(1,m*32//b)
    ig="mf2" if (b,m)==(64,1) else f"m{idx}"
    d=out/f"{name}-{b}-m{m}"
    (d/"logs").mkdir(parents=True)
    def cmd(args,**kw):
        sp.run(args,cwd=d,check=True,env=dict(os.environ,TMPDIR=str(d)),**kw)
    cc=(["clang","--target=riscv32-unknown-elf"] if name=="clang" else ["riscv64-unknown-elf-gcc"])
    cc+=["-march=rv32imafdv","-mabi=ilp32d","-mcmodel=medany","-mno-relax","-c"]
    cmd(cc+[v1/"start.S","-o","start.o"])
    flags=["-fno-vectorize","-fno-slp-vectorize"] if name=="clang" else ["-fno-tree-vectorize"]
    cmd(cc+["-O2"]+flags+["-ffreestanding","-I",v1,f"-DBITS={b}",f"-DLMUL={m}",f"-DGROUP=m{m}",
                  f"-DIGROUP={ig}",here/"test.c","-o","test.o"])
    cmd(["riscv64-unknown-elf-ld","-melf32lriscv","--no-relax","-T",v1/"check.ld","start.o","test.o","-o","test.elf"])
    with (d/"sim.log").open("w") as f:
        cmd([pair,"+permissive","+max_tick=350000","+permissive-off",d/"test.elf"],stdout=f,stderr=sp.STDOUT,timeout=900)
    assert "[SUCCESS]" in (d/"sim.log").read_text()
    calls=[]
    for line in (d/"h1.ticks").read_text().splitlines():
        _,pc,word,exc,_=line.split()
        assert exc=="0"
        w=int(word,16)
        if w&0x707f==0x7057: cfg=w>>20
        if w&0x0600707f==0x0400407b:
            i,c=(w>>20)&31,(w>>7)&31
            assert i%idx==0 and c%m==0 and (i+idx<=c or c+m<=i)
            assert cfg==(0xd0 if b==32 else 0xd8)+m.bit_length()-1
            calls.append((i,c))
    assert len(calls)==(12 if m==1 else 14),(job,calls)
    print(d.name,"PASS",len(calls),sorted(set(calls)),flush=True)

with ThreadPoolExecutor(8) as pool:
    list(pool.map(run,[(cc,b,m) for m in (8,4,2,1) for b in (32,64) for cc in ("clang","gcc")]))
