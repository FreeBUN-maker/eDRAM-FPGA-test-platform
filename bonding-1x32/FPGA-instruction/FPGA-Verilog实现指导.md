# eDRAM 1×32 母版 FPGA Verilog 实现指导

核对日期：2026-12-09。目标：在 Windows 的 Vivado 中为 AXU5EVB-E 编写 PL 逻辑，通过 DATA 写入指定单元，从母版 ADC 读取模拟响应，并把带时间戳的结果传到电脑。

## 1. 本次核对对象与结论

通过 LCEDA MCP 实际读取工程 `eDRAM-bonding-1x32`，工程 UUID 为 `7808722ab34b4227a35569f1953a9968`。使用板子 **`母版_1x32`**，不要误用同工程里的旧版 `母板`。

| 对象 | 名称 / UUID |
| --- | --- |
| 原理图 | Schematic6 / `9b72226c13543308` |
| 图页 | Decoder、Readout_TIA_ADC、Power_Generation、Power_Bias |
| PCB | PCB7_1 / `fc8083d84aa379d6` |
| FPGA 开发板 | 本文件夹手册中的 AXU5EVB-E，XCZU5EV-2SFVC784I |

原理图网表有 163 个元件，PCB 网表有 161 个元件；共有的 **720 个引脚逐一比较，网络名全部一致**。原理图额外的 U38、U39 全部引脚未接线，PCB 没有这两个元件。PCB 飞线计算状态为 active，查询返回 0 条飞线。这证明本次提取的逻辑连接一致；不等于完整 DRC、信号完整性、模拟稳定性或实物电气验收通过。本次没有修改 LCEDA 设计。

主要结论：

1. FPGA→母版：10 根控制线 `A[4:0]、ENW、WRITE、DATA、ENR、READ`，再加 `ADC_CLK_FPGA、ADC_PDWN`，共 12 根数字输出。
2. 母版→FPGA：`ADC_D[11:0]、ADC_OTR` 共 13 根数字输入；建议再接 `POWER_GOOD`，合计 14 根输入。
3. 外部数字线使用 **3.3 V LVCMOS**。模拟的 +3 V、+0.5 V、−1 V、AFE ±5 V、ADC VREF 均由母版电路产生，不能由 FPGA GPIO 直接充当。
4. 母版唯一需要 FPGA 连续提供的采样时钟是 ADC 时钟。WWL 和 RBL 通过 WRITE、READ 产生操作脉冲，不需要另接所谓 eDRAM 自由运行主时钟。
5. **READ 低有效**：`READ=0` 使 VR=0.5 V，`READ=1` 使 VR=0 V；`ENW/ENR=0` 才选通对应 ADG732。
6. 地址存在重排：物理单元 0～11 的地址分别为 11～0，单元 12～31 的地址等于单元号。RTL 必须显式映射。
7. 可以设计“一个目标单元写一次，随后重复短脉冲读出超过 100 s”的实验。**当前硬件不能仅凭资料保证 <80 ns 的有效模拟脉冲，也不能保证连续逐地址写入后保留任意 32 位字**，详见第 7 节。

本指导区分“网表和手册已确认”“建议初始配置”“必须实测”。它是后续 RTL 与 Vivado 工程的规格说明，不是已经上板验证的完整 FPGA 工程。

## 2. 实际信号链

```text
电脑命令 → 开发板 PL USB-UART → 命令寄存器 → 时序状态机
                                                 │
                       A[4:0], ENW, ENR, WRITE, READ, DATA
                                                 ↓
 U2 ADG719: DATA → VW(0/3V) → U1 ADG732 → 被选 WBL[n]
 U34 TMUX7219: WRITE → WWL(-1/3V)，32 个单元共用
 U12 ADG719: READ → VR(0.5/0V) → U11 ADG732 → 被选 RBL[n]
                                                 │
 RWL 公共读电流 → U21 OPA657 TIA → U22 AD8138 → U23 AD9235
                                                 │
                  ADC_D[11:0] + OTR → 捕获/标记 → FIFO → UART → 电脑 CSV
```

U1 与 U11 共用 A0～A4，不能同时选择不同的读、写地址。RWL 接 TIA 反相端，TIA 同相端接 0V；正常闭环下 RWL 为近似 0 V 的虚地。**FPGA 不直接驱动 RWL，也不把它当数字输入。** J1 是 RWL/0V 测试接口，不能用跳线帽把两针短接。

## 3. FPGA 与母版之间保留的接口

### 3.1 U33：数字控制，全部由 FPGA 输出

| U33 针号 | PCB 网络 | RTL 建议名称 | 含义 |
| --- | --- | --- | --- |
| 1 | A0 | pcb_addr[0] | ADG732 地址最低位 |
| 2 | A1 | pcb_addr[1] | 地址 |
| 3 | A2 | pcb_addr[2] | 地址 |
| 4 | A3 | pcb_addr[3] | 地址 |
| 5 | A4 | pcb_addr[4] | 地址最高位 |
| 6 | ENW | pcb_enw_n | 0=写列选通，1=全部写列断开 |
| 7 | WRITE | pcb_write | 0→WWL=−1 V；1→WWL=+3 V |
| 8 | DATA | pcb_data | 0→VW=0 V；1→VW=+3 V；这是单比特写数据 |
| 9 | ENR | pcb_enr_n | 0=读列选通，1=全部读列断开 |
| 10 | READ | pcb_read_n | 0→VR=+0.5 V；1→VR=0 V |
| 11、12 | 未连接 | 不分配 | **不是 GND，也不是备用已布通信号** |

U35/U36 为地址、WRITE、READ、DATA 的 10 kΩ 下拉；U37 为 ENW/ENR 的 10 kΩ 上拉。配置前通常使两组列开关关闭，WRITE=0。RTL 建议空闲值为 `ENW=1, ENR=1, WRITE=0, DATA=0, READ=1`。READ 的硬件下拉与此不同，但因 ENR 上拉关闭，不会正常选通 RBL。若希望配置前 READ 也为 1，应修改硬件默认偏置；不能靠配置后的代码改变配置前的状态。

### 3.2 J3：ADC 数字接口

| J3 针号 | 网络 | FPGA 方向 | 说明 |
| --- | --- | --- | --- |
| 1～12 | ADC_D0～ADC_D11 | 输入 | 针 1 是最低位，针 12 是最高位，12 位并行 CMOS |
| 13 | ADC_CLK_FPGA | 输出 | 经 R11=33Ω 后到 U23 CLK；建议连续时钟 |
| 14、16、18、19、20 | 0V | 共地 | 尽量多接回流地 |
| 15 | ADC_OTR | 输入 | 与数据同时捕获；超量程，不是数据有效信号 |
| 17 | ADC_PDWN | 输出 | 0 正常工作；1 掉电，R10=10k 下拉 |

ADC 不是 SPI、I²C 或 LVDS 接口；这里没有 SCLK、CS、DRDY、DCO。不要等待不存在的 ADC ready 信号，也不要把 12 位总线逐位两级同步后拼回一个码。

### 3.3 J7 与模拟/供电接口

J7.1=`POWER_GOOD`，J7.2=`0V`。POWER_GOOD 由四个 LDO 的 PG 汇合并经 R28=10k 上拉到 3V3。建议接入 FPGA，两级同步后要求持续稳定再 arm；它不能代替实际电压测量，也不直接监视全部模拟性能。

| 母版接口 | 实际针序 | 用途 |
| --- | --- | --- |
| J4 | 1=5V，2=0V，3=3V3，4=0V | 电源输入/引出节点，需确认实物供电方案 |
| J2 | 1=AFE_+5V，2=0V，3=AFE_-5V，4=3V3 | 模拟电源节点 |
| J5 | 1=AFE_-5V，2=0V，3=−1V，4=0V | 负电压测试/引出 |
| J6 | 1=3V，2=0V，3=0.5V，4=0V | 写入及读取电压测试/引出 |

这些接口属于同名电源网络，不代表要在每个接口各接一组电源。采用母版产生偏置时，不再从别处强行并联驱动相同电源。外部稳定 5 V、3.3 V 供电与两板共地的方案应先确定电流预算；本指导不假设开发板扩展口供电能力足够带整块母版。母版和 FPGA 任一侧未上电时避免由信号反向灌电。

### 3.4 母版到子板，不占 FPGA 数字 IO

| 母版接口 | 针脚与网络 |
| --- | --- |
| U29 | 1～16 → RBL0～RBL15 |
| U30 | 1～16 → WBL0～WBL15 |
| U31 | 1=RWL，2～17 → RBL16～RBL31 |
| U32 | 1=WWL，2～17 → WBL16～WBL31 |

最终“物理单元号”还需与子板插接方向及 bonding 对照。本指导的 cell_id 指母版 WBLn/RBLn 网络编号。

## 4. 时钟、逻辑电平与参考电压分工

### 4.1 推荐时钟树

开发板手册第 21 页：PL 系统差分晶振 200 MHz，P=AE5、N=AF5；教程中的输入标准为 DIFF_SSTL12。用 Clocking Wizard / MMCM 生成相关的：

| 时钟 | 初始建议 | 用途 |
| --- | --- | --- |
| clk_ctrl | 100 MHz，10 ns/周期 | 状态机、波形计数器、时间戳、UART |
| clk_adc | 50 MHz，20 ns/周期，50% 占空比 | 连续采样及 ADC 输出捕获的参考 |
| ADC_CLK_FPGA | 从 clk_adc 转发 | 送到 J3.13，外部 3.3 V 单端时钟 |

两路时钟来自同一 MMCM，保持确定的频率和相位关系。用器件支持的 ODDRE1/输出寄存器转发时钟，具体原语及放置须通过目标器件 Vivado 检查；不要用组合逻辑门控时钟，也不要把普通计数器某一位当整个设计的新时钟。

50 MHz 是建议调试点，不是时序图指定值。AD9235BRUZ-65 的最高采样率为 65 MSPS，数据手册列出最低转换率 1 MSPS。连续短读脉冲的重复率与 ADC 采样率是两件事：例如每 1 ms 读一次，而 ADC 仍连续 50 MHz。不要为降低 UART 数据量把 ADC 改成每毫秒打一拍的工作方式。

MODE 在当前板上直接接 0V，ADC 的 DCS 禁用，故应保证外部时钟接近 50% 占空比。表内 -65 的 6.2 ns 高/低宽度条件带有 DCS 启用脚注，不能把它直接当作当前连接的完整保证。50 MHz 的理想高低各 10 ns，也必须在 U23 CLK 实测占空比、振铃及幅度。

### 4.2 FPGA 只控制开关，不产生模拟参考

| 电压 / 参考 | 母版来源与用途 | FPGA 行为 |
| --- | --- | --- |
| +3 V | U27 LT3042，R43=30k；U2 的 S2 与 U34 的 S2 | DATA/WRITE 选择，不用 GPIO 电平替代 |
| +0.5 V | U28 LT3042，R48=5k；U12 的 S1 | READ 选择 |
| −1 V | U26 LT3094，R38=10k；U34 的 S1 与 VSS | 不接 FPGA IO |
| AFE −5 V | U24 TPS63700 负压前级 + U25 LT3094，R33=50k | 不接 FPGA IO |
| AFE +5 V | 5V 经 R27=0Ω | 不接 FPGA IO |
| 0 V | 母版公共地；TIA 同相端参考 | 与 FPGA GND 共地 |
| VCM_ADC | R6/R7=1k/1k 从 ADC_AVDD 分压，约 1.65 V | AD8138 共模，不是数字参考输入 |
| ADC_VREF | U23 SENSE=0V，内部参考配置，名义 1 V | 不需要 FPGA DAC 或外部参考信号 |
| ADC_REFT/REFB | ADC 内部参考缓冲及去耦 | 不接 FPGA IO |

ADC 输入名义差分满量程跨度 2 Vp-p，即约 −1 V～+1 V。母版 `0.5V` 读激励与 ADC 内部参考不是同一网络。上述电压来自连接和标称设置，实际精度、纹波、启动时间需用仪表确认。[S4]

ADG732、ADG719 在 5 V 供电时高电平门限为 2.4 V；用 3.3 V FPGA IO 驱动匹配。开发板 J15/J16 应按 3.3 V IO 使用；不能换到 1.2 V/1.8 V Bank 仍沿用本连接。[S1][S2]

## 5. 地址映射和开关真值

ADG732 的 5 位二进制地址 k 选择 S(k+1)。母版 U1/U11 的 S12 接 BL0、S11 接 BL1，依次到 S1 接 BL11；S13～S16 接 BL12～BL15，S17～S32 接 BL16～BL31。因此：

```verilog
function [4:0] cell_to_addr;
    input [4:0] cell_id;
    begin
        if (cell_id < 5'd12)
            cell_to_addr = 5'd11 - cell_id;
        else
            cell_to_addr = cell_id;
    end
endfunction
```

例如写物理单元 0 必须输出 `A[4:0]=01011`，写单元 11 输出 `00000`，写单元 12 输出 `01100`。完整表见 [cell_address_map.csv](cell_address_map.csv)。两组复用器的 CS#、WR# 都接 0V，地址为透明控制，不能认为地址会自动锁存；改变地址前先关闭两组 EN。[S1]

| 控制条件 | 模拟结果 / 作用 |
| --- | --- |
| ENW=1 / ENW=0 | 所有 WBL 通道断开 / 选定 WBL 接 VW |
| ENR=1 / ENR=0 | 所有 RBL 通道断开 / 选定 RBL 接 VR |
| DATA=0 / DATA=1 | VW=0V / VW=3V |
| WRITE=0 / WRITE=1 | WWL=−1V / WWL=3V |
| READ=1 / READ=0 | VR=0V / VR=0.5V |

ADG719 为 IN=0 选 S1、IN=1 选 S2；U2 与 U12 的 S1/S2 接法不同，所以 DATA 和 READ 的有效极性不同。[S2] U34 的 EN 接 5V 常开，SEL=WRITE，SEL=0 选 S1，SEL=1 选 S2。[S3]

## 6. 把 PPT 时序转换成状态机

### 6.1 PPT 已确定的要求

`时序图promax.pptx` 第 1 页是写“1”后连续读，第 2 页是写“0”后连续读，第 3 页是 32 路 WBL、32 路 RBL、公共 WWL/RWL 的 pad 概念图。

- WWL 空闲 −1 V，写入脉冲 +3 V，宽度 **严格小于 80 ns**。
- 写“1”：目标 WBL 0→3→0 V，WBL 的有效窗口包住 WWL 脉冲，前后余量取决于电路；写“0”：目标 WBL 保持 0 V，但仍需 WWL 写入脉冲。
- 另外 31 路 WBL 名义 0 V。
- 读：目标 RBL 0→0.5→0 V，单次脉冲严格小于 80 ns；RWL sensing 与未选中的 31 路 RBL 保持等电位，图中均为 0 V。
- 写入完成后，连续重复读出超过 100 s。图没有指定重复间隔、准确建立时间、ADC 采样相位或判决电流。
- 写“1”后的电流可能随时间下降，低于门限后判为“0”；写“0”应始终只有小电流。PPT 的 Output signal 是判决概念，当前板没有独立数字比较器输出，须从 ADC 计算。

### 6.2 写入状态与建议时长

所有外部输出用寄存器驱动，空闲时 `ENW=ENR=1, WRITE=0, DATA=0, READ=1`。命令提交时一次性锁存 cell_id、DATA 和全部计时参数，不允许 UART/VIO 在操作中途改变。

以下是 **100 MHz 控制时钟的初始实验计划**；周期数只表示 FPGA 管脚命令，不代表芯片 pad 已满足相同宽度。短脉冲配置需先完成第 7 节的硬件确认。

| 状态 | 关键输出 | 初始周期数 | 目的 |
| --- | --- | --- | --- |
| W_ISOLATE | ENW=1, ENR=1, WRITE=0, READ=1, DATA=0 | 20=200ns | 关闭列路径，等待上次操作恢复 |
| W_ADDR | 两组 EN 仍=1，A=cell_to_addr(cell_id) | 20=200ns | 地址与译码建立 |
| W_CONNECT_ZERO | ENW=0, DATA=0, WRITE=0 | 20=200ns | 先让选定 WBL 接 0V |
| W_DATA_SETUP | ENW=0, DATA=待写 bit, WRITE=0 | 50=500ns | VW/WBL 建立；bit=0 仍保持 0V |
| W_WWL_HIGH | WRITE=1，其余保持 | 6=60ns | 名义写脉冲；不能采用 8 周期=80ns |
| W_DATA_HOLD | WRITE=0，ENW=0，DATA 保持 | 50=500ns | 等实际 WWL 完全回到 −1V，再释放 WBL |
| W_RETURN_ZERO | DATA=0，ENW=0，WRITE=0 | 50=500ns | 主动把选定 WBL 拉回 0V |
| W_RELEASE | ENW=1，DATA=0 | 20=200ns | 关闭写路径，记录写入结束时间 |

**WBL 下降不要只靠关闭 ENW。** 全部 WBL 虽然有 10k 下拉，实际下降由 10k×总电容决定，可能远慢于写脉冲。主动 DATA=0 后等待再关 ENW，可减少该问题；未选中列仍需测量瞬态扰动。

写“0”时保持 DATA=0 完成同样状态序列。不要把 DATA=0 等同于“不写”，也不要把 ENW 当作 WWL 脉冲。WRITE 直接控制公共 WWL，与 ENW 没有硬件互锁。

计数器用 `state_cycle == duration_cycles - 1` 判断结束，进入新状态时归零，并拒绝 duration=0。规定状态输出在进入状态的时钟沿更新，以仿真确认恰好 N 个周期，避免非阻塞赋值造成 N+1。

### 6.3 读出状态与建议时长

读之前 WRITE 必须保持 0，ENW=1，DATA=0。保持 RWL 为 TIA 虚地，不向 RWL 加数字脉冲。

| 状态 | 关键输出 | 初始周期数 | 目的 |
| --- | --- | --- | --- |
| R_ISOLATE | ENR=1, ENW=1, READ=1 | 20=200ns | 所有读列关闭，VR=0V |
| R_ADDR | ENR=1，更新地址 | 20=200ns | 避免带 0.5V 切列 |
| R_CONNECT_ZERO | ENR=0, READ=1 | 20=200ns | 目标 RBL 先连接 0V，等待基线恢复 |
| R_BASELINE | 保持 READ=1, ENR=0 | 可配置，例如 20 周期 | 获取脉冲前 ADC 基线 |
| R_PULSE | **READ=0**，ENR 保持 0 | 6=60ns | 使目标 RBL 接 0.5V；记录本次 pulse_id |
| R_ZERO_RECOVER | **READ=1**，ENR 仍为 0 | 50=500ns 初值 | 主动回 0V，采集恢复尾部 |
| R_WAIT | READ=1，其他写控制安全 | 补齐读周期 | 到下个绝对计划时间再读 |

对同一单元连续读时，可在 R_CONNECT_ZERO 后一直保持 ENR=0、地址不变，只切换 READ；这样每次不必重新等待 ADG732 通道开启。切换单元时先 READ=1，等待回零，再 ENR=1，等待断开，然后改地址。结束实验也先回零再关闭。

读取期间测量 RWL 和所有未选 RBL 的等电位程度。10k 接地只是静态约束，不能保证短脉冲时串扰和 TIA 输入瞬态仍为 0V。如果 ADC 有脉冲但未选列被反向充电，数据不满足 PPT 的实验条件。

### 6.4 超过 100 s 的重复读实验

初始建议：重复周期 1 ms，持续 120 s，每次目标读脉冲命令宽 60 ns。120 s 是明确超过 100 s 的设置；1 ms 是工程初值，PPT 没有指定。可先固定一个单元写 1，然后在不重新写入的情况下重复读；再独立执行一次写 0 对照实验。

用绝对时间调度：`next_pulse_tick += period_ticks`，不要用“UART 发送完成后等待 1ms”控制周期。UART 堵塞不能延长 READ 有效时间。若错过计划时间，应记录 missed_pulse 或停止本次实验，不要压缩间隔补打一串脉冲。

100 MHz 下 100 s 为 10,000,000,000 周期，120 s 为 12,000,000,000 周期，均超出 32 位。使用 **64 位自由运行 tick、64 位目标结束时间和 64 位下一次脉冲时间**；64 位 `pulse_id` 更便于长实验。参数乘法必须先扩展到 64 位，例如 `64'd120 * 64'd100_000_000`。

同时保留 t_write_end、t_read_aperture、pulse_id、cell_id、写入 bit。若写入 1 随读次数衰减，得到的是该读扰动条件下的寿命；纯保持时间实验需要另加“等待期间不读”的对照。首次跌破门限若发生在 t[k]，只能报告失效时间在上一次有效读与本次读之间，不能声称测到了精确翻转时刻。

## 7. 开始正式短脉冲实验前的硬件问题

### 7.1 U34 的速度无法凭当前设计保证 <80 ns

U34 是 TMUX7219DGKR。官方数据手册切换参数中，例如 ±15V 条件 tTRAN 典型 120ns，最坏值随温度可到 210ns；12V 单电源表也为百 ns 量级。这些条件**不是**本板 +5V/−1V，因此不能直接当作本板测量值，但足以说明不能把它当成已确认的 60ns WWL 驱动器。数据手册的模拟通道传播延迟/带宽，也不能代替 SEL 控制到切换完成的时间。[S3]

本板 +5V/−1V 的 6V 总电源差、VDD=5V 符合数据手册推荐电源差范围；问题不应误写成“负电源必须 −4.5V”。真正需验证的是速度、负载和脉冲保真度。

用实际 WWL 负载或等效负载，测 WRITE、WWL、目标 WBL 的关系：WWL 是否到达 +3V、有效平台是否存在、是否小于 80ns、是否在 WBL 有效窗口内。不能通过单纯把 FPGA WRITE 减短就宣布满足要求。若不满足，需要更换经评估的高速电平切换/驱动电路；保留本指导的逻辑接口并重新标定延时。未确认前短脉冲模式默认不 arm；任何加宽脉冲的硬件调试只作为独立调试模式，不作为 PPT 合规实验。

### 7.2 公共 WWL 对其他 31 位的影响

母版只有一根 WWL。WRITE=1 时整行 32 个写晶体管共用同一个高电压，而未选 WBL 通过 10k 接 0V。根据这一连接，未选单元有被写 0/扰动的风险；短脉冲下实际擦除程度还依赖单元和电容。

因此当前固件先按“单个目标写入并做保持/读扰动测量”实现，**不要直接宣称可以循环 32 次 DATA 写入得到任意 32 位存储内容**。若需要这种能力，应在电路/器件层确认写抑制方案，或者增加逐列保持的并行写电压与锁存等能力。可通过“先写 cell a=1，再写 cell b，再读 a”的实验验证是否被扰动。软件影子寄存器保存 32 位数据不代表器件也保存了这些位。

### 7.3 读脉冲与模拟链路建立时间

U12 ADG719 较快，但 ADG732、走线、bonding 及单元电容仍会影响实际 RBL 上升下降。[S1][S2] U21 的 R1=4.99k、C1=2.2pF，对应简单 RfCf 时间常数约 11ns；ADC 前 R8+R9=66Ω、C3=100pF 对应简单差分 RC 约 6.6ns。这些只是局部一阶估算，不是整个闭环的稳定或精度保证。

60ns 读命令不能默认提供 60ns 稳定电流平台。先用示波器观察目标 RBL、TIA_OUT、ADC 差分输入，再选择采样相位；保留脉冲附近多个原始采样点，测量噪声、基线、振铃和串扰。若全链路在 80ns 内不能建立，需调整模拟前端或读出方法，不能靠数字平均恢复从未被正确采到的瞬态。

## 8. ADC 接收、延迟对齐与电流换算

### 8.1 当前 ADC 的确定配置

U23=`AD9235BRUZ-65`，TSSOP-28，12 位、最高 65MSPS。MODE=0V → **offset binary，DCS 禁用**；SENSE=0V → 名义 VREF=1V、差分跨度 2Vp-p。零差分输入的理想中码约 2048，并非代码 0。PDWN 高为掉电，拉低恢复后需要等待参考稳定，数据手册给出的典型唤醒时间约 3ms；可初设 10ms 等待并实测确认。[S4]

ADC 在时钟上升沿采样，转换结果经 **7 个 ADC 时钟周期**后输出，另有输出延迟。50MHz 时，流水线约 140ns；这不代表读脉冲要持续 140ns，也不要求读脉冲结束前结果必须返回。[S4]

### 8.2 正确捕获方法

初始可尝试在内部相关 `clk_adc` 的下降沿捕获 `adc_d[11:0]` 和 `adc_otr` 到 IO 寄存器，再经明确的相关时钟传输或 FIFO 送入处理域。但下降沿不是天然正确：ADC 没有返回 DCO，实际路径包含 FPGA 时钟输出、排线到 ADC、ADC tPD、排线回 FPGA 和输入寄存器建立时间。需要由 MMCM 相位/捕获相位扫描寻找稳定窗口，并用外部时序约束检查。

数据手册 tPD=3.5ns 是典型值，不能把它当保证的最大值来签核。50MHz 半周期只有 10ns，若往返路径余量不够，应选其他采集相位或降低速率并评估时间分辨率。20MHz 只有约一到两个采样落在短脉冲内，适合接口初调，不能自动满足完整瞬态波形测量。

OTR 与 12 位数据必须一起捕获、一起标记。PDWN=1 时输出可为高阻，此时禁止保存为有效样本。使用 ILA 验证输入位序、静态中码、超量程和连续波形。

### 8.3 样本与实验事件的对齐

每个 ADC 采样事件生成一份标签：`{valid, cell_id, pulse_id, phase, sample_time}`。标签表示**外部采样孔径对应的事件**，需纳入时钟输出传播与模拟响应，而不是简单读取“此刻状态机是不是 R_PULSE”。

事件示例：在外部 ADC 上升沿 K 采到某脉冲的样本，码在外部上升沿 K+7 后出现；若选择同一周期下降沿捕获，它属于 K，而非 K+7 时状态机正在执行的操作。再加上 FPGA 捕获、寄存和 FIFO 延迟，最后得到 `LATENCY_TOTAL`。用 ADC 行为模型逐样本编号验证，避免随意移动 valid 7 个寄存器后就认定对齐正确。50MHz 外部时钟和内部控制的相位关系也应包含在验证中。

建议保持一个连续原始样本环形缓冲区，先抓每次脉冲前后共 16～32 个采样点，包含前基线、脉冲和恢复尾部。正式统计采用经过标定的窗口和极性计算 mean/peak/area，不单靠第一拍判断。管线延迟只决定何时收到码，不改变模拟响应发生的时间。

### 8.4 从 ADC 码到电流

在未饱和且基准准确时，名义换算为：

```text
Vdiff = VIN+ - VIN- ≈ (code - 2048) × 2V / 4096
TIA_OUT ≈ -I_into_RWL × 4990Ω
Vdiff ≈ -(750/499) × TIA_OUT
I_into_RWL ≈ Vdiff / [(750/499) × 4990Ω] = Vdiff / 7500Ω
```

因此名义 1 LSB 约 65.1nA，正向满量程约 133µA。电流方向定义为“流入 TIA 求和节点为正”；若实际器件电流方向相反，代码变化方向也相反。该关系根据网表电阻连接推导，未考虑器件误差、偏置、滤波、动态失真、TIA 饱和和负载。

实际分析优先使用 `delta_code = pulse_code - baseline_code`，用已知电流/信号标定极性、斜率与偏置。写 0、写 1 的分布用于选阈值，可设迟滞或连续多次失效确认。不要无依据写死 `code>2048 就是 1`；OTR=1 的样本应标为超量程，不能作为正常电流或存储位判定。

## 9. 建议 RTL 模块与接口

先用纯 PL 实现 UART + 控制 + ADC + BRAM FIFO，不要求先搭 PS/Linux。建议目录：

```text
edram_vivado/
  rtl/top_edram.v
  rtl/reset_ctrl.v          // PLL lock、按键、PG，异步置位/各域同步释放
  rtl/cell_addr_map.v       // 本指导映射函数
  rtl/edram_seq.v           // 写入、读取、120s调度；输出寄存器及互锁
  rtl/adc_rx.v              // 12bit+OTR捕获，相位及流水线标记
  rtl/pulse_extract.v       // 原始窗口、基线、peak/mean/area
  rtl/result_fifo.v         // 数据与标签整体入队，溢出计数
  rtl/uart_rx.v
  rtl/uart_tx.v
  rtl/cmd_parser.v
  rtl/result_packet.v
  constraints/board.xdc
  constraints/adc_timing.xdc
  sim/tb_edram_seq.sv
  sim/ad9235_model.sv
```

顶层可按以下端口命名，便于与本文件夹 `fpga_pin_plan.csv` 对应：

```verilog
module top_edram (
    input  wire       sys_clk_p,
    input  wire       sys_clk_n,
    input  wire       rst_n,
    input  wire       uart_rx,
    output wire       uart_tx,
    output wire [4:0] pcb_addr,
    output wire       pcb_enw_n,
    output wire       pcb_write,
    output wire       pcb_data,
    output wire       pcb_enr_n,
    output wire       pcb_read_n,
    output wire       adc_clk_out,
    output wire       adc_pdwn,
    input  wire [11:0] adc_d,
    input  wire       adc_otr,
    input  wire       power_good
);
// 各模块实例化；此处仅规定接口，不构成可下载工程。
endmodule
```

接口约定：序列器接收 `cmd_valid/cmd_ready`，在握手时锁存配置；执行期间 busy=1。数据通路 `valid/ready` 只控制缓冲/传输，不能拖长物理读写脉冲。所有外部驱动归一个输出寄存器模块管理，避免多个 always 块驱动同一个引脚。

建议参数/寄存器包含：cell_id、write_bit、write_width_cycles、read_width_cycles、data_setup_cycles、data_hold_cycles、addr_settle_cycles、read_period_ticks、run_duration_ticks、capture_phase、window_pre/post、threshold、arm、abort、overflow_count、missed_pulse_count。将“硬件已确认”设为人工 arm 前提，复位后默认解除。

硬性互锁：

- READ 有效时禁止 WRITE；WRITE 有效时 ENR=1。
- 仅在安全隔离阶段更新地址；整个 WWL 有效窗口内地址、ENW、DATA 不变。
- 对目标模拟脉冲严格 <80ns 的模式，100MHz 下命令初值设 6 周期，参数检查拒绝 ≥8 周期；7 周期虽数字上 <80ns，但余量较小，需实测。
- 任何参数错误、PG 失效、PLL 失锁或 abort 均进入退出处理：先撤 WRITE，保持 WBL 数据到规定 hold 结束；READ 回 1、恢复后关闭 ENR；最后 ENW=1、DATA=0。电源骤降不能靠这一数字顺序保证模拟安全。
- 上电/reset 的强制安全输出按第 3.1 节；若需要立即异步撤除 WRITE，应单独设计置位/复位逻辑，并确认不会在释放时产生毛刺。
- 不以串口、主机连接或 FIFO ready 作为波形宽度计数条件。FIFO 满则记录丢失或在安全状态停止，不能静默丢数据。

## 10. 连接电脑与数据量规划

开发板手册第 39 页给出 PL 侧 USB-UART：FPGA TX=AH12、RX=AH11，均 3.3V；使用对应 PL USB-UART 接口连接电脑，不要误插 PS UART。下载使用 JTAG，数据查看使用 PL UART，可同时连接。

第一阶段可用 Vivado ILA 抓取数十次读波形，VIO 设置 cell_id/bit/arm；持续 120s 的记录由 UART/主机完成，ILA 作为短窗口调试。

建议提供 ASCII 控制命令以便串口终端调试，例如 `WRITE 0 1`、`READ_ONCE 0`、`RUN 0 120000 1000`（依次为 cell、持续 ms、周期 µs）、`ABORT`、`STATUS`。这些是待实现的协议建议，不是当前已有功能。每个命令回 ACK/NACK 及原因，超过单次命令时长也能处理 ABORT。

采样数据建议使用固定结构二进制帧，定义字节序为 little-endian，并在 README 固定版本：

| 字段 | 建议大小 | 含义 |
| --- | --- | --- |
| sync | 2B | 例如 A5 5A |
| version、type | 各1B | 协议版本和帧类型 |
| payload_length | 2B | 后续有效载荷长度 |
| sequence | 4B | 帧序号，发现丢帧 |
| payload | 可变 | cell、write_bit、pulse_id、64位时间戳、窗口原始码/统计值、OTR/状态 |
| CRC16 | 2B | 固定 CRC-16/CCITT-FALSE：poly=0x1021, init=0xFFFF, refin/refout=false, xorout=0；覆盖 version 到 payload |

主机保留原始帧并导出 CSV：`cell_id,write_bit,pulse_id,t_since_write_s,baseline_code,pulse_code,delta_code,current_uA,decision,otr,overflow_count`。波形模式另存 `sample_index,aperture_tick,adc_code,otr`。状态帧还应记录实际频率、宽度、间隔、相位和门限，便于追溯。

**不能用 UART 实时全传 50MSPS。** 仅 12bit 原始数据就是 600Mbit/s，若每码装成 16bit 为 100MB/s。8N1 下 115200 baud 约 11.52kB/s，1Mbaud 约 100kB/s，必须留协议余量并实测串口稳定性。

示例：1k次读/秒，每次一帧 40B 统计结果约 40kB/s，可用经验证的 1Mbaud；115200 不够，先降低读重复率或减少传输频率。每次 32点×2B、加 24B 元数据后约 88B，再加帧头/CRC约 100B，1k次/秒已接近 1Mbaud 极限，不宜持续这样传。正式长测输出统计帧，并仅对每第 N 次读保存原始窗口；明确抽取率和丢包计数。

若后续需要每次完整波形且高重复率，使用 PL→AXI DMA→PS DDR→以太网/文件等方案。它需要额外的 PS 软件和带宽设计；开发板有 USB 接口不代表 PL 的任意采样流会自动通过 USB 到电脑。Windows 主机可用 Python + pyserial 接收，matplotlib 绘制电流-时间/读次数曲线，先完成解帧和 CRC 再画图。

## 11. Windows / Vivado 建工程步骤

1. 将整个 `FPGA-instruction` 文件夹带到 Windows。先阅读本指导第 7 节，核对开发板实物丝印、原理图版本与线束方向。本次没有生成 .xpr/.bit。
2. 安装支持 Zynq UltraScale+ MPSoC 和目标器件的 Vivado 及驱动。按实物选择器件；手册是 XCZU5EV-2SFVC784I，通常对应 `xczu5ev-sfvc784-2-i`，不要照抄教程示例里的 -1 速度级。板卡文件不是使用 PL 的必要条件。
3. Create Project → RTL Project → 添加 RTL/仿真文件/XDC。先只建立时钟、复位和 UART 回环；确认串口与下载链路。
4. Clocking Wizard 设置 200MHz 差分输入，输出 100MHz/50MHz，确定相位；每个域复位在 locked 稳定后同步释放。PG 两级同步，持续稳定时间初值例如 10ms；ADC 唤醒等待与板上 LDO 启动时间分别检查。
5. 依据 `fpga_pin_plan.csv` 建 XDC。该表是**本次提出的线束分配**，不是母版已有的 40pin 直插接口。需要分线转接 U33、J3、J7，不能整排直接相插。
6. 按下面说明补完 ADC 往返外部时序约束；先综合检查引脚/Bank/原语支持，再实现和时序分析。不能把所有 ADC 数据端口设成 false path 来消除报错。
7. 加 ILA：addr、WRITE/READ/EN、DATA、state、tick、ADC 原始码、OTR、标签、FIFO 水位、PG 和错误状态。模拟电平仍用示波器确认，ILA 看不到 −1/3V 的实际 WWL。
8. 完成第 12 节仿真与上板顺序后，Run Synthesis → Run Implementation → 查看 timing/DRC/CDC/clock reports → Generate Bitstream → Hardware Manager 下载。
9. 先 JTAG 临时下载确认实验。上电自动启动涉及板子的启动配置和启动镜像，待基本 PL 工作后再做，不应把 .bit 当作已经可独立上电运行的 BOOT 镜像。

### 11.1 引脚规划和 XDC 注意点

建议用开发板 **J15 一个 40 针口**完成 26 根实验数字信号（含 POWER_GOOD），保留 J16。详细针号见 CSV。J15.1/.37/.38 为 GND，.2 为 +5V，.39/.40 为 +3.3V；电源针绝不能作为 IO。输入手册文字对 Bank 名有不一致之处，应以逐针表、实际开发板原理图及 Vivado 封装/Bank 检查共同确认。

固定板载接口的 XDC 片段：

```tcl
set_property PACKAGE_PIN AE5 [get_ports sys_clk_p]
set_property PACKAGE_PIN AF5 [get_ports sys_clk_n]
set_property IOSTANDARD DIFF_SSTL12 [get_ports {sys_clk_p sys_clk_n}]
create_clock -name sys_clk -period 5.000 [get_ports sys_clk_p]

set_property PACKAGE_PIN AF12 [get_ports rst_n]
set_property PACKAGE_PIN AH12 [get_ports uart_tx]
set_property PACKAGE_PIN AH11 [get_ports uart_rx]
set_property IOSTANDARD LVCMOS33 [get_ports {rst_n uart_tx uart_rx}]

# J15 提议分配中的示例；其余按 fpga_pin_plan.csv 完成
set_property PACKAGE_PIN AG11 [get_ports adc_clk_out]
set_property PACKAGE_PIN AB14 [get_ports {adc_d[0]}]
set_property PACKAGE_PIN AE14 [get_ports {pcb_addr[0]}]
set_property IOSTANDARD LVCMOS33 [get_ports {pcb_addr[*] pcb_enw_n pcb_write pcb_data pcb_enr_n pcb_read_n adc_clk_out adc_pdwn adc_d[*] adc_otr power_good}]
```

AF12 为板载 PL_KEY1，低有效，可作为实验复位输入；与系统 RESET 按钮不同。以上片段缺少全量引脚和 ADC 外部时序约束，不能当作最终 XDC 直接签核。输出驱动强度、slew 和串联终端结合实物调试，避免一开始全部设最大驱动。

### 11.2 ADC 外部时序约束的建模

J3 没有回传时钟。对同源转发时钟的往返接口建立相关时钟关系；若工具没有正确自动推导，应在 adc_clk_out 创建由内部源时钟产生的 generated clock，不能另建无关自由时钟。[S5]

设参考为 FPGA 的 adc_clk_out 输出端口：

```text
input_delay_max = 外部时钟去程最大延迟 + ADC tPD_max + 外部数据回程最大延迟
input_delay_min = 外部时钟去程最小延迟 + ADC tPD_min + 外部数据回程最小延迟
```

外部路径包括两块 PCB、转接板和线束，FPGA 管脚内侧由 STA 处理。对 12 位与 OTR 都要设置 min/max，考虑数据线间偏斜和时钟抖动；参考边沿是 ADC 上升沿数据更新的边沿，内部下降沿捕获由时钟关系表达。不能因为用了下降沿就把 input delay 的参考随意改成 falling edge。

正式数值需要芯片时序边界和外部路径测量/预算。3.5ns 典型值不足以填写生产级最大/最小边界；本指导不编造数值。检查 `report_clocks`、`report_clock_interaction`、`report_timing_summary`、`report_cdc` 和输入到捕获寄存器的 setup/hold 报告。UART RX、按键、POWER_GOOD 为异步输入，单独经同步器处理；相关 ADC 数据路径不应被一并 false path。[S5]

## 12. 仿真和上板验收顺序

### 12.1 仿真必须覆盖

1. 穷举 cell_id=0～31，验证地址函数同时选中同号 WBL/RBL；非法主机 cell_id 不能截断成另一个有效地址。
2. 写 0/写 1 均有 WWL 命令脉冲；DATA/WBL 命令窗口包住 WRITE，整个窗口地址不变。验证 reset、abort、PG 丢失的退出顺序。
3. READ 低有效、ENW/ENR 低有效；同时读写禁止；读周期和脉冲宽度不受 UART busy/FIFO full 影响。
4. AD9235 模型加入 7 周期流水线、可变 tPD、12位数据和 OTR；每个样本附带唯一序号，验证最终 cell/pulse/time/window 标签与数据一一对应，捕获半周期和后续寄存延迟也计算在内。
5. 长时间调度验证 120s 结束，覆盖 32 位周期计数会溢出的边界；可用缩短时钟比例的仿真加上直接初始化到边界，确认硬件仍使用 64 位。
6. 帧丢失、CRC 错误、慢主机、满 FIFO、参数为 0/越界/≥80ns、busy 时收到新写命令，都有明确定义结果。

数字仿真不能证明模拟 pad 电压或细胞保持特性。还需要实际模拟波形和器件测试。

### 12.2 上板按以下顺序

1. **断开 eDRAM 子板**，确认针 1 方向、所有共地、供电不冲突；测 J4/J5/J6 和 POWER_GOOD，验证 −1V/+3V/+0.5V 和 AFE ±5V。检查参考与共模稳定。
2. 只运行安全空闲与连续 ADC 时钟。观察 ADC 输入为零差分时的基线，验证 ADC_D 位序、OTR 和 PDWN。需要注入测试信号时按模拟前端允许范围和连接方法操作。
3. 用等效负载测 DATA→VW、READ→VR、地址→列、WRITE→WWL；特别确认 U34 是否能实现目标 <80ns WWL。若失败，先调整硬件，不进入“已满足 PPT”的实验状态。
4. 接入子板后重新测实际 pad / 尽可能靠近 bonding 接口的 WWL、WBL、RBL 和 RWL，检查两侧时序余量、振铃和未选列等电位。单独记录探头和负载影响。
5. 对 cell 0、11、12、31 至少分别执行写 0/读、写 1/读；随后遍历全部 32 列，验证映射与 bonding。测试“写 b 是否扰动 a”。
6. 扫描 ADC 捕获相位与采样窗口，确认多个点覆盖真实响应，标定电流与判决门限；所有 OTR、饱和和无效样本均有标志。
7. 单单元写 1 后以固定间隔读 120s，记录每次结果与真实时间；再做写 0 对照。验证无 UART/FIFO 丢失，或丢失被正确计数并在报告中说明。

最终验收记录至少包含：实测 WWL/RBL 有效宽度、WBL 前后余量、未选 RBL 对 RWL 的电压差、ADC 时钟/相位、原始窗口、写 0/1 分布、门限、实验持续时间和丢帧计数。

## 13. 随附证据与来源

本地资料：

- [时序图promax.pptx](时序图promax.pptx)：第 1～3 页的原始实验要求；已解析文字并检查时序波形。
- [AXU5EVB-E开发板用户手册.pdf](AXU5EVB-E开发板用户手册.pdf)：第 21 页系统时钟、第 39 页 PL UART、第 41～42 页 J15/J16、第 48 页 PL_KEY1。
- [course_s1_ALINX_ZYNQ_MPSoC开发平台FPGA教程V1.02.pdf](course_s1_ALINX_ZYNQ_MPSoC开发平台FPGA教程V1.02.pdf)：第 115 页附近的 PLL/XDC 示例，确认 DIFF_SSTL12 及 AE5。
- [FPGA-interface.png](FPGA-interface.png)：U33 与默认上下拉的局部图；内容已用当前 LCEDA 网表再次核对。
- [LCEDA 原理图网表](evidence/lceda_schematic_netlist.json)、[PCB 网表](evidence/lceda_pcb_netlist.json)：本次 MCP 读取的快照，均为母版_1x32。
- [连接核对记录](evidence/connectivity_audit.json)：720 个共同引脚的网络比较结果、原理图独有元件和飞线查询状态。
- [Decoder 图页局部导出](evidence/Decoder.svg)、[TIA/ADC 图页局部导出](evidence/Readout_TIA_ADC.svg)：LCEDA 原生 SVG，透明背景，浏览器可放大查看。
- [建议 FPGA 线束针脚表](fpga_pin_plan.csv)、[地址映射表](cell_address_map.csv)。

官方器件与约束文档（本次已查阅）：

- [S1：ADG726/ADG732 数据手册 Rev.C](https://www.analog.com/media/en/technical-documentation/data-sheets/ADG726_732.pdf)：引脚定义、5V 逻辑门限、EN 低有效、透明地址控制、Table 11 通道真值表。
- [S2：ADG719 数据手册 Rev.D](https://www.analog.com/media/en/technical-documentation/data-sheets/adg719.pdf)：SOT-23 引脚、Table 5 真值表、输入逻辑和切换参数。
- [S3：TMUX7219 数据手册 Rev.F](https://www.ti.com/lit/ds/symlink/tmux7219.pdf)：5.4 推荐电源条件、5.7/5.13 切换参数、7.5 真值表。注意本板电源/负载不同于表中条件。
- [S4：AD9235 数据手册 Rev.D](https://www.analog.com/media/en/technical-documentation/data-sheets/AD9235.pdf)：Table 3、Figure 2、Table 7/8，采样率、7周期延迟、参考、编码、DCS 和掉电恢复。
- [S5：AMD UG903 Input Delay](https://docs.amd.com/r/en-US/ug903-vivado-using-constraints/Input-Delay) 与 [Input Delays](https://docs.amd.com/r/en-US/ug903-vivado-using-constraints/Input-Delays?contentId=WqwzeQfSy6vRRXcxXiZlMA)：外部接口 min/max、边沿和相关时钟约束原则。

本地两本 PDF 在本环境渲染时有字体/解析异常；上述开发板针脚按可提取的逐针表与教程交叉核对。最终接线前仍需对照 Windows 上的厂家原理图和实物版本，特别是 J15/J16 编号、pin1 方向和 Bank 电压。本指导没有把建议线束当作实物已接线，也没有报告已完成 Vivado/上板验证。
