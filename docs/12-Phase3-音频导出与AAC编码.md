# Phase 3 第六轮：音频导出与 AAC 编码

> 2026-11-23 夜 · 承接 `docs/11` §七「下一轮清单」第 1、4 项
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000010`（v11），`libconcat_harmony.so` 34.57MB，HAP 65.29MB

本轮把导出侧的声音接上：视频仍走 `OH_AVC` 硬编，音频从 FFmpeg 软件 AAC 换成平台音频编码器，再把两条轨 mux 成 MP4，最后用 Player 回放导出片验证。docs/11 的清单里，第 1 项（AAC 硬编）与第 4 项（导出侧音频接线）共用同一条链，合成一轮做；10-bit/HDR 顺延。

**一句话结论：平台 AAC（`OH.Media.Codec.Encoder.Audio.Vendor.AAC`，实为系统软件编码器）10s 立体声混音+编码 49ms，FFmpeg 237ms，约 4.8×；两边 RMS 都是 -15.1 dBFS。带音导出 1080p/300 帧，平台版 10.85s、FFmpeg 版 10.95s（总时长由视频编码主导，音频侧相差约 0.2s）。测得 AAC 预读 2049 样本（42.7ms），扣除后点击回到 1000.0ms；导出片在 Player 里音频正常起播，A/V +23.3ms、欠载 0。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 平台 AAC 编码器接入 | ✅ | `Vendor.AAC`，hw=false，10s 混音 49ms（编码 32ms），236KB / 471 包 | `p3r6-aac-ab.jpeg` |
| 2 | 平台 vs FFmpeg A/B | ✅ | **49ms vs 237ms（4.8×）**；236KB vs 56KB；RMS 均 -15.1 dBFS | 同上 |
| 3 | 编码器预读测量 | ✅ | **2049 样本 / 42.7ms**；校正后点击 1000.0ms | 同上 |
| 4 | 带音导出（平台 AAC） | ✅ | 1080p/300 帧，**10.85s**；视频 hw=true 15133KB；音频 236KB；回读 10.000s | `p3r6-audio-export-platform.jpeg` |
| 5 | 带音导出（FFmpeg 对照） | ✅ | **10.95s**；视频 14953KB；音频 56KB；回读 10.000s | `p3r6-aac-ffmpeg-export.jpeg` |
| 6 | 导出片回放 | ✅ | 音频 48kHz/2ch 10.0s，延迟 45ms；**A/V +23.3ms，欠载 0**，30.2fps | `p3r6-player-export-new.jpeg` |
| 7 | 预读固化 / FFmpeg 码率 | ⏭ | 2049 仍是进程内值；FFmpeg 实际约 46kbps | §七 |

## 二、设计取舍

### 2.1 为什么接平台编码器

docs/06 的原则是“编码是平台的生意”。FFmpeg 的 AAC 是纯软件实现，占 CPU、与系统媒体管线割裂，也拿不到后续的硬件/低功耗路径。平台编码器的收益：

- 与系统媒体框架共用 buffer 与时间戳语义，少一层跨栈换算；
- 随系统升级自动获得更优实现，应用侧不用改代码；
- 输出裸 AAC + ASC，直接进 MP4 muxer，不必把 ADTS 再包一层。

FFmpeg AAC 保留为对照与兜底：平台编码器缺失、或需要复现固定参数时使用。

### 2.2 为什么用同步模式

`OH_AudioCodec_*` 有同步与异步两种消费方式。导出是离线任务，选同步（`OH_MD_KEY_ENABLE_SYNC_MODE=1`，API 20+）：

- 吞吐优先，没有回调线程与队列开销；
- `Query → Get → Push` 与 `Query → Get → Free` 都是直接返回值，错误路径就是返回 `Err`；
- 时间戳由样本数自己推进，不依赖回调到达顺序。

代价是输入满/输出空要自己等，集中在 `feed` / `drain`。

### 2.3 数据流

```
AudioClip（解码后的 PCM）
   │  混音：音量曲线、淡入淡出、filter chain
   ▼
PCM f32 stereo 48kHz
   │  转 S16LE，按 1024 帧（4096 字节）切块，末块补零
   ▼
OH_AudioCodec（audio/mp4a-latm, AAC-LC, 48k, 2ch, 192kbps）
   │  输出 AAC 帧（部分实现带 ADTS 头，需剥离）
   ▼
MP4 muxer（extradata = ASC 0x11 0x90）
   │  时间戳按 1024 样本自增，扣除编码器预读
   ▼
.mp4（视频轨来自 render_video_slice，音频轨来自本路径）
```

## 三、实现

### 3.1 FFI 层：`concat-ohcodec`

- `build.rs`：追加 `cargo:rustc-link-lib=dylib=native_media_acodec`。
- `src/ffi.rs`：声明统一音频编解码 API：

```rust
OH_AudioCodec_CreateByMime / Destroy / Configure / Prepare / Start / Stop
OH_AudioCodec_Flush / Reset / GetOutputDescription / SetParameter
OH_AudioCodec_PushInputBuffer / FreeOutputBuffer
OH_AudioCodec_QueryInputBuffer / GetInputBuffer
OH_AudioCodec_QueryOutputBuffer / GetOutputBuffer
```

音频 key **不能猜字符串**：`OH_MD_KEY_AUD_SAMPLE_RATE`、`OH_MD_KEY_AUD_CHANNEL_COUNT`、`OH_MD_KEY_AUDIO_SAMPLE_FORMAT`、`OH_AVCODEC_MIMETYPE_AUDIO_AAC` 全按链接符号声明。字符串值随版本可能变，猜错时 `Configure` 不报错而是静默忽略，最后表现为采样率/声道数不对。

`src/audio.rs`：

- `AudioConfig`：48kHz / 2ch / 192kbps / profile 0（AAC-LC）/ `max_input_size=8192`，默认开同步模式；
- `AudioEncoder`：`create → capability → configure → start`；`query_input / push_input / notify_end`；`query_output / output / output_description`；`stop`；
- `AudioFrame`：Drop 自动 `FreeOutputBuffer`，异常路径不泄漏；`is_codec_config()` 判 `CODEC_DATA`；
- `AudioDescription`：`GetOutputDescription` 取 extradata（ASC）；
- `unsafe impl Send`：编码器随任务线程移动。

### 3.2 平台 AAC 路径：`concat-media/src/audio/oh_aac.rs`

| 常量 | 值 | 说明 |
|---|---|---|
| `FRAME` | 1024 | AAC-LC 每帧样本数 |
| `CHANNELS` | 2 | 立体声 |
| `BITRATE` | 192000 | 目标码率 |
| `WAIT_US` | 2000 | 每次重试等待 |
| `INPUT_TRIES` | 50 | 输入等待上限，约 100ms |
| `FLUSH` | 10s | 冲刷上限 |

流程：

1. `audio_specific_config()` 生成 ASC `0x11 0x90`（AAC-LC / 48k / stereo），写 muxer extradata。
2. `feed()` 把 PCM 转 S16LE，按 1024 帧切块；末块补零；`pts_us = samples * 1000 / 48000`；push 后立刻 `drain()`。输入等超过 100ms 抛 `Error::Stalled`。
3. `drain()` 循环 `query_output(0) → get_output_buffer → … → free_output_buffer`。
4. 尾部先喂 `delay_samples() + FRAME` 个零样本，再 `notify_end`，`drain(to_end=true)`，`write_trailer`。

**时间戳不能信编码器的 `attr.pts`。** 首版直接用，真机上出现重复与非单调，muxer 在 `mux.c` 的 dts 单调性检查处报 `EINVAL`。改成按样本自增：

```rust
seq += FRAME;
let out_pts = packet_pts - delay_samples();
```

`packet_pts` 严格单调；`out_pts` 可能为负，由 muxer 写 edit list（`movenc.c` 的 `start_dts < 0` 分支写 `elst`）。

**ADTS 剥离。** 平台编码器部分机型输出带 ADTS 头的帧；`adts_header()` 识别 `0xFFF` 同步字，返回 7 或 9 字节头长度，`drain` 中剥掉并置 `adts=true`。不剥会开头爆音、时长偏长。

**EOS 必须识别。** 输出 buffer 的 `attr.flags & EOS != 0` 即流结束，必须 `drop(frame)` 后立即 `return Ok(())`。第一版没这个分支，`notify_end` 后一直 `TryAgain`，10 秒超时后报 `the encoder gave no end of stream when flushed`。

### 3.3 混音路由：`concat-media/src/audio.rs`

```rust
pub enum AacChoice { Platform, Ffmpeg }

pub struct MixReport {
    pub encoder: String,
    pub hardware: bool,
    pub packets: u64,
    pub codec_config: usize,
    pub adts: bool,
    pub first_pts: i64,
    pub last_end: i64,
    pub encode_ms: u128,
}
```

`mix_to_file_until` 内部委托 `mix_to_file_report(..., choice, ...)`；`mix_into` 增 `choice` 参数：

- `Platform && !wav && !opus`：校验 filter chain 后走 `oh_aac::mix`；
- 其余仍走 FFmpeg，并统计包数与首尾时间戳，返回 `encoder=codec_name, hardware=false`。

WAV 与 Opus 显式留给 FFmpeg：前者无压缩容器，后者平台编码器不支持，强行走只会多一条失败分支。

注意 `concat-media` 自己的 `ffi` 模块没有 `buffer_flags`，EOS 必须写全路径 `concat_ohcodec::ffi::buffer_flags::EOS`。

### 3.4 导出任务：`render_clip_with_audio`

`concat-harmony/src/lib.rs` 新增 `RenderAudioTask` 与 NAPI：

```rust
render_clip_with_audio(input, audio, output, frames, fade, codec,
                       scale_width, scale_height, audio_encoder)
    -> AsyncTask<RenderAudioTask>
```

顺序：

1. `render_video_slice` → `${output}.video.mp4`；
2. `AudioClip`（`start=0`、`duration=rate.time_of_frame(frames).as_f64()`、`volume=1`、无曲线）→ `mix_to_file_report` 到 `${output}.audio.m4a`；
3. `concat_media::audio::mux(video, audio, output)`；
4. `probe` 取 codec / channels / rate；
5. `decode_audio_stats` 回读：`AudioDecoder::open` + `AudioOptions{channels:1, format:F32, duration}` + `collect_f32()`，算样本数、峰值、RMS、峰值位置；
6. 删临时文件，组 `AudioRenderStats`。

`AudioRenderStats` 覆盖三段耗时与两端质量：`frames / width / height / encoder / hardware / elapsed_ms / decode_ms / composite_ms / encode_ms / video_bytes / audio_encoder / audio_hardware / audio_mix_ms / audio_encode_ms / audio_bytes / audio_packets / audio_adts / audio_delay_ms / audio_codec / audio_channels / audio_rate / audio_duration_ms / audio_samples / audio_peak / audio_rms_dbfs / mux_ms / output_bytes / output / note`。

`render_video_slice` 从 `RenderTask::compute` 抽出，返回 `(RenderStats, FrameRate)`；`FrameRate::time_of_frame(i64)` 给 `Rational`，再 `.as_f64()`。

### 3.5 A/B 任务：`audio_aac_bench`

`AacBenchTask{tone, dir}` + NAPI `audio_aac_bench`：

1. 生成 6s 立体声 16-bit WAV，1.000s 处插 48 样本、幅度 20000 的点击；
2. `delay=0`，平台 AAC 混到 `aac-click-raw.m4a`；
3. 回读峰值索引，`measured = idx - 48000`，clamp 0..4096，`set_delay_samples`；
4. 再混 `aac-click-fixed.m4a` 验证点击位置；
5. 平台混 10s 到 `aac-tone-oh.m4a`，计时 + 回读；
6. FFmpeg 混到 `aac-tone-ffmpeg.m4a`，同样计时 + 回读。

选点击法而不是查编码器延迟参数：没有可靠的 `encoder delay` 查询接口，不同实现报的值与输出对不上；用已知位置的脉冲测系统总延迟最直接。

### 3.6 ArkTS 与 UI

- `Index.ets` 标题 `Phase 3 基准 v11`；新增 `prepareRaw / prepareVideo / prepareAudio`；`tone-b.mp4` 拷到 `${filesDir}/audio-tone.mp4`，已存在则复用。
- 按钮 14 `runAacBench`；15 `runAudioExport(..., 'oh')`；16 `runAudioExport(..., 'ffmpeg')`。
- 导出参数：1080p H.264、300 帧、fade 15；输出 `export-1080p-audio.mp4` / `export-1080p-audio-ffmpeg.mp4`。
- 页面原来 `Column` 不滚动，按钮 14–16 被裁；改为 `Scroll(){ Column{...} }`，`.scrollBar(BarState.Auto)`。
- `Player.ets` 增 demoMode 5 “导出片”，直接开 `${filesDir}/export-1080p-audio.mp4`，`reopenDemo(5)`、`useCompositor=false`。
- `Index.d.ts` 增 `AudioRenderStats`、`AacBenchStats` 与两个方法声明。
- `app.json5` versionCode `1000009 → 1000010`。

## 四、实测

### 4.1 AAC A/B（按钮 14，10s `tone-b`）

| 指标 | 平台 AAC | FFmpeg AAC |
|---|---|---|
| 编码器 | `OH.Media.Codec.Encoder.Audio.Vendor.AAC` | `aac` |
| hardware | false | false |
| 混音总耗时 | **49ms** | **237ms** |
| 其中编码 | 32ms | — |
| 输出体积 | **236KB** | **56KB** |
| 包数 | 471 | 470 |
| 容器形态 | ADTS（已剥离） | 裸 AAC |
| 回读时长 | 10.005s | 10.005s |
| 峰值 | 0.920 | 0.925 |
| RMS | **-15.1 dBFS** | **-15.1 dBFS** |

- 速度：**4.8×**（首轮 49ms vs 241ms，复测 49ms vs 237ms）。
- 体积：236KB / 10s ≈ **193kbps**，与 192kbps 设定吻合；56KB ≈ **46kbps**，FFmpeg 路径没有按 192k 编码，需核对 `Aac::open` 的 `bit_rate`。
- 质量：RMS 完全一致，峰值差 0.005，属量化差异。

### 4.2 预读

| 步骤 | 数值 |
|---|---|
| 原始点击位置 | 50049 样本（1042.7ms） |
| 测得预读 | **2049 样本（42.7ms）** |
| 校正后点击 | **1000.0ms** |

预读来自 AAC-LC 编码窗口（约 2 帧）。混音写包统一 `pts - delay`，首包为负，muxer 写 edit list；解码按 elst 跳过预读，点击回到 1.000s。

### 4.3 带音频导出（1080p / 300 帧）

| 指标 | 平台 AAC（首轮） | 平台 AAC（复测） | FFmpeg AAC |
|---|---|---|---|
| 视频编码器 | `oh_avc` hw=true | 同左 | 同左 |
| 视频体积 | 15133KB | 15133KB | 14953KB |
| 总耗时 | **13.28s** | **10.85s** | **10.95s** |
| 解码 | 430ms | 466ms | 400ms |
| 合成 | 5454ms | 4817ms | 4892ms |
| 视频编码 | 6344ms | 4880ms | 4815ms |
| 音频混音 | **105ms**（编码 58–60ms） | 同左 | **379ms** |
| 封装 | 70ms | 80ms | 24ms |
| 音频体积 / 包数 | 236KB / 471 | 同左 | 56KB / 470 |
| 音频回读 | 10.000s / 479999 样本 | 同左 | 10.000s / 480000 样本 |
| 峰值 / RMS | 0.920 / -15.1 dBFS | 同左 | 0.925 / -15.0 dBFS |

- 首轮 13.28s 明显偏高（视频编码 6344ms），复测 10.85s（4880ms）与 FFmpeg 10.95s（4815ms）同档，疑为冷机或连续重负载后的波动。**总时长由视频编码主导，不能拿来比较音频编码器**；音频侧（混音+封装）平台 185ms、FFmpeg 403ms，差约 0.2s。
- 平台版视频与音频轨严格 10.000s；`note`：`ADTS 头已剥离 · 包 471 · 首 0ms · 尾 10133ms · 预读 2049 样本`。这里的首/尾是编码器原始 pts：真正写入的首包为 -2049 样本（muxer 写 elst），尾包 10133ms 之后的部分在写入时被截断/丢弃，容器内音频仍是 10.000s。
- 输出：`/data/storage/el2/base/haps/entry/files/export-1080p-audio.mp4`、`...-ffmpeg.mp4`。

### 4.4 导出片回放（Player demo 5）

| 项 | 首条导出片 | 复测导出片 |
|---|---|---|
| 音频 | 48kHz/2ch 10.0s · 混音 23ms · 延迟 45ms | 同左，混音 24ms |
| 位置 | 7.73s / 10.00s | 7.80s / 10.00s |
| 帧 / fps | 232 帧 / 30.0 | 234 帧 / 30.2 |
| A/V 差 | **+30.0ms** | **+23.3ms** |
| 欠载 | **0** | **0** |

- A/V 差都在一个帧间隔（33.3ms）内，属帧量化落点，不是累积漂移。
- 截图落在 8.17s / 245 帧，状态面为 29.5fps、A/V **+16.7ms**；与 7.80s 的 +23.3ms 同档，29.5~30.2fps 属采样窗口波动。
- 预览混音 23–24ms，比导出时的 105ms 低，是因为预览只解一条 10s 音轨、无编码。

## 五、踩坑与经验

1. **EOS 必须显式识别。** 只看 `TryAgain` 会等到 10s 超时；`attr.flags & EOS` 才是流结束。
2. **编码器 `attr.pts` 不可信。** 实测重复/非单调，直接进 muxer 报 `EINVAL`；按 1024 样本自增才稳。
3. **ADTS 是平台实现的差异，不是错误。** 同一 API 不同机型可能带/不带 ADTS 头，必须按同步字判断再剥。
4. **负 pts 不是 bug。** 首包 `0 - 2049` 为负，muxer 写 `elst`，解码端据此跳过预读；把负值抹平成 0 反而会多出 42.7ms 偏移。
5. **`concat-media::ffi` 没有 `buffer_flags`。** 编译期 `E0425`，改用 `concat_ohcodec::ffi::buffer_flags::EOS`。
6. **hvigor 要显式给 SDK/JDK。** 不设 `DEVECO_SDK_HOME`、不加 `tools\node` 与 `jbr\bin` 到 PATH，`PackageHap` 报 `spawn java ENOENT`；改 PATH 后先 `--stop-daemon`。
7. **真机自动化只认可见节点。** 结果文本在屏外读不到；滑动必须从按钮外的边距（`x≈2740`）起手，从按钮上起手会被吞掉或回弹。
8. **总耗时对比要看视频。** 视频编码 4.8–6.3s 的波动足以盖过音频侧 0.2s 的差；比较编码器只取混音/编码段。

## 六、本轮变更

- 新增 `port/engine/crates/concat-ohcodec/src/audio.rs`：`AudioConfig` / `AudioEncoder` / `AudioFrame` / `AudioDescription`。
- `concat-ohcodec`：`build.rs` 链接 `native_media_acodec`；`ffi.rs` 增 AudioCodec API、sample_format、mime 与 4 个链接符号；`lib.rs` 导出 `audio`。
- 新增 `port/engine/crates/concat-media/src/audio/oh_aac.rs`：平台 AAC 混音/mux 路径。
- `concat-media/src/audio.rs`：`AacChoice`、`MixReport`、`mix_to_file_report`、ohos 路由、FFmpeg 统计。
- `concat-harmony/src/lib.rs`：`render_video_slice` 抽取；`RenderAudioTask`、`AacBenchTask`、`render_clip_with_audio`、`audio_aac_bench`。
- `Index.ets` v11、按钮 14/15/16、Scroll 包裹、`prepareAudio`、结果展示；`Player.ets` demo 5 导出片。
- `Index.d.ts` 两接口两声明；`app.json5` versionCode 1000010。
- 证据：`port/testdata/p3r6-aac-ab.jpeg`、`p3r6-audio-export-platform.jpeg`、`p3r6-aac-ffmpeg-export.jpeg`、`p3r6-player-export.jpeg`、`p3r6-player-export-new.jpeg`；原始 UI 文本见 `port/testdata/phase3-round6-results.txt`。

## 七、未决

1. **预读固化。** 2049 只在 bench 进程内设置，重启归零；应写进 `oh_aac.rs` 的 `DELAY_SAMPLES` 初值，bench 仍可覆盖。
2. **FFmpeg 码率。** 56KB/10s ≈ 46kbps，与 192kbps 设定不符；核对 `Aac::open` 是否把 `bit_rate` 传进 `AVCodecContext`。
3. **10-bit/HDR、音频流式化、P2、音频中断/路由**：docs/11 §七 其余项未动。

## 八、下一轮清单

1. 固化 2049，重启后再跑一次点击，确认仍为 1000ms；
2. 修 FFmpeg 码率，让 A/B 的体积一栏可比；
3. 按 docs/11 清单推进 10-bit/HDR 评估与音频流式化；
4. 导出片加“带音频/静音”开关，便于主观听感对照。

## 九、复现命令

```powershell
# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# HAP
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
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

Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "基准页" 2
& $hdc shell uitest uiInput swipe 2740 1700 2740 300 200
.\drive.ps1 click "14 · AAC 对照" 2
.\drive.ps1 click "15 · 带音导出" 2
.\drive.ps1 click "16 · 带音导出" 2
.\drive.ps1 click "导出片" 2
```
