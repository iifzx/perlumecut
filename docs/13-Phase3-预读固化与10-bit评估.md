# Phase 3 第七轮：预读固化、AAC 码率归因与 10-bit 评估

> 2026-11-23 深夜 · 承接 `docs/12` §八「下一轮清单」第 1–4 项
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000011`（v12），`libconcat_harmony.so` 34.63MB，HAP 73.18MB（含 7.8MB 10-bit 样片）

这一轮把 docs/12 留下的四件事一次做完：预读从“bench 进程内值”固化为构建默认；FFmpeg AAC 的 46kbps 查清是内容自适应还是设置丢失；导出片加“带音频/静音”开关；10-bit/HDR 按 docs/11 的清单做能力与吞吐评估。

**一句话结论：预读 2049 样本已进构建默认，重启后直接导出就是 42.7ms，点击校正仍是 1000.0ms；FFmpeg 码率不是没传进去——目标 192kbps 已读到，音调内容让 ABR 主动降到 46kbps，换成 5s 噪声后平台 197kbps、FFmpeg 195kbps；静音导出 15,248,906B 无音轨、带音版 15,496,048B 含 AAC 192kbps，Player 里静音片 29.9fps 正常回放；10-bit 评估给出硬结论：HEVC 解码器列了 main10，但只列 NV12/NV21 输出，RGBA1010102 被 `OH_AVCodec unsupported (9)` 拒绝，NV12 实际按 P010 大小出缓冲（8-bit NV12 的 2.01×），芯片 4.1ms/帧、软解 51.5ms/帧——HDR 暂不进主线。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 预读 2049 固化进构建 | ✅ | `MEASURED_DELAY = 2049`，`DELAY_SAMPLES` 初值即 2049 | `oh_aac.rs` |
| 2 | 重启后直接导出验证 | ✅ | 新进程**先跑 15**：预读 42.7ms / 2049 样本；未跑 bench | 终端记录 §四 |
| 3 | 点击校正复测 | ✅ | 点击 50049 样本（1042.7ms）→ 校正 2049 → **1000.0ms** | `p3r7-aac.jpeg` |
| 4 | FFmpeg 码率归因 | ✅ | 打开即读到 **192kbps** 目标；音调 46kbps；噪声 195kbps | 同上 |
| 5 | 平台码率对照 | ✅ | 音调 194kbps；噪声 **197kbps** vs FFmpeg 195kbps | 同上 |
| 6 | 带音/静音开关 | ✅ | Toggle 控制；静音版无音轨，带音版 AAC 192kbps | `p3r7-export-probe.txt` |
| 7 | 静音导出产物 | ✅ | 15,248,906B / 300 帧 1920x1080；修复“清理删交付片” | 同上 |
| 8 | 静音片回放 | ✅ | `timeline has no audio stream; silent preview`，29.9fps | `p3r7-player-silent.jpeg` |
| 9 | 10-bit 能力枚举 | ✅ | HEVC `main(0), main10(1)`；输出仅 NV12/NV21 | `p3r7-hdr10.jpeg` |
| 10 | RGBA1010102 输出 | ❌ | `configure ... pixel format 6: OH_AVCodec unsupported (9)` | 同上 |
| 11 | Main10 走 NV12 实测 | ✅ | 60 帧 4.10–4.46ms/帧；缓冲 **6120KB/帧 = 2.01×** | 同上 |
| 12 | 10-bit 软解对照 | ✅ | 60 帧 2906–3219ms（**48.4–53.7ms/帧**） | 同上 |
| 13 | HDR 进主线 | ⛔ | 无 10-bit 输出格式；软解 1080p 只有 18–20fps | 见 §七 |

## 二、范围与判断

docs/12 §八列了四项：固化 2049、修 FFmpeg 码率、按 docs/11 清单推进 10-bit/HDR 与音频流式化、导出加带音/静音开关。音频流式化（docs/11 P1-3）是预览侧的独立工程，本轮不动；其余三项加 10-bit 评估全部收口。

### 2.1 为什么预读要进构建默认

上一轮的 2049 是 `audio_aac_bench` 测完写进进程的，导出页先跑 bench 才能用上；重启后直接导出，预读回到 0，AAC 的前 42.7ms 就会错位。预读是**编码器的物理属性**，不是一次测量的会话状态，因此：

- `concat-media::audio::oh_aac` 增加 `const MEASURED_DELAY: i64 = 2049`；
- `DELAY_SAMPLES` 的初值改为 `MEASURED_DELAY`，`set_delay_samples()` 保留给 bench 重测覆盖；
- 导出的 `AudioRenderStats.audioDelayMs` 与 `note` 都从同一个原子读，页面显示与封装行为不可能不一致。

### 2.2 FFmpeg 码率：先证明“传到了”，再谈“为什么小”

`Aac::open` 一直有 `set_bit_rate(192_000)`，但上一轮只看到 56KB/10s ≈ 46kbps，无法区分：

1. `bit_rate` 没进 `AVCodecContext`；
2. 进了，但编码器按内容自适应降码率。

`MixReport` 增加 `bit_rate`，在 `open()` 之后直接读 `(*encoder.as_ptr()).bit_rate`；`AacBenchStats` 增加 `ffmpegTargetKbps`、双方实际 kbps，再补一段 5s 稠密噪声做对照。结论是第 2 种：目标值读回 192000，稀疏音调降到 46kbps，稠密噪声回到 195kbps。**这不是配置 bug，不应为它改编码器参数；A/B 的音量栏只能在噪声段比，音调段比的是内容自适应策略。**

### 2.3 静音开关：UI 状态、NAPI 参数、无音轨路径

`render_clip_with_audio` 增加 `with_audio: bool`：

- `true`：原路径——视频切片到 `.video.mp4`、音频到 `.audio.m4a`、mux 到最终文件、删中间文件；
- `false`：直接渲染到最终文件，跳过混音/封装/回读音频，`audio*` 字段全 0，`note = 静音导出 · 无音轨`。

ArkTS 侧在 15/16 上方放 `Toggle`（默认 on），关掉后输出名加 `-mute`；Player 增加第 6 个演示“静音片”直接打开它，状态面会显示 `timeline has no audio stream; silent preview`。

**踩到的坑**：静音路径的 `video_path` 就是 `self.output`，原来无条件 `remove_file(video_path)` 把交付片删了——统计里 14,892KB、沙箱里找不到文件。现在只在 `with_audio` 时清理中间文件。

### 2.4 10-bit：能力问清楚，速度量出来

`OH_AVCodec` 的像素格式枚举里**没有 P010**（SDK 头文件只有 YUVI420/NV12/NV21/SURFACE/RGBA/RGBA1010102），所以评估分两步：

1. `OH_AVCapability_GetSupportedProfiles` + `GetVideoSupportedPixelFormats` 报出解码器真正列的 profile 与输出格式；
2. 新增 `bench_pixel_format()`：绕过 `takes()` 的 8-bit 门禁，把 Main10 HEVC 的 Annex B 包直接送进芯片，按 `RGBA1010102` 与 `NV12` 各解 60 帧，复制 `attr.size` 字节并计时。

这一步不改主线解码策略：`takes()` 仍只接受 `YUV420P / YUVJ420P / NV12`，10-bit 源继续落软解——所以**现有的 8-bit 图不会被 P010 数据污染**。

## 三、实现

### 3.1 预读固化（`concat-media`）

`src/audio/oh_aac.rs`：

```rust
const MEASURED_DELAY: i64 = 2049;                       // 2026-11-23 点击实测
static DELAY_SAMPLES: AtomicI64 = AtomicI64::new(MEASURED_DELAY);
```

`set_delay_samples()`、`delay_samples()` 不变；bench 仍在测完后覆盖。

### 3.2 码率读回（`concat-media`）

`src/audio.rs`：

- `MixReport` 新增 `pub bit_rate: i64`（bps，0 表示编码器未声明）；
- FFmpeg 路径在 `audio.open()` 后读 `(*encoder.as_ptr()).bit_rate`；
- `oh_aac` 路径填 `BITRATE`（192000）。

`src/audio/oh_aac.rs` 的 `MixReport` 构造同步补字段。

### 3.3 静音导出（`concat-harmony`）

`RenderAudioTask` 新增 `with_audio`；`compute()` 分成两条：

```text
with_audio=true   → render_video_slice → mix_to_file_report → mux → probe → 删中间
with_audio=false  → render_video_slice 直接写 output → probe → 不删 output
```

`AudioRenderStats` 的音频字段在静音路径保持 0/空串，`note` 明确写“静音导出 · 无音轨”。

### 3.4 10-bit 能力与直通基准（`concat-ohcodec` / `concat-media` / `concat-harmony`）

- `concat-ohcodec/src/ffi.rs`：补 `OH_AVCapability_GetSupportedProfiles`、`AV_PIXEL_FORMAT_RGBA1010102 = 6`。
- `concat-ohcodec/src/decoder.rs`：新增 `DecoderCapability` 与 `decoder_capability(mime)`（硬件优先，回退平台），新增 `DecodedPicture::raw()` 读整个 `attr.size` 缓冲。
- `concat-media/src/oh_decode.rs`：新增 `PixelBench` 与 `bench_pixel_format(path, frames, pixel_format)`——FFmpeg 解封装 + `h264/hevc_mp4toannexb` + 同步模式 OH 解码，1 包进 1 帧出，避免 Kirin 表面池被灌满。
- `concat-harmony/src/lib.rs`：`HdrDecodeStats` + `decode_hdr_bench(input, frames)`，先报能力再跑 RGBA1010102/NV12 两路；`AacBenchStats` 补目标/实际码率与噪声段；`render_clip_with_audio` 补 `with_audio`。

### 3.5 ArkTS

- `Index.ets`：v12；`exportAudio` 状态 + Toggle；按钮 17（10-bit 评估）、18（10-bit 软解）；AAC 结果多一行“5s 噪声”；10-bit 结果把能力、两路实测、P010 结论同屏。
- `Player.ets`：演示 6“静音片”，打开 `export-1080p-audio-mute.mp4`。
- `Index.d.ts`：`HdrDecodeStats`、`decodeHdrBench`、`withAudio`、`AacBenchStats` 新字段。

## 四、实测

### 4.1 预读固化（新进程，未跑 bench）

```text
[export-1080p-audio] oh_avc hw=true 300帧 1920x1080 15133KB
总 10.88s | 解 408 合 4884 编 4769 ms | 混音 111ms（编码 48）封装 59ms
音频 OH.Media.Codec.Encoder.Audio.Vendor.AAC hw=false aac 2ch 48000Hz 236KB 471包 预读 42.7ms
回读 10.000s / 479999 样本 峰值 0.920 RMS -15.1dBFS
ADTS 头已剥离 · 包 471 · 首 0ms · 尾 10133ms · 预读 2049 样本 · 目标 192kbps
```

同一进程随后跑 14：

```text
点击 50049 样本（1042.7ms），校正 2049 样本 · 校正后点击 1000.0ms
```

`1042.7 - 42.7 = 1000.0ms`，与固化值严丝合缝。

### 4.2 AAC 码率

| 信号 | 平台 | FFmpeg | 说明 |
|---|---|---|---|
| 10s 音调（660Hz 脉冲） | 194kbps / 236KB / 471 包 | 46kbps / 56KB / 470 包 | FFmpeg 目标 192kbps，ABR 按稀疏内容降 |
| 5s 稠密噪声 | **197kbps** | **195kbps** | 同样参数、同样编码器，回到目标 |

平台 10s 混音 45–49ms（编码 27–33ms）；FFmpeg 236–254ms。

### 4.3 带音 vs 静音（ffprobe）

```text
export-1080p-audio.mp4      15,496,048B
  Video: h264 (High) 1920x1080 12197kbps 30fps
  Audio: aac (LC) 48000Hz stereo 192kbps
export-1080p-audio-mute.mp4 15,248,906B
  Video: h264 (High) 1920x1080 12197kbps 30fps
  （无音频流）
```

导出统计：静音版 300 帧 1920x1080，总 12.53s（视频编码主导），`混音 0 / 封装 0`，回读音频全 0。

Player：

```text
preview: timeline has no audio stream; silent preview
preview: layer clip ... /export-1080p-audio-mute.mp4
playing · gpu · Maleoon 920 Gl · 1920x1080 · 29.9 fps · 114 帧
```

带音版仍是 `audio mix ready (48kHz/2ch 10.0s)`、`A/V 30.0ms`、欠载 0。

### 4.4 10-bit 能力

```text
HEVC profile main(0), main10(1) → 输出 NV12, NV21
H.264 profile baseline(0), main(8), high(4) → 输出 NV12, NV21
RGBA1010102 FAIL 0帧
configure failed ... pixel format 6: OH_AVCodec unsupported (9)
NV12 OK 60帧 4.10 ms/帧 每帧 6120KB
60 帧 · 1920x1080 stride 1920 · 共 358.6MB
NV12 缓冲 5.98MB/帧 = 8-bit NV12 的 2.01×（P010 排布，格式键仍报 NV12）
[10-bit 软解] decoder=hevc hw=false 60帧 3093ms（51.55 ms/帧）
```

推算：

- 8-bit NV12 1080p 应为 `1920×1080×1.5 = 3,110,400B`；
- 实测 `6120KB ≈ 6,266,880B = 1920×1088×3`，即 10-bit 4:2:0 的 16-bit 样本排布（P010），高度按 8 行对齐到 1088；
- 格式键仍写 NV12，`stride` 仍报 1920——**只看 key 会把它当 8-bit 读，色度平面直接错位**。

吞吐：芯片 4.10–4.46ms/帧（≈224–244fps），软解 48.4–53.7ms/帧（≈18.6–20.7fps）。10-bit 在 1080p 软解下**跑不满 30fps**。

## 五、踩坑

1. **静音导出删掉了自己的交付片。** `video_path == output`，清理中间文件的 `remove_file` 把成品删了；统计有 14,892KB，目录里没有。清理必须按 `with_audio` 分支。
2. **10-bit 的“NV12”不是 NV12。** `attr.size` 是 2.01×，格式键却不变；任何按 `luma()/chroma()` 读它的代码都会错位。`takes()` 的 8-bit 白名单是现有防线，评估代码必须用 `raw()`。
3. **`input.packets()` 的 item 是 `Result<(Stream, Packet)>`**，写成 `for (stream, packet) in ...` 编译报 E0308；先解 `Result` 再取。
4. **`hdc file send` 写不进应用沙箱**（shell uid 2000 无权限，`run-as` 不存在）；10-bit 样片只能进 `rawfile`，HAP 因此 +7.8MB。
5. **软解结果覆盖了能力结果。** `runHdrSoft` 先用 `hdrResult = '10-bit 软解…'` 占位，再去判断旧值前缀，旧值已经没了；先存 `previous` 再占位。
6. **Toggle 的视觉与 checked 属性在截图里不一致**（dump 报 `checked=true`，截图像 off）。以 `checked` 与导出文件名（有无 `-mute`）为准，不以外观为准。

## 六、变更文件

```text
port/engine/crates/concat-media/src/audio.rs          MixReport.bit_rate，FFmpeg 读回
port/engine/crates/concat-media/src/audio/oh_aac.rs   MEASURED_DELAY=2049；如实填 bit_rate
port/engine/crates/concat-media/src/oh_decode.rs      PixelBench + bench_pixel_format
port/engine/crates/concat-media/src/lib.rs            ohos 导出 PixelBench
port/engine/crates/concat-ohcodec/src/ffi.rs          GetSupportedProfiles；RGBA1010102
port/engine/crates/concat-ohcodec/src/decoder.rs      DecoderCapability；DecodedPicture::raw
port/engine/crates/concat-harmony/src/lib.rs          HdrDecodeStats；AacBench 噪声；with_audio
projects/entry/src/main/ets/pages/Index.ets           v12；Toggle；17/18；码率/10-bit 显示
projects/entry/src/main/ets/pages/Player.ets          演示 6 静音片
projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts
projects/entry/src/main/resources/rawfile/hdr10-1080p.mp4   5s Main10 HDR10 样片
projects/AppScope/app.json5                           versionCode 1000011
```

## 七、未决与下一轮清单

1. **10-bit 预览策略**：现在 10-bit 源落软解（正确但 18–20fps）。下一轮在 `PreviewStatus` 里显式报“10-bit/HDR · 软解 SDR · xx fps”，并给低分辨率代理或抽帧策略；不追求 1080p30 全帧。
2. **HDR 颜色**：软解到 RGBA8 目前是 swscale 默认矩阵，没有 BT.2020/PQ → sRGB 色调映射；画面会偏灰。若要主观可用，先做一次静态色调映射（GPU pass 或 LUT），仍属预览层。
3. **10-bit 进主线的条件**：等平台给出可寻址的 10-bit 输出（P010 或对本解码器开放 RGBA1010102），或改走 Surface 输出 + GPU 采样；在此之前不加半成品路径。10-bit 导出同样不可行——OH 编码器只吃 8-bit NV12，FFmpeg 构建无 x265。
4. **音频流式化**（docs/11 P1-3）仍未动：预览是整段 PCM 预混，长片内存与起播时间都会顶到上限。
5. **主观听感对照**：带音/静音两版已就位，下一轮用同一副耳机听 15 与静音片，确认起播无 click/pop、42.7ms 预读扣除后无“前半拍丢失”。

## 八、复现命令

```powershell
# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# HAP（先全清，hvigor 增量不可信）
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
Remove-Item -Recurse -Force .\entry\build, .\.hvigor
$env:DEVECO_SDK_HOME = "D:\Program Files\DevEco Studio\sdk"
$env:PATH = "D:\Program Files\DevEco Studio\tools\node;D:\Program Files\DevEco Studio\jbr\bin;" + $env:PATH
& "D:\Program Files\DevEco Studio\tools\node\node.exe" `
  "D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.js" `
  --mode module -p product=default assembleHap

# 真机
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 驱动（结果在屏内才读得到；屏外先 swipe，起手点在按钮外）
Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "基准页" 2
& $hdc shell uitest uiInput swipe 2740 1750 2740 400 300
.\drive.ps1 click "15 · 带音导出" 3      # 新进程先跑 15，验证预读默认
.\drive.ps1 click "14 · AAC 对照" 3
.\drive.ps1 click "17 · 10-bit" 3
.\drive.ps1 click "18 · 10-bit" 3
```

## 九、证据清单（`port/testdata/`）

| 文件 | 内容 |
|---|---|
| `p3r7-aac.jpeg` | 14 · AAC 对照：预读 42.7ms、点击 1000.0ms、码率 194/46/197/195 |
| `p3r7-hdr10.jpeg` | 17/18：能力清单、RGBA1010102 拒绝、6120KB/帧、软解 51.55ms |
| `p3r7-player-silent.jpeg` | 静音导出片回放：无音轨、29.9fps |
| `p3r7-export-probe.txt` | ffprobe：带音版 AAC 192kbps；静音版无音频流 |
| `export-1080p-audio.mp4` / `export-1080p-audio-mute.mp4` | 两版导出片（15,496,048B / 15,248,906B） |
| `media/hdr10-1080p.mp4` | 5s 1080p30 HEVC Main10 HDR10 样片（libx265，BT.2020/PQ 标记） |
