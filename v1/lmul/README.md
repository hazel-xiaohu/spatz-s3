# V4-LMUL

在 `fbb3f3c35a5358ebc6e26c1937e94ea027c7b0d6` 的基础上移植 V1-LMUL（`06acc267`）。同一份 RTL 提供两条独立指令，保留 V1 和 Range 二进制编码。原有 Range 输入模块和 `v2/` 目录未修改。

## 两条执行路径

- GMACS.V1 读取 VRF，使用当前 SEW 和整数 LMUL。FP32 支持 16、32、64、128 个元素，FP64 支持 8、16、32、64 个元素。Li 固定为 u32，索引组 EMUL 在 FP32 下等于 LMUL，在 FP64 下等于 LMUL/2。各组起始寄存器按自己的有效组长度对齐。索引须在 VL 内互异、有效，地址自然对齐。支持零长度，vstart 必须为零。
- 后端复用现有执行队列。满段使用 512 位 Lx 和 512 位或 256 位 Li。每段收齐四路写确认才允许 next_vrf 推进读指针并清空段计数，尾段按剩余长度执行。整条指令只产生一次完成事件。next_vrf 不驱动 Range 的 advance。
- GMACS.RANGE 仍使用 rs1、rs2 和标量系数，长度由 rs2 给出。V4 保持双缓冲、跨批执行和跨端口同址检测，未加入数据转发。Range 不按 LMUL 选择批次宽度，保持原有 vstart 条件，不改写 vl 或 vtype。

## 接口

```c
#include "gmacs_v1.h"

void update(double *x, const uint32_t *i, const double *a, double alpha, size_t n) {
    __riscv_gmacs_update_f64m8(x, i, a, alpha, n);
}
```

指针形式 `__riscv_gmacs_update_f{32,64}m{1,2,4,8}` 和向量形式 `__riscv_gmacs_vf_f{32,64}m{1,2,4,8}` 都由编译器分配寄存器。上例 m8 的向量参数形式使用 vuint32m4_t 和 vfloat64m8_t。kernel.c 的默认 LMUL 为 1，可用 -DGM_LMUL=8 修改。kernel.S 保留为原始 m1 参考。

## 验证和测量

从仓库根目录运行，按原版 V1 配置 Verilator、FESVR、GCC 和 Clang。仿真器路径以 v1/run.sh 的输出为准。

```bash
bash v1/run.sh
# 将 PAIR 指向上一步工作目录中的 pair
python3 -B v1/test_intrinsics.py "$PAIR"
python3 -B v1/lmul/test.py "$PAIR"
python3 -B v1/lmul/mixed.py "$PAIR"
bash v2/test_stalls.sh
python3 -B v2/test_range.py "$PAIR"
sha256sum -c v1/lmul/results/measurements.sha256
```

混合测试在两条 V1 指令之间执行实际的 FP32 Range，使用不同的数组，连续跨三个批次，之后不再设置 vtype、不重载 VRF。覆盖 FP32/FP64、大组对齐到 v31 及 FP64 索引半组。

[分矩阵更新窗口](results/samples.csv) 与 [完整 KLU 分阶段数据](results/full.csv) 的运行条件如下。

- 每种精度、每种执行路径使用相同的 12 个大矩阵，各取 1,024 次独立列更新。保留完整调用、系数和目标行地址模 128 字节。压缩 X 快照，不保留跨列依赖。每版 777 个输入块，每块分别实跑 m1、m2、m4、m8 和 Range。逐笔验证 Scatter 地址、字节使能和结果位模式。区间从 start_window 到 stop_window，左闭右开，包含标量准备、循环和最终等待。指令数取计算核实际执行轨迹，周期取对应 RTL 时间戳之差。
- samples.csv 中 baseline_cycles 是同输入的历史周期，m1 至 m8 对照 V1-LMUL，Range 对照本分支原版 Range。cycle_saving_pct 和 speedup 以当前实测 m1 为基准。各矩阵按周期求和。
- 完整 KLU 单独运行 demo 和 west0067，验证写回、求解误差与后向误差。stages 为分析、分解、求解的总计。lsolve_numeric 已计入 factor。full.csv 中 lmul 为 0 表示 Range，与 RVV 的分组无关。
- 在 HyperAI 重跑需要归档的 KLU 输入、二进制与对照轨迹。包括 /output 下的 spatz-klu、spatz-gmacs-v1-lmul、spatz-gmacs-v2、spatz-gmacs-v3-lab、spatz-gmacs-v3.1-lab 和 spatz-gmacs-v4-lab。脚本读取这些外部夹具，数值结果和汇总表不依赖 GitHub 上存放大型仿真文件。请在新构建目录中运行。

```bash
source /output/spatz-klu/env.sh
bash v1/lmul/prepare.sh "$PAIR"
python3 -B v1/lmul/verify.py
python3 -B v1/lmul/full.py
python3 -B v1/lmul/summarize.py
```
