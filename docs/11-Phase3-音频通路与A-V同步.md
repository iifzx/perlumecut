# Phase 3 第五轮：音频通路 · 设备采样时钟 · A/V 同步

> 2026-11-23 夜 · 承接 `docs/10` §六「下一轮清单」第 1 项
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000009`（v10），`libconcat_harmony.so` 32.8MB，HAP 65.0MB

本轮把 Phase 3 主线缺的最后一块——**声音**——接上：时间线里的 AAC 音轨解码成 PCM、铺到时间线、交给 `OH_AudioRenderer`，再用设备自己报的采样位置当预览主时钟。上一轮的三条 P1 里，这轮只做第 1 条（音频播放）；AAC 硬编与 10-bit/HDR 顺延到下一轮（§七），原因是音频通路本身要动解码、混音、时钟、状态面四层，一次做完才有可信的 A/V 数据。

**一句话结论：10s AAC 音轨混成 48kHz/2ch/s16 PCM 冷启 34ms、热 29ms；`OH_AudioRenderer`（MOVIE/NORMAL）设备延迟 45ms；以 `framePosition` 减延迟做主时钟，2 层 1080p 时间线 30.0~30.6fps、回调欠载 0、A/V 差稳定在一个帧间隔内（+10~+23ms）；关声 A/B 30.0fps，音频没有占预览的帧预算。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 时间线音轨解码 + 混音 | ✅ | 10s AAC → 48k/2ch/s16，冷 34ms / 热 29ms，1.92MB | `p3r5-audio-cold.jpeg` trace |
| 2 | OH_Audio 渲染 | ✅ | MOVIE / NORMAL / 回调 1024 帧（21.3ms）/ 设备延迟 45ms | 状态面「音频 48kHz/2ch 10.0s · 延迟 45ms」 |
| 3 | A/V 同步（音频主时钟） | ✅ | 播放中 A/V **+10.0~+23.3ms**；小于一个帧间隔（33.3ms） | `p3r5-audio-play.jpeg` |
| 4 | 回调欠载 | ✅ | **0**（片尾补静音不计） | 状态面「欠载 0」，trace `underflows 0` |
| 5 | Seek / 暂停 | ✅ | 暂停 5.03s / 151 帧；暂停态 seek 8.03s / 241 帧，A/V +3.3ms | `p3r5-audio-paused5.jpeg`、`p3r5-audio-seek8.jpeg` |
| 6 | 关声 A/B | ✅ | 30.0fps，解 2.2 / 合 1.4 / 屏 0.9 ms/帧，无音频行 | `p3r5-mute-play.jpeg` |
| 7 | 音频线程占用 | ✅ | 解 1.9~2.7 / 合 1.1~1.3 / 屏 0.8~0.9，与上一轮同档 | §三.4 表 |
| 8 | AAC 硬编 / 10-bit HDR | ⏭ | 顺延 P1-3 / P1-2 | §七 |

## 二、P1-1 音频通路

### 2.1 数据流

```
clips JSON（path / startMs / durationMs / sourceStartMs / fadeIn / fadeOut）
   → build_mix：逐片段 probe 找音轨 → AudioDecoder（FFmpeg，AAC → 48k/2ch/s16）
   → 按 startMs 铺进时间线、按 fade 增益相加、clamp 成 i16（10s ≈ 1.92MB）
   → AudioOutput：dlopen libohaudio → OH_AudioStreamBuilder（S16LE/48k/2ch/RAW/MOVIE/NORMAL）
   → SetRendererWriteDataCallback（1024 帧）→ 回调从内存游标拷样本（无锁）
   → OH_AudioRenderer_Start；framePosition 即播放时钟（§三）
```

- **预解码而不是流式**：演示时间线是 10s 级，一块 PCM 换来回调里零锁、零解码抖动、零分配。上限 120s（23MB），超过截断；分钟级工程时间线要换环形缓冲（§七）。
- **谁有声谁进混音**：`probe` 查不到音轨的片段（bbb、wipe-b）直接跳过；当前规则是每片段音量 1.0，淡入淡出复用画面的 `fadeIn/fadeOut`（工程里的 `audio_fade_*` 与音量自动化还没接，§七）。
- **重复 probe 的账**：`build_timeline` 已经 probe 过一次，`build_mix` 又 probe 一次；10s 演示无感（<1ms/片段），下一轮把 `MediaInfo` 缓存下来。
- **失败只降级**：`libohaudio` 缺符号、渲染器建不出来、混音失败，都写进状态面的 `audio_note` 后继续无声预览，不挡画面。

素材是这轮新造的 `tone-b.mp4`（testsrc2 640×360@30 + AAC 48k 单声道，660Hz 每秒 0.25s 鸣响，1.07MB）：

```powershell
ffmpeg -y -f lavfi -i "testsrc2=size=640x360:rate=30:duration=10" `
  -f lavfi -i "aevalsrc=0.5*sin(2*PI*660*t)*(lt(mod(t\,1)\,0.25)):s=48000:d=10" `
  -c:v libx264 -profile:v main -pix_fmt yuv420p -g 60 -c:a aac -b:a 128k -shortest tone-b.mp4
```

`testsrc2` 自带的烧录 timecode（`00:00:04.367`）正好当画面锚点：截图和状态面的毫秒能对上，不用开 hdc 也能肉眼核对。

### 2.2 渲染器参数

| 项 | 值 | 说明 |
|---|---|---|
| 采样率 / 声道 | 48kHz / 2ch | AAC 源 48k 单声道，解码时上混 |
| 格式 | `AUDIOSTREAM_SAMPLE_S16LE` + `ENCODING_TYPE_RAW` | 与回调拷贝的 i16 一致 |
| 用途 / 延迟模式 | `USAGE_MOVIE` / `LATENCY_NORMAL` | 电影预览，不要 FAST 的低延迟抢路由 |
| 回调粒度 | 1024 帧 ≈ 21.3ms | `SetFrameSizeInCallback` |
| 音量 | 1.0 | `OH_AudioRenderer_SetVolume` |
| 设备延迟 | **45ms** | `OH_AudioRenderer_GetLatency(ALL)`，起播取一次 |

`libohaudio` 沿用 `native_window` 的 dlopen 套路（`docs/07`）：候选 `libohaudio.so` / `libohaudio.z.so` / `libohaudio.so.1`，取 21 个符号（16 个必需 + 5 个可选）；NDK 头文件里的枚举按 C ABI 传 i32（`MOVIE = 10`、`NORMAL = 0`、`S16LE = 1`、`RAW = 0`）。

### 2.3 真机状态面

冷启动（`force-stop` → 启动 → 点「有声」）后的 trace 与状态面：

```
preview: timeline 3 clips / 3 tracks · 30.000fps 10000ms, 300 frames expected
preview: audio mix ready (48kHz/2ch 10.0s · 混音 34ms)
preview: layer clip Clip#0v0 opened .../tone-b.mp4 (30.000 fps, hardware=false)
preview: layer clip Clip#1v0 opened .../bbb.mp4
preview: layer clip Clip#2v0 opened .../bbb.mp4
preview: audio closed at 10000.0ms (underflows 0, latency 45ms)
```

```
音频 48kHz/2ch 10.0s · 混音 34ms · 延迟 45ms
5.10s / 10.00s · 解 1.9 合 1.3 屏 0.8 ms/帧 · A/V +23.3ms · 欠载 0
playing · gpu · Maleoon 920 Gl · 1920x1080 · 30.5 fps · 153 帧 · 2 层
```

## 三、时钟与 A/V 同步

### 3.1 为什么不用墙钟

音频回调的取数节奏由音频设备决定，墙钟只能"近似"；`OH_AudioRenderer_GetAudioTimestampInfo` 给的 `framePosition` 是**已经送进硬件的帧数**，用它换算时间线位置，视频帧按它排队，声音和画面就不会各跑各的。没有音频、或设备还没起跑（位置还在 0）时退回墙钟。

### 3.2 设备延迟必须减掉

`framePosition` 只代表"进了硬件"，真正听到还要经过路由缓冲。首版不减 45ms：画面会比声音早 **45ms ≈ 1.35 帧**（30fps）——这是路由延迟，不是漂移。现在：

```
raw      = origin_ms + framePosition / 48000 * 1000
position = clamp(raw - 45ms, [origin_ms, content_ms])
```

上界夹到内容时长：片尾回调补静音时 `framePosition` 还在涨，不夹会报出 10s+ 的假位置（首版 trace `audio closed at 10035ms`，现在 10000.0ms）。

### 3.3 主循环

```
due_frame = floor(audio_position * fps / 1000)
index > due_frame → 等声音追上来（最多 40ms，防时钟抖动卡死）
index ≤ due_frame → 立即出帧（落后不睡、不丢帧）
```

没有音频时保持上一轮的墙钟口径，所以关声 A/B 可以直接比。

### 3.4 实测

| 场景 | 时间线位置 | 帧 | 上屏 fps | 层 | A/V 差 | 欠载 |
|---|---|---|---|---|---|---|
| 冷启播放 | 5.10s | 153 | 30.5 | 2 | **+23.3ms** | 0 |
| 播放 | 5.43s | 163 | 30.6 | 2 | **+10.0ms** | 0 |
| 片尾前 | 9.83s | 295 | 30.6 | 2 | +10.0ms | 0 |
| ended | 10.00s | 300 | 30.4~30.9 | 2 | +23.3ms | 0 |
| 暂停 | 5.03s | 151 | — | 2 | +23.3ms | 0 |
| 暂停态 seek | 8.03s | 241 | — | 2 | **+3.3ms** | 0 |
| 关声 A/B | 6.00s | 180 | **30.0** | 2 | — | — |

- A/V 差 = 音频时钟 − 刚上屏那帧的时间戳。帧是 33.3ms 一格，所以 **0~33ms 就是"不超过一帧"**；表里的 +10/+23.3 不是累积漂移，是帧量化 + 上屏延迟的落点。
- 上屏 fps 与上一轮 2 层无音频的 30.0~30.1 同档；音频解码在预览线程里一次性做完（34ms），回调在音频线程，预览的帧预算没动：解 1.9~2.7 / 合 1.1~1.3 / 屏 0.8~0.9 ms/帧。
- 暂停窗口里状态面会显示 26.9~27.5 fps，那是"最后一次播放 + 等命令"的混合窗口，不是性能退化；性能结论只取 `playing` 状态。

## 四、Seek 与暂停

- **Pause** → `OH_AudioRenderer_Pause`；**Play** → `Start`（`GetLatency` 只在起播取一次，文档明确说别频繁查，路由切换会阻塞）。
- **Seek** → `Stop` + `Flush` + `Release` + **重建渲染器**，`origin = 目标毫秒`，播放中就再 `Start`。这样 `framePosition` 从 0 开始，位置 = `origin + frames − latency` 的式子才成立。
- 为什么不用 Flush 归零：NDK 只承诺"flush 会重置位置"，但没写清 `framePosition` 与 `GetFramesWritten` 的起点如何重新对齐；跨版本不可赌，所以 seek 改成重建渲染器，代价是每次 seek 重建一次音频流。
- 实测：暂停在 5.03s / 151 帧（A/V +23.3ms）；暂停态 seek 到 8.03s / 241 帧（A/V +3.3ms）。`p3r5-audio-seek8.jpeg` 里画面烧录的 timecode 是 `00:00:08.000 / 240 帧`，与状态面 8.03s / 241 帧只差一个 present 计数——画面和音频位置一致。

## 五、本轮变更

- 新增 `port/engine/crates/concat-harmony/src/preview/audio.rs`（630 行）：`build_mix` / `AudioMix` / `Feed`（原子游标）/ `AudioApi`（dlopen 21 符号）/ `AudioOutput`（建流、起停、seek、时间戳、欠载、延迟）。
- `preview.rs`：`PreviewConfig.audio`；`State`/`PreviewStatus` 增 `audio`、`audio_position_ms`、`audio_drift_ms`、`audio_underflows`、`audio_latency_ms`、`audio_note`；音频混音接在效果包试编译之后；主循环音频主时钟；Play/Pause/Seek 接渲染器；片尾夹位；关闭时打印 `audio closed`。
- NAPI：`preview_open`、`preview_open_timeline` 各加一个 `audio: bool`。
- `Player.ets`：「有声」演示（tone-b 底片 + bbb 溶解 + PIP）、「关声/开声」A/B、状态面音频行；`Index.d.ts` 同步。
- 素材：`rawfile/tone-b.mp4`（1.07MB）；`port/testdata/tone-b.mp4` 同一份。
- 版本：`AppScope/app.json5` versionCode `1000009`；`Index.ets` 标题 v10。
- 证据：`port/testdata/p3r5-*.jpeg`、`port/testdata/phase3-round5-results.txt`。

## 六、踩坑与经验

1. **45ms 是路由延迟，不是漂移。** `framePosition` 是"进硬件"，`GetLatency` 才是"到耳朵"；不减延迟，画面稳定超前 1.35 帧。别把设备延迟当同步误差调。
2. **Flush 之后的 `framePosition` 语义没写死。** 官方注释只说 flush 会重置位置，但计数起点与 `GetFramesWritten` 怎么对齐没定义；seek 改成重建渲染器，`origin + frames` 的口径才干净。
3. **回调里不能有锁。** 音频线程按 21ms 节拍取数，等一次预览线程的锁就欠载；预解码 PCM + `AtomicU64` 游标 + `copy_nonoverlapping` 是这轮欠载 0 的直接原因。
4. **片尾的静音会继续涨 `framePosition`。** 不夹到内容时长，结束态会报 10s+ 的假位置；夹住后 `audio closed at 10000.0ms`。
5. **fps 统计包含暂停间隙。** `presents` 不在暂停时清零，27fps 是混合窗口；对外只报 `playing` 的 30.0~30.6。
6. **A/V 差要用"帧时间戳 vs 音频时钟"看。** 帧是 33.3ms 一格，单次 +23ms 不是累积漂移；要更细的口径得在 present 前后打点，而不是拿状态面单值当结论。
7. **素材要自带时间锚。** `testsrc2` 的烧录 timecode + 每秒鸣响，让"画面到哪、声音在哪"在截图上就能复核；纯色片测不出 A/V。
8. **预解码 PCM 的内存账要写在台面上。** 10s 1.92MB，120s 23MB；`AudioOutput::open(&mix)` 还 clone 了一份（再 1.92MB），下一轮流式化时一起消掉。

## 七、下一轮清单

1. **[P1] AAC 硬编（`OH_AVCodec` 音频编码器）** —— 导出侧还是 FFmpeg 原生 aac（LGPL），和视频硬编不对称；先 `mix_to_file` → AAC，再对照 1080p 导出的耗时/体积。
2. **[P1] 10-bit / HDR P010 评估** —— `oh_decode` 仍只吃 8-bit NV12；先量 P010 输出能力与合成器 `Rgba16Float` 路径，再决定是否进主线。
3. **[P1] 音频流式化** —— 分钟级工程时间线要环形缓冲 + 边播边解码；同时接工程的 `audio_fade_*`、片段音量/静音轨（当前借用画面 fade）。
4. **[P1] 导出侧音频接线** —— `concat-media` 的 `mix_to_file` + `mux` 已有，HAP 面还没暴露"带音频导出"；补一个按钮跑 1080p 带音导出。
5. **[P2] 132 包驱动矩阵 / 多蒙版 / 合成器缓存 / 工程时间线** —— 顺延 `docs/10` §六 4~6。
6. **[P2] 音频中断与路由** —— 耳机插拔、来电焦点抢占的回调还没接；目前只处理正常起停，`SetAudioInterruptMode` 也没设。

## 八、复现命令

```powershell
# 引擎 + HAP
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

Set-Location D:\MyData\Mywork_Files\concutharmony\projects
Remove-Item -Recurse -Force entry\build,.hvigor -ErrorAction SilentlyContinue
$env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:NODE_HOME='D:\Program Files\DevEco Studio\tools\node'
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'
$env:PATH='C:\Windows\System32;D:\Program Files\DevEco Studio\jbr\bin;D:\Program Files\DevEco Studio\tools\node;'+$env:PATH
& 'D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.bat' --mode module `
  -p product=default -p buildMode=debug assembleHap --no-daemon

# 真机
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc shell "aa force-stop com.concutharmony.editor"
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell "aa start -a EntryAbility -b com.concutharmony.editor"

Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "有声" 1      # 混音 + OH_AudioRenderer + 音频主时钟
.\drive.ps1 shot p3r5-audio-cold
.\drive.ps1 click "关声" 2      # A/B：同时间线关掉音频
.\drive.ps1 shot p3r5-mute-play
```
