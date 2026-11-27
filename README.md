# PCD-Cli / PCD-Core

被动空化检测（Passive Cavitation Detection）的**命令行产品版**：无前端、无打包器、无自动更新，只有后端闭环控制与完整数据采集。算法来自 Washington University Chen 实验室（Chien 等, *CMMM* 2022, [9867230](https://doi.org/10.1155/2022/9867230)）。本实验室 PCD 中心约 **3 MHz**，稳态空化 SC 用 **2f（3.0 MHz）**，不用原文因 4.7 MHz PCD 而选的 3f（4.5 MHz）。

本项目 fork 自 `AsagiriBeta/Public-Feedback-Control` 与 `jiaxuanli2504-cell/Passive-Cavitation-Detection`，目标是边缘计算场景下的最小可用产品：用少量代码完成成熟闭环，采集数据一次存全，出图供人复核。

运行需要 **MATLAB R2026a**、**Instrument Control Toolbox**、已安装的 **NI-VISA**。唯一的入口是 `pcd_cli.m`，加参数即可完成从单次采集到闭环反馈的全部流程。

## 硬件

| 角色 | 型号 | 接口 |
|------|------|------|
| 示波器 | **RIGOL DHO814**（DHO800 系列） | USB-VISA / USBTMC |
| 信号源 | **RIGOL DG2052**（DG2000 系列） | USB-VISA |

VISA 地址不写死在代码里。运行 `pcd_cli config --auto` 会枚举本机 VISA 资源、逐个发 `*IDN?` 读出型号，自动填好 DHO814 / DG2052；已有地址不会被冲掉。也可以直接编辑纯文本配置文件 `<工作根>/rigol_config.ini`。

### 接线（本实验室）

| 示波器 | 信号 |
|--------|------|
| **CH1** | 波形发生器回读（触发；FFT 应见 **1.5 MHz**） |
| **CH2** | PCD 接收 |

DHO814 没有 EXT 口，因此用 CH1 边沿触发每一发。无换能器/50 Ω 负载时不要打开射频输出。

## 采集链（改之前先读这一节）

下面三条都是拿真实数据定位出来的，改动前请确认没有把问题放回去。改完跑一次：

```matlab
pcd_cli selftest       % 不需要接仪器
```

### 1. 波形必须用 WORD 读，不要改回 BYTE

`rigol_dho814_read_channel.m` 用 `:WAVeform:FORMat WORD`。DHO814 是 12 位 ADC，BYTE 只取低 8 位，等于白扔 24 dB 动态范围。实测某轮数据里 IC 频带（3.3 MHz 一带）的信号只有 20–95 µV，而 BYTE 的量化噪声 RMS 就有约 72 µV —— 那时**测到的全是量化本底**。

字节序**不能**靠发命令声明：DHO800 的 `:WAVeform:*` 一共 14 条命令，**没有** `:WAVeform:BYTeorder`（手册 3.28 逐节核对过）。所以解码按约定来：小端 + 手写字节拼装（不依赖宿主机字节序），并用 `YREFerence` 反推 WORD 到底是有符号补码还是偏移二进制（手册 3.28.11 只说它随 FORMat 变、没写是哪种）——参考位置在 0 附近按补码解，在 32768 附近按偏移二进制解。实现见 `rigol_decode_waveform.m`。

### 2. CH2 量程要留余量，削顶帧必须重采

量程照**上一帧**峰值定（`pcd_run_experiment` 的 `set_ranges`，系数 `K_DIV=1.0`：峰值占 1 格，半边满量程 ≈ 4×峰值）。旧的 `/3.2` 余量只有 36%，信号一变大就顶穿量程。

为什么必须拦：**对称削顶只生奇次谐波**（3f/5f），偶次反而被压掉，于是 3f 假性飙升。实测那一轮 92 帧里有 **26 帧（28%）** 峰值贴在竖直量程上限，其中 3f 电平最高的一帧比中位帧高约 45 dB。不剔除的话，闭环会把 3f 的假性飙升当成「空化增强」去追目标值。

判定在 `rigol_dho814_clipped.m`：峰值贴到满量程 **90%** 即判削顶（旧版是 98%，软削顶「平顶但峰值略低于满格」会漏过去，已改；`tests/pcd_selftest_acquisition.m` 自检也按 90% 写）。**不要**改用波峰因数判：实测统一到「猝发段」口径后，削顶帧 1.13–2.29、其余帧 1.51–5.19，两段区间重叠、分不开；满量程是硬边界，才分得开。

> 事后怎么判断一帧有没有被削顶：算 `峰值 / SCALe`。贴住的帧这个比值会聚在 4.0–4.37（标称 ±4 格，实测硬上限 4.368），而且**在量程各不相同时比值一致**——被钉在量程上限就是这个指纹；正常帧明显小于 4。

### 3. 水平偏移显式归零，并记录波形几何

`rigol_dho814_setup.m` 里 `:TIMebase:MAIN:OFFSet 0`。以前从不设置它、用的是仪器残留状态：实测某轮 92 帧里 1 ms 的猝发只有 0.42 ms 落在采集窗内（猝发起点一致在 1.180 ms、零抖动）。后果是 SC/IC 被占空比稀释约 11 dB，而且**稀释系数取决于一个不受控的参数** —— 换台机器、或有人动过面板，标定就变了。

手册里有两个容易望文生义的地方，别拿它们当依据：

- `:TIMebase:HREFerence:MODE LB` **不是**「把触发点放在屏幕左边」。手册 3.26.7 写的是「改变水平时基时，围绕屏幕左侧扩展或压缩波形」——它是**缩放锚点**，与触发点落在窗内哪个位置无关。
- `:WAVeform:XORigin?` 在 **RAW** 模式下返回的是**内存**波形的起始时间（手册 3.28.7）。内存记录与屏幕窗不重合时，第 1 个采样点就不在触发点上 —— 这本身就能造成一个固定偏移，而且归零 `MAIN:OFFSet` 治不了它。

所以每轮采集做三件事：① `MAIN:OFFSet` 归零（消除不受控状态）；② 读回 `XORigin/XREFerence/YORigin/YREFerence/YINCrement` 存进数据（`wf_*` 字段）；③ 跑一次 `check_burst_window`，把猝发在窗内的位置打进日志、存成 `burst_align`。对齐对不对，看日志那行与 `burst_align.in_window`，不要靠猜。

### 存进 .mat 的采集质量元数据

| 字段 | 含义 |
|------|------|
| `n_clip_retry` | 因削顶被丢弃并重采的帧数（未进 V/SC/闭环/图） |
| `n_prime_discard` | 只为标定量程而未入库的帧数（正常为 1） |
| `pcd_scale_vdiv` / `tx_scale_vdiv` | 结束时 CH1/CH2 的量程 (V/div)，解释竖直分辨率 |
| `timebase_offset_s` | 采集时实际生效的水平偏移 |
| `wf_xorigin_s` / `wf_xref` | RAW 模式下内存波形的起始时间 / 时间参考基准 |
| `wf_yorigin` / `wf_yref` / `wf_yinc` | 竖直原点 / 参考位置 / 单位电压；`wf_yref` 反映二进制约定 |
| `burst_align` | 猝发在窗内的位置：`burst_s` / `win_s` / `start_s` / `in_window` |
| `waveform_format` | `WORD`（16 位容器 / 12 位 ADC） |

> 真机看 `n_clip_retry` 是否接近 0；不是 0 就说明量程/触发还要调。

## 命令行用法

所有命令都是 `pcd_cli <子命令> [参数]`；参数写成 `--freq 1.5`、`--freq=1.5` 或 `freq=1.5` 都可以。

```matlab
% 1) 不接仪器的采集链自检（解码、削顶、参数、绘图、存盘）
pcd_cli selftest

% 2) 仪器配置：查看 / 自动扫描 / 打印配置文件路径
pcd_cli config --show
pcd_cli config --auto
pcd_cli config --file

% 3) 开环单次采集：发一帧、收一帧，写 raw.mat 与分析图
pcd_cli oneshot --freq 1.5 --volt 100 --prf 100 --ncycle 1000 --npts 100000

% 4) 闭环实验（阶段4）：假超声基线 + 2f 反馈调压
pcd_cli run --mode feedback --freq 1.5 --volt 100 --prf 100 --duration 30 ...
            --base 100 --max 120 --step 5 --target 2 --iclimit 1 ...
            --ctrl 2f_window_sum --gain 40 --study mouse01 --out data/mouse01_run
```

`--mode` 可选：

| 值 | 含义 |
|----|------|
| `before` | 阶段2：无微泡，猝发，CH1+CH2 |
| `open_mb` | 阶段3：有微泡开环（输液泵已在跑，不等待注射） |
| `feedback` / `during` | 阶段4：基线 + 闭环（同样假定泵已在输液） |

常用参数（`--ncycle` 与 `--cav` 二选一，同时给以 `--ncycle` 为准）：

| 参数 | 含义 |
|------|------|
| `--freq` / `--volt` | FUS 频率 (MHz) / 发生器电压 (mVpp)，必填 |
| `--prf` / `--duration` | 脉冲重复频率 (Hz) / 墙钟总时长 (s)，必填 |
| `--ncycle` / `--cav` | BurstCount / 空化率 (%)，按占空比互算 |
| `--npts` | 采样点数，受 `pcd_param_limits` 上下限约束 |
| `--base` / `--max` / `--step` | 假超声电压、闭环上限、每次调压步长 (mVpp) |
| `--target` / `--iclimit` | SC 目标 dB / IC 上限 dB |
| `--ctrl` | 控制量：`2f_window_sum`（默认）、`2f_peak_over_floor` 等 |
| `--gain` | 功放倍率；只用于日志换算，不改发生器电压 |
| `--mb` | 上微泡后等待秒数 |
| `--study` / `--out` | 实验编号 / 保存目录（默认 `<工作根>/data`） |

安全约定：电压单位一律是 mVpp；频率/电压/PRF/时长缺失或非法时直接报错，**绝不静默兜底成默认值**，避免误开射频。手动信号源（`rigol_config.ini` 里 `awg_mode=manual`）只支持采集，不做闭环。

### 保存的数据

每一轮（含 oneshot）写成一个目录，raw 与分析图放在一起，便于日后复核与作图：

```
data/<study>_YYYYMMDD_HHMMSS/
  raw.mat           % 与旧扁平 .mat 同一套字段（顶层旧名 + params）
  params.txt        % pcd_save_params 快照
  fft_ch1.png       % CH1 谱，标 f0
  fft_ch2.png       % CH2 谱，标 f0/2f
  time_ch1_ch2.png  % 短时域片段
  pulse_sc_ic.png   % 电压 / SC / IC / 2f-vs-EMI（多帧且有这些向量时）
```

DHO814 屏幕上有 Math FFT，但闭环用的 SC/IC 和存盘分析都在**电脑端 FFT** 完成，不依赖把示波器 MATH 波形读回来。出图只在存盘结束时做一次；画失败也不丢 raw。

## 目录结构

```
pcd_cli.m              唯一入口：参数解析 + 无界面适配层 + 运行锁
pcd_setup.m            把子目录加入 MATLAB 路径
pcd_root.m             可写工作根目录（PCD_HOME 可覆盖）
src/core/              参数校验、采集/闭环、信号处理、存盘与作图
src/io/                仪器会话、VISA 锁、通道标签、接线说明
rigol/                 DHO814 / DG2052 驱动与 VISA 工具
tests/                 不接仪器的采集链自检
```

CLI 用 `containers.Map` 作为运行锁主人（不用 figure），因此 `matlab -batch "pcd_cli selftest"` 在无图形环境下也能跑。

## 许可

©2022 Washington University。非商业、非临床、不可用于人体。RIGOL 仪器层为本实验室扩展。
