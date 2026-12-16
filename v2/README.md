# GmacS V2 Range

基线为干净版 V1 提交 `78c22501ae`。新增一条 GMACS.RANGE 指令，软件提供区间起点、元素数、X 基址及标量 alpha。硬件从 TCDM 直接读取原始 Li 和 Lx，逐批执行 `X[Li[k]] = fma(-alpha, Lx[k], X[Li[k]])`。保留原 V1 指令和向量参数接口。V2 的编码与早期固定寄存器的 FP64 Range 实验不同，软件需使用本版头文件重新编译。

## C 接口

```c
#include "gmacs_range.h"

// 软件负责选择列、确定区间、跳过对角项、读取 alpha 和处理依赖。
int update(float *X, const uint32_t *Li, const float *Lx,
           uint32_t begin, uint32_t end, float alpha) {
    if (end < begin) return -1;
    return __riscv_gmacs_range_f32(X, Li + begin, Lx + begin, alpha, end - begin);
}
```

- [gmacs_range.h](gmacs_range.h) 提供 FP32 和 FP64 两个入口。双精度使用 `__riscv_gmacs_range_f64`，Li 仍为 uint32_t 数组。成功返回 0，参数不合法返回 −1，长度为零不发指令。裸指令也支持零长度。
- KLU 中 GET_POINTER 已确定列的区间。仅在分配器保证 TCDM 布局且长度已知合法的热路径中使用 `gmacs_range_f32_unchecked` 或 `gmacs_range_f64_unchecked`。
- 输入无需预移位、重排、复制或写入描述符。软件仍要用标量运算将三处地址及长度编码到两个通用寄存器。编译器通过 r、r、f 约束选择三处寄存器。memory clobber 防止编译器跨越间接读写错误重排。一次调用无须设置 vl 或 vtype。
- S3 的 TCDM 窗口为 [0x100000,0x120000)。Li 自然对齐 4 字节，Lx 与 X 按元素大小自然对齐。所有 X 下标须由软件保证合法，且 X 不与输入重叠。同一批次内不可重复更新一个元素，不同批次可以重复。没有跨核原子性。调用时 vstart 必须为 0。

## 指令位段

| 字段 | 含义 |
|---|---|
| 31..27 | alpha 的浮点寄存器编号 |
| 26..25 | 11 |
| 24..20 | rs2，内容为 X 偏移及区间长度 |
| 19..15 | rs1，内容为 Li 和 Lx 起始偏移 |
| 14..12 | 100 |
| 11..7 | 0000W，W=0 表示 FP32，W=1 表示 FP64，无目的寄存器 |
| 6..0 | CUSTOM-3，0x7b |

匹配条件为 `(word & 0x06007f7f) == 0x0600407b`。所有偏移均以 TCDM 窗口起点为基准，单位为 4 字节。rs1[14:0] 为 Li，rs1[30:16] 为 Lx，rs2[30:16] 为 X，rs2[15:0] 为 n。其余位必须为零。FP64 的 Lx、X 偏移要求偶数。硬件拒绝非法保留位、越界输入区间、未对齐的 FP64 以及不支持的配置。软件在缩窄地址前负责检查真实指针，硬件不会扫描 Li 来保护 X。

## 单批数据流

1. 整条 Range 只登记一次在途访存和一次写操作。等待更早向量操作结束，锁存两个整数参数和 alpha。
2. 选择当前批的长度，FP32 上限 16，FP64 上限 8。四个物理端口读取 Li 和 Lx 的连续 64 位字。每路按请求授权和响应分别计数，按端口内有序响应匹配数据。32 位区间从高半字开始时会跨越额外一个字，首尾使用有效字节掩码。这个对齐字属于当前批。
3. 本批输入全部到齐后启动四路地址计算与 Gather。沿用 V1 的 Gather → FPnew → Scatter 两级旁路，固定 RNE。V2 不读写 VRF，不修改原生 vl 或 vtype。
4. 每路写响应计数追上读请求计数、四路均结束后，才复用同一个 Li/Lx 输入缓冲。若仍有元素，FP32 推进 Li/Lx 各 64 字节，FP64 分别推进 32/64 字节。最后一批完成时才发送整条指令的完成事件。
5. 不支持双缓冲、跨批预取或流水、跨列硬件调度、跨批转发。一个区间共享同一个 alpha。外层列间依赖仍由软件处理。

## RTL 修改清单

下表行号相对于 V2。Snitch 文件在 hw/ip/snitch/src，Spatz 文件在 hw/ip/spatz_vpu/hw/src。

| 文件 | 行号及改动 |
|---|---|
| riscv_instr.sv | 4–7，增加 RANGE 掩码。重新生成指令包时须保留 V1 和 V2 两项 |
| snitch.sv | 2785–2794，增加 Range 下发，开启第二个 GPR 读端口和相关性检查 |
| spatz_fpu_sequencer.sv | 81–82、501–505、667，复用浮点源等待和访存计数，把两个整数参数合并后传给向量侧 |
| spatz_controller.sv | 252–275，分离 V1 和 Range 合法性，检查输入跨度、精度及零长度 |
| spatz.sv | 673–676，传递新命令类型和 X/长度字段 |
| spatz_gmacs_v1.sv | 12–13、53–65、74–123，记录剩余长度、计算尾批、切换输入源。134–212，区分输入阶段和执行阶段，隔离应答，收齐 ACK 再推进 |
| spatz_gmacs_range.sv | 新增单缓冲输入模块。负责对齐、V1 与 V2 共用输入存储、四端口读请求及返回计数 |
| Bender.yml、s3/sim.f、s3/read.ys | 在共享后端前加入输入模块 |
| s3/sim.sha256、s3/synth.sha256 | 重新计算受影响文件的摘要，分别为 375、161 项 |

## 复测

从仓库根目录运行。请在 PATH 中配置 RISC-V 工具链、Verilator 和支持 Slang 的 Yosys，并将 VERILATOR_ROOT 和 V1_WORK_VLT 分别指向 Verilator 安装目录和已构建的 Snitch work-vlt 目录。后者提供仿真支持库和 FESVR。构建脚本沿用 V1 的目录前缀，使用当前分支的 RTL 生成完整集群仿真器。

```bash
bash s3/run.sh check
bash s3/run.sh elaborate
bash v2/test_stalls.sh
bash v1/run.sh
```

将 PAIR 设为上一步输出的 V1 work directory 中的 pair 可执行文件路径。请确认仿真器包含当前 V2 RTL。

```bash
python3 -B v1/test_intrinsics.py "$PAIR"
python3 -B v2/test_range.py "$PAIR"
```

- [test_range.py](test_range.py) 核对编码、原始访存地址、端口、字节使能、阶段顺序、V2 的零 VRF 写回和 libm 逐位参考。配套 [test_range.c](test_range.c) 与 [mixed.S](mixed.S) 覆盖 C 接口、零长度、尾批、跨批重复地址、非法参数及 V1/V2 交错执行。
- [range_stalls.sv](range_stalls.sv) 使用独立时序测试桩与延迟存储响应，仅供单元测试。完整集群测试使用真实 FPnew。
