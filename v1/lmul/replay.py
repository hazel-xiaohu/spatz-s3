"""Replay sampled complete KLU V1 calls in the real Spatz cluster."""
from pathlib import Path
import os, re, struct, csv, hashlib, subprocess as sp, sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
root=Path(__file__).resolve().parents[2]/"build/bench"
os.chdir(root)
assert __debug__
base=Path('/output/spatz-gmacs-v3-lab/batch1024')
def read(path,w):
    buf=path.read_bytes()
    p=0
    while p<len(buf):
        seq,n=struct.unpack_from('<Qi',buf,p)
        p+=12
        a=buf[p:p+w];p+=w
        li=struct.unpack_from(f'<{n}I',buf,p);p+=n*4
        assert n==len(set(li))
        lx=buf[p:p+n*w];p+=n*w
        ix=[]; seen=Counter()
        # Compact independent X snapshots, preserving each row's address
        # modulo 128 B (16 banks with 64-bit words). No batch splitting.
        for r in li:
            stride=128//w
            col=r%stride
            ix.append(col+stride*seen[col]);seen[col]+=1
        x=bytearray(w*(max(ix)+1));gold={}
        for r in ix:
            x[r*w:(r+1)*w]=buf[p:p+w]
            gold[r]=buf[p+w:p+2*w]
            p+=2*w
        yield seq,n,a,ix,lx,x,gold
    assert p==len(buf)

def groups(d):
    bits=int(d.parent.name);w=bits//8
    blocks=[]
    for seq,n,a,ix,lx,x,gold in read(d/'samples.bin',w):
        if not blocks or len(meta)==64 or (len(data)+127)//128*128+len(x)+4*n+w*n+8>126976:
            data=bytearray(2048)
            meta=[];stores=set()
            blocks.append((data,meta,stores))
        data+=bytes(-len(data)%128)
        x0=len(data);data+=x
        i0=len(data);data+=struct.pack(f'<{n}I',*ix)
        data+=bytes(-len(data)%w)
        v0=len(data);data+=lx
        assert len(data)<=126976
        for r,val in gold.items():
            addr=x0+r*w
            mask=((1<<w)-1)<<(addr%8)
            stores.add((addr,mask,int.from_bytes(val,'little')<<(8*(addr%8))))
        off=8+len(meta)*(16+w)
        struct.pack_into('<4I',data,off,0x100000+x0,0x100000+i0,0x100000+v0,n)
        data[off+16:off+16+w]=a
        meta.append((seq,n))
    assert sum(len(b[1]) for b in blocks)==1024
    for k,(data,meta,stores) in enumerate(blocks):
        o=root/'replay'/str(bits)/d.name/str(k)
        o.mkdir(exist_ok=True,parents=True)
        struct.pack_into('<I',data,0,len(meta))
        (o/'init.bin').write_bytes(data+bytes(131072-len(data)))
        (o/'calls.csv').write_text(''.join(f'{seq},{n}\n' for seq,n in meta))
        yield o,bits,meta,stores

import tempfile, gzip, shutil, time
from multiprocessing import Pool

def run(job):
    rel,bits,m,count,elem,expected,sha=job
    o=root/rel
    dst=o/f'm{m}'
    dst.mkdir(exist_ok=True)
    tag=f'b{bits}m{m}'
    image=root/(tag+'.elf')
    dis=image.with_suffix('.dis').read_text()
    def addr(mark):
        return int(re.search(r'([0-9a-f]+) <'+mark+r'>:',dis)[1],16)
    begin,end=addr('start_window'),addr('stop_window')
    with tempfile.TemporaryDirectory(dir='/dev/shm',prefix='gm-lmul-') as tmp:
        d=Path(tmp)
        (d/'logs').mkdir()
        data=(o/'init.bin').read_bytes()
        assert hashlib.sha256(data).hexdigest()==sha
        (d/'init.bin').write_bytes(data)
        with (d/'sim.log').open('w') as f:
            proc=sp.run([root/'rtl/preload/pair','+permissive','+max_tick=500000','+permissive-off',image],
                        cwd=d,stdout=f,stderr=sp.STDOUT,timeout=900)
        try:
            assert not proc.returncode and '[SUCCESS]' in (d/'sim.log').read_text(),proc.returncode
            ticks=[r.split() for r in (d/'h1.ticks').read_bytes().splitlines()]
            assert all(r[3]==b'0' for r in ticks)
            def stamp(pc):
                t,=[i for i,r in enumerate(ticks) if int(r[1],16)==pc]
                return t,int(ticks[t][4])
            i,lo=stamp(begin)
            j,hi=stamp(end)
            words=[int(r[2],16) for r in ticks[i:j]]
            ng=sum(w&0x0600707f==0x0400407b for w in words)
            nv=sum(w&0x707f==0x7057 for w in words)
            nl=sum(w&0x707f in (0x6007,0x7007) for w in words)
            assert (ng,nv,nl)==(expected,expected,2*expected),(ng,nv,nl,expected)
            rows=[r.split() for r in (d/'requests.log').read_bytes().splitlines()]
            assert int(rows[0][0])>lo and int(rows[-1][0])<hi
            writes=sorted((int(a,16),int(be,16),int(v,16)) for t,p,a,we,be,v in rows if we==b'1')
            assert len(writes)==elem
            assert hashlib.sha256(repr(writes).encode()).hexdigest()==(o/'gold.sha256').read_text()
            (dst/'trace.gz').write_bytes(gzip.compress((d/'h1.ticks').read_bytes(),compresslevel=1,mtime=0))
            return [bits,o.parent.name,int(o.name),m,count,elem,j-i,hi-lo,ng,nv,nl,j-i-ng-nv-nl,sha]
        except Exception:
            shutil.copytree(d,dst/'failure',dirs_exist_ok=True)
            raise RuntimeError(str(dst))

if __name__=='__main__':
    jobs=[]
    for folder in sorted((base/'samples').glob('*/*')):
        for o,bits,meta,stores in groups(folder):
            (o/'gold.sha256').write_text(hashlib.sha256(repr(sorted(stores)).encode()).hexdigest())
            sha=hashlib.sha256((o/'init.bin').read_bytes()).hexdigest()
            for m in (1,2,4,8):
                vl=512//bits*m
                jobs.append((str(o.relative_to(root)),bits,m,len(meta),sum(n for _,n in meta),
                             sum((n+vl-1)//vl for _,n in meta),sha))
    print('jobs',len(jobs),flush=True)
    with Pool(int(os.environ.get('NWORK',28))) as pool,open('shards.csv','w') as f:
        w=csv.writer(f)
        w.writerow('bits matrix shard lmul calls updates inst cycles gmacs vsetvli vle other sha256'.split())
        for i,row in enumerate(pool.imap_unordered(run,jobs,chunksize=1)):
            w.writerow(row)
            if i%50==0:
                f.flush()
                print(time.strftime('%T'),i,row[:9],flush=True)
    print('PASS',len(jobs),flush=True)
