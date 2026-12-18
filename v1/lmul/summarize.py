"""Aggregate a complete, matched LMUL/Range run. Never extrapolate missing trials."""
from collections import Counter, defaultdict
from pathlib import Path
import csv
import hashlib
import sys

assert __debug__
root = Path(__file__).resolve().parents[2]
results = Path(__file__).resolve().parent / 'results'
results.mkdir(exist_ok=True)
with open(root/'build/bench/measurements.csv') as f:
    sampled = list(csv.DictReader(f))
with open(root/'build/full/full.csv') as f:
    full = list(csv.DictReader(f))
version, = {r['version'] for r in sampled + full}
assert len(sampled)==3885 and len(full)==20
names = {r['matrix'] for r in sampled}
assert len(names)==12 and {r['matrix'] for r in full}=={'demo','west0067'}
modes = [1,2,4,8,0]  # Zero is a CSV sentinel for Range, never an RVV configuration.
records = defaultdict(Counter)
images = defaultdict(dict)
for r in sampled:
    b,name,sh,m = int(r['bits']),r['matrix'],int(r['shard']),int(r['lmul'])
    assert m in modes and r['cycles']==r['baseline_cycles']
    group = images[b,name,sh]
    assert m not in group
    group[m] = r['input_hash'],r['updates'],r['calls']
    assert int(r['range'])==(int(r['calls']) if not m else 0)
    assert (int(r['gmacs'])>0)==bool(m)
    for n in (name,'TOTAL'):
        records[b,n,m].update({k:int(r[k]) for k in
                               ['calls','updates','inst','cycles','baseline_cycles','gmacs','range']})
assert len(images)==777 and all(len(x)==5 and len(set(x.values()))==1 for x in images.values())
rows = []
for b in (32,64):
    for name in sorted(names)+['TOTAL']:
        m1 = records[b,name,1]
        for m in modes:
            x = records[b,name,m]
            assert x['calls']==(12288 if name=='TOTAL' else 1024)
            rows.append(dict(version=version,bits=b,matrix=name,mode=f'm{m}' if m else 'Range',
                             **x,cycle_saving_pct=round(100*(1-x['cycles']/m1['cycles']),4),
                             speedup=round(m1['cycles']/x['cycles'],5)))
            if name=='TOTAL': print(rows[-1])
    for name in ['demo','west0067']:
        selection = [r for r in full if int(r['bits'])==b and r['matrix']==name]
        assert sorted(int(r['lmul']) for r in selection)==sorted(modes)
        assert len({(r['max_error'],r['backward']) for r in selection})==1

for name, table in [('samples',rows),('full',full)]:
    with (results/(name+'.csv')).open('w') as f:
        w=csv.DictWriter(f,table[0],lineterminator='\n')
        w.writeheader()
        w.writerows(table)
with (results/'measurements.sha256').open('w') as f:
    for name in ('samples.csv','full.csv'):
        p=results/name
        print(hashlib.sha256(p.read_bytes()).hexdigest(), ' '+str(p.relative_to(root)), file=f)
