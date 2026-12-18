当前支持 [m1、m2、m4、m8](lmul/README.md)，下文原有用例和历史测量使用 m1。

# GmacS V1 C intrinsic

本接口支持 GmacS V1 的 FP32 和 FP64 列更新，配套的汇编和 C 内核遵循相同的 RV32 ILP32D 调用约定。

## 数组入口

KLU 拥有连续的 Li 和 Lx 数组，使用按列处理的接口。传入未移位的 32 位索引、系数、标量和元素总数。调用方不需要先设置 VL 或自行分批。

```c
#include "gmacs_v1.h"

void update(float *x, const uint32_t *li, const float *lx,
            float alpha, size_t n) {
    __riscv_gmacs_update_f32m1(x, li, lx, alpha, n);
}
```

FP64 调用 `__riscv_gmacs_update_f64m1`，将 X、Lx 和 alpha 改为双精度，索引仍为 uint32_t。两个入口都可直接内联。完整示例见 [kernel.c](kernel.c)。

每批在同一个扩展汇编块中连续执行 vsetvli、vle32.v、vle32.v 或 vle64.v、GmacS。FP64 以 e64,m1 配置执行 32 位索引加载，索引 EMUL=1/2。编译器为两个临时向量分配寄存器，约束为 `=&vr`，VL 使用 `=&r`，防止提前覆盖仍需读取的输入。基址及标量沿用 r 和 f。memory、vl 和 vtype 声明了副作用。调用方必须提供有效的 TCDM 区间，保证每批目标互异。

非空时根据硬件返回的实际 VL 推进指针并扣减剩余元素。循环条件的分支预测提示使当前 Clang 把下一列排在循环之后，省去无条件跳转。该提示不改变零长度语义。此处仍需要空列检查和条件回边。换用其他编译器或选项时应重新核查反汇编。

## 已有向量寄存器输入的单批入口

当 Li、Lx 已由其他 RVV 计算产生时，可使用原有向量参数接口。通用入口无法保证调用瞬间的 VL、SEW 和 LMUL，保留了零长度保护和显式配置。

```c
#include "gmacs_v1.h"

void update(float *x, const uint32_t *li, const float *lx,
            float alpha, size_t n) {
    while (n) {
        size_t vl = __riscv_vsetvl_e32m1(n);
        vuint32m1_t idx = __riscv_vle32_v_u32m1(li, vl);
        vfloat32m1_t val = __riscv_vle32_v_f32m1(lx, vl);
        __riscv_gmacs_vf_f32m1(x, idx, val, alpha, vl);
        li += vl;
        lx += vl;
        n -= vl;
    }
}
```

头文件内联接口可独立使用。已有数组接口的调用方可以直接链接 [kernel.c](kernel.c)，它与旧 kernel.S 导出相同的两个函数名，链接时二选一。数组函数在返回前额外执行 fence rw,rw。

| 单批接口 | X 指针 | Li | Lx | alpha | vl |
|---|---|---|---|---|---|
| __riscv_gmacs_vf_f32m1 | float * | vuint32m1_t | vfloat32m1_t | float | size_t |
| __riscv_gmacs_vf_f64m1 | double * | vuint32mf2_t | vfloat64m1_t | double | size_t |

结果直接写回 X，函数返回 void。对每个活动元素执行 X[Li[k]] = fma(−alpha, Lx[k], X[Li[k]])，固定 RNE。Li 是未缩放的元素下标，FP64 的索引仍是 32 位。调用方应使用 vsetvl 返回的实际长度并准备足够的有效向量元素。单条指令仅处理一批，S3 上 FP32 最多 16×LMUL 项、FP64 最多 8×LMUL 项，零长度不发出融合指令。基础 V1 要求批内目标互异、自然对齐、位于 TCDM，不能依赖跨核原子更新。

## 向量参数入口的寄存器分配

[gmacs_v1.h](gmacs_v1.h) 使用始终内联的 C 函数和扩展汇编约束。调用处直接传值，无需指明编号，编译器能看到所有输入和内存副作用。项目自定义的 __riscv_gmacs_* 名字由该头文件提供，未向上游 GCC/LLVM 增加 builtin 或修改工具链。

| C 实参 | 约束 | 编码位置 |
|---|---|---|
| x | r | rs1，19..15 |
| li | vr | rs2，24..20 |
| lx | vr | rd 字段，11..7，仅读 |
| alpha | f | rs3，31..27 |
| vl | r | vsetvli 的 AVL 输入 |

- Clang 集成汇编器可直接编码 .insn r4 中的向量名。当前 GNU as 只接受相应位置的整数或浮点寄存器拼写，故 GCC 路径在汇编阶段把编译器选择的 vN 转换成同编号的编码字段。该映射不生成搬运指令，不占用对应 xN 寄存器。
- 内联块先发出 vsetvli，保证正确的 SEW、LMUL 和 VL。vl、vtype clobber 告知编译器后续原生向量指令要重新建立配置。显式检查零长度，避免常量零使用 x0 时改变 AVL 含义。memory clobber 约束编译器对间接读写的重排。
- 每次非空调用有一条融合指令。零长度判断和重设 vsetvli 可能比手写循环多出指令。此实现不自动识别普通 C 稀疏循环，也不保证与手写汇编等周期。

## 编译和复测

```bash
# 从仓库根目录执行，先设置工具链 PATH 和指向 V1 集群仿真器的 PAIR
mkdir -p build
export TMPDIR="$PWD/build"
flags="-std=c11 -march=rv32imafdv -mabi=ilp32d -mcmodel=medany -mno-relax -O3 -ffreestanding"
clang --target=riscv32-unknown-elf $flags -c v1/kernel.c -o build/kernel-clang.o
riscv64-unknown-elf-gcc $flags -c v1/kernel.c -o build/kernel-gcc.o
python3 v1/test_intrinsics.py "$PAIR"
```

仿真器可用 `bash v1/run.sh` 构建。将环境变量 PAIR 设置为该次构建生成的 build/gmacs-v1.*/pair 的实际路径。测试使用 Clang 20.1 集成汇编器及 GCC 16.1 配套 GNU as。其他版本、Clang 外部汇编模式和其他目标配置未经验证。

[test_intrinsics.c](test_intrinsics.c) 同时覆盖数组循环及两组独立的单批调用。通过不同 VL 的两次融合指令之后再次以完整 VL 执行原生 RVV 存储，并核对结果。初始化循环用编译器屏障避免 Clang 合并为当前 S3 上会触发非法指令的 vid.v，此限制只作用于测试夹具。

[test_intrinsics.py](test_intrinsics.py) 为两种位宽和两个优化级分别构建 ELF，检查仿真退出状态，并从执行轨迹提取实际寄存器字段和指令计数。输出位于独立的 build/intrinsics.* 目录，包括 registers.csv、反汇编和原始日志。标准 objdump 可能将 GmacS 显示为 unknown，以执行指令位段为准。

## 本次实测

Clang 20.1 和 GCC 16.1 分别以 -O2、-O3 运行 FP32、FP64，8 个 ELF 全部通过，共执行 416 条融合指令。每个 FP32 ELF 执行 67 条，FP64 执行 37 条。37 元素数组覆盖多批和尾批，另对 0 至 VLMAX 的每种长度连续调用两次向量接口，再调用两次指针接口逆向更新。测试会核对快速路径每条融合指令前的三条机器码及两个加载目标与 GmacS 源寄存器的对应关系。

| 编译器与调用点 | xBase | vIndex | vCoeff | fAlpha | 机器码 |
|---|---|---|---|---|---|
| Clang 数组循环 | a0 | v8 | v9 | fa0 | 0x548544fb |
| Clang 双调用 A | a0 | v10 | v8 | fa0 | 0x54a5447b |
| Clang 双调用 B | a1 | v11 | v9 | fa1 | 0x5cb5c4fb |
| GCC 数组循环 | a0 | v1 | v2 | fa0 | 0x5415417b |
| GCC 双调用 A | a0 | v4 | v1 | fa0 | 0x544540fb |
| GCC 双调用 B | a1 | v2 | v3 | fa1 | 0x5c25c1fb |

表中分配是本次反汇编和 RTL 执行记录的结果。改变编译器、优化级、调用约定或周围代码后，寄存器编号可以变化。
