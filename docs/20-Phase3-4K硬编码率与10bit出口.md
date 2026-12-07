# Phase 3 第十四轮：4K 硬编的码率控制、10-bit 出口的真面目

> 2026-11-24 · 承接 `docs/19` §八 第 1、2、4 项（第 3、5、6、7 项本轮未动）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000018`（v19），`libconcat_harmony.so` 33.17MiB，HAP 175.7MiB

这一轮把编码侧最后两个问号拉直了，答案一好一坏。

好的一半：**4K H.264 硬编不但能跑，码率控制还真落地**——用真 4K 源（28.3Mbps、300 帧）端到端导出 120 帧，CBR 40/20 Mbps 两档实测 38.92/20.09 Mbps（误差 −2.7%/+0.4%），默认 VBR 47.18 Mbps 对隐含目标 48.5（−2.7%）；编码段稳定在 **70.0–70.8 ms/帧**，三档码率几乎不改变它，说明成本由 4K 像素和内容复杂度决定，不由目标码率决定。

坏的一半：**`OMX.hisi.video.encoder.hevc` 能力表里的 `RGBA1010102` 是"表里有、口不收"**。configure/start 都 ok，推第一、二帧也 ok，第三帧的 `QueryInput` 直接回 `AV_ERR_INPUT_DATA_ERROR (10)`，一个包都没出来。docs/13 等的那个"不经 P010 的 10-bit 出口"，在这台机器的 buffer 输入路上走不通。

意外的一半：**8-bit RGBA 反而能直喂**（AVC 5 包 632KiB、HEVC 5 包 834KiB，3 帧均出包）。这意味着 `encode/oh.rs` 每帧的 swscale RGBA→NV12 在 4K 上可能是白付的，下一轮值得做 A/B。

另外把 docs/18 缺的"1440p 表面 + 900p 中代"补上了：2560×1440 表面、中代理 1600×900、300/300 帧、29.9fps、解码 EMA 22.5ms——表面尺寸不是瓶颈，代理尺寸才是。

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 编码器开箱（24 档） | ✅ | avc/hevc × 1080p/4K × NV12/RGBA/RGBA1010102 × 按 MIME/按名字，20 绿 4 红 | `r14-encoder-probe.txt` |
| 2 | 编码器吃数据（推帧） | ✅ | NV12/RGBA 四种组合全收；HEVC RGBA1010102 推第 3 帧 `input data error (10)`，0 包 | `r14-encoder-push-probe.txt` |
| 3 | 4K H.264 硬编（真 4K 源） | ✅ | 120 帧 20196ms（**168.3 ms/帧**）；解 3540 / 合 6721 / 编 8498ms | 基准页 19 号 · `r14-4k-default.txt` |
| 4 | CBR 40 Mbps | ✅ | 实测 **38.92 Mbps（97.3%）**，编 70.0 ms/帧 | 基准页 20 号 · `r14-4k-cbr40.txt` · ffprobe |
| 5 | CBR 20 Mbps | ✅ | 实测 **20.09 Mbps（100.4%）**，编 70.0 ms/帧 | 基准页 21 号 · `r14-4k-cbr20.txt` · ffprobe |
| 6 | 默认 VBR | ✅ | 实测 **47.18 Mbps**（隐含目标 48.5，97.3%） | 基准页 19 号 · ffprobe |
| 7 | 10-bit 编码出口（RGBA64→1010102） | ❌ 平台不收 | configure/start ok，推 3 帧即 `AV_ERR_INPUT_DATA_ERROR` | 基准页 23 号失败 · `r14-depth-10bit.txt` · 24 号复现 |
| 8 | 1440p 表面 + 900p 中代 | ✅ | 2560×1440 · 29.9fps · 300/300 · 解 EMA 22.5 / 均值 21.2ms | `r14-1440p-900p-trace.txt` |

## 二、编码器开箱：24 档，只有 AVC 的 10-bit 被 configure 拒

`encoder_probe()` 对 avc/hevc × 1080p/4K × NV12/RGBA/RGBA1010102，每条路都走 `create → configure(30fps, CBR 20Mbps, 对应 profile) → start → stop`，`CreateByMime` 与 `CreateByName` 各一遍：

| | 1080p NV12 | 1080p RGBA | 1080p 1010102 | 4K NV12 | 4K RGBA | 4K 1010102 |
|---|---|---|---|---|---|---|
| `OMX.hisi.video.encoder.avc` | ok | ok | **unsupported (9)** | ok | ok | **unsupported (9)** |
| `OMX.hisi.video.encoder.hevc` | ok | ok | ok | ok | ok | ok |

按名字与按 MIME 完全同结果，说明能力归属没有"另一个实例"的问题。三条读法：

1. **4K 硬编可用**：4K NV12 的 configure/start 全绿，docs/19 §二.2 的"尺寸到 4096×4096"不是纸面参数。
2. **AVC 没有 10-bit**：`RGBA1010102` 被 configure 以 `AV_ERR_UNSUPPORT (9)` 拒掉，符合 H.264 8-bit 的设计，不是缺陷。
3. **HEVC 的 1010102 configure 通过**——但"接受参数"不等于"接受数据"，见下一节。

## 三、吃数据：RGBA 收，RGBA1010102 不收

`encoder_push_probe()` 每档推 3 帧合成画面（NV12 灰帧 / RGBA 斜纹 / 1010102 打包斜纹），再收包：

| 档位 | configure | start | push 0/1/2 | 出包 | 字节 |
|---|---|---|---|---|---|
| avc 1080p NV12 | ok | ok | ok/ok/ok | 5 | 2165 |
| avc 1080p RGBA | ok | ok | ok/ok/ok | 5 | 647029 |
| avc 1080p 1010102 | **unsupported (9)** | — | — | — | — |
| hevc 1080p NV12 | ok | ok | ok/ok/ok | 5 | 2342 |
| hevc 1080p RGBA | ok | ok | ok/ok/ok | 5 | 854042 |
| hevc 1080p 1010102 | ok | ok | **ok/ok/`input data error (10)`** | 0 | 0 |

两条结论：

- **十位不行**：第 3 帧才炸，是同步 buffer 的异步校验——前两帧只是进了队列，编码器处理第一帧时发现数据不合规，错误挂在下一轮 `QueryInput` 上。基准页 23 号（`encode_10bit_bench`，深帧 RGBA64 → 打包 → HEVC Main10）在同一步失败，报的也是 `query input: OH_AVCodec input data error (10)`，两条路互相印证。
- **八位 RGBA 行**：3 帧出 5 包、编码字节正常，说明编码器的输入口吃 packed RGBA8888。当前 `encode/oh.rs` 是每帧 swscale 把 RGBA 转 NV12 再喂（4K 33MB/帧），这条路有可能是白付的——列入下一轮 A/B。

至于 1010102 为什么不收，现有证据只能排除"configure 参数写错"和"buffer 容量不够"（容量检查在 `push_input` 里，越界会先报 `ErrCode(3)`，本轮没触发）。剩下的可能：这个格式是 surface 输入专用；或驱动只实现了枚举、没实现 buffer 路径。**"能力表列了"和"能用"是两件事**——docs/19 §二.2 那句"10-bit 出口的另一半"要改成"半个"。

## 四、4K 硬编：真 4K 源的第一份端到端数

源是 `bench-4k-h264.mp4`（3840×2160、30fps、H.264 High@5.1、**28.3 Mbps**、300 帧、10s），原尺寸解码 → GPU 合成 → 4K H.264 硬编，各跑 120 帧：

| 档位 | 总耗时 | ms/帧 | 解码 | 合成 | 编码 | 编码 ms/帧 | 输出 | 实测码率 | 目标达成 |
|---|---|---|---|---|---|---|---|---|---|
| 默认（VBR，隐含 48.5） | 20196ms | 168.3 | 3540 | 6721 | 8498 | 70.8 | 22.5MiB | **47.18 Mbps** | 97.3% |
| CBR 40 Mbps | 20840ms | 173.7 | 3655 | 7493 | 8397 | 70.0 | 18.6MiB | **38.92 Mbps** | 97.3% |
| CBR 20 Mbps | 21270ms | 177.3 | 3715 | 7852 | 8398 | 70.0 | 9.6MiB | **20.09 Mbps** | 100.4% |

`ffprobe` 回读三份文件（`High@5.1`、3840×2160、30fps、120 帧、4.000s）：

| 文件 | 码率（ffprobe） | 大小 |
|---|---|---|
| `r14-rate-4k-default.mp4` | 47.176 Mbps | 23.59MB |
| `r14-rate-4k-cbr40.mp4` | 38.919 Mbps | 19.46MB |
| `r14-rate-4k-cbr20.mp4` | 20.084 Mbps | 10.04MB |

三个读法：

1. **码率控制落地**：两档 CBR 与默认 VBR 都在 ±2.7% 内，CBR 20 甚至 +0.4%。`EncodeOptions.bitrate_kbps + RateMode::Cbr` 一路传到 OH 的 `video_encoder_bitrate_mode`，没有在中途被改写。
2. **编码耗时与码率无关**：70.8 / 70.0 / 70.0 ms/帧——4K 硬编的成本由像素吞吐和内容复杂度决定，降码率不省时间。这解释了 docs/08 里"编码段是最大单项"的结论为什么一直不变。
3. **合成段已与编码段同量级**：56–65 ms/帧（4K RGBA8 = 33MB/帧上传），三档里合成的占比 33%–37%，编码 39%–42%。4K 导出的瓶颈现在是"合成 + 编码"两段并列，不再只是编码器。

和 docs/08 的旧数不能直接比：那一轮是 360p 源放大到 4K（21.9s / 182.2 ms/帧，编码 7.6s），本轮是真 4K 源（20.2s / 168.3 ms/帧，编码 8.5s）。编码段慢了 0.9s 是因为内容更难、码率更高（28.3Mbps 的源 vs 放大出来的平滑画面），不是回归。

顺带记一笔容器开销：`outputBytes` 与落盘文件差 4–5%（编码器字节数 vs 含容器），报告里两个数都留。

## 五、1440p 表面 + 900p 中代：补上 docs/18 缺的那格

Player 表面切到 1440p（1280×720vp → **2560×1440 px**，`Rgba8Unorm`），源为 4K HDR10（HEVC Main10、深帧软解），代理两档各播 10s：

| 表面 | 代理 | 解码 EMA | 解码均值 | 峰值 | 帧数/上屏 | 输出 |
|---|---|---|---|---|---|---|
| 2560×1440 | 小代 1280×720 | 22.1 | 20.5 | 185.6 | 300/300 | 29.8fps |
| 2560×1440 | 中代 1600×900 | **22.5** | **21.2** | 188.8 | 300/300（丢 0） | 29.9fps |

trace 原文：

```text
preview: Maleoon 920 (Gl) surface 2560x1440 Rgba8Unorm
preview: layer clip Clip#0v0 opened ... HDR10/PQ · 16bit 深帧 · 软解 ... 中代理 3840x2160→1600x900
preview: layer final HDR10/PQ · 16bit 深帧 · 软解 · 22.5ms/帧 · 峰 188.8ms · ≤44fps · 中代理 3840x2160→1600x900
preview: 300 presented / 300 decoded · 0 dropped · decode avg 21.2ms · peak 188.8ms · spikes 1
```

两个读法：

1. **900p 只比 720p 贵 0.4ms**（22.5 对 22.1 EMA），远小于 docs/19 在 1080p 表面量的 4.9ms 差（28.6 对 23.7 的小代/中代段）；跨会话单样本，但方向一致——代理尺寸是主项，表面尺寸不是。
2. 1440p 表面不比 1080p 表面贵：docs/19 的 1080p 表面 + 中代是 EMA 28.6 / 均值 25.3，本轮 1440p 表面 + 中代 22.5 / 21.2 反而更低（跨会话单样本，只作方向参考）；合成器输出到 2560×1440 的 present 成本，被 900p 代理的解码节省盖过去了。

## 六、这意味着什么

1. **4K 导出可以交付**：码率可控（±3%）、格式合规（High@5.1 4K30）、4 秒 4K 约 20–21s 出片，约 5× 实时。1080p 300 帧仍是 19s 量级（docs/08），4K 120 帧 20s——单位像素成本 4K 更高，但在可接受范围内。
2. **10-bit 编码在这条 buffer 路上走不通**：docs/13 的期待落空。要真做 10-bit 导出只剩三条路——surface 输入（`OH_VideoEncoder_GetSurface`）、ImageEffect 的 `YCBCR420 10bit`（`image_effect_filter.h` 里有，但那是图像后处理不是编码器）、或软编 libx265 10-bit 兜底。
3. **8-bit RGBA 直喂是意外收获**：若通道顺序验证通过，4K 导出可省掉每帧 33MB 的 RGB→NV12 swscale，编码段 70.8ms 里拿出十几毫秒是有可能的。
4. **4K 合成的账该算了**：33MB/帧上传，56–65ms/帧，已经是和编码并列的大项。

## 七、踩坑

1. **NAPI 名字不是猜的那个**：`encode_10bit_bench` 在 JS 侧是 **`encode10BitBench`**（数字后的单词首字母大写），不是 `encode10bitBench`。第一次点 23 号按钮直接 `encode10BitBench is undefined`；用 `rg -a "BitBench" libconcat_harmony.so` 查真名是 30 秒的事，比重新编译猜名字快。
2. **configure 通过 ≠ 收数据**：开箱探针只打到 start 就会得出"10-bit 能行"的错结论；必须推帧。而且错误不在 `push_input`，在下一轮 `QueryInput`——同步 buffer 的校验是异步的。
3. **Scroll 里的按钮不进 layout 树**：`drive.ps1 click` 按文本找会 `text not found`；要先 `uitest uiInput swipe` 把按钮滚进视野，再点。本轮新按钮 19–24 都在页面底部。
4. **`drive.ps1` 的结果过滤只认 `[`/`PASS`/`WARN`/`FAIL` 前缀**：`[rate-4k-cbr40]` 能直接显示；探针文本以 `encoder open probe…` 开头，要点名 `read` 或直接 `hdc file recv`。
5. **`outputBytes` 不是文件大小**：差 4–5%，是编码器字节 vs 容器封装。报告里两个都写，别混。
6. **默认 VBR 的目标不是 40**：`implied_kbps(crf18, 3840×2160, 30fps, H264)` = 16 × 2^(−0.4) × 4 ≈ **48.5 Mbps**。看到 47.18 别以为"超了 40"，它是 48.5 的 97.3%。
7. **`VideoConfig` 加了字段，所有构造点都要补**：`encode/oh.rs` 的默认 NV12 是在编译错误里被逼出来的（E0063），不是设计时想到的。改动共享 struct 先 `cargo check` 整个 workspace。

## 八、变更文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-ohcodec/src/encoder.rs` | `VideoConfig.pixel_format`（默认 NV12）；`create_by_name()`；`probe()` 逐步报错；`push_probe()` + `synthetic_frame()` 推帧验证 |
| `port/engine/crates/concat-media/src/encode/oh.rs` | `VideoConfig` 构造补 `pixel_format: NV12` |
| `port/engine/crates/concat-media/src/oh_encode.rs` | 新增：`bench_encode_10bit`（深帧解码 → RGBA64→RGBA1010102 打包 → HEVC Main10 编码 → SPS profile 解析 → 平台解码器回读色卡） |
| `port/engine/crates/concat-media/src/lib.rs` | 导出 `DepthBench` / `bench_encode_10bit`（ohos） |
| `port/engine/crates/concat-harmony/src/lib.rs` | NAPI `encoder_probe()`、`encoder_push_probe()`、`render_clip_rate()`、`encode_10bit_bench()`；`render_video_slice` 增 `bitrate` 参数；`DepthEncodeStats` |
| `projects/entry/src/main/ets/pages/Index.ets` | 按钮 19–24（4K 默认/CBR40/CBR20、编码器开箱、吃数据探针、10-bit 出口）+ 四处落文件（含失败原文）；标题 v19 |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | 新接口与 `DepthEncodeStats` 声明 |
| `projects/AppScope/app.json5` | versionCode 1000018 |
| `docs/20-Phase3-4K硬编码率与10bit出口.md` | 本轮报告 |

## 九、下一轮清单

1. **RGBA 直喂 A/B**：先验通道顺序（红蓝是否反、A 通道是否被当 alpha），再量 4K 编码段能省多少 swscale。
2. **10-bit 换路**：surface 输入（`OH_VideoEncoder_GetSurface` + 渲染直出）或 libx265 10-bit 软编兜底；ImageEffect 的 `YCBCR420 10bit` 只作旁证。
3. **4K 合成段**：33MB/帧上传是主项（56–65ms），试 PBO / 双缓冲 / GPU 侧直接出 NV12。
4. **4K HEVC 硬编导出**：本轮只跑了 AVC，HEVC 4K 开箱 ok 但没跑端到端；同源同参数补一条。
5. **实拍 4K 素材的 720p/900p 对比**（docs/19 §八 第 3 项）。
6. **GPU YUV→RGB**（docs/17 §八 第 3 项）。
7. **主观听感**（docs/15 §七 第 2 项，仍需人耳）。

## 十、复现命令

```powershell
# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

# HAP
cd ..\..\projects
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'; $env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:PATH='D:\Program Files\DevEco Studio\jbr\bin;'+$env:PATH
node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" --mode module -p product=default assembleHap --no-daemon

$hdc='D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 基准页（先在 Player 点"基准页"，再 swipe 到底部）
cd ..\port\tools
.\drive.ps1 click "22 · 编码器开箱探针" 10
.\drive.ps1 click "24 · 编码器吃数据探针" 12
.\drive.ps1 click "19 · 4K源" 20
.\drive.ps1 click "20 · 4K源" 20
.\drive.ps1 click "21 · 4K源" 20

# 1440p 表面 + 900p 中代
.\drive.ps1 click "1080p 表面" 6      # → 540p
.\drive.ps1 click "540p 表面" 6       # → 720p
.\drive.ps1 click "720p 表面" 6       # → 1440p
.\drive.ps1 click "4K HDR" 12
.\drive.ps1 click "深帧小代" 12       # → 半代
.\drive.ps1 click "深帧半代" 12       # → 中代

# 取证据
$dir='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$dir/encoder-probe.txt" ..\testdata\r14-encoder-probe.txt
& $hdc file recv "$dir/encoder-push-probe.txt" ..\testdata\r14-encoder-push-probe.txt
& $hdc file recv "$dir/preview-trace.txt" ..\testdata\r14-1440p-900p-trace.txt
```

## 十一、证据清单

| 文件 | 内容 |
|---|---|
| `port/testdata/r14-encoder-probe.txt` | 编码器开箱 24 档全文（137 行） |
| `port/testdata/r14-encoder-push-probe.txt` | 推帧验证 6 档（含 HEVC 1010102 的 `input data error`） |
| `port/testdata/r14-depth-10bit.txt` | 23 号 10-bit 出口的失败原文（`query input: OH_AVCodec input data error (10)`） |
| `port/testdata/r14-4k-default.txt` / `r14-4k-cbr40.txt` / `r14-4k-cbr20.txt` | 三档 4K 硬编的 UI 结果原文 |
| `port/testdata/r14-rate-4k-default.mp4` / `r14-rate-4k-cbr40.mp4` / `r14-rate-4k-cbr20.mp4` | 三份 4K 输出，ffprobe 可复核 |
| `port/testdata/r14-1440p-900p-trace.txt` | 1440p 表面 + 900p 中代的 preview trace |
| 屏幕 | 基准页 19/20/21/22/23/24 结果（23 的失败原文含 `query input: OH_AVCodec input data error (10)`） |
