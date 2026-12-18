"""Audit matched LMUL windows, save per-matrix metrics and weighted totals."""
from pathlib import Path
from collections import Counter, defaultdict
import csv
import sys

root=Path(__file__).resolve().parents[2]
bench=root/'build/bench'
partial='--partial' in sys.argv
data=defaultdict(Counter)
seen={}
refs={}
cols='calls updates inst cycles gmacs vsetvli vle other'.split()
with open(bench/'shards.csv') as f:
    for row in csv.DictReader(f):
        b=int(row['bits'])
        m=int(row['lmul'])
        mat=row['matrix']
        key=b,mat,int(row['shard'])
        sig=row['sha256'],row['calls'],row['updates']
        assert sig==refs.setdefault(key,sig)
        assert m not in seen.setdefault(key,set())
        seen[key].add(m)
        values=Counter({c:int(row[c]) for c in cols})
        assert values['inst']==sum(values[c] for c in ('gmacs','vsetvli','vle','other'))
        data[b,mat,m]+=values
if not partial:
    assert len(seen)==777 and all(v=={1,2,4,8} for v in seen.values())
    assert len(data)==96
    with open('/output/spatz-gmacs-v4-lab/shards.csv') as f:
        for r in csv.DictReader(f):
            assert refs[int(r['bits']),r['matrix'],int(r['shard'])][0]==r['sha256']

def metrics(b,mat,m):
    v=data[b,mat,m]
    base=data[b,mat,1]
    return dict(bits=b,matrix=mat,lmul=m,**{c:v[c] for c in cols},
                inst_reduction_pct=round(100*(1-v['inst']/base['inst']),4),
                cycle_reduction_pct=round(100*(1-v['cycles']/base['cycles']),4),
                speedup=round(base['cycles']/v['cycles'],5))
rows=[]
for b,mat in sorted({(b,n) for b,n,m in data}):
    if any(data[b,mat,m]['calls']!=1024 for m in (1,2,4,8)):
        assert partial
        continue
    for m in (1,2,4,8):
        data[b,'ALL',m]+=data[b,mat,m]
        rows.append(metrics(b,mat,m))
    print(b,mat,[(r['inst'],r['cycles']) for r in rows[-4:]])
for b in (32,64):
    if (b,'ALL',1) not in data: continue
    for m in (1,2,4,8):
        r=metrics(b,'ALL',m)
        rows.append(r)
        print(b,m,*[r[k] for k in ('calls','updates','inst','cycles','gmacs','inst_reduction_pct','cycle_reduction_pct','speedup')])
if not partial:
    assert len(rows)==104
    dest=root/'v1/lmul/results'
    dest.mkdir(exist_ok=True)
    with open(dest/'samples.csv','w') as f:
        w=csv.DictWriter(f,rows[0],lineterminator="\n");w.writeheader();w.writerows(rows)
