# V1 整数 LMUL 扩展

[RTL 实测报告](results/README.md)

基线 `78c22501`，VLEN 为 512 位。FP32 与 FP64 均支持 m1、m2、m4、m8。继续使用 V1 的 CUSTOM-3 编码。第二个向量操作数编码在 rd 字段，两个向量字段都表示寄存器组的起始编号，不写回 VRF。

## 接口与分段

```c
#include "gmacs_v1.h"

void update(float *x, const uint32_t *li, const float *lx, float a, size_t n) {
    __riscv_gmacs_update_f32m8(x, li, lx, a, n);
}
```

两个 API 系列分别是 `__riscv_gmacs_update_f{32,64}m{1,2,4,8}` 和 `__riscv_gmacs_vf_f{32,64}m{1,2,4,8}`。指针接口接收任意元素数，循环按 vsetvli 返回的实际 VL 推进。向量接口接收一组寄存器和有效长度。传入有效且不超过组容量的 VL。向量源由编译器按类型和 vr 约束分配。独立 C 内核 kernel.c 用 `-DGM_LMUL=8` 选择组大小，默认 m1。kernel.S 保留原来的 m1 参考实现。

| 精度 | LMUL | Li 分组 | Lx 分组 | 最大 VL |
|---|---|---|---|---|
| FP32 | m1 / m2 / m4 / m8 | m1 / m2 / m4 / m8 | 同 LMUL | 16 / 32 / 64 / 128 |
| FP64 | m1 / m2 / m4 / m8 | mf2 / m1 / m2 / m4 | 同 LMUL | 8 / 16 / 32 / 64 |

寄存器组按各自的整数 EMUL 自然对齐，mf2 取单个寄存器的低半段。对同一条指令，所有活动索引应互异，X 地址有效且自然对齐。Li 为未缩放的 uint32_t。保持 vstart 为零，使用无掩码操作和 RNE 舍入。

- spatz_controller.sv 检查组对齐、精度和长度。spatz.sv 将 8 位架构 VL 传给后端。
- spatz_gmacs_v1.sv 保持每路 4 槽。每段最多 16 个 FP32 或 8 个 FP64 元素。Lx 每个满段前进两个 256 位 VRF 字。Li 在 FP32 下前进两字，在 FP64 下前进一字。内部段尾等待四路写确认，然后才复用队列。busy 覆盖全部段，done 仅在最后一段完成时产生一次。
- 没有增加预取、双缓冲或跨段流水。向量加载仍通过 VRF。加大 LMUL 降低指令调度次数，不减少 X 更新次数。

## 在 HyperAI 复测

在仓库根目录运行。用独立目录保留每次实验结果。下面的完整 KLU 与样本重放依赖远端已有的 SuiteSparse 驱动、交叉编译器、V2 公共目标文件和 V3/V4 样本快照，路径记录在各脚本中。重跑会刷新 build/full 和 build/bench。

```bash
source /output/spatz-klu/env.sh
bash v1/run.sh
# PAIR 指向上述输出目录中的 pair
python3 -B v1/test_intrinsics.py "$PAIR"
python3 -B v1/lmul/test.py "$PAIR"
bash v1/lmul/full.sh "$PAIR"
bash v1/lmul/prepare.sh "$PAIR"
python3 -B v1/lmul/replay.py
python3 -B v1/lmul/summarize.py
python3 -B v1/lmul/report.py
```

- 完整 KLU 在同一新建 RTL 模型上运行。full.py 使用原 KLU 监视器逐条核对 PC 和指令，按 analyze、factor、solve 三段计数，排除驱动初始化和解后检查。lsolve_numeric 计入 factor，不重复相加。核对所有写事件的地址、掩码、数值及重数，并比较求解误差和后向误差。
- 大矩阵沿用 12 个矩阵每种精度各 1,024 次独立列更新。按原采样序号分层，保留每次完整调用、系数和行地址模 128 字节。压缩独立的 X 快照，未保留跨列依赖。start_window 至 stop_window 左闭右开，包含标量参数、分批循环和最终等待，排除复位预置及结果检查。每个输入块的 SHA-256 与 V4 比对。输出逐笔匹配预先保存的写回地址、字节掩码和结果位模式。动态指令从计算核 h1.ticks 读取，周期取同窗口的 RTL 时间戳之差。
- build/bench/shards.csv 保存分块数据，build/bench/replay 下保留输入、调用序号和各组压缩指令轨迹。results/samples.csv 汇总每个矩阵和全部窗口。other 包含标量控制及其余指令。加速比取 m1 总周期除以目标总周期。没有以指令数或频率推算周期。

## 检验归档数据

在仓库根目录执行 `sha256sum -c v1/lmul/results/measurements.sha256` 即可校验两份汇总 CSV。重跑 KLU 还需要 HyperAI 上的外部数据和工具链。可通过 `KLU_FIXTURE` 指定另一份同布局的 KLU 目标文件目录。原始仿真轨迹、二进制和运行目录不随源码发布。
