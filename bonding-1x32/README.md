# 1×32 eDRAM 阵列测试

本仓库为 AXU5EVB-E（`xczu5ev-sfvc784-2-i`）与 **母版_1x32** 实现纯 PL 测试逻辑，以及 Python UART 命令行工具。依据 [Verilog 实现指导](FPGA-instruction/FPGA-Verilog实现指导.md)、[引脚规划](FPGA-instruction/fpga_pin_plan.csv) 和 [单元地址表](FPGA-instruction/cell_address_map.csv) 编写；UART 底层复用 `../no-bonding` 的收发模块，Vivado 流程参考其 project-mode Tcl。

支持指定单元写 0/1、单次读、写一次后按固定周期连续读、ABORT、状态查询、原始 ADC 窗口抽取和 CSV 记录。默认实验为 **写一次、每 1 ms 读一次、持续 120 s**。标准版控制时钟 100 MHz，ADC 连续 50 MHz。降频 R2W 调试版见下文。UART **1,000,000 baud、8N1、无流控**。

**已于 2026-12-13 使用本机 Vivado 2018.3 完成目标器件的仿真、综合、布局布线和 bitstream 生成。** 2 ns/9 ns 两端点的 UART 系统仿真及 PC 解码核对通过，序列器、ADC、FIFO、协议解析和异常退出自检通过；实现后的 setup/hold 时序检查通过，具体结果见第 3 节。尚未下载 FPGA 或验证实板。尤其 WRITE 的 60 ns 数字命令不代表 U34 输出的 WWL 已满足 <80 ns；正式短脉冲测试必须先测实际 WWL/WBL/RBL。代码复位后不 arm，PC 操作需要显式传入 `--hardware-confirmed`。

## 目录

- `rtl/`：SystemVerilog 源码；顶层 `top_edram.sv`。
- `constraints/`：完整引脚约束与 ADC 外部时序约束。
- `vivado/`：工程配置、源码清单、分阶段构建 Tcl。
- `pc/`：串口命令、协议编解码、示例计时配置。
- `sim/`：序列器、ADC、异常和串口系统自检仿真。
- `scripts/`：CSV 对照检查与自动仿真入口。
- `tests/`：PC 协议与数据记录测试。
- `FPGA-instruction/`：原始规格和网表证据，保留原样。
- `build/`、`captures/`：构建及实测输出，已加入 `.gitignore`。

## 1. 接线与测试前提

FPGA 与母版的**信号和地线**按下表逐根连接杜邦线，共 **26 根数字信号线、3 根地线**；电源接法见本节后面的供电说明。左侧使用开发板上的 **J15** 丝印位号，右侧使用母版上的 **J3、U33、J7** 丝印位号；点号后为该接口的**物理针号**。例如 `J15.3 → J3.13` 表示开发板 J15 的第 3 脚接母版 J3 的第 13 脚，表中不使用 XDC 的芯片封装球号。

接线前先找到各接口的 **1 脚标记**，再核对针序和观察方向。J15 是双排 40 针接口，奇数脚、偶数脚分列排列，同一列相邻针号相差 2；不要把一整列当作 1、2、3 顺序数。下表是分线连接，不能将开发板 J15 与母版任一接口整排直接相插。

| FPGA 开发板引脚（丝印位号.物理针号） | PCB 母版引脚（丝印位号.物理针号；信号） |
| --- | --- |
| J15.1 | J3.14（0V，共地） |
| J15.3 | J3.13（ADC_CLK_FPGA，采样时钟） |
| J15.5 | J3.1（ADC_D0，数据最低位） |
| J15.6 | J3.2（ADC_D1） |
| J15.7 | J3.3（ADC_D2） |
| J15.8 | J3.4（ADC_D3） |
| J15.9 | J3.5（ADC_D4） |
| J15.10 | J3.6（ADC_D5） |
| J15.11 | J3.7（ADC_D6） |
| J15.12 | J3.8（ADC_D7） |
| J15.13 | J3.9（ADC_D8） |
| J15.14 | J3.10（ADC_D9） |
| J15.15 | J3.11（ADC_D10） |
| J15.16 | J3.12（ADC_D11，数据最高位） |
| J15.17 | J3.15（ADC_OTR，超量程标志） |
| J15.18 | J3.17（ADC_PDWN，掉电控制） |
| J15.19 | U33.1（A0，地址最低位） |
| J15.20 | U33.2（A1） |
| J15.21 | U33.3（A2） |
| J15.22 | U33.4（A3） |
| J15.23 | U33.5（A4，地址最高位） |
| J15.24 | U33.6（ENW，低有效） |
| J15.25 | U33.7（WRITE，高有效） |
| J15.26 | U33.8（DATA，写入的 0/1） |
| J15.27 | U33.9（ENR，低有效） |
| J15.28 | U33.10（READ，低有效） |
| J15.29 | J7.1（POWER_GOOD，电源就绪） |
| J15.37 | J3.16（0V，共地） |
| J15.38 | J7.2（0V，共地） |

表格与 [fpga_pin_plan.csv](FPGA-instruction/fpga_pin_plan.csv) 的线束分配一致；J15 物理针序见 [开发板用户手册](FPGA-instruction/AXU5EVB-E开发板用户手册.pdf#page=42) 第 41～42 页，母版信号已与仓库中的 PCB 网表核对。表中已包含当前程序必需的 `POWER_GOOD`，它需连续稳定约 10 ms，同时等待 ADC 启动后，FPGA 才允许 ARM。

电脑另用 USB 线连接开发板的 **PL UART** 接口发送命令，用 **JTAG** 接口下载 bitstream；复位使用板载 **PL_KEY1** 按键。板载晶振、UART 芯片和按键已在开发板内部连接，无需接到母版。

控制/ADC 数字接口使用 **3.3 V（LVCMOS33）**；模拟的 −1 V、+3 V、+0.5 V、AFE ±5 V 由母版供电电路提供。本表只连接信号和地，母版按自身供电方案上电；不要将 J15 的电源针直接接到母版信号针。U33.11/.12 未连接，不能当作地线使用。J1 的 RWL/0V 不可用跳线帽短接；RWL 接 TIA，FPGA 不驱动。

**母版供电必须另行连接，以上信号接线不会自动给母版供电。** 按当前 PCB 网表且电源器件完整焊接的设计，外部需要提供 **+5 V、+3.3 V 和公共地**：

- 外部 +5 V 接母版 **J4.1**，给模拟前端、模拟开关及板上电源转换电路供电。
- 外部 +3.3 V 接母版 **J4.3**，给 ADC 和 POWER_GOOD 上拉等电路供电。
- 外部电源的公共 0 V 接母版 **J4.2 / J4.4**，并保持母版与 FPGA 的共地连接。

母版从 +5 V 经 U24（TPS63700）产生负压前级，再经 U25/U26（LT3094）产生 AFE −5 V、−1 V；U27/U28（LT3042）从 +5 V 产生 +3 V、+0.5 V；AFE +5 V 经 R27（0 Ω）由 +5 V 引入。因此正常使用这套板上电源电路时，不需要再外接 −5 V、−1 V、+3 V 或 +0.5 V。J2、J5、J6 上的这些电源脚属于同名网络的引出/测量点，不要将其他电源直接并联到板上稳压器输出。

**使用开发板供电的可选接法：** J15 的专用电源针可作为上述 +5 V / +3.3 V 的来源，但须先核实开发板剩余供电电流、母版实测电流与启动浪涌，以及线束压降。开发板手册确认了引出电压，未给出本接法可用的剩余电流预算；当前尚未验证开发板能否稳定带动整块母版。初次调试宜使用可限流的独立双路电源测量母版耗电。

| FPGA 开发板电源引脚（丝印位号.物理针号） | PCB 母版电源引脚（丝印位号.物理针号；电压） |
| --- | --- |
| J15.2（+5 V） | J4.1（5V） |
| J15.39（+3.3 V） | J4.3（3V3） |

采用上述可选接法时，前面接线表的三根地线仍需连接；J4.2/.4 与母版 J3、J7 的 0V 是公共地。电源脚属于开发板固定电源网络，不需要修改 XDC 或重新生成 bitstream。普通空闲 GPIO 不可用作母版电源，也不要并联 GPIO 供电。开发板供电与独立外部电源两种方案应择一，不能同时将两套电源并联到母版的同一电源网络；开发板自身的 12 V 输入也不能接到母版 J4。

上电后先测母版 J4.1（+5 V）、J4.3（+3.3 V）、J5.1（−5 V）、J5.3（−1 V）、J6.1（+3 V）、J6.3（+0.5 V）对公共地的电压，再测 J7.1（POWER_GOOD，正常应为接近 +3.3 V）。即使未插 eDRAM 子板，ARM 仍要求该 POWER_GOOD 连续为高约 10 ms；未就绪时 UART 返回 `NOT_READY`。

先断开 eDRAM 子板，确认电源、共地、ADC 基线和时钟，再用等效负载测实际开关波形。详细模拟检查步骤见指导文件第 7、12 节。公用 WWL 可能扰动其他 31 个单元，因此本实现按单个目标单元测试，不能将逐列写入视为任意 32 位字的可靠存储。

单元号是母版 `WBLn/RBLn` 的编号：0～11 映射到地址 11～0，12～31 保持原号。PC 拒绝越界 cell；RTL 也检查完整命令字节，不会将 32 截断为 0。

## 2. 创建 Vivado 工程与仿真

安装包含 Zynq UltraScale+ 目标器件支持的 Vivado。在 Vivado Tcl Console 中切换到仓库根目录（Windows 路径可用正斜杠）：

```tcl
cd E:/Files/SEC-Lab/eDRAM/FPGA-code/bonding-1x32
source vivado/run_project_mode.tcl
```

本机已验证的 Vivado 2018.3：`E:/App/AMDDesignTools/vivado2018/Vivado/2018.3/bin/vivado.bat`。补装 **Zynq UltraScale+ MPSoC 正式器件支持** 后，`get_parts -quiet xczu5ev-sfvc784-2-i` 已能返回目标器件，Synthesis/Implementation 许可检查及完整构建均通过。仅安装其他 UltraScale+ 系列或 Zynq MPSoC ES 器件包不足以构建本工程；主脚本会在创建工程前检查目标器件是否可用。

更新后的开发板手册中，AXU5EVB-E 是开发套件名称，ACU5EV 是核心板名称；对应芯片为 `XCZU5EV-2SFVC784I`，Vivado 使用 `xczu5ev-sfvc784-2-i`，现有工程的器件设置正确。

默认依次运行 `project sources constraints simulate`，生成工程在 `build/vivado/edram_bonding_1x32/`。仿真顶层是 `tb_system`，直接测试纯逻辑 core，检查串口、七周期 ADC 模型和操作时序。查看仿真控制台是否出现 `PASS tb_system`；UART 输出同时写入仿真工作目录的 `uart_output.hex`。脚本不连接 Hardware Manager，也不自动下载。

只建工程、不运行仿真：

```tcl
set ::EDRAM_VIVADO_STAGES {project sources constraints}
source vivado/run_project_mode.tcl
```

运行综合作初步器件兼容性检查：

```tcl
set ::EDRAM_VIVADO_STAGES {project sources constraints synth}
source vivado/run_project_mode.tcl
```

阶段支持 `project sources constraints simulate synth impl bitstream`，`all` 表示全部；也接受逗号分隔字符串。`EDRAM_VIVADO_*` 既可用 Tcl 全局变量，也可用环境变量设置。常用参数：`STAGES`、`PROJECT_DIR`、`JOBS`（默认 4）、`RECREATE`（默认 0）、`VALIDATE_ONLY`（默认 0）。修改后再次 source 即可。工程名称、器件和顶层在 [vivado/config.json](vivado/config.json)。

`RECREATE=1` 仅允许删除仓库 `build/` 下的子目录；默认复用已有工程。源码或配置变化后请重新综合，不要下载以前残留的 bitstream。

## 3. ADC 时序约束与 bitstream

本实现通过 MMCME4_BASE 将 200 MHz 生成相关的 100 MHz/50 MHz，经 BUFG 分配；ODDRE1 转发 50 MHz 时钟。MMCM 原语接口参考 [AMD UG974](https://docs.amd.com/r/2024.2-English/ug974-vivado-ultrascale-libraries/MMCME4_BASE)。ADC 总线与 OTR 在内部 50 MHz 的**下一个上升沿整体捕获上一拍 ADC 输出**，再传到相关的 100 MHz 域，以整周期 20 ns 接收窗口覆盖外部 2～9 ns 延迟及 FPGA I/O 路径。ADC 仍在每个上升沿连续采样；接收端多等待半周期不会改变采样率。代码不会对 ADC 每一位做两级异步同步。

需要为实际线束确定以下外部往返延迟，单位 ns，不能直接使用 ADC 3.5 ns 典型值充当最坏边界：

```text
min = FPGA 时钟输出端到 ADC 的最小延迟 + ADC tPD_min + 数据返回最小延迟
max = FPGA 时钟输出端到 ADC 的最大延迟 + ADC tPD_max + 数据返回最大延迟
```

对于当前计划的 **每根 5～10 cm 杜邦线**，仓库提供了初次调试配置：

```tcl
# 在 Vivado Tcl Console 直接执行；无需先 cd，也不需要连接 FPGA 才能构建。
source E:/Files/SEC-Lab/eDRAM/FPGA-code/bonding-1x32/vivado/build_dupont_5_10cm.tcl
```

该入口设置 **min=2.0 ns、max=9.0 ns**，依次创建/打开工程、加入源码和约束、分别以 2 ns/9 ns 外部延迟运行系统仿真、综合、布局布线、检查时序并生成 bitstream。默认复用工程，不删除项目，不自动下载 FPGA。完整入口见 [build_dupont_5_10cm.tcl](vivado/build_dupont_5_10cm.tcl)。如需改变并行任务数，可在 source 前设置 `set ::EDRAM_VIVADO_JOBS 4`。

**这是基于假设的初始预算，不是实测或厂商保证的整套接口指标。** 估算组成如下：

- ADC 本体：AD9235 Rev.D 第 5 页 Figure 2 标注 tPD=2～6 ns；第 4 页表格的 3.5 ns 为典型值，输出延迟测量条件为每位负载 5 pF、50% 电平交叉点。见 [官方数据手册](https://www.analog.com/media/en/technical-documentation/data-sheets/AD9235.pdf)。
- 杜邦线：假设传播延迟约 5～7 ps/mm，每根 50～100 mm 为约 0.25～0.70 ns；时钟去程加数据回程为约 0.50～1.40 ns。5～7 ps/mm 是工程估算假设，不是已取得的杜邦线厂家规格。
- 两块 PCB 的时钟去程与数据回程总传播延迟，暂假设不超过 1.0 ns。作为量级参考，FR4 常见约 140～180 ps/in，即 5.5～7.1 ps/mm；1 ns 约对应累计 14 cm 的保守走线预算。现有网表未提取线长，这一项尚未核实。参考 [SiTime AN10002](https://www.sitime.com/support/resource-library/application-notes/an10002-termination-recommendations-single-ended)。
- 上界预留额外 0.6 ns：`6.0 + 1.4 + 1.0 + 0.6 = 9.0 ns`。下界保守采用 2.0 ns，不把正的线缆/PCB 传播延迟计入下界。

这 0.6 ns 预留不能证明任意杜邦线负载、振铃或串扰都已覆盖；如 PCB 路径超过假设、线长增加或波形稳定更慢，需要更新预算。尽量缩短时钟线并靠近地线，数据线尽量等长，并连接足够的共地回流线。指导文件中的下降沿捕获是初始尝试建议；实际 STA 显示它在此预算下不满足 setup，因此当前实现改为下一个上升沿接收，保留 2～9 ns 约束。若脚本报告时序失败，不应缩小 max 来绕过检查。

以预算范围运行的功能仿真使用理想 FPGA 时钟/I/O，只验证这些延迟假设下的功能与标签；FPGA 实际路径由实现后的 STA 检查，模拟波形与杜邦线信号完整性仍需上板验证。每次仿真的 PASS 和 UART 日志分别保存在工程 `reports/` 下。

已有测量或更准确的预算时，也可以手工指定，替换上面的初始配置：

```tcl
# 将下面两行右侧分别填为实际确定的数字（ns）：
# set ::EDRAM_ADC_DELAY_MIN <实际最小值>
# set ::EDRAM_ADC_DELAY_MAX <实际最大值>
set ::EDRAM_VIVADO_STAGES {project sources constraints synth impl bitstream}
source vivado/run_project_mode.tcl
```

缺少这两个值时，脚本允许仿真/探索性综合，但拒绝实现及生成 bitstream。数值、初始预算说明及直接的 `set_input_delay` 命令会写入工程内的 `adc_budget.xdc`，重开 `.xpr` 后仍可使用。若配置了延迟预算，仿真阶段自动检查 min/max 两个端点；未配置时按默认 4.2 ns 功能模型运行。Tcl 显式设置优先于同名环境变量。手工建工程应将 `board.xdc`、`adc_timing.xdc` 设为 NORMAL，将生成的 `adc_budget.xdc` 设为 LATE，使输入延迟在转发时钟定义后生效。Vivado 2018.3 的 XDC 中不使用 `if` 控制流；仅添加 board XDC 不够。

ADC generated clock 以转发端口为参考，input delay 参考上升更新沿，下一上升沿接收由相关时钟关系表达。ADC 路径没有 false path。异步 UART、按键和 PG 单独处理。这里给出约束模型，不能替代实际外部延迟确认；修改时钟/捕获方案后应重新验证标签与时序。

脚本布局布线后生成 `reports/` 下的 timing、clocks、clock_interaction、CDC、DRC 报告，以及专门的 `adc_max.rpt`（setup）和 `adc_min.rpt`（hold），并检查全设计及 13 根 ADC 输入逐条路径的 setup/hold slack；失败或找不到 ADC 时序路径时拒绝继续。还需人工检查未约束路径、CDC、控制 GPIO 的布线延迟/偏斜和电气 DRC。控制 GPIO 是外部开关的异步控制，没有下游同步接收时钟；脉宽和模拟建立时间必须在 pad 上测量。

生成文件为 `build/vivado/edram_bonding_1x32/top_edram.bit`。用 Hardware Manager → Open Target → Program Device 下载到 PL。该 `.bit` 用于 JTAG 临时下载，不是完整的上电启动镜像。

2026-12-13 完整构建使用上述 2～9 ns 初始预算：全设计最差 setup slack 为 **+4.858 ns**、hold slack 为 **+0.010 ns**，13 根 ADC 输入最差 setup/hold slack 分别为 **+5.905 ns / +4.213 ns**，均无失败端点。内部寄存器没有缺失时钟或未约束端点，CDC 报告没有 Unsafe/Unknown 路径。控制 GPIO 和 UART 等输出没有下游同步时钟，报告中的输出延迟提示仍需结合前述实板波形检查理解。

DRC 和 bitstream 生成检查结果为 **0 Errors、1 Warning（PDRC-153）、0 Critical Warnings**。已核查布线网表：布局器为报文缓存的高扇出使能自动插入 BUFGCE，输出负载为 1011 个寄存器 CE 引脚，没有寄存器时钟引脚；这一用法触发了门控时钟提示。保留原始警告供复核，核查日志为 `build/inspect_fifo_clock_leaf.log`，未降低 DRC 严重级别或放宽时序约束。

可重新运行的完整 PowerShell 批处理命令如下，退出码应为 0，日志末尾应出现 `Bitgen Completed Successfully` 和 `eDRAM flow complete`：

```powershell
& 'E:/App/AMDDesignTools/vivado2018/Vivado/2018.3/bin/vivado.bat' -mode batch -source vivado/build_dupont_5_10cm.tcl -log build/vivado_2018_3.log -journal build/vivado_2018_3.jou
```

已生成的工程入口是 `build/vivado/edram_bonding_1x32/edram_bonding_1x32.xpr`，本次 `.bit` 大小为 7,797,805 字节。完整 Vivado 日志在 `build/vivado_2018_3.log`，两端点仿真的 PASS 标记、UART 字节和时序/CDC/DRC 报告均在工程的 `reports/` 目录。生成成功只证明该预算下的数字实现通过，2～9 ns 仍需用真实线束确认。

### 降频 R2W 调试版

降频版的控制时钟为 **20 MHz**，ADC 采样时钟为 **10 MHz**。控制 tick 为 **50 ns**，ADC 每 **100 ns** 采样一次。默认读写各 6 个控制周期，即 **300 ns** 命令脉宽，可用于观察写驱动建立和读出饱和。正式短脉冲实验仍使用标准版。`status` 应报告 `ctrl_hz=20000000`、`adc_hz=10000000` 和 `baud=1000000`。

从仓库根目录在 Vivado Tcl Console 执行：

```tcl
set ::EDRAM_VIVADO_CLOCK_PROFILE slow
source vivado/build_dupont_5_10cm.tcl
```

调试版生成在 `build/vivado/edram_bonding_1x32_20mhz_10mhz/top_edram.bit`。标准版的 `EDRAM_VIVADO_CLOCK_PROFILE` 为 `standard`。PC 脚本从 `STATUS` 获取实际控制频率，默认重复间隔和总时长仍为 1 ms 和 120 s。JSON 中显式指定的 `period_ticks`、`duration_ticks` 按原始 tick 使用。降频复测时可省略这两个字段，或用 `--period-us`、`--seconds` 指定物理时间。

### 1 µs 写脉冲调试版

控制时钟 **16 MHz**，ADC 采样时钟 **8 MHz**，UART **1 Mbaud**。默认 WRITE 为 16 个控制周期，即 **1 µs**。READ 为 5 个控制周期，即 **312.5 ns**，接近上一版调试固件的 300 ns。ADC 每 **125 ns** 采样一次，时间戳每个控制 tick 为 **62.5 ns**。WWL 的实际 +3 V 平台以示波器测量为准。

从仓库根目录在 Vivado Tcl Console 执行：

```tcl
set ::EDRAM_VIVADO_CLOCK_PROFILE write_1us
source vivado/build_dupont_5_10cm.tcl
```

生成文件为 `build/vivado/edram_bonding_1x32_16mhz_8mhz_write_1us/top_edram.bit`。下载后用 `status` 核对 `ctrl_hz=16000000`、`adc_hz=8000000` 和 `write_cycles=16`。PC 脚本按板端报告的频率选择各版本的默认脉宽。使用本版默认值时省略 `--config`，或在自定义配置中省略 `write_cycles` 和 `read_cycles`。

## 4. 安装 PC 工具

建议 Python 3.10 或更新版本。以下命令在仓库根目录的 PowerShell 运行：

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe pc/edram_uart.py ports
.\.venv\Scripts\python.exe pc/edram_uart.py --port COM7 ping
.\.venv\Scripts\python.exe pc/edram_uart.py --port COM7 status
```

下面示例简写为 `python`；也可继续使用虚拟环境 Python 的完整路径。替换 `COM7` 为实际 PL UART 端口。Linux 可使用 `/dev/ttyUSB0` 等端口。只允许一个程序占用该串口，关闭其他串口终端。固件默认 1 Mbaud；PC 的 `--baud` 必须与 `rtl/edram_pkg.sv` 的 `BAUD` 相同，修改波特率需重新生成 bitstream。

## 5. 发送测试命令

可以先填写所有选项，再填写操作所需的 `cell`、`bit`，最后填写操作名。用 `python pc/edram_uart.py --help run` 查看某个操作支持的选项。原有顺序仍可使用。

确认实物接线和模拟波形后，分别写 1、写 0 或单次读：

```powershell
python pc/edram_uart.py --port COM7 --hardware-confirmed 0 1 write
python pc/edram_uart.py --port COM7 --hardware-confirmed 0 read
python pc/edram_uart.py --port COM7 --hardware-confirmed 11 0 write
python pc/edram_uart.py --port COM7 --hardware-confirmed 11 read
```

每次 write/read/run 会先提交并验证计时配置，再 ARM，再执行；CONFIG 会清除之前的 armed 状态。`--hardware-confirmed` 是操作者对硬件实测前提的明确确认，不是软件对模拟波形的认证。未上电稳定会返回 `NOT_READY`，未 arm 会返回 `NOT_ARMED`。

给 `read` 或 `write` 加 `--all` 时，省略 `cell` 参数。`write --all` 仍需指定写入值，32 个 cell 都写同一个 bit。

```powershell
python pc/edram_uart.py --port COM7 --hardware-confirmed --capture-root "captures/exp01" --all read
python pc/edram_uart.py --port COM7 --hardware-confirmed --capture-root "captures/exp01" --all 1 write
```

批量操作按硬件地址 0 至 31 发送，对应 cell 11 至 0、再到 12 至 31。相邻命令的发送时间间隔为 1 秒，且收到上一个操作的 DONE 后才会继续。每个 cell 开始时，终端会输出一行操作、cell 编号和硬件地址。每批共用一个捕获目录，`metadata.json` 的 `operations` 逐项记录地址、cell、ACK 和 DONE。发生错误或按 Ctrl+C 时停止批次，已采集的记录会保存。

对单元 0 写 1 后，不再重写，以 1 ms 周期读 120 s：

```powershell
python pc/edram_uart.py --port COM7 --hardware-confirmed --seconds 120 --period-us 1000 --raw-every 100 --out captures/cell0_one_120s 0 1 run
```

写 0 对照实验独立执行：

```powershell
python pc/edram_uart.py --port COM7 --hardware-confirmed --seconds 120 --period-us 1000 --raw-every 100 --out captures/cell0_zero_120s 0 0 run
```

`run` 在写入释放结束时记录 `write_end`，实验结束目标为 `write_end + duration_ticks`。首次读发生在建立/基线等待之后，后续 pulse 按绝对时间加 period 调度；结束目标之后不再发新读脉冲。它测量的是这一重复读取条件下的保持/读扰动表现。

指定配置文件：

```powershell
python pc/edram_uart.py --port COM7 --config pc/config.example.json configure
python pc/edram_uart.py --port COM7 --hardware-confirmed --config pc/config.example.json --seconds 120 12 1 run
```

未给出的 JSON 字段使用默认值；可只写需要覆盖的字段。命令行 `--seconds`、`--period-us`、`--raw-every` 优先于 JSON。全部时间计数为控制时钟周期，标准版、300 ns 调试版和 1 µs 写脉冲调试版的每 tick 分别为 10 ns、50 ns、62.5 ns。一个 ADC 采样间隔为 2 ticks。

主要配置及默认值：标准版 WRITE/READ 各 6 cycles（60 ns），300 ns 调试版各 6 cycles，1 µs 写脉冲调试版 WRITE/READ 分别为 16/5 cycles，隔离/地址/接零各 20，写数据建立/保持/主动回零各 50，读基线 40，读恢复 80，脉冲前 4 点、从脉冲开始及之后 12 点，每 100 次读保留一组原始窗口（pulse 0 始终保留，`raw_every=0` 则全部关闭）。完整字段见 [config.example.json](pc/config.example.json)。原始窗口从 `pulse_tick - 2*pre_samples` 起，到 `pulse_tick + 2*post_samples` 前结束。

PC/FPGA 均拒绝零时长、超过对应版本的 WRITE 上限（前两版 7 cycles，1 µs 写脉冲调试版 16 cycles）或 READ 上限（7 cycles）、超过 32 点窗口、建立/恢复时间不足、周期不足 2000 ticks 或不足以容纳采集窗口、持续时间小于周期等配置。周期可设得比串口承载能力更快，但这会触发 FIFO 满并停止，不能用来获得无损高速记录。

中止与复位：

```powershell
python pc/edram_uart.py --port COM7 abort
python pc/edram_uart.py --port COM7 disarm
```

正在 run 的同一终端按 Ctrl+C 时，工具会发送 ABORT 并等待安全退出与数据排空。另一个程序不能同时打开串口；需先释放端口。ABORT/DISARM 撤销 arm，并请求有序退出。串口断开不会自动终止实验；重新连上后可 ABORT，或按 PL_KEY1 强制复位。强制复位/PLL 失锁会立即恢复数字安全值，不等待写保持顺序，当前实验应视为无效。

## 6. 结果文件与判读

`write`、`read` 和 `run` 支持 `--capture-root`。可以先创建实验根目录并存放硬件配置记录，再让多条测试命令共用这个根目录。每次执行都会创建一个独立的 `YYYYMMDD_HHMMSS_ffffff` 子目录。

```powershell
python pc/edram_uart.py --port COM7 --hardware-confirmed --capture-root "captures/exp01" 0 1 run
python pc/edram_uart.py --port COM7 --hardware-confirmed --capture-root "captures/exp01" 0 0 run
```

`--out` 可直接指定单次测试的输出目录，该目录必须尚未创建。两个输出参数只能选一个，都省略时保存到 `captures/时间戳/`。每次测试的输出文件包括：

- `results.csv`：每次读一行，前两列为硬件地址 `cell_pa` 和单元编号 `cell_id`，随后是写 bit、64 位 pulse_id、相对写入时间、baseline/pulse/delta、OTR、有效标志、FIFO 溢出及漏脉冲计数。
- `waveforms.csv`：抽取的原始窗口，前两列同样为 `cell_pa` 和 `cell_id`，并记录每点的 aperture_tick、12 位 ADC 码、OTR。
- `uart_rx.bin`：收到的原始串口字节，含 ACK/RESULT/DONE，可用 `pc/protocol.py` 的 Decoder 离线重解。
- `metadata.json`：操作参数、配置 ACK、时钟/串口频率、最后状态、结束原因、CRC 错误和丢帧计数；异常退出也尽量保存。

`baseline_code` 是脉冲前最后一个样本；`pulse_code` 是命令 READ 有效窗口内，相对 baseline 绝对偏差最大的样本。当前统计是初始测量方式，模拟响应存在延迟时，应先用原始窗口确认峰值位置，必要时扩展/调整统计窗口。保留的尾部原始点可用于离线计算 mean/area 等。ADC 数据是 offset binary，不能无依据把 `code>2048` 判为存储 1。

窗口任一点 OTR 会使该行无效，`current_uA` 和 `decision` 留空。缺少有效基线/脉冲样本同样无效。固件只记录最近一次成功写入的单元。读取其他单元时，或写入记录因异常退出被清除时，`write_bit`、`t_since_write_s` 留空。

电流标定后可传入带符号的 µA/code 系数和 delta-code 门限，例如将实测参数代入：

```powershell
# 0.0651041667 是网表推导的名义系数，20 只是语法演示的门限；正式实验需替换。
python pc/edram_uart.py --port COM7 --hardware-confirmed --ua-per-code 0.0651041667 --threshold 20 --polarity 1 0 1 run
```

不提供标定系数/门限时，这两列留空。计算为 `current_uA=delta_code*ua_per_code`，`decision=(polarity*delta_code >= threshold)`。不包含自动迟滞或多次失效确认；失效时刻只能按相邻有效读之间的区间解释。

每次正常统计帧为 64 字节（52 字节 payload+12 字节协议开销），默认 1000 次/s 约 64 kB/s，原始抽取另加少量数据。1 Mbaud 的 8N1 理论有效带宽约 100 kB/s，需要实测余量。不要将 `raw_every=1` 配合最大 32 点窗口用于 1 kHz 长测并假设无丢失。

FIFO 默认 128 条 BRAM 记录加输出暂存。RAM 读写不使用异步复位；复位清除队列指针、计数和 valid，旧内存内容不会成为有效记录。满时增加累计 `overflow_count`，停止当前实验并按顺序撤销输出；不会为等待 UART 拉长脉冲。错过计划的 pulse 同样停止，不补发密集脉冲。DONE 排在已排队 RESULT 之后。退出码为 0 表示正常结束且未发现 CRC/帧序号/pulse 数量/FIFO/调度错误；发生中止或错误返回非零，检查 metadata 的原因和计数。

## 7. 安全输出与时间含义

空闲/复位：`ENW=1, ENR=1, WRITE=0, DATA=0, READ=1`。更改地址前关闭两组列路径；WRITE 高期间地址、DATA、ENW 不变。写后先撤 WRITE，保持 DATA，再主动 DATA=0，等待后关闭 ENW。读后 READ=1，ENR 保持接通到恢复结束，再关闭。ABORT、PG 丢失或 FIFO 满采用保持/回零/隔离退出；电源骤降的模拟安全不能由这个数字序列保证。

64 位自由运行 tick 用于调度，结果的 64 位 pulse_id 从 0 编号；STATUS/DONE 的 pulse_count 统计已经发出的脉冲，包含异常退出时可能被截短/未保存的最后一次。ADC 标签在采样参考上升沿产生，匹配 ADC 的七周期流水线，再随下一上升沿接收的码和 OTR 一起转入控制域。RTL 在同一时钟沿读取更新前的 `tags[7]`，因此额外接收等待不会将样本标签错移一拍。原始时间戳是 **FPGA 采样参考边沿的 tick**，不含线束传播与模拟响应的标定补偿；应在实验记录中另存这些实测延迟。接收边沿固定，不提供运行时相位扫描。标准版和降频版均保持 2:1 的控制与 ADC 时钟关系。ADC 转发时钟约束随 MMCM 输出更新，采样标签仍以控制 tick 记录。

## 8. 协议 v1

所有帧：`A5 5A | version:u8 | type:u8 | payload_length:u16 | sequence:u32 | payload | CRC:u16`。多字节 little-endian；version=1；payload 上限 120 字节。CRC-16/CCITT-FALSE，poly=0x1021、init=0xFFFF、无反转、xorout=0，覆盖 version 到 payload，CRC 本身低字节先发送。

type：CMD=0x10、ACK=0x11、RESULT=0x20、DONE=0x21。请求 sequence 由 PC 生成，ACK 回显。RESULT/DONE 共用独立的 32 位连续帧序号；每次复位归零。命令采用 **stop-and-wait，一次最多一个未确认命令**；运行期间可查询状态或发 ABORT。ACK 表示接受命令，完成由 DONE 表示。

CMD payload 首字节 opcode：PING=0、STATUS=1、CONFIG=2、ARM=3、WRITE=4、READ=5、RUN=6、ABORT=7、DISARM=8。CONFIG 后接 42 字节结构（见 `Config.FORMAT`），ARM 后接 ASCII `ARM1`，WRITE/RUN 后接 cell:u8、bit:u8，READ 后接 cell:u8，其余无参数。活动期间的新配置/写读返回 BUSY。

ACK 固定 92 字节：op/status/armed/busy/pg/reason 各 u8，然后 ctrl_hz/adc_hz/baud/overflow/missed 各 u32，然后 tick/write_end/pulse_count 各 u64，最后 42 字节配置。状态码为 OK=0、BAD_LEN=1、BAD_CRC=2、BAD_OP=3、BAD_ARG=4、BUSY=5、NOT_ARMED=6、NOT_READY=7。头部无效、帧不完整或 UART framing error 丢弃并重新找帧头；接收中断约 2 ms 自动丢弃半帧，PC 超时报告错误。

RESULT payload：cell:u8、bit:u8、flags:u16、pulse_id/write_end/pulse_tick/first_aperture_tick 各 u64、sample_count/read_cycles 各 u16、overflow/missed 各 u32、baseline/pulse 各 u16，随后 sample_count 个 u16 原始样本。样本 bits[11:0] 为码、bit12 为 OTR。flags bit0=窗口有 OTR、bit1=存在基线、bit2=存在脉冲内样本、bit3=已知此前对该 cell 完成写入。未抽取原始波形时 sample_count=0，但统计仍有效。

DONE 固定 25 字节：reason:u8、tick:u64、pulse_count:u64、overflow:u32、missed:u32。reason 为正常=0、ABORT/DISARM=1、PG 失效=2、FIFO 满=3、错过 pulse 计划=4。溢出计数从复位起累计，missed 每次操作归零。RESULT 的计数为记录入队时快照，最终以 DONE/STATUS 为准。

## 9. 运行检查

PC 与 CSV 对照检查不要求 FPGA 工具：

```powershell
python -m unittest discover -s tests -v
python scripts/check_design.py
python -m pip install pyslang
python scripts/check_design.py --lint
```

可移植 RTL 仿真需要 `iverilog` 和 `vvp`。Windows 可使用 PATH 中的原生 Icarus，或安装 WSL Ubuntu 后在其中安装 `iverilog`；脚本会自动选择后者：

```powershell
python scripts/run_sim.py
# 也可 --test seq / adc / packet / fifo / faults / system 单独运行
# 按杜邦线初始预算检查系统功能模型：
python scripts/run_sim.py --test system --adc-delay-ns 2
python scripts/run_sim.py --test system --adc-delay-ns 9
```

仿真覆盖全部 32 个地址、写 0/1、精确周期、各工作状态的 abort、PG 失效、实际 FIFO 满、busy/错误命令、CRC、ADC tPD=1/8 ns 时的七周期标签和 OTR、跨 2^32 的 120 s 调度、漏计划检测。长实验通过测试台推进 64 位时间验证，不模拟 120 亿个周期。系统仿真通过实际 UART 收发后，用 PC Decoder 核对结果。

Windows 下也可直接运行本机 Vivado 自带的 XSim，**无需器件包、工程或实物 FPGA**：

```powershell
# 所有逻辑自检，系统模型的外部延迟为 9 ns：
python scripts/run_vivado_sim.py --vivado-bin E:/App/AMDDesignTools/vivado2018/Vivado/2018.3/bin --adc-delay-ns 9
# 单独验证 2 ns 端点的系统模型：
python scripts/run_vivado_sim.py --vivado-bin E:/App/AMDDesignTools/vivado2018/Vivado/2018.3/bin --test system --adc-delay-ns 2
```

该入口会执行 xvlog/xelab/xsim，检查日志中的错误和每个测试的 PASS，并用 PC Decoder 验证系统输出。输出在 `build/xsim_native/adc_9000ps/` 或 `adc_2000ps/`。首次实际验证的 2/9 ns 系统日志与原始 UART 输出另保留在 `build/xsim_2018_3/`。已处理旧版 XSim 的默认 timescale 要求，以及 Windows batch 对 `ADC_DELAY_PS=数值` 参数的引用；这些是仿真启动兼容处理，不改变 RTL 脉冲配置。

在 Vivado 外静态验证 Tcl：设置 `EDRAM_VIVADO_VALIDATE_ONLY=1` 后用 `tclsh vivado/run_project_mode.tcl`。这只检查文件、配置、阶段和路径，不代表综合通过。

数字仿真、CSV 检查与协议测试通过后，仍需按指导文档第 12 节执行器件实现与模拟实测验收，再开始正式数据采集。
