"""Publish only matched measurements after both complete test sweeps."""
from pathlib import Path
import csv, hashlib, shutil
root=Path(__file__).resolve().parents[2]
out=Path(__file__).resolve().parent/'results'
full=root/'build/full/full.csv'

def read(p):
    with p.open() as f:
        return list(csv.DictReader(f))

def table(rows):
    return '\n'.join('| '+' | '.join(map(str,r))+' |' for r in [rows[0],['---']*len(rows[0]),*rows[1:]])+'\n'

s=read(out/'samples.csv')
f=read(full)
assert len(s)==104 and len(f)==32
groups=(1,2,4,8)
lines=['# GmacS V1 整数 LMUL 的 RTL 实测结果','',
       '同一份 Verilator 集群，四个 64 位 TCDM 端口，四个 FPnew 单元。下表是动态指令和周期。总计用各窗口之和。详细数据见 [samples.csv](samples.csv) 和 [full.csv](full.csv)，测量边界和重放条件见 [实验说明](../README.md)。','']
for b in (32,64):
    lines+=['## FP%d 大矩阵 KLU 更新窗口'%b,'']
    a=[['LMUL','指令','GmacS','vsetvli','向量加载','其余','周期','指令降幅','周期降幅','加速比']]
    for m in groups:
        r,=[r for r in s if int(r['bits'])==b and r['matrix']=='ALL' and int(r['lmul'])==m]
        a.append(['m%d'%m]+[format(int(r[k]),',') for k in ('inst','gmacs','vsetvli','vle','other','cycles')]+
                 [f"{float(r[k]):.2f}%" for k in ('inst_reduction_pct','cycle_reduction_pct')]+[f"{float(r['speedup']):.3f}×"])
    lines+=[table(a)]
    a=[['矩阵','m1 周期','m2 周期','m4 周期','m8 周期','m8 降幅']]
    for name in sorted({r['matrix'] for r in s}-{'ALL'}):
        subset=sorted((r for r in s if r['matrix']==name and int(r['bits'])==b),key=lambda r:int(r['lmul']))
        a.append([name]+[format(int(r['cycles']),',') for r in subset]+[f"{float(subset[-1]['cycle_reduction_pct']):.2f}%"])
    lines+=[table(a)]
    lines+=['## FP%d 完整 KLU'%b,'']
    a=[['矩阵','LMUL','lsolve 指令','lsolve 周期','分析+分解+求解指令','分析+分解+求解周期']]
    for name in sorted({r['matrix'] for r in f})+['合计']:
        for m in groups:
            subset=[r for r in f if int(r['bits'])==b and int(r['lmul'])==m and name in ('合计',r['matrix'])]
            assert len(subset)==(4 if name=='合计' else 1)
            a.append([name,'m%d'%m]+[format(sum(int(r[k]) for r in subset),',') for k in ('lsolve_inst','lsolve_cycles','stages_inst','stages_cycles')])
            if name in ('合计','west0067'): print(b,a[-1])
    lines+=[table(a)]
lines+=['完整 KLU 中只有 west0067 的 FP64 更新长度超过 m1 容量。m2 已能容纳其最长的 14 项。增大 LMUL 不减少内部分段数和稀疏更新次数，主要节约向量指令发射与标量循环开销。大矩阵列更新窗口的降幅不代表这些矩阵完整分解与求解的降幅。']
shutil.copyfile(full,out/'full.csv')
(out/'README.md').write_text('\n'.join(lines)+'\n')
with (out/'measurements.sha256').open('w') as fp:
    for p in [out/'samples.csv',out/'full.csv']:
        print(hashlib.sha256(p.read_bytes()).hexdigest(), ' '+str(p.relative_to(root)), file=fp)
