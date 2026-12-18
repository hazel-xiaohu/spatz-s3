"""Full KLU on original RV32 binaries, with independent S3 monitor validation."""
from pathlib import Path
import csv, sys, hashlib, subprocess as sp, shutil
from multiprocessing import Pool
sys.path.insert(0,'/output/spatz-gmacs-v2/v2/klu')
from check import inspect, stores
assert __debug__
ref=Path('/output/spatz-gmacs-v1-lmul/build/full')
ranges=Path('/output/spatz-gmacs-v2/build/klu-range.BO6Zv49S')
def execute(job):
    v,b,mat,m=job
    build=Path(__file__).resolve().parents[2]/'build'
    pair=Path((build/'pair.path').read_text().strip())
    sub=Path(f'fp{b}/gmacs/{mat}')
    src=ref/f'm{m}' if m else ranges
    dest=build/'full'/f'm{m}'
    d=dest/sub
    (d/'logs').mkdir(parents=True,exist_ok=True)
    for name in ('klu.elf','klu.dis','nm'):
        shutil.copyfile(src/sub/name,d/name)
    with (d/'sim.log').open('w') as log:
        sp.run([pair,'+permissive','+max_tick=6000000','+permissive-off',d/'klu.elf'],
                   cwd=d,stdout=log,stderr=sp.STDOUT,timeout=3500,check=True)
    result=inspect(dest,b,mat,'v1' if m else 'v2')
    if m:
        assert (d/'h1.ticks').read_bytes()==(src/sub/'h1.ticks').read_bytes(),job
    assert stores(dest,b,mat)==stores(ref/'m1',b,mat),job
    r=next(r for r in csv.DictReader((ref/'full.csv').open()) if r['bits']==str(b) and r['matrix']==mat and r['lmul']==str(m or 1))
    assert all(float(r[k])==result[k] for k in ['max_error','backward']),job
    return dict(version=v,lmul=m,elf_sha256=hashlib.sha256((d/'klu.elf').read_bytes()).hexdigest(),**result)
if __name__=='__main__':
    versions=['v3.1']
    jobs=[(v,b,mat,m) for mat in ('demo','west0067') for m in (1,2,4,8,0) for b in (32,64) for v in versions]
    with Pool(12) as pool:
        rows=list(pool.imap_unordered(execute,jobs))
    for v in versions:
        target=Path(__file__).resolve().parents[2]/'build/full/full.csv'
        with target.open('w') as f:
            w=csv.DictWriter(f,rows[0],lineterminator='\n')
            w.writeheader()
            w.writerows(sorted([r for r in rows if r['version']==v],key=lambda r:(r['bits'],r['matrix'],r['lmul'])))
    print('PASS',len(rows))
