[![English](https://img.shields.io/badge/Language-English-blue)](README.md) [![简体中文](https://img.shields.io/badge/Language-%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-red)](README_cn.md)

[![discord](https://img.shields.io/discord/1579541820348567585?logo=discord "Discord")](https://discord.gg/3shCmk8Fq2)
[![GitHub Downloads (all assets, latest release)](https://img.shields.io/github/downloads/Auburn/fpvDROID/latest/total)](https://github.com/Auburn/fpvDROID/releases/latest)

# fpvDROID

> **维护说明：** 本项目主要维护鸿蒙（HarmonyOS）版本。Android 及其他版本与原项目 [Auburn/fpvDROID](https://github.com/Auburn/fpvDROID) 保持一致。

## 构建鸿蒙版本

在仓库根目录执行：

```sh
./harmonyos/build.sh
```

首次构建前初始化子模块：

```sh
git submodule update --init third_party/libusb third_party/wifi-sdr
git -C third_party/wifi-sdr submodule update --init external/devourer
```

需要 Python 3、Git、DevEco Studio / `devecocli`、`mipsel-linux-gnu` binutils 和 `xxd`。

HAP 会输出到 `harmonyos/entry/build/default/outputs/default/`。没有配置签名时，文件是 `entry-default-unsigned.hap`。

`./harmonyos/build.sh --sync` 用于刷新生成文件；`./harmonyos/build.sh --check` 只检查生成文件是否最新。更多细节见 [harmonyos/README.md](harmonyos/README.md)。

fpvDROID 能把一台 Android 手机变成 FPV VRX。把一块便宜的、带 RTL8812BU 芯片的 USB Wi-Fi 网卡插到手机上，就能观看 5.8GHz 的模拟或 HDZero 图传。

用 240fps 相机测得的端到端（glass to glass）延迟：
- 首个像素 9ms
- 平均 17ms

![Channel 标签页，左下角预览中显示实时画面](https://github.com/user-attachments/assets/12f6ec39-aa7e-4cf1-b296-7af7aaf47928)

## 需要什么

- 一台运行 Android 10 或更高版本、带有 USB 3 的 USB-C 接口的手机。
- 一块带 Realtek RTL8812BU 芯片的 USB 3 Wi-Fi 网卡。便宜的通用型号也可以：fpvDROID 的开发使用的是
  [AliExpress 上的这款 Comfast](https://www.aliexpress.com/item/1005007123363018.html)（带天线版本）。
- 两者之间需要一个 USB 3 OTG 转接头或数据线。图传需要 USB 3；如果链路只有 USB 2，应用会提示。

应用支持上报 Realtek 自家 USB ID 的网卡（`0bda:b812`，Comfast 就是这种），也支持 TP-Link 的 Archer T4U v3、T3U、T3U Plus 和 T5U Plus 之一。两款 T3U 型号和 T5U Plus 目前尚未测试，欢迎反馈。

fpvDROID 已在 Pixel 8 Pro、Pixel 7a 和 LG G7+ 上测试过。网卡会占用手机的 USB-C 接口，因此观看时无法通过数据线充电。

它显示模拟视频和 HDZero。HDZero 支持是新加入的：使用的是 kepyur 的解码器，在 fpvDROID 中目前只在一台手机（Pixel 8 Pro）上配合真实 VTX 试过。DJI 和 Walksnail 信号会出现在 Spectrum 标签页上，但应用无法解码它们。

## 安装

从[最新发布](https://github.com/Auburn/fpvDROID/releases/latest)下载 [`fpvdroid.apk`](https://github.com/Auburn/fpvDROID/releases/latest/download/fpvdroid.apk) 并在手机上打开。较新的版本会覆盖安装并保留你的设置。

对于尚未发布的改动，[main 预发布版](https://github.com/Auburn/fpvDROID/releases/tag/main-latest)提供 `fpvdroid-main.apk`，每次 `main` 有改动都会重新构建。它与正式发布版使用相同的密钥签名，因此可以在两者之间切换并保留设置。

0.1.0 之前的 APK 各自使用不同的密钥签名。如果手机上装的是其中一个，或者是你自己构建的 fpvDROID，请先卸载它（设置也会一并删除）。较早的 kepyur 构建版是另一个应用，会一直保留到你手动卸载。

## 观看

1. 把网卡插到手机上并打开 fpvDROID。当 Android 询问是否允许应用使用网卡时，选择允许。
2. 稍等几秒：网卡会切换到 USB 3，无线电也会启动。菜单顶部的一行会显示当前状态。
3. 在 Channel 标签页选择频段和频道，或者按 Scan 在所有频道上查找视频。对于 HDZero VTX，先把 System 设为 HDZero（扫描也会自行发现 HDZero 并切换过去）。
4. 点击左下角的小画面。菜单会关闭，画面会铺满屏幕。

要重新打开菜单，按返回键，或者先点一下画面，再点会出现三秒的 MENU 按钮。应用会记住你上次使用的频道。

菜单关闭后，画面旁黑色区域中的数字会说明当前频道接收情况。左侧显示：频道、频率、无线电测得的 VTX 与频道的偏差、画面格式，以及手机电量和温度。右上角是录制按钮（录制时下方会显示片段时长）。右侧下方显示：每根天线的信号强度（dB）；模拟信号显示 **Lock**，即画面中行同步所占的比例；HDZero 显示 **Corrupt**，即接收损坏的块所占的比例（开启 **HDZero: Hide bad blocks** 时，该数字用于判断块是否可信）；适配器数据流中通过 **USB** 到达的比例；以上三项最近两秒内的数值；如果 40 MS/s 持续丢数据，还会显示采样率；**CPU**，即应用中最繁忙的处理线程占用时间（达到 100% 时处理会跟不上，画面会撕裂）；以及自动增益时的增益值。数值偏低时会变成琥珀色，很差时变成红色。

菜单关闭时，每个数字都会保持在固定位置，数字变化时不会移动。如果画面两侧没有黑边，这些数字会排在画面下方的一条横栏里（录制按钮仍在右上角）；只有画面铺满屏幕（Stretch、Crop 或放大）时，数字才会覆盖在画面底部边缘。如果空间不够，不重要的数字会先隐藏。开启眼镜模式后不显示这些数字。

![菜单关闭时的全屏画面](https://github.com/user-attachments/assets/99bc9308-f722-4517-8e93-835b44e3eaa4)

## 功能

### 频谱

![扫描过程中的 Spectrum 标签页，包含一个 DJI 信号、一个模拟信号和两个 Wi-Fi 网络](https://github.com/user-attachments/assets/75744b8d-fa79-4152-b092-8f783b886e94)

- 频谱分析仪大约每两秒扫描一次 5635 到 5955 MHz（Lowband 为 5340 到 5640 MHz）。
- 所选频段的频道显示在图表下方。有信号的频道会亮起并列出，点击模拟或 HDZero 频道即可观看。
- 标记可以从模拟频段切换到 DJI（V1/V2、O3、O4）或 HDZero（Raceband 或 Lowband）的频道。Walksnail Avatar 使用 DJI V1/V2 的频道。
- 无论当前标记的是哪些频道，扫描都会识别 DJI、HDZero 和其他数字信号并标出名称。
- 它还会标出 5 GHz Wi-Fi 网络——这是 5.8 GHz 频段最常见的干扰源——并说明每个网络正在使用还是空闲。

### HDZero

- 在 Channel 标签页把 System 设为 HDZero 即可观看 HDZero VTX。该标签页会像 HDZero 眼镜一样显示它自己的两个频段：Raceband（R1-R8、E1、F1、F2 和 F4）和 Lowband（L1-L8，适用于已解锁低频段的 VTX）。Scan 会在这些频道上自行发现 HDZero，识别出的芯片会显示“HDZ”。
- 画面分辨率取决于 VTX 模式：960 × 720 @ 60fps；540p90 或其裁切模式为 720 × 536 @ 90fps；窄带 540p60 为 720 × 536 @ 60fps；1080p30 为 1440 × 1080 @ 30fps。应用会自动识别并在状态行中显示。960x720p60、540p90 和 540p60（Nano 90 的设置）来自 kepyur，尚未在真实 VTX 上测试。VTX 的其他模式（720p30 和 50、1080p24）尚未解码：此时应用不显示画面，状态行会显示 VTX 所处的模式。
- 画面会按照 VTX 上报的摄像头宽高比显示，与眼镜的显示方式一致：4:3，或者广角摄像头为 16:9（1080p30 始终为 16:9）。View 标签页中的宽高比用于模拟摄像头。
- 飞控 OSD 会按照 HDZero 眼镜的布局叠加在画面上（Picture 标签页中的 HDZero: Show OSD 可以关闭）。在 4:3 画面上，字符会比眼镜上更窄，因为眼镜会把 OSD 铺满整个 16:9 屏幕。
- 信号较弱时，画面会继续显示，只是噪点越来越多，直到信号真正消失。在 kepyur 的弱信号修复之前，解码器大约会提前 8 dB 卡死。只有噪声的部分会被丢弃，因此最后一张正常画面会保留下来。接收太弱、不可信的块会保留前一帧画面一到两帧，而不是闪烁；这样能消除弱信号画面中一半以上只闪一帧的情况（可在 Picture 标签页用 HDZero: Hide bad blocks 关闭）。
- 关闭 Vsync 时，画面会像模拟信号一样，随着解码分条绘制：在 kepyur 的手机上，这让画面提前了大约 10 ms（尚未在本应用中测量）。
- HDZero 同样支持分集：Combine 会把两根天线按载波合并，Best 会在当前天线信号弱时改用更强的那根。
- 自动增益会按照 HDZero 解码器的需要跟随信号电平。
- 解码器来自 kepyur，运行在五个线程上，需要性能较好的手机；如果跟不上，应用会给出提示。
- 在 Spectrum 标签页中，点击被识别为 HDZero 的信号，或者点击已标记为 HDZero 频道的频道，即可观看。

### 画面

![眼镜模式：画面并排显示两次](https://github.com/user-attachments/assets/271eca40-abcb-48d1-b227-01e407a1060c)

- 宽高比：模拟摄像头可选 4:3，或广角摄像头的 16:9。HDZero 使用 VTX 上报的宽高比。
- 缩放：完整显示画面并保留黑边（fit）、拉伸到屏幕（stretch），或者裁切铺满屏幕（crop）。
- 眼镜模式：画面左右并排显示两次，分别对应装在手机眼镜中的两只眼睛。通过大小、瞳距以及水平和垂直偏移滑块，让两个画面与镜片对齐。

在 View 标签页拖动滑块时，菜单会让到一边，方便你直接在画面上观察变化。

### 图像

![Picture 标签页](https://github.com/user-attachments/assets/26a2fcf5-d05a-4bcb-aae9-d4200a8b6b19)

| 设置 | 作用 | 默认值 |
|---|---|---|
| Analog: Comb filter | 让文字和细节更清晰，避免出现彩虹边缘。关闭可节省处理性能 | 开启 |
| Analog: Smooth lines | 让画面更稳定，斜线平滑而不是锯齿状 | 开启 |
| Analog: Hold torn lines | 因干扰而撕裂、或丢了一两帧的行会显示之前的画面。关闭可节省处理性能 | 开启 |
| Analog: Auto levels | 根据视频信号调整黑白点，在不裁切的情况下提高对比度 | 开启 |
| Analog: Noise filter | 减少彩色噪点和颗粒。需要开启 comb filter。关闭可节省处理性能 | 开启 |
| Max screen Hz | 让屏幕保持在最快刷新率 | 开启 |
| Vsync | 只显示完整画面。关闭时，画面每一部分一解码就立即绘制 | 关闭 |
| HDZero: Show OSD | 在 HDZero 画面上显示飞控 OSD | 开启 |
| HDZero: Hide bad blocks | HDZero 画面中接收太弱、不可信的块会保留前一帧画面一到两帧，而不是闪烁。关闭可节省处理性能 | 开启 |

前五项都不会增加延迟。

解码器以彩色显示 NTSC 和 PAL，当色度信号太弱时自动变为黑白。信号弱到找不到同步脉冲时，画面会保持住；对于画面中出现亮光时同步电平会跳变的发射机，画面也会保持住。它会从画面本身学习摄像头的黑白范围，因为很少有摄像头严格符合标准电平：摄像头发送过的最暗和最亮值会被绘制成黑色和白色。这个范围只会扩大（更亮的天空会在十分之一秒内被纳入，之后较暗的场景不会被拉伸）。只有干净信号才能教会它，因此噪声不会扩大范围；在弱信号下仍会使用已经学到的范围。Picture 标签页中的 Auto levels 可以关闭它。

Max screen Hz 和 Vsync 与延迟有关。关闭 Vsync 后，在图形能力允许的手机上，应用会直接绘制到屏幕正在显示的缓冲区。

#### 实测延迟

在屏幕刷新率为 120 Hz 的 Pixel 8 Pro 上，使用默认设置（Max screen Hz 开启、Vsync 关闭）。
通过 240fps 录像测试，使用闪烁 LED 测量 glass-to-screen 延迟。

| 测量项 | 结果 |
|---|---|
| 画面开始变化 | 13 ms |
| 画面变化一半 | 22 ms |

### 信号

![Signal 标签页，Diversity 设为 Combine](https://github.com/user-attachments/assets/0b162e6a-8b9e-4702-8bb0-486e0bf9b335)

- SDR 采样率：40 MS/s 能听到更多频道内容，20 MS/s 对 USB 链路更轻松。默认的 Auto 会先使用 40，当 40 持续丢数据时自动切换到 20；选择 40 则无论发生什么都会保持在 40。
- Diversity 会使用网卡的两根天线。Combine 把两根天线叠加，一根出现衰落时另一根可以补上。Best 会使用当前更干净的那根，处理负担更小，并且切换时画面不会跳变。
- Tune beside the channel 会把芯片的盲区移出画面，避免左边缘出现条纹和重影轮廓。需要 40 MS/s。
- Blind spot repair 会在信号强时清除这些条纹和轮廓，适用于 20 MS/s 或没有在频道旁调谐的情况。
- 增益可以自动控制（弱信号时提高；在 20 MS/s 或未在频道旁调谐时，如果近处发射机使适配器过载，会降低增益），也可以手动设置。
- 设置下方的一行数字会显示 USB 速度、处理负载、丢块、重启次数和画面延迟。
- 数字下方的 **Developer options** 会把适合随错误报告发送的内容保存到 **Download/fpvDROID**：一份 IQ 采样（2、5 或 10 秒的频道原始数据，包含两根天线和应用日志，打包成一个 .zip；在 40 MS/s 时每秒约 100 到 200 MB，采用无损压缩），以及单独的应用日志文本文件。

### 录制

你可以录制任何模拟频段上的 NTSC 或 PAL（包括 Raceband 和 Lowband），以及应用支持的所有 HDZero 模式（720p60、960x720p60、540p90、540p90 crop、540p60 和 1080p30）。

1. 打开频道画面并进入全屏。画面锁定后，点击右上角的录制按钮（红点）。（开启眼镜模式时没有按钮：请使用下方的 **Auto-record**。）
2. 再次点击它（此时变成红色方块），即可把片段保存到 **Movies/fpvDROID**。你可以在图库中回放，或者从 **Menu → DVR** 打开该文件夹。

每个片段都是只包含视频的 MP4，内容为接收到的画面，包括屏幕上的 OSD。模拟 OSD 是接收画面的一部分，始终会被录制；HDZero 的 OSD 可以排除（见下方的 **HDZero: Record OSD**）。切换频道或开始扫描会保存当前片段。

#### DVR 设置

打开 **Menu → DVR**，可以修改片段何时开始和停止、占用多少存储空间，以及查找已有片段。

| 设置 | 作用 | 默认值 |
|---|---|---|
| Auto-record | 画面稳定一秒后开始录制，画面开始变成彩条时保存。 | 关闭 |
| HDZero: Record OSD | 在 HDZero 片段中录制飞控字符。关闭后字符仍会显示在屏幕上，但片段中只有画面。已经开始录制的片段会保持开始时的设置。 | 开启 |
| Quality | 选择 **Low**、**Balanced** 或 **Best**。菜单会显示首选硬件编码器对应的 Mb/s 以及适用信号：信号锁定后显示该信号的值（**Balanced · NTSC 7 Mb/s**、**Balanced · HDZero 720p60 10 Mb/s**）；锁定前，在模拟频道上显示 NTSC 和 PAL 的值，在 HDZero 频道上显示 HDZero 各模式的范围（**Balanced · HDZero 8–12 Mb/s**）。**Custom bitrate...** 可以输入精确的目标码率。 | Balanced |
| Keep recordings | 片段最多可占用的空间：**1**、**5** 或 **20 GB**，或者 **Custom...**。每次保存片段后，应用会删除最旧的片段，直到剩余片段能放下（最新片段始终保留）。如果选择的限制低于当前已占用的空间，删除前会先询问。只统计和删除本应用安装产生的片段。 | 全部 |
| Recordings | 应用已生成的片段数量、总大小和总时长，以及手机剩余空间。**Open** 会在手机的文件应用中打开该文件夹。 | |

开启 **Auto-record** 时，每次信号恢复都会开始一个新片段。如果想在短暂掉线期间保持同一个片段，请关闭它并使用 **Record**。如果手动停止片段，**Auto-record** 会等待新的信号。

录制优先使用设备的硬件 HEVC（H.265）编码器，失败时回退到硬件 H.264。
片段使用方形像素，因此每个播放器和编辑器都会按照录制开始时的 **View → Aspect ratio** 设置显示。PAL 片段为 768 × 576（4:3）或 1024 × 576（16:9），包含画面的每一行。
对于 NTSC，应用会先尝试 646 × 484（4:3）或 860 × 484（16:9），60 fps，并使用所选码率测试每个编码器。如果该尺寸失败，则尝试同样帧率的 640 × 480 或 864 × 480；这种尺寸会省略接收画面顶部两行和底部两行。

HDZero 片段会采用眼镜显示的画幅（由 VTX 上报）以及该模式的帧率：

| 模式 | 片段 |
|---|---|
| 720p60, 960x720p60 | 960 × 720（4:3 摄像头）或 1280 × 720（16:9 摄像头），60 fps |
| 540p90, 540p90 crop | 720 × 536，90 fps |
| 540p60 | 720 × 536，60 fps |
| 1080p30 | 1920 × 1080，30 fps |

如果编码器不接受 536 行，应用会尝试 528 行，即省略顶部四行和底部四行。
切换模式且画面尺寸不同会保存当前片段。
[DVR 技术说明](docs/development.md#android-dvr) 介绍了应用如何选择编码器。

### 出现问题时

菜单顶部的一行会显示网卡正在做什么。菜单关闭时，如果有需要报告的信息，它会显示在画面上。除非明确提示，否则不需要你处理。

- 如果无线电没有启动或停止发送数据，应用会在原来的频道上重新启动它。
- 有些手机会每隔几秒到几分钟锁死网卡的 USB 3 链路。网卡会自行恢复；如果持续发生，应用会提示换一台手机或网卡可能会更好。
- 因数据流重启而撕裂的帧不会显示，上一帧会保留。
- 手机性能跟不上时，应用会提示，并列出可以关闭的设置。
- 如果菜单关闭时画面消失（例如网卡被拔出），菜单会打开并说明原因，画面恢复后再自动关闭。
- 屏幕熄灭时，应用会立即释放网卡；切换到其他应用 30 秒后也会释放。返回时它会重新打开网卡。应用只在自己位于前台时保持屏幕常亮，并在释放网卡时关闭 RTL8812BU 的芯片，避免一直插着的网卡继续消耗电量。

## 与 kepyur 版本相比的变化

当 fpvDROID 从 kepyur 分叉出来时，kepyur 的 Android 应用会扫描频段、列出找到的发射机，并显示你点击的那个。fpvDROID 在它的无线电和解码器基础上增加了：

- 处理部分手机上的 USB 3 链路错误，这些错误会导致信号卡死。某些手机因此从无法使用变成可以正常使用。
- 改进的解码器：在弱信号下大幅提升画质和同步锁定能力。
- 更快的解码器：重新实现了滤波器，在手机上的处理器占用减少约 40%，帮助较慢的手机跟上解码。
- 用标签页菜单取代发射机列表。可以直接选择任意频段和频道，扫描变成可选项，并会记住频道。
- [录制](#录制)会把接收到的画面保存到设备图库。
- Spectrum 标签页，以及 DJI、HDZero 和 Wi-Fi 识别。
- 图像处理：用于 NTSC 和 PAL 的逐行 comb filter、平滑线条，以及把受干扰撕裂的行保留为前一帧。
- 双天线分集和频道旁调谐
- 盲区修复，用于消除网卡在左边缘留下的条纹。
- 在 20 MS/s 时启用网卡自带的 20 MHz 滤波器，噪声降低约 2 dB。
- 从 kepyur 移植回来的 HDZero（包括 OSD）；kepyur 在分叉之后才加入 HDZero。fpvDROID 还能解码它的 1080p30 模式和 540p90 crop，支持 Lowband，按 VTX 的宽高比显示画面，并完整绘制最后一行。
- View 设置：宽高比、缩放和眼镜模式。
- 更低的延迟（[实测结果](#实测延迟)）。画面解码时按条绘制，在手机允许时直接写入屏幕缓冲区，并让屏幕保持在最快刷新率。

kepyur 后来也采用了 fpvDROID 的模拟解码器和低延迟绘制方式，所以现在两个应用都具备这些能力。

## 致谢

- [kepyur](https://github.com/gilankpam/kepyur) 是 fpvDROID 分叉来源的应用，也是其 HDZero 解码器的来源。
- [hdzero-goggle](https://github.com/hd-zero/hdzero-goggle) 是 OSD 字体（MIT：[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）和 OSD 布局的来源。
- [Play RX](https://github.com/scerstt/PlayRX)，一个基于 kepyur 的 Windows 接收器，是 Smooth lines、双天线合并、频道旁调谐和更稳健的 USB 流式传输的来源。
- [wifi-sdr](https://github.com/snokvist/wifi-sdr) 和 [devourer](https://github.com/OpenIPC/devourer) 让网卡能够输出原始无线电采样。
- [FPVDesktopWiFiReceiver](https://github.com/Pwn3dP4nd4/FPVDesktopWiFiReceiver) 是数字信号检测器和 Wi-Fi 标记思路的来源。

## 构建与细节

[docs/development.md](docs/development.md) 包含构建步骤、手机和桌面测试工具，以及扫描和 Spectrum 标签页背后的精确规则。

许可证：GPL-2.0（wifi-sdr 仅使用 GPL-2.0）。
