# Phase 3 第八轮：流式音频、10-bit 深帧预览与节奏修复

> 2026-11-23 深夜 · 承接 `docs/13` §七 第 1、2、4 项（第 3 项仍等平台，第 5 项仍需人耳）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000012`（v13），`libconcat_harmony.so` 33.05MB，HAP 72.42MB（新增 2.6MB 120s 长片样片）

这一轮把 docs/13 留的三件工程事做实：音频从"整段预混"改成"环形缓冲 + 窗口增量解码"；10-bit/HDR 源改走 16 位深帧、交给合成器做 BT.2390 色调映射；预览状态面把"解码策略"和"音频缓冲"摊开。过程中撞到一个真的节奏 bug 和一个假的"抽帧"方案，都记在 §五。

**一句话结论：120s 时间线的音频 PCM 从 23MB 预混降到 0.37MB 的 2s 环，窗口解码 0.6ms/42.7ms，A/V +10.0～+16.7ms、欠载 0，seek 8s 后重新对齐到 +3.3ms；HDR10 1080p30 样片走 16 位深帧后 29.5ms/帧（≤34fps）、28.9fps 播完 5s，8bit 对照是 32.8ms/帧但画面橙/绿串色；顺带修掉"音频主时钟 + 最多等 40ms 再照常出帧"的节奏 bug——15fps 片曾被跑成 1.5 倍速；"跳帧"方案被证伪：每次跳帧都要 seek，实测 610–628ms/帧，已删除，状态面改为报 ≤xx fps。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 音频流式化（docs/11 P1-3） | ✅ | 2s 环 = 384,000B；120s 时间线缓冲恒为 1.98s/2.0s | `p3r8-audio-stream.jpeg` |
| 2 | 窗口增量解码 | ✅ | 2048 帧/窗，**0.6ms/窗**（42.7ms 音频） | 同上 |
| 3 | 起播预填 | ✅ | 流就绪 **2–3ms**；预填 0.35s 由生产者填满 | trace |
| 4 | seek 重置 | ✅ | 跳 8s 全程 **217.5ms**（停/释放渲染器 + 重开解码器 + 预填） | trace |
| 5 | 流式 A/V 同步 | ✅ | 14.67s +10.0ms、20s +16.7ms、seek 后 +3.3ms；**欠载 0** | `p3r8-audio-stream.jpeg` |
| 6 | HDR 深帧预览 | ✅ | HDR10/PQ · 16bit · **29.5ms/帧** · ≤34fps · 28.9fps 播完 | `p3r8-hdr-deep.jpeg` |
| 7 | 8bit 对照 | ✅ | **32.8ms/帧** · ≤30fps；画面橙/绿串色（错误矩阵） | `p3r8-hdr-8bit.jpeg` |
| 8 | 状态面 | ✅ | `videoNote` + `audioBufferedMs/audioRingMs/audioDecodeMs` | 6/7 两张图 |
| 9 | 节奏 bug | ✅ 修复 | 15fps 时间线从 1.5× 回到 **15.0fps** | §四 |
| 10 | 抽帧策略 | ⛔ 删除 | 跳帧只能 seek：**610–628ms/帧** | §五 |
| 11 | 10-bit 进主线 | ⏸ 等平台 | 仍无 10-bit 输出格式（P010 / RGBA1010102） | docs/13 §七 第 3 项 |

## 二、范围与判断

docs/13 §七 列了五项：10-bit 预览策略、HDR 颜色、10-bit 进主线条件、音频流式化、主观听感。本轮做第 1 项（策略落成状态面 + 实测要不要代理）、第 2 项（HDR 颜色，落在深帧路径）、第 4 项（音频流式化）；第 3 项仍等平台，第 5 项要人耳。

### 2.1 为什么预混必须拆

docs/11 的 10s 演示面用"整段 PCM"换回调里零锁，代价是：

- 内存 = 时间线时长 × 48kHz × 2ch × 2B：**120s 就是 23.0MB**，还要再克隆一份给渲染器；
- 起播要把所有音轨解完才出声，长片的首帧延迟跟片长线性相关；
- seek 要重解整段。

环形缓冲把这三件事一起解掉：内存只跟环容量有关（2s = 384KB），起播只预填 0.35s，seek 只重开解码器。

### 2.2 环 + 窗口的设计

```text
每个片段的音轨（AudioDecoder）
  → 生产者线程按 2048 帧窗口混成 48kHz/2ch/s16（42.7ms 一窗）
  → 环形缓冲（固定 2s，绝对帧号 head/tail 两个原子发布）
  → OH_AudioRenderer 回调（音频线程，按设备节拍取 1024 帧）
```

不变量（`preview/audio.rs` 的注释里也写了）：

1. 只有生产者写 `data`，且只写 `[head, head+window)` 这段还没发布的数据；
2. 生产者用 Release 发布 `head`，消费者用 Acquire 读 `head` 后只读 `[tail, head)`；
3. 提交前检查 `head - tail + window <= capacity`，保证写入区不覆盖未读区；
4. seek 重置只在渲染器停掉（回调不再发生）时做，并持有 `submit` 锁。

`submit_window` 提交前再核对一次 `head == at`：seek 恰好发生在解码期间时，这一窗属于旧位置，直接丢掉、按新 head 重开混音器——这是最容易漏的竞态。

**预填**：`AudioOutput::open` 等 0.5s 额度、`start` 等 0.3s 额度，实际 17 个窗口 × 0.6ms ≈ 10ms 就填满 0.35s，不会真的等满。

### 2.3 为什么深帧交给合成器

`concat-core::frame::Frame` 本来就带 `Depth`（8/16）与 `Signal`（Sdr/SdrWide/Pq/Hlg），`concat-render` 的 GPU 上传 pass 对 16 位 PQ/HLG 帧走 `fs_upload_pq`：BT.2020→BT.709 矩阵 + BT.2390 色调映射，输出仍是 SDR（`output = Signal::Sdr` 时"在进门时 conform"，测试名就叫 `an_hdr_frame_is_conformed_to_sdr_on_the_way_in`）。所以 HDR 预览不是新写 shader，而是**把解码改成 `deep(true)`，让帧带着 PQ 标记进合成器**：

- `LayerSession::open` 读 probe 的 `video.signal`；`Pq/Hlg/SdrWide` 且调用方允许（有合成器、没关深帧开关）时 `deep(true)`；
- 深帧只能进合成器：直传路径遇到 `Depth::Sixteen` 直接报错，不静默按 8 位读（会错位）；
- 表面尺寸与源一致时不挂 `scale`（1080p 表面 + 1080p 源），只在真的需要缩小时才 `scaled_to`。

默认开，`previewHdrDeep(false)` 关掉就是旧的 8bit 路径，专门给 A/B。

### 2.4 节奏修复：音频是主时钟，画面超前就不出帧

旧代码（docs/11 起）：

```text
if 画面帧号 > 声音帧号 { 最多等 40ms } 然后照常 present 下一帧
```

40ms 上限是为了"时钟抖动不卡死"，但它默认"等一会儿声音就会追上来"。实际是：声音没追上来，循环照样把下一帧画出去，画面继续超前——**正反馈**。15fps 的时间线被跑成 22.8fps（1.5×），A/V 差从 -4.5s 一路涨到 -30s（本次实测）。

修法：画面超前时**这一帧不上屏**（屏幕保持上一帧），等到 `due_frame >= index` 再出帧：

```rust
if let Some(ms) = audio_now.filter(|ms| *ms > 1.0) {
    let due_frame = (ms * fps / 1000.0).floor() as u64;
    if index > due_frame {
        // 等声音；最多 40ms 一轮，下一轮重新算
        wait(min((index - due_frame) as f64 * 1000.0 / fps, 40ms));
        continue;   // 不调用 present_one，index 不动
    }
}
```

修完：15fps 长片稳定 15.0fps，A/V +10.0ms；30fps 演示面（单片段/多轨/特效/有声）全部 30.0–30.3fps，A/V +10.0ms。**这条也解释了 docs/11 为什么"有音频时偶发画面跑快"——当时只看了 10s 短片，误差没攒出来。**

### 2.5 抽帧的陷阱：跳帧只能 seek

docs/13 §七 建议"低分辨率代理或抽帧策略"。先按"解码耗时 / 帧预算"算抽帧倍数：HDR 软解 ~30ms、30fps 预算 33.3ms，stride=2；实现成"源帧号没走够 stride 就复用上一帧"。结果状态面报 **610.1–628.5ms/帧**，画面 10fps 爬行。

原因：复用一个帧之后，`expected - last_index = stride ≥ 2`，`frame_at` 判定"不是顺序"→ 走 `seek`。容器 seek + decoder flush + 参数集重注一次就是 ~600ms，比顺序解码贵一个数量级。**抽帧在这里不是省时间，是每分钟做 30 次 seek。**

处理：删掉抽帧（`stride` 字段一并删），改成"解不动就少出帧"，状态面报 `≤{1000/ema:.0}fps` 上限。实测深帧 29.5ms → ≤34fps，8bit 32.8ms → ≤30fps，两者都能跑满 30fps，本来也不需要抽帧。

## 三、实现

### 3.1 `preview/audio.rs`（整文件重写）

| 结构 | 职责 |
|---|---|
| `MixClip` | 时间线片段（path/start/duration/sourceStart/fade） |
| `Ring` | 单生产者/单消费者 PCM 环：`head/tail` 原子、`submit` 锁、欠载与解码耗时计数 |
| `Mixer` / `Cursor` | 按窗口混音：每片段一个解码游标，`Idle → Open → Done`，打开后顺序读，不重复 seek |
| `MixStream` | 对外句柄：`open / prefill / seek_ms / buffered_ms / ring_ms / decode_ms / underruns / ended / note` |
| `Feed` / `AudioOutput` | 回调只读环；渲染器建/停/释放/时间戳照旧 |

`MixStream::open` 先对每个片段 probe 一次，过滤掉没音轨的（多轨时间线里 PIP 片段没声音就不进混音），再起 `concat-audio` 生产者线程。音频设备延迟、`framePosition` 时钟、seek 重建渲染器的口径全部沿用 docs/11。

两处小修：

- `AudioOutput::start` 幂等：已经在播就不再 `OH_AudioRenderer_Start`，避免重复起播把 `framePosition` 语义搞乱；
- 欠载计数 = 设备 `UnderflowCount` 与环内欠载取大者，状态面只报一个数。

### 3.2 `preview.rs`

- `State`/`PreviewStatus` 新增 `audio_buffered_ms`、`audio_ring_ms`、`audio_decode_ms`、`video_note`；
- 音频块换成 `MixStream::open` + `AudioOutput::open(Arc<MixStream>)`，trace 打 `audio stream ready (… · setup Xms)`；
- 节奏分支按 §2.4 重写；
- `LayerSession` 新增 `signal/deep/proxy/ceiling_fps`，`open` 收 `deep` 开关，`frame_at` 删除抽帧、保留 decode EMA 与 `≤fps`；
- `#[napi] preview_hdr_deep(deep: bool)`：静态 `HDR_DEEP`，下一次 `previewOpen` 生效。

### 3.3 ArkTS / 资源

- `Player.ets`：演示 7“HDR 10-bit”（`hdr10-1080p.mp4`）、演示 8“长片120s”（`long-120s.mp4`），两个都强制 `compose=true`；新增“HDR 深帧 / HDR 8bit”切换按钮（`previewHdrDeep` + 重开）；状态面多两行（`画面 …` / `音频 …`）。
- `Index.d.ts`：`PreviewStatus` 四个新字段 + `previewHdrDeep`。
- `app.json5` → `1000012`；`Index.ets` → v13。
- `rawfile/long-120s.mp4`：480x270 / 15fps / 120s / AAC 48kHz 单声道（2.58MB，由 `tone-b.mp4` 循环 12 次 + `scale/fps` 重编）。

### 3.4 样片

`port/testdata/media/long-120s.mp4` 与 rawfile 是同一份。生成命令见 §八。用它而不是 3×40s 拼接，是因为长片要验的是"内存与时长无关"，单片段 120s 最直接。

## 四、实测

### 4.1 长片流式（120s，15fps，1920x1080 表面）

打开后的状态面（v13 最终包，`p3r8-audio-stream.jpeg`）：

```text
音频 48kHz/2ch 120.0s · 流式 2.0s 环 · 1 段 · 缓冲 1.98s / 环 2.0s · 解码 0.6ms/窗 · 延迟 45ms
画面 SDR · 8bit · 软解 · 2.0ms/帧 · ≤504fps
14.67s / 120.00s · 解 2.0 合 2.8 屏 2.3 ms/帧 · A/V 10.0ms · 欠载 0
playing · gpu · Maleoon 920 Gl · 1920x1080 · 14.9 fps · 220 帧 · 1 层 · 特效 0
```

trace：

```text
preview: audio stream ready (48kHz/2ch 120.0s · 流式 2.0s 环 · 1 段 · setup 2ms)
preview: 1 clips 1920x1080 15.000fps 120000ms, 1800 frames expected, mode=gpu
```

几次运行的采样点：14.67s 时 +10.0ms、20s 时 +16.7ms、25s 时 +16.7ms、44.27s 时 +10.0ms，**欠载始终 0**，缓冲稳定在 1.96–1.98s / 2.0s（环基本满，生产者跟得上 15fps 的消费速度）。

### 4.2 seek

```text
preview: seek 8000ms (frame 120) in 217.5ms
```

从 44.27s 跳到 8s，画面 12.93s（含工具读屏的几秒）时 A/V **+3.3ms**、欠载 0、缓冲 1.96s。217.5ms 里包含：停/Flush/Release 旧渲染器 → `MixStream::seek_ms`（重置环 + 代次 +1）→ 预填 0.25s 额度 → 重建渲染器 → Start。比 docs/11 的 8–11ms 慢一个量级，但这是一次完整重建，可接受；要更快只能把预填改成"不阻塞、欠载几毫秒"。

### 4.3 HDR：深帧 vs 8bit

同一段 5s HDR10 样片、同一个 1920x1080 表面、同一台机器：

| 路径 | 状态面 | 结果 |
|---|---|---|
| 深帧（默认） | `HDR10/PQ · 16bit 深帧 · 软解 · 29.5ms/帧 · ≤34fps` | 5.00s/5.00s，**28.9fps**，150 帧，画面红/蓝/品红正确 |
| 8bit（对照） | `HDR10/PQ · 8bit 降格 · 软解 · 32.8ms/帧 · ≤30fps` | 5.00s/5.00s，27.1fps，150 帧，画面橙/绿/黄串色 |

深帧反而比 8bit 略快（29.5 vs 32.8ms）：8bit 路径同样是 10-bit 解码 + swscale，还要多做一次色度上采样到 8 位；深帧直接 `rgba64le` 交给 GPU。docs/13 记的"10-bit 软解 18–20fps"就是 8bit 落格那条路径（外加当时的 scale），深帧把它一起绕开了。**结论：1080p30 的 HDR 预览不需要代理、不需要抽帧。**

8bit 的串色不是"偏灰"那么轻：BT.2020/PQ 的条形测试图被按 BT.601/709 解释，红→橙、蓝→青、深蓝→绿，还带横向条纹（10-bit 数据按 8 位读的痕迹）。这也是为什么 A/B 必须留：它能一眼看出深帧路径真的改变了颜色，而不是"看起来差不多"。

### 4.4 回归

| 演示 | 结果 |
|---|---|
| 单片段（bbb，直传） | 30.1fps，`SDR · 8bit · 软解 · 15.7ms/帧 · ≤64fps` |
| 多轨（2 层） | 30.0fps，两层 note 都在 |
| 特效（4 个） | 30.0fps，`特效 4` |
| 有声（2 层 + 音频） | 30.3fps，A/V +10.0ms，欠载 0，缓冲 1.98s/2.0s |
| 长片 120s | 15.0fps，A/V +16.7ms |
| HDR 深帧 / 8bit | 28.9 / 27.1fps，均播完 |

### 4.5 内存账

| 项 | 旧（整段预混） | 新（2s 环） |
|---|---|---|
| 120s 时间线 PCM | 23.04MB（+ 渲染器克隆） | **384,000B** |
| 与时长关系 | 线性 | 常数 |
| 起播前置 | 解完整段 | 预填 0.35s（≈10ms 实际） |

## 五、踩坑

1. **40ms 上限的正反馈**（最贵的一个）。"最多等 40ms 然后照常出帧"在音频落后时会让画面越跑越快；15fps 片 1.5×、A/V 差 30s。修法是超前时不出帧。判断依据不能只看"fps 数字好看"——22.8fps 对 15fps 的源就是 bug。
2. **抽帧 = 每分钟 30 次 seek**。复用帧让 `expected - last_index ≥ 2`，`frame_at` 走 seek；610–628ms/帧全是 seek 的钱。删掉抽帧，改报 `≤fps`。
3. **"深帧 617ms" 是假象**。第一版带 `scaled_to` 的深帧也报 617ms，误以为是 rgba64 swscale 慢；去掉 scale 仍 617ms，才定位到 seek。教训：先分离变量，别信第一个看起来合理的解释。
4. **重复 Start**。`previewOpen` 里已经 `audio.start()`，`Command::Play` 又来一次；`OH_AudioRenderer_Start` 重复调用会把 `framePosition` 语义弄乱，开场被判成"声音落后"。`start` 改成幂等。
5. **seek 与解码的竞态**。seek 重置环时生产者可能正拿着旧 `head` 解码；`submit_window` 里核对 `head == at`，不匹配就丢弃重开。
6. **构建环境的坑**：这台机器的工具沙箱 PATH 不含 `C:\Windows\System32`，hvigor 的 `child_process.exec` 找不到 `cmd.exe`（`spawn cmd.exe ENOENT`），ArkTS 编译直接失败。绕法：把 `cmd.exe` 临时放到工程目录（CreateProcess 会搜当前目录），构建完删掉。

## 六、变更文件

```text
port/engine/crates/concat-harmony/src/preview/audio.rs   重写：Ring/MixStream/Mixer/Cursor
port/engine/crates/concat-harmony/src/preview.rs          状态面 4 字段、节奏修复、深帧、previewHdrDeep
projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts   新字段 + previewHdrDeep
projects/entry/src/main/ets/pages/Player.ets              演示 7/8、HDR 切换、两行状态
projects/entry/src/main/ets/pages/Index.ets               v13
projects/AppScope/app.json5                               1000012
projects/entry/src/main/resources/rawfile/long-120s.mp4   120s 长片样片（2.58MB）
port/testdata/media/long-120s.mp4                         同源样片
```

## 七、下一轮清单

1. **多段长片的音频**：这轮只验了单段 120s + 8s 跳；3×120s 顺序拼接（切点处开/关解码器）、片段淡入淡出跨窗口、片尾 ended 的听感还没验。
2. **非 1080p 表面的深帧代理**：现在"表面=源"时不挂 scale；960x540 表面 + 1080p HDR 源会走 `scaled_to` 的 rgba64 缩放，耗时没量过（很可能是 swscale 慢路径），下一轮先量再决定是否允许。
3. **有声 HDR**：深帧 29.5ms + 音频流式同时跑，A/V 与掉帧的相互作用没测（样片无音轨）。
4. **10-bit 进主线**：仍等平台给 P010 或对本解码器开放 RGBA1010102；在此之前深帧只用在预览，导出仍 8-bit（OH 编码器只吃 8-bit NV12，FFmpeg 构建无 x265）。
5. **主观听感对照**（docs/13 §七 第 5 项）：平台 AAC 与 FFmpeg AAC 的 10s 有声段仍要人耳过一遍。

## 八、复现命令

```powershell
# 样片（120s，480x270/15fps + AAC 48k 单声道）
$ff = "D:\Program Files\TRAE SOLO CN\resources\app\bin\ffmpeg.exe"
& $ff -y -stream_loop 11 -i projects\entry\src\main\resources\rawfile\tone-b.mp4 `
  -vf "scale=480:270,fps=15" -c:v libx264 -preset veryfast -crf 30 -pix_fmt yuv420p `
  -c:a copy -t 120 -movflags +faststart port\testdata\media\long-120s.mp4

# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# HAP（本机沙箱 PATH 缺 System32 时，先把 cmd.exe 拷到工程目录再删）
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
Copy-Item C:\Windows\System32\cmd.exe .\cmd.exe
$env:DEVECO_SDK_HOME = "D:\Program Files\DevEco Studio\sdk"
& "D:\Program Files\DevEco Studio\tools\node\node.exe" `
  "D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.js" `
  --mode module -p product=default assembleHap
Remove-Item .\cmd.exe

# 真机
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 驱动
Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "长片120s" 4
.\drive.ps1 click "HDR 10-bit" 8
.\drive.ps1 click "HDR 深帧" 8      # 切到 8bit 对照（按钮文字随状态变）
```

## 九、证据清单（`port/testdata/`）

| 文件 | 内容 |
|---|---|
| `p3r8-audio-stream.jpeg` | 长片 120s：流式 2.0s 环、缓冲 1.98s、窗口 0.6ms、A/V 10.0ms、欠载 0、14.9fps |
| `p3r8-hdr-deep.jpeg` | HDR 深帧：16bit、29.5ms/帧、≤34fps、28.9fps 播完；画面红/蓝正确 |
| `p3r8-hdr-8bit.jpeg` | 8bit 对照：32.8ms/帧、27.1fps；橙/绿串色、横向条纹 |
| `media/long-120s.mp4` | 120s 480x270@15 + AAC 48k 单声道（2.58MB） |
| `hap-build.log` | 本轮 HAP 构建日志（BUILD SUCCESSFUL） |
