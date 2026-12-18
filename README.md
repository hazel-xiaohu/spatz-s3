# Spatz S3 + GmacS V4 Range + V1 LMUL 1/2/4/8

[LMUL 使用说明与 KLU 测量方法](v1/lmul/README.md) · [更新窗口](v1/lmul/results/samples.csv) · [完整 KLU](v1/lmul/results/full.csv)

V4 基于干净的 V3.1 提交 `42af454ee9`，在一条 Range 内允许两批更新同时执行。下一批可在旧批 Scatter 尚未完成时发起独立的 Gather 并送入 MAC。若命中旧批尚未确认的 X 地址，等待对应写确认后重新读内存，不做 Scatter-to-Gather 转发。沿用 [Range 指令及验证](v2/README.md) 和 [C 接口](v2/gmacs_range.h)，V2 程序可直接运行。

原 V1 基于原生 S3 的提交 `2eff86a`，加入基础融合指令。请先阅读 [指令定义与验证](v1/README.md)、[优化的 C intrinsic](v1/INTRINSICS.md) 和 [逐文件修改清单](v1/CHANGES.md)。以下综合数据及 s3/results 均为历史基线，未包含 GmacS V1、V2、V3、V3.1 或 V4 的面积或时序。

本仓库保存完整 Spatz 硬件源码快照。基于 Spatz 2972061d 与 Spatz VPU 3e39bfef，采用 S1_keep_div 的浮点流水配置和 S3 的 VSLDU 组合逻辑。处理器采用 RV32，VLEN 为 512 位，ELEN 为 64 位，有 4 个浮点单元和 4 个 64 位存储端口。

## 硬件目录

| 内容 | 路径 |
|---|---|
| 集群、互连、外设、配置、启动 ROM 和仿真平台 | [hw/system/spatz_cluster](hw/system/spatz_cluster/) |
| 双核集群的 S3 顶层 | [spatz_cluster_wrapper.sv](hw/system/spatz_cluster/src/generated/spatz_cluster_wrapper.sv) |
| Snitch 标量核心与测试环境 | [snitch](hw/ip/snitch/) 和 [snitch_test](hw/ip/snitch_test/) |
| 核心复合模块 | [spatz_cc](hw/ip/spatz_cc/) |
| 向量核、译码、控制器、VRF、VFU、VLSU 和 VSLDU | [hw/ip/spatz_vpu/hw/src](hw/ip/spatz_vpu/hw/src/) |
| VSLDU 并行前缀计数及桶形移位器 | [spatz_vsldu.sv](hw/ip/spatz_vpu/hw/src/spatz_vsldu.sv) |
| 向量核参数 | [spatz_pkg.sv](hw/ip/spatz_vpu/hw/src/generated/spatz_pkg.sv) |
| FPnew 与 DIVSQRT 的独立流水配置 | [fpnew_top.sv](hw/ip/fpnew/src/fpnew_top.sv) |
| 外部硬件 IP、接口和依赖 | [hw/ip](hw/ip/) |
| 单个向量核的综合顶层 | [s3/synth/top.sv](s3/synth/top.sv) |

保留了 Spatz 的 hw/ip、hw/system 结构。原先由 Bender 获取的 16 个依赖包按包名放在 hw/ip 下，包内沿用原有层次。含生成好的 iDMA RTL。依赖版本见 [provenance.tsv](s3/provenance.tsv) 和 [Bender.lock](Bender.lock)。每个包保留原许可证与版权声明，参见 [LICENSE](LICENSE)、[hw/LICENSE](hw/LICENSE) 和各 IP 的 LICENSE 文件。

## 使用 S3

在仓库根目录执行。已验证的文件清单使用相对路径，无需原机器的 Bender 缓存或重新下载 IP。

```bash
bash s3/run.sh check
bash s3/run.sh lint
bash s3/run.sh elaborate
bash s3/lockstep.sh
```

- check 用 SHA-256 检查 375 个仿真源文件及 161 个综合源文件，两组有重叠。修改 RTL 以后，该检查会报告相对快照的变化。
- lint 使用 [s3/sim.f](s3/sim.f) 和 Verilator 的 testharness 顶层。历史测试采用 Verilator 5.047 开发版。保留上游的非致命告警，包括分层组合数组的 ALWCOMBORDER 提示。
- elaborate 使用 [s3/read.ys](s3/read.ys) 和带 Slang 插件的 Yosys，检查 vector_top。可用环境变量 VERILATOR、YOSYS 指定工具可执行文件。
- lockstep 使用独立参考 VSLDU 和三组伪随机种子检查读写背压。需要 Verilator、Make 和 C++ 编译器。参考模块只参与此项测试。
- 集群仿真和向量核综合是两个不同的顶层。请按各自文件清单编译，避免递归编译所有 IP 产生重名模块。综合专用的 fpnew_opgroup_multifmt_slice.sv 仅移除了前端无法处理的 FP8 警告语句。

### 配置边界

已提交的生成 RTL 和文件清单定义 S3。计算核心使用 DISTRIBUTED，DMA 核心保留 BEFORE，DIVSQRT 单独使用 BEFORE。集群启用 XDivSqrt，向量包的 divsqrt_is_shared 为 0。S3 在 32 字节 VRF 字上使用五层并行前缀求和，并采用双字桶形移位器，未增加流水级。

上游的 HJSON、模板和 Makefile 用于保留其他硬件配置及生成逻辑。直接运行上游默认配置生成命令会覆盖已验证的 S3 设置。建议在独立分支中重新生成，随后使用 check 对比。仓库范围为硬件和相关验证文件，未包含完整软件 SDK、KLU 数据集、工具链、PDK 或构建缓存。

## 综合与结果

可选命令 `S3_EDA=/path/to/eda bash s3/run.sh ppa` 使用外部工具目录。目录下需要 cells.lib、oss-cad-suite/bin/yosys、oss-cad-suite/bin/yosys-abc、usr/bin/sta 及运行时依赖。输出写入新建的 build 子目录。原实验使用 Yosys 0.71+243、ABC、OpenSTA 2.0.17、Nangate45 typical 1.10 V 25 °C，目标周期 5 ns，输入和输出延迟各 0.25 ns。

| 版本 | 向量核面积 (mm²) | 全局数据到达 (ns) | Fmax (MHz) |
|---|---:|---:|---:|
| S1_keep_div | 1.636880 | 7.7871 | 127.98 |
| S3 | 1.607622 | 6.2877 | 158.35 |

[历史实验的原始汇总表](s3/results/) 仅反映单个 vector_top 的布局布线前静态时序，未计 Snitch、TCDM SRAM 或集群互连。此前 172 个 ELF 的逐周期对比没有新增回归，其中 146 项符合预期、20 项共同失败、6 项共同达到周期上限。测试结果不代表完整 RVV 合规认证。
