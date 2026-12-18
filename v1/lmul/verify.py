"""Replay identical V1 and Range KLU snapshots on the newly built cluster."""
import csv, gzip, hashlib, os, re, shutil, subprocess, tempfile, time
from pathlib import Path
from multiprocessing import Pool
assert __debug__
base=Path('/output')
ref=base/'spatz-gmacs-v1-lmul/build/bench'
old=base/'spatz-gmacs-v3-lab/batch1024'
v4=base/'spatz-gmacs-v4-lab'
versions=['v3.1']
assert versions and set(versions)<=set(('v2','v3.1','v4'))
def root(v):
    return Path(__file__).resolve().parents[2]/'build/bench'
def data(p):
    with open(p/'shards.csv') as f:
        return list(csv.DictReader(f))
def key(r):
    return (int(r['bits']),r['matrix'],int(r['shard']))
refs={(*key(r),int(r['lmul'])):r for r in data(ref)}
others={key(r):r for r in data(old)}
cross={key(r):r for r in data(v4)}
assert len(refs)==3108 and len(others)==len(cross)==777
def sha(x):
    return hashlib.sha256(x).hexdigest()
def run(job):
    v,b,mat,num,m=job
    x=(b,mat,num)
    r=refs[(*x,m or 1)]
    d=root(v)
    src=ref/'replay'/str(b)/mat/str(num)
    image=d/f'b{b}m{m}.elf' if m else old/f'replay{b}.elf'
    dis=image.with_suffix('.dis').read_text()
    def addr(name):
        return int(re.search(r'([0-9a-f]+) <'+name+r'>:',dis)[1],16)
    begin,end=addr('start_window'),addr('stop_window')
    data=(src/'init.bin').read_bytes()
    assert sha(data)==r['sha256']==others[x]['sha256']==cross[x]['sha256']
    calls,updates=int(r['calls']),int(r['updates'])
    expected=int(r['cycles'] if m else (others[x]['v2'] if v=='v2' else cross[x][v.replace('.','')]))
    with tempfile.TemporaryDirectory(dir='/dev/shm',prefix='spatz-lmul-') as tmp:
        t=Path(tmp)
        (t/'logs').mkdir()
        (t/'init.bin').write_bytes(data)
        try:
            with (t/'sim.log').open('w') as f:
                subprocess.run([d/'rtl/preload/pair','+permissive','+max_tick=500000','+permissive-off',image],
                               cwd=t,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=600)
            assert '[SUCCESS]' in (t/'sim.log').read_text()
            raw=(t/'h1.ticks').read_bytes()
            ticks=[line.split() for line in raw.splitlines()]
            assert all(row[3]==b'0' for row in ticks)
            def stamp(pc):
                item,=[(i,int(row[4])) for i,row in enumerate(ticks) if int(row[1],16)==pc]
                return item
            i,lo=stamp(begin)
            j,hi=stamp(end)
            words=[int(row[2],16) for row in ticks[i:j]]
            gm=sum(w&0x0600707f==0x0400407b for w in words)
            rg=sum(w&0x06007f7f==0x0600407b for w in words)
            if m:
                assert gm==int(r['gmacs']) and rg==0 and j-i==int(r['inst'])
                assert raw==gzip.decompress((src/f'm{m}/trace.gz').read_bytes()), 'V1 trace changed'
            else:
                assert rg==calls and not gm and not (t/'writes.log').read_bytes().strip()
            req=[line.split() for line in (t/'requests.log').read_bytes().splitlines()]
            assert lo<int(req[0][0])<=int(req[-1][0])<hi
            writes=sorted((int(a,16),int(be,16),int(vv,16)) for _,_,a,we,be,vv in req if we==b'1')
            assert len(writes)==updates and sha(repr(writes).encode())==(src/'gold.sha256').read_text()
            assert hi-lo==expected, (hi-lo,expected)
            return [v,b,mat,num,m,calls,updates,j-i,hi-lo,expected,gm,rg,sha(data),sha(raw)]
        except Exception as exc:
            shutil.copytree(t,d/'failed'/f'{b}-{mat}-{num}-{m}',dirs_exist_ok=True)
            raise RuntimeError((job,str(exc))) from exc

if __name__=='__main__':
    tables={}
    fields='version bits matrix shard lmul calls updates inst cycles baseline_cycles gmacs range input_hash trace_hash'.split()
    for v in versions:
        d=root(v)
        for b in (32,64):
            for m in (1,2,4,8):
                elf=f'b{b}m{m}.elf'
                assert (d/elf).read_bytes()==(ref/elf).read_bytes(),elf
            assert (old/f'replay{b}.elf').read_bytes()==(v4/f'replay{b}.elf').read_bytes()
        dest=d/'measurements.csv'
        # Never mix stale measurements from different RTL builds.
        if dest.exists():
            raise FileExistsError(f'Archive the previous {dest} before running.')
        f=dest.open('a',buffering=1)
        tables[v]=csv.writer(f,lineterminator='\n')
        if not dest.stat().st_size: tables[v].writerow(fields)
    jobs=[(v,b,mat,n,m) for b,mat,n in sorted(others,key=lambda k:(k[2],k[1],k[0]))
          for v in versions for m in (0,1,2,4,8)]
    print(time.ctime(),'PENDING',len(jobs),flush=True)
    with Pool(int(os.environ.get('NWORK','42'))) as pool:
        for k,row in enumerate(pool.imap_unordered(run,jobs),1):
            tables[row[0]].writerow(row)
            if k%250==0 or k==1: print(time.ctime(),k,row[:12],flush=True)
    print(time.ctime(),'PASS',len(jobs),flush=True)
