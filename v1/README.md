# 基础 GmacS V1

本版从原生 Spatz S3 提交 `2eff86ace50f0c07ea6148f0f8c0cc99ecd9054e` 派生。面向 KLU 稀疏列更新，每条指令处理一个已经装入 VRF 的 Li、Lx 批次。保留 S3 的 VSLDU、除法和浮点流水配置。请同时参阅 [逐文件修改清单](CHANGES.md)。

## C intrinsic 接口

可以直接调用 [GmacS V1 C intrinsic](INTRINSICS.md)，由编译器分配基址、两个向量和浮点标量的寄存器。[kernel.c](kernel.c) 与原 kernel.S 的函数签名兼容。以下指令编码和汇编调用方式仍然有效。

## 操作语义

```c
// SEW = 32 或 64。Li 固定为 uint32_t 元素下标。
for (unsigned k = 0; k < vl; ++k) {
    uint32_t addr = base + (Li[k] << (SEW == 32 ? 2 : 3));
    T old = load_T(addr);
    T result = fma_T(-alpha, Lx[k], old);
    store_T(addr, result);
}
```

对应 RVV 的 `vsll.vi`、`vluxei32.v`、`vfnmsac.vf` 和 `vsuxei32.v`。四条核心操作折叠为一条，动态指令数在这个片段上减少 75%。这个比例不包含两条输入载入、vsetvli、指针推进和循环控制，也不等于运行时间收益。浮点采用 FPnew 的 FMADD、固定 RNE、单次舍入，按 KLU 消元方向减去乘积。正向累加可传入相反数。FP32 使用低 32 位，送入标量 FPnew 时补齐高 32 位。软件应提供合法浮点操作数。

## 32 位编码

| 位段 | 字段 | 含义 |
|---|---|---|
| 31..27 | fAlpha | 标量浮点源寄存器号 |
| 26..25 | 10 | V1 固定位 |
| 24..20 | vIndex | VRF 内的 32 位无符号元素下标 Li |
| 19..15 | xBase | 整数寄存器给出 X 的字节基址 |
| 14..12 | 100 | funct3 |
| 11..7 | vCoeff | VRF 内的浮点系数 Lx，只读，无 rd 或 vd 写回 |
| 6..0 | 1111011 | CUSTOM-3，0x7b |

`(word & 0x0600707f) == 0x0400407b`。汇编宏接收四个寄存器编号。公式为 `0x0400407b | (fAlpha<<27) | (vIndex<<20) | (xBase<<15) | (vCoeff<<7)`。SEW 和 VL 取自当前 RVV 状态。此地使用本项目自定义编码，需要随 RTL 一起更新软件。旧的预移位指令字不能替换此宏。

```asm
.include "gmacs_v1.inc"
# a7 = X, a1 = Li, a2 = Lx, a3 = AVL, fa5 = alpha
vsetvli t0,a3,e32,m1,ta,ma
vle32.v v8,(a1)
vle32.v v9,(a2)
gmacs_v1 17,8,9,15       # 0x7c88c4fb
```

[实际循环](kernel.S) 使用 a0、v8、v9、fa0，对应 `0x548544fb`。FP64 用 e32,mf2 装入 Li，再用 e64,m1 装入 Lx，保持相同 VL。代码中的两个标量 slli 仅推进 Li、Lx 指针。融合的是每元素的地址移位。无需提前打包或移位 Li。

```c
#include <stdint.h>
void gmacs_v1_f32(float *X, const uint32_t *Li, const float *Lx, uint32_t n, float alpha);
void gmacs_v1_f64(double *X, const uint32_t *Li, const double *Lx, uint32_t n, double alpha);
```

使用 RV32 ILP32D ABI。请在 v1 目录编译，或将 v1 加入汇编包含路径。汇编使用 .word，标准 objdump 可能只显示原始编码。

## 每批的硬件执行顺序

一条指令处理一个寄存器组，内部按 512 位 Lx 串行分段。第一步只执行一次，第 2 至 6 步按段重复，k 为段内下标。参见 [LMUL 实现与复测](lmul/README.md)。

1. Snitch 读取 xBase，浮点序列器以 fs2 读端口读取 fAlpha，等待相关标量浮点生产者。向量控制器在常规请求缓冲前识别 V1，等待已有向量指令退出。合法且非空的命令只登记一次访存和一次待完成写。
2. 独立后端借用原 VLSU 的两个 VRF 读口，采集 Li 和 Lx。每个源分别按 256 位字握手，可以重用前一批的向量寄存器。VRF 不保存移位下标、Gather 返回值或乘加结果。
3. 第 p 路处理 k = 4 × row + p。地址按 RV32 计算，FP32 以地址位 2 选择半字和 0x0f/0xf0 字节使能，FP64 使用 0xff。读请求真正获准时才记录地址与 Lx。
4. **Gather → MAC**。若该路没有更早的积压且 FPnew 可接收，返回当拍送入 MAC。若有背压，每个返回值保留在对应槽位，按序消费。四路各复用一个现有 FPnew，每路每次计算一个元素。
5. **MAC → Scatter**。结果进入每路深度为 4 的队列。该端口发完本批所有读请求后，有结果就可写回，其他端口可继续读。每个端口按读后写的请求次序识别响应，最后一个写响应到达后才释放本批。
6. 计数器满足 `ack ≤ wr ≤ prod ≤ mac ≤ rx ≤ rd ≤ 4`。每个端口的 TCDM 响应须按序、每个请求一次，最早下一拍返回。设计不依赖固定响应延迟。端口之间可以独立停顿。

## 软件契约和边界

- 配置为 S3，RV32、VLEN 512、ELEN 64、4 个 FPnew、4 个 64 位 TCDM 端口、256 位 VRF 字。要求 LMUL 为 1、2、4 或 8，vstart=0、vill=0、全激活。FP32 的 VL 为 0 到 16×LMUL，FP64 为 0 到 8×LMUL。组起始寄存器须按各自 EMUL 对齐。合法配置下 VL=0 直接结束，不发起访存。
- 非空时基址须按 4 或 8 字节对齐。错误配置或基址未对齐时触发非法指令。软件保证有效地址全部落在 TCDM 内，避免地址回绕，避免与后续输入别名。硬件不逐项做范围保护。
- **批内目标地址必须互异**。相同 bank 上的不同地址允许。重复目标应拆到不同批次，批间按写响应排序。操作不保证跨核原子性。
- 同时只有一个批次在途。V1 未加入描述符流、多批流水、双缓冲和跨批 Scatter-to-Gather 转发。没有扩展工具链助记符。重新生成 Snitch 的 riscv_instr.sv 时须保留 GMACS_V1 定义，测试会检查掩码。

## 复现

从仓库根目录运行以下命令。测试依赖 Linux、Python 3、libm、clang、llvm-objdump、RISC-V GNU ld、支持协程的 g++、Verilator，以及与当前 Verilator 版本匹配的 Snitch 仿真支持对象和 FESVR。仓库不携带预编译工具链。V1_WORK_VLT 可以指定已有的 work-vlt 目录，默认使用环境中 C 指向的集群目录下的 work-vlt。

```bash
# 在 PATH 中配置 RISC-V 工具链和 Verilator，设置 VERILATOR_ROOT 和 V1_WORK_VLT
bash s3/run.sh check
bash s3/run.sh elaborate  # 需要带 Slang 插件的 Yosys
bash v1/run.sh
# 已有 V1 仿真器时，可将 PAIR 设置为其路径，直接执行以下两项测试
# bash v1/run.sh "$PAIR"
# python3 v1/test_intrinsics.py "$PAIR"
```

每次测试生成独立的 build/gmacs-v1.* 目录，含 ELF、日志和 v1_custom.csv。复核日志可运行 `python3 v1/check_traces.py "$RUN_DIR"`，其中 RUN_DIR 指向本次测试的输出目录。C 接口的编译与测试方法见 [INTRINSICS.md](INTRINSICS.md)。

| 验证 | 本次观察 |
|---|---|
| 译码 | Snitch 包中 621 条 32 位模式，仅 V1 自身匹配 |
| fp32、fp32-banks | 每组 34 条融合指令，含 VL=0，两次连续访问同一批目标。每组核对 272 对读写，48 次 VRF 写均为输入 |
| fp64、fp64-banks | 每组 18 条融合指令，核对 72 对读写，20 次 VRF 写均为输入 |
| 上述四组结果 | 全部 128 个 X 元素逐位比对主机 fmaf/fma 参考值。按端口、地址、读写和字节使能核对请求次数，合计 688 对，VRF 中间写回为 0 |
| mixed | 16 个 VL。原生加法更新与 V1 减法更新抵消，再用原生 Gather 读回 |
| kernel32、kernel64 | 各处理 37 个元素，分别执行 3 和 5 条 V1，含 5 元素尾批，核对未触及的 3 个保护元素 |
| 非法输入 | e16、m2、FP64 基址偏移 4 均捕捉到目标指令的非法事件，零向量访存、零 VRF 写回 |
| 原生 RVV 对照 | 172 个相同 ELF 的状态、异常编码、带周期的指令、VRF 写和访存轨迹摘要均与 S3 一致。144 个成功、2 个预期非法、16 个非预期非法、4 个返回错误、6 个达到 250000 tick 限制 |

原生 RVV 对照来自独立的 S3 历史回归集。该集合与原始轨迹未打包。172 项一致仅表明本组测试没有新增回归。
