# Phase 3 第九轮：三段长片音频、切点预开与非 1080p 深帧代理

> 2026-11-24 凌晨 · 承接 `docs/14` §七 第 1、2、3 项（第 4 项仍等平台，第 5 项仍需人耳）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000013`（v14），`libconcat_harmony.so` 33.05MiB，HAP 90.50MiB（新增 3×120s 与 HDR 有声样片 18.96MB）

这一轮把 docs/14 留的三件工程事做实：3×120s 顺序/交叉淡入的音频切点、非 1080p 表面的深帧代理、HDR 深帧与流式音频同时跑。过程中撞到两个真问题：8bit 降格路径的"首帧 1.2s"会让音频抢跑，以及 8bit 路径在有音频时根本守不住 30fps；都记在 §五。

**一句话结论：358s 三段时间线的音频 PCM 仍是 384KB 的 2s 环（整段预混要 68.7MB），切点提前 1s 预开 + 预取一窗，打开 2.9–4.7ms、窗口峰值 7.0–8.4ms，A/V 3.3→10.0ms、欠载 0，10740 帧全上屏、30.3fps 播完；540p 表面的 HDR 深帧走代理 6.5–11.3ms/帧（30.1fps、A/V 10.0ms），全尺寸 22.0–23.9ms/帧（29.2–30.7fps、A/V 30–70ms），8bit 对照 28.9–33.9ms/帧、A/V 从 0.16s 涨到 0.36s 且继续涨、颜色仍串；把音频起播挪到第一帧之后，8bit 起播差从 1.24s 降到 0.16s。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 3×120s 多段音频 | ✅ | 358s 时间线，缓冲恒为 1.96–1.98s/2.0s，欠载 0 | `p3r9-audio-multi-start.jpeg` |
| 2 | 切点开/关解码器 | ✅ | 预开 1s：clip 1 @119000（4.0ms）、clip 2 @238000（3.6ms） | `p3r9-audio-cut1/2.jpeg` |
| 3 | 交叉淡入淡出跨窗口 | ✅ | 1s 交叉（119–120 / 238–239），跨 23 个音频窗，A/V 10.0ms | 同上 |
| 4 | 片尾 ended | ✅ | 358.00/358.00s，10740 帧，`audio closed 358000ms`，欠载 0 | `p3r9-audio-end.jpeg` |
| 5 | 540p 表面深帧代理 | ✅ | **6.5–11.3ms/帧**，≤88–154fps，30.1fps，A/V 10.0ms | `p3r9-hdr-540-proxy3.jpeg` |
| 6 | 540p 表面深帧全尺寸 | ✅ | **22.0–23.9ms/帧**，29.2–30.7fps，A/V 30–70ms（近片尾） | `p3r9-hdr-540-full.jpeg` |
| 7 | 540p 表面 8bit 对照 | ✅ | **28.9–33.9ms/帧**，26.4–29.5fps，A/V 0.16→0.36s 持续涨 | `p3r9-hdr-540-8bit-final.jpeg` |
| 8 | 音频起播时机 | ✅ 修复 | 8bit 起播 A/V 差 **1236.7ms → 163.3ms**（同为 1.8s 附近） | §4.5 |
| 9 | HDR 深帧 + 音频（1080p） | ✅ | 27.4ms/帧，29.3–30.3fps，300/300 帧，A/V 83.3ms 瞬态 | `p3r9-hdr-audio-1080-final.jpeg` |
| 10 | 长片/多轨回归 | ✅ | 120s 14.9fps、A/V 10.0ms；多轨 30.2fps、A/V 3.3ms | `p3r9-long-regression.jpeg` 等 |
| 11 | 10-bit 进主线 | ⏸ 等平台 | 仍无 10-bit 输出格式（P010 / RGBA1010102） | docs/13 §七 第 3 项 |

## 二、范围与判断

docs/14 §七 列了五项：多段长片音频、非 1080p 深帧代理、有声 HDR、10-bit 进主线、主观听感。本轮做前三项；第 4 项仍等平台，第 5 项要人耳。多段样片同时把"片段淡入淡出跨窗口"和"切点两条音轨同时解码"一起验了。

### 2.1 切点前预开：把打开解码器的钱挪出混音窗

生产者按 2048 帧（42.7ms）一窗增量解码。旧做法是"窗口第一次碰到片段才 `Cursor::open`"——打开 AAC 解码器（参数集、seek、首包）是切点上唯一的毫秒级开销，会正好落在真正混音的那一窗里。seek 后环里只预填 0.35s，这个洞更危险。

这轮加了两件事：

1. `PREOPEN_FRAMES = 1s`：窗口 `at` 之前 1s 内将要开始的片段，先 `open(start)`；
2. `open` 里立刻 `prefetch(2048 * 2)`，把切点第一窗的 PCM 先解进 `pending`。

预开只对 `start > at` 的空闲游标做，正在播的片段仍由混音循环打开；seek 时 `Mixer` 重建，旧的预开游标一起丢掉。

### 2.2 音频起播挪到第一帧之后

旧顺序是 `previewOpen` 里先 `audio.start()`，再进播放循环。只要首帧解码/合成慢，音频渲染器就先跑起来：8bit 路径处理 10-bit 源时，从点开到首帧上屏实测要 1.2–1.5s，开场 A/V 差直接是 1.2s（§4.5）。这不是"音频延迟"，是两边的原点没对齐。

修法：`previewOpen` 不再 Start；播放循环第一帧 `present_one` 成功之后，若 `playing` 才 `audio.start()`。第一帧用墙钟立即上屏，音频从 0 帧开始，A/V 原点对齐。暂停/恢复/seek 的 `Command::Play` 仍保留幂等 Start。

### 2.3 深帧的两条缩放路

深帧一帧 16 字节/像素，1080p 就是 16MB。表面小于源时只有两条路：

```text
代理（默认）：DecodeOptions.scaled_to(表面) + deep(true)
             → 10-bit → rgba64le @ 960x540（4MB/帧）
全尺寸：      deep(true) 不挂 scale
             → rgba64le @ 1920x1080（16MB/帧），GPU 合成时缩到 960x540
```

尺寸相同（1080p 表面 + 1080p 源）时两条路一样，仍然不挂 scale。`previewDeepProxy(false)` 切全尺寸，专给 A/B；状态面的 `proxy` / `scaled` 字段把"代理 960x540"或"全尺寸 1920x1080"标出来。

### 2.4 状态面新增

`PreviewStatus` 加 `audioDecodeMaxMs`：`Ring::note_decode` 里用 `fetch_max` 记单窗峰值。均值会被几百个 0.5ms 的窗口摊平，切点预开的 7–8ms 只有峰值看得见。

## 三、实现

### 3.1 `preview/audio.rs`

- `PREOPEN_FRAMES = RATE`（1s）；`Mixer::fill` 进混音循环前调 `preopen(at)`。
- `Cursor::open` 里 `prefetch(WINDOW_FRAMES * CHANNELS)`；`read` 改成先 `prefetch(want)` 再出队，预取的样本不会丢。
- `Cursor` 加 `id`，打开/关闭各打一条 trace（含 setup 耗时与 source 秒）；关闭只在 `first_local + count >= frames` 时打一次。
- `Ring` 加 `decode_max_us`，`AtomicU64::fetch_max`；`MixStream`/`AudioOutput` 暴露 `decode_max_ms()`。

打开日志示例：

```text
audio: clip 1 opened at 119000ms (setup 4.0ms, source 0.00s)
audio: clip 0 opened at 118000ms (setup 2.9ms, source 118.00s)
audio: clip 0 closed at 120000ms
```

### 3.2 `preview.rs`

- `static DEEP_PROXY: AtomicBool`，`preview_deep_proxy(enabled)` NAPI；
- `LayerSession` 存 `proxy: Option<(u32,u32)>`、`scaled: bool`、`source: (u32,u32)`；`scale = (scale_to_surface || (deep && proxy_deep)) && !same_size`；
- `PreviewStatus.audio_decode_max_ms` 从 state 透出；
- 第一帧 `present_one` 之后才 `audio.start()`（§2.2）。

### 3.3 ArkTS / 样片

- 演示 9「三段120s」：`tone-440/660/880-120s.mp4`，1s 交叉，总长 358s；
- 演示 10「HDR+有声」：`hdr10-audio-1080p.mp4`（10s，HDR10 视频流 copy + AAC 48k 单声道）；
- 「540p 表面 / 1080p 表面」切换 XComponent 的 vp 尺寸（480×270 / 960×540 vp，设备 2× = 960×540 / 1920×1080 px），切完停 700ms 再 `tryOpen`；
- 「深帧代理 / 深帧全尺」切换 `DEEP_PROXY` 并重开；
- 「跳118s / 跳238s / 跳358s」直接 `previewSeek`，用来快速跨切点与验 ended。

## 四、实测

### 4.1 三段 120s：358s 时间线

时间线：clip 0 `0–120s`（fadeIn 1.5s、fadeOut 1s）、clip 1 `119–239s`（fadeIn/Out 1s）、clip 2 `238–358s`（fadeIn 1s）。交叉区 119–120 / 238–239。

| 位置 | fps | A/V | 缓冲 | 解码/峰值 | 欠载 |
|---|---|---|---|---|---|
| 5.10s（起播） | 30.1 | 3.3ms | 1.96/2.0s | 0.5 / 3.4ms | 0 |
| 124.33s（跨 120s 切点） | 30.4 | 10.0ms | 1.96/2.0s | 0.6 / 7.0ms | 0 |
| 244.23s（跨 239s 切点） | 30.0 | 10.0ms | 1.98/2.0s | 0.6 / 8.4ms | 0 |
| 358.00s（ended） | 30.3 | 33.3ms | 0.00/2.0s | 0.7 / 8.4ms | 0 |

片尾 `10740` 帧全部上屏（预期 10740）。A/V 33.3ms 是音轨到 358.000s 后位置被钳位、画面最后一帧的 1 帧差，属正常收尾。

### 4.2 切点 trace

第一个交叉区（跳 118s，seek 235.5ms）：

```text
audio: clip 1 opened at 119000ms (setup 4.0ms, source 0.00s)   ← 提前 1s 预开
audio: clip 0 opened at 118000ms (setup 2.9ms, source 118.00s) ← seek 后当前片段
audio: clip 0 closed at 120000ms
```

第二个交叉区（跳 238s，seek 232.0ms）：

```text
audio: clip 1 opened at 238000ms (setup 4.7ms, source 119.00s)
audio: clip 2 opened at 238000ms (setup 3.6ms, source 0.00s)
audio: clip 1 closed at 239000ms
```

预开的打开开销只有 **2.9–4.7ms**，比预想的小；它没有把切点弄坏，反而把这段开销从真正混音的那一窗挪到了前面。峰值 7.0/8.4ms 就是预开 + 预取一窗的实际成本，均值仍 0.6ms。

### 4.3 内存账

| 项 | 值 |
|---|---|
| 358s 全预混 PCM | 358 × 48000 × 2ch × 2B = **68,736,000B（68.7MB）** |
| 2s 环 | 2 × 48000 × 2ch × 2B = **384,000B** |
| 倍数 | **179×** |

缓冲在 5s、124s、244s 都是 1.96–1.98/2.0s，不随时长增长；片尾归 0。

### 4.4 HDR10 + 音频：四种组合

样片 10s，HDR10/PQ 1920x1080@30 + AAC 48k 单声道。表面 960x540 时三种深帧路径对比：

| 表面/路径 | 解码 | 速率 | fps | A/V | 画面 |
|---|---|---|---|---|---|
| 1920x1080 深帧（无缩放） | 27.4ms/帧 | ≤36fps | 29.3–30.3 | 33.3–83.3ms | 正确 |
| 960x540 深帧 + 代理 | **6.5–11.3ms/帧** | ≤88–154fps | 30.1 | 10.0–16.7ms | 正确 |
| 960x540 深帧 + 全尺寸 | **22.0–23.9ms/帧** | ≤42–46fps | 29.2–30.7 | 30.0–70.0ms | 正确 |
| 960x540 8bit 降格 | **28.9–33.9ms/帧** | ≤29–32fps | 26.4–29.5 | 163→363ms，继续涨 | 橙/绿/青串色 |

1080p 表面那一行 300/300 帧全上屏；960x540 代理行 10s 播完、欠载 0；全尺寸行也播完，但靠近片尾 A/V 从 30ms 涨到 70ms（音频先到 10s、画面还在追）。8bit 行最差：2.0s 时 A/V 已 236.7ms，6.7s 时 363.3ms，26–29fps，颜色仍是错误矩阵（红→橙、绿→橄榄、蓝→青、品红→粉）。

**结论：非 1080p 表面默认必须走代理。** 代理比全尺寸快 2–3 倍，而且 A/V 稳在 10ms；全尺寸只是"能跑"，16MB/帧的上传和 GPU 缩放没有收益。

### 4.5 起播时机 A/B（8bit 路径，540p）

| 构建 | 位置 | A/V |
|---|---|---|
| 旧：先 `audio.start()` | 1.87s | **+1236.7ms** |
| 旧：先 `audio.start()` | 5.10s | **+1523.3ms** |
| 新：第一帧后 `audio.start()` | 1.80s | **+163.3ms** |
| 新：第一帧后 `audio.start()` | 2.00s | **+236.7ms** |
| 新：第一帧后 `audio.start()` | 6.70s | **+363.3ms** |

第一段差从 1.24s 降到 0.16s，说明"首帧 1.2s"确实是旧顺序在付。剩下的 0.16→0.36s 是另一回事：8bit 路径解码 30.8ms/帧，加合成/上屏已经超过 33.3ms，画面只能以 ~29fps 走，音频按 1× 走，A/V 每秒涨约 40ms。这不是原点问题，是产能问题——8bit 只能做 A/B，不能当预览路径。

### 4.6 回归

| 演示 | 结果 |
|---|---|
| 单片段（bbb，直传） | 正常 |
| 多轨（2 层） | 30.2fps，A/V 3.3ms，欠载 0 |
| 有声（2 层 + 音频） | 30.2fps，缓冲 1.96/2.0s，欠载 0 |
| 长片 120s | 14.9fps（15fps 源），A/V 10.0ms，缓冲 1.96/2.0s |
| 三段 120s | 30.0–30.4fps，10740 帧 |
| HDR 深帧 + 音频 | 1080p 29.3–30.3fps；540p 代理 30.1fps |

起播延后没有把 15fps 长片或 30fps 演示带偏；`audio.start` 仍幂等。

## 五、踩坑

1. **首帧 1.2s 被算成"声音抢跑"**。旧顺序先起音频，8bit 路径打开 10-bit 解码器 + 首帧转换要 1.2–1.5s，A/V 差直接 1.2s。把 Start 挪到第一帧之后，原点才对。教训：A/V 差要先分"原点差"和"产能差"，别一上来调延迟。
2. **8bit 守不住 30fps**。30.8–33.9ms/帧 + 合成/上屏 > 33.3ms，音频按 1× 走、画面 ~29fps，A/V 每秒涨 40ms。以前只看 `≤fps` 的数字，以为"接近 30 就能用"；有音频主时钟时，差 1fps 就是持续漂移。8bit 只能 A/B。
3. **代理比全尺寸快 2–3 倍**。960x540 代理 6.5–11.3ms，全尺寸 22.0–23.9ms；rgba64 1080p 的上传是 16MB/帧，GPU 缩放并不省。默认代理是对的，`previewDeepProxy(false)` 只留作对照。
4. **预开只有 3–5ms，但峰值统计必须留**。均值 0.6ms 会把切点成本摊没；`audioDecodeMaxMs` 才看得见 7.0/8.4ms。预开的价值不是"省 5ms"，是让这 5ms 不落在混音窗里，尤其是 seek 后只预填 0.35s 的时候。
5. **8bit 串色不是新问题**。docs/14 已记；本轮 540p 截图里红→橙、绿→橄榄、蓝→青、品红→粉，直接作为"不要用 8bit 看 HDR"的证据。
6. **`drive.ps1 click` 按前缀匹配，会点到状态文本**。点 `HDR 深帧` 时先命中了右侧状态标签 `HDR 深帧 + 有声`，点了没反应；最后按 `uitest dumpLayout` 的 bounds 用坐标点按钮。以后带"状态标签同名"的按钮都用坐标。
7. **ffmpeg 构建不全**。TRAE 自带的 ffmpeg 没有 `lavfi`、没有 AAC 编码器，生成样片直接 `Unknown input format: lavfi`；改用 `D:\MyData\Mywork_Files\tiktok\apec_shenzhen\ffmpeg.exe`（gyan 9.0.2，有 libx264/libx265/aac/sine/hue）。HDR 有声样片用 `-stream_loop 1` + `-c:v copy` 把 5s 变 10s，避免重编 x265。

## 六、变更文件

```text
port/engine/crates/concat-harmony/src/preview/audio.rs   预开/预取、切点日志、峰值统计
port/engine/crates/concat-harmony/src/preview.rs         深帧代理、状态字段、第一帧后起音频
projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts   audioDecodeMaxMs + previewDeepProxy
projects/entry/src/main/ets/pages/Player.ets             演示 9/10、540p 表面、代理开关、跳切点
projects/entry/src/main/ets/pages/Index.ets              v14
projects/AppScope/app.json5                              1000013
projects/entry/src/main/resources/rawfile/tone-440-120s.mp4   1.06MB
projects/entry/src/main/resources/rawfile/tone-660-120s.mp4   1.06MB
projects/entry/src/main/resources/rawfile/tone-880-120s.mp4   1.06MB
projects/entry/src/main/resources/rawfile/hdr10-audio-1080p.mp4  15.78MB
port/testdata/media/                                     同源样片 + phase3-round9-results.txt
```

## 七、下一轮清单

1. **10-bit 进主线**：仍等平台给 P010 或对本解码器开放 RGBA1010102；在此之前深帧只用在预览，导出仍 8-bit。
2. **主观听感对照**（docs/13 §七 第 5 项）：3×120s 的切点、1s 交叉淡入、片尾 ended 仍要人耳过一遍；平台 AAC 与 FFmpeg AAC 的 10s 有声段也一样。
3. **1080p HDR+音频的 83ms 瞬态**：1080p 深帧 27.4ms 贴着预算，音频主时钟下偶发 2–3 帧的落后。下一轮拉长样片、抓 decode 毛刺，确认是首帧/seek 还是持续。
4. **1080p 表面的"小代理"**：本轮代理只做"缩到表面"。1080p 表面 + 1080p HDR 源没有收益；可以试"解码缩到 1280x720、GPU 放大到 1080p"，用 rgba64 8.3MB/帧换解码时间。
5. **解码不足时的策略**：8bit 的 A/V 漂移是"每帧都上屏"的结果。要决定是"按音频时钟丢展示帧"还是"允许漂移并报 ≤fps"；丢展示帧不 seek，成本比 docs/14 证伪的解码跳帧低，但会改变帧数语义。
6. **更多表面/片段组合**：720p、1440p 表面的代理曲线；多段混合分辨率/帧率；非零 sourceStart + 切点淡入淡出。

## 八、复现命令

```powershell
# 三段 120s 样片（480x270/15fps + AAC 48k 单声道，各 1.06MB）
$ff = 'D:\MyData\Mywork_Files\tiktok\apec_shenzhen\ffmpeg.exe'
$specs = @(@('darkred',440,'tone-440-120s.mp4'),@('darkgreen',660,'tone-660-120s.mp4'),@('darkblue',880,'tone-880-120s.mp4'))
foreach ($s in $specs) {
  & $ff -y -f lavfi -i "color=c=$($s[0]):s=480x270:r=15:d=120" `
    -f lavfi -i "sine=frequency=$($s[1]):sample_rate=48000:duration=120" `
    -c:v libx264 -preset veryfast -crf 30 -pix_fmt yuv420p `
    -c:a aac -b:a 64k -ac 1 -shortest -movflags +faststart `
    "port\testdata\media\$($s[2])"
}

# HDR10 有声样片（5s 循环成 10s，视频 copy，不重编 x265）
& $ff -y -stream_loop 1 -i port\testdata\media\hdr10-1080p.mp4 `
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=10" `
  -c:v copy -c:a aac -b:a 128k -ac 1 -shortest -t 10 -movflags +faststart `
  port\testdata\media\hdr10-audio-1080p.mp4

# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# HAP
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
$env:DEVECO_SDK_HOME = "D:\Program Files\DevEco Studio\sdk"
$env:PATH = "C:\Windows\System32;D:\Program Files\DevEco Studio\tools\node;D:\Program Files\DevEco Studio\jbr\bin;$env:PATH"
& "D:\Program Files\DevEco Studio\tools\node\node.exe" `
  "D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.js" `
  --mode module -p product=default assembleHap

# 真机
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 驱动（带状态标签同名的按钮用坐标，别用前缀）
Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "三段120s" 5
.\drive.ps1 click "跳118s" 6
.\drive.ps1 click "跳238s" 6
.\drive.ps1 click "跳358s" 5
```

## 九、证据清单（`port/testdata/`）

| 文件 | 内容 |
|---|---|
| `p3r9-audio-multi-start.jpeg` | 三段起播：30.1fps、A/V 3.3ms、缓冲 1.96s/2.0s、3 段 |
| `p3r9-audio-cut1.jpeg` | 跨 120s 切点：clip 1 @119000 setup 4.0ms、clip 0 closed @120000；A/V 10.0ms、峰值 7.0ms |
| `p3r9-audio-cut2.jpeg` | 跨 239s 切点：clip 2 @238000 setup 3.6ms、clip 1 closed @239000；A/V 10.0ms、峰值 8.4ms |
| `p3r9-audio-end.jpeg` | 片尾：358.00/358.00s、10740 帧、audio closed 358000ms、欠载 0 |
| `p3r9-hdr-audio-1080-final.jpeg` | 1080p HDR+有声：27.4ms/帧、29.3fps、A/V 83.3ms 瞬态 |
| `p3r9-hdr-audio-1080-late.jpeg` | 同上片尾：30.3fps、300 帧、A/V 33.3ms |
| `p3r9-hdr-540-proxy3.jpeg` | 540p 深帧代理：6.5ms/帧、30.1fps、A/V 10.0ms；红/绿/蓝/品红正确 |
| `p3r9-hdr-540-full.jpeg` | 540p 深帧全尺寸：23.9ms/帧、29.2fps、A/V 70.0ms（近片尾）；颜色正确 |
| `p3r9-hdr-540-8bit.jpeg` | 旧构建（先起音频）8bit：A/V 1236.7→1523.3ms，33.5ms/帧、27.1fps；串色 |
| `p3r9-hdr-540-8bit-final.jpeg` | 新构建（第一帧后起音频）8bit：30.8ms/帧、27.1fps、A/V 236.7ms；串色 |
| `p3r9-long-regression.jpeg` | 120s 长片：14.9fps、A/V 10.0ms、缓冲 1.96s/2.0s |
| `p3r9-audio-regression.jpeg` | 多轨有声：30.2fps、2 层、A/V 3.3ms、欠载 0 |
| `media/tone-440-120s.mp4` 等 | 3×120s 480x270@15 + AAC 48k 单声道（各 1.06MB） |
| `media/hdr10-audio-1080p.mp4` | 10s HDR10/PQ 1080p30 + AAC 48k（15.78MB） |
| `phase3-round9-results.txt` | 本轮状态面/trace 原始读数 |
| `hap-build.log` | 本轮 HAP 构建日志（BUILD SUCCESSFUL） |

> 第十轮（1080p 小代理、丢展示帧、混分辨率）见 `docs/16-Phase3-1080p小代理与丢展示帧.md`。
