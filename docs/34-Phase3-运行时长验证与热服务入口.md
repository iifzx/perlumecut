# 第三十轮：运行时长验证与 ThermalService 新入口

> 日期：2026-11-26 · 承接 `docs/33` §六.1–2
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000039`（v39），本轮无代码改动
> 完整账本：`port/testdata/r32/results.txt`、`port/testdata/r32/sha256.txt`

## 一、结论

- **“开机一小时内触发 VDEC 慢态”不成立**。设备 23:09 重启后，在开机约 48、61、63 分钟各跑一趟 52（4K 自动直出、120 帧），解码分别为 **2088 / 2045 / 2159ms**，v39 diag 全部判为 `fast state`（13.9 / 14.1 / 14.4ms/帧，均为 1.7ms/百万像素）。没有观察到 30→60 分钟之间的状态切换。
- **运行时长假设没有被证实，也没有被完全排除**。本轮只覆盖开机后约一小时；`docs/33` 的慢态可能要在连续运行数小时后才出现。下一步若继续验证，应把观察点拉到 2–4 小时，而不是再重复 30/60 分钟。
- **找到新的温度读取入口**：`hidumper -s ThermalService -a "-t"` 可读到电池、外壳、射频板和 system_h 温度；61 分钟时电池 27.0°C、外壳 28.0°C、system_h 27.5°C。此前 `/sys/class/thermal/*` 对应用 `Permission denied`，并不等于系统服务也不可读。`-l/-s/-p/-a` 当前只返回服务头，没有热档位明细。
- **AVCodecService 看不到本应用实例**：dump 只有 `com.ohos.sceneboard` 的 HEVC  wallpaper decoder。本应用的 `OH_AVCoder` 路径很可能绕开该服务直接走 HDI/codec_host，因此不能用这个 dump 判断应用会话泄漏。
- **发现一例编码尾部波动，但不是像素通路回归**：61 分钟样本的 MP4 哈希从历史锚点 `f27c7d0f…` 变为 `bb2f36bf…`；帧级比对显示前 71 帧完全相同，后 49 帧不同，与稳定对照的平均 PSNR 为 **49.99dB**。紧接着的 63 分钟对照恢复历史 MP4 哈希，且 120 帧 framemd5 与 48 分钟样本逐字节相同。后续回归不能只看 MP4 SHA256，还要看 framemd5/PSNR。

## 二、真机账本

三趟参数完全相同：入口 52、4K H.264 源、120 帧、自动选外部 NV12 直出、CBR 40Mbps、drain=4。

| 样本 | 开机时长 | 总 | 解 | 合 | 编 | 传 | 槽查询 | diag 判定 |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| up48 | 约 48min | 4093 | 2088 | 873 | 412 | 490 | 25+1 | 13.9ms/帧 · 1.7ms/MP · fast |
| up61 | 约 61min | 3842 | 2045 | 810 | 316 | 485 | 40+1 | 14.1ms/帧 · 1.7ms/MP · fast |
| up63（对照） | 约 63min | 4228 | 2159 | 916 | 394 | 538 | 18+1 | 14.4ms/帧 · 1.7ms/MP · fast |

单位 ms。`合` 为合成段，`传` 为外部缓冲交回/上传段。三趟都落在 v39 快态区间，结构和历史快态账本同档。

### 2.1 系统面

61 分钟开跑前：

```
00:10:30 up 1:01
Load average: 12.5 / 12.7 / 12.6
Total: 13.07%; idle: 86.48%
```

跑完后一分钟负载升到 15.5，是测试自身造成的短时上升；五分钟/十五分钟仍为 12.9/12.8，与设备常态一致。

61 分钟后温度：

```
Battery      27.000°C
charger      27.238°C
rfboard      25.954°C
shell_back   28.000°C
shell_frame  28.000°C
shell_front  28.000°C
system_h     27.523°C
```

温度不高，且没有可读的热档位字段，不能据此判断 VDEC 的独立频率状态。

## 三、编码尾部波动

### 3.1 文件哈希

| 样本 | MP4 SHA256 | framemd5 SHA256 |
|---|---|---|
| up48 | `f27c7d0f5bcfb7e8…` | `126f3ff9c6e6a189…` |
| up61 | `bb2f36bf77214a97…` | `69faaf1485948fed…` |
| up63 | `f27c7d0f5bcfb7e8…` | `126f3ff9c6e6a189…` |

up48 与 up63 的 MP4、framemd5 都逐字节相同。up61 的 120 帧中，前 71 帧 framemd5 与稳定样本一致，差异从第 71 帧开始，持续到末尾。

### 3.2 差异量级

用 FFmpeg `psnr` 比较 up61 与 up63：

```
PSNR y:48.509484 u:57.595149 v:56.999817 average:49.991804 min:43.388487 max:inf
```

平均约 50dB，属于高位深度的轻微压缩差异；结合“对照趟完全恢复历史哈希”，更像 VENC 码率控制/时间相关的一次波动，而不是合成器、外部纹理导入或跨距写入的图像错误。当前证据不足以定责到具体编码器机制，留作异常样本保留。

## 四、系统诊断入口

### 4.1 ThermalService

```bash
hdc shell 'hidumper -s ThermalService -a "-t"'
```

注意参数必须走 `-a "-t"`；直接写 `hidumper -s ThermalService -t` 会被 hidumper 当成缺参数。服务 help 还列出 `-l/-s/-a/-p/-i`，但当前账号下这些只返回服务头。

### 4.2 AVCodecService

```bash
hdc shell 'hidumper -s AVCodecService'
```

当前只有系统壁纸的 `OMX.hisi.video.decoder.hevc` 实例，没有 `com.concutharmony.editor`。因此本应用会话状态应从 HDI/codec_host 或 hilog 侧追，而不是等这个服务列出应用实例。

## 五、下一步

1. **运行时长假设延长到 2–4 小时**：一小时内三次快态已经足够，不需要再重复短观察。若设备能连续运行到慢态出现，开跑前后同时抓 `ThermalService -t`、`hidumper --cpuusage` 和 hilog。
2. **VDEC 状态改从 codec_host/HDI 侧找**：AVCodecService 不可用；下一步查 `HdfDeviceServiceManager`、codec_host 日志和编解码服务日志，寻找会话数、频率/档位或资源回收信息。
3. **回归增加帧级校验**：MP4 SHA256 用作强锚点，但出现差异时先跑 framemd5 与 PSNR，避免把编码尾部波动误判为画面回归。
4. **生产提示仍暂缓**：只有确认慢态在常见使用时长内出现，才值得加“检测 + 提示重启设备”；目前一小时证据反而说明它可能不是普通用户的高频问题。

## 六、证据清单

| 证据 | 位置 |
|---|---|
| 48 分钟快态 | `r32/up48-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5` |
| 61 分钟快态（异常编码样本） | `r32/up61-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5` |
| 63 分钟稳定对照 | `r32/up63-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5` |
| 帧级/PSNR 比较 | `r32/up61-vs-up63-psnr.txt` |
| 温度与服务面 | `r32/thermal-zones-up61.txt`、`avcodec-service-up61.txt`、`battery-info.txt`、`display-power-service.txt` |
| 系统服务枚举 | `r32/sa-list.txt`、`ps.txt`、`socperf-service.txt` |
| 总账与哈希 | `r32/results.txt`、`sha256.txt` |
