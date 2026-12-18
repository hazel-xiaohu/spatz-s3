from pathlib import Path
import sys,csv
sys.path.insert(0,'/output/spatz-gmacs-v2/v2/klu')
from check import inspect,stores
root=Path(__file__).resolve().parents[2]/'build/full'
rows=[]
for b in (32,64):
    for mat in ('demo','west0067','rajat14','rajat05'):
        for m in (1,2,4,8):
            d=root/f'm{m}'
            r=inspect(d,b,mat,'v1')
            values=(r['max_error'],r['backward'],stores(d,b,mat))
            if m==1: reference=values
            assert reference==values and r['source_loads']==2*r['gmacs'] and r['gmacs']>0
            rows.append(dict(lmul=m,**r))
with (root/'full.csv').open('w') as f:
    w=csv.DictWriter(f,rows[0],lineterminator="\n");w.writeheader();w.writerows(rows)
