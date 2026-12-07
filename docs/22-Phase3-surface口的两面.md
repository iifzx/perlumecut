# Phase 3 第十六轮：surface 口的真面目——八位能出流，十位把平台打崩

> 2026-11-24 · 承接 `docs/21` §八.1（§八 第 2–5 项未动）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000020`（v21），`libconcat_harmony.so` 33.33MiB，HAP 175.95MiB

上一轮的 29 号探针只回答到“surface 口是真的”：`GetSurface` 有、buffer 领得到、`BufferHandle` 读得出。这一轮把“它到底收什么”问到底。三个结果，一个好、一个坏、一个反常识：

- **好**：八位 RGBA 的 surface 能出流，码流解回来是真八位（Main / yuv420p / 8 帧）。
- **坏**：十位同口径（configure `RGBA1010102` + buffer 格式 34）在 `RequestBuffer` 里让平台的 `libsurface` **SIGSEGV**——不是错误码，是进程死；360p 与 1080p 各崩一次。
- **反常识**：configure 里报的 `pixel_format` 不参与取样。configure 十位、buffer 给八位，编出来的码流与纯八位那档 **MD5 完全相同**。真正决定精度的是 `BufferHandle.format`。

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | surface 布局全表（29 号探针） | ✅ | 队列默认 `RGBA8888(12)`；geometry 必须显式给；format 可被覆盖成 24/35/34 | `r16-surface-probe.txt` |
| 2 | 口径不一致（configure NV12·buffer 十位） | ❌ 必错 | P010/1010102 两组 `OH_AVCodec input data error (10)`，0 包 | 同上 |
| 3 | 八位 surface 出流（1080p） | ✅ | 10 包 6250B，8 帧，ffprobe **Main / yuv420p / level 120** | `r16-surface-8bit-1080.h265` |
| 4 | configure 十位 + buffer 八位 | ✅ 但降级 | 码流与 #3 **MD5 相同**（`BB0A7DD5…`），仍是 Main / yuv420p | `r16-surface-10bit-buf8-1080.h265` |
| 5 | 4K 十位错口径 | ✅ 但降级 | 18355B，8 帧，Main / yuv420p / level 150 | `r16-surface-10bit-buf8-4k.h265` |
| 6 | 十位同口径（360p） | ❌ 平台崩 | SIGSEGV @ `libsurface` `ProducerSurface::AddCacheLocked+772` | `r16-cppcrash-360p-10bit.log` |
| 7 | 十位同口径（1080p） | ❌ 平台崩 | 同一栈、同一偏移，进程 61s 时死 | `r16-cppcrash-1080p-10bit.log` |

## 二、surface 的真身：默认八位 RGBA，几何要自己给

29 号探针把 `configure(真实像素格式) → GetSurface → set_geometry → RequestBuffer` 走了一遍，读回平台真正分配的 `BufferHandle`：

| 档 | configure 说 | 队列自己的 format | stride | size | B/px | planes |
|---|---|---|---|---|---|---|
| H.264 1080p NV12 | NV12 | **12（RGBA8888）** | 7680 | 8,294,400 | 4.00 | 1.00 |
| HEVC 1080p NV12 | NV12 | **12（RGBA8888）** | 7680 | 8,294,400 | 4.00 | 1.00 |
| HEVC 1080p RGBA | RGBA | 12（RGBA8888） | 7680 | 8,294,400 | 4.00 | 1.00 |
| HEVC 1080p Main10 RGBA1010102 | RGBA1010102 | **12（RGBA8888）** | 7680 | 8,294,400 | 4.00 | 1.00 |
| HEVC 4K NV12 | NV12 | 12（RGBA8888） | 15360 | 33,177,600 | 4.00 | 1.00 |
| 覆盖成 NV12（24） | NV12 | 24（NV12） | 1920 | 3,112,960 | 1.00 | 1.50 |
| 覆盖成 P010（35） | NV12 | 35（P010） | 3840 | 6,221,824 | 2.00 | 1.50 |
| 覆盖成 RGBA1010102（34） | NV12 | 34（RGBA1010102） | 7680 | 8,294,400 | 4.00 | 1.00 |

四条读法：

1. **队列不读 configure 的 `pixel_format`**：四档真正的像素格式（NV12/RGBA/1010102）拿到的都是 12，除非应用显式 `SET_FORMAT`。configure 里的像素格式只用来定 profile/level 与参数集，buffer 布局是另一套。
2. **geometry 必须显式 `SET_BUFFER_GEOMETRY`**：不给就是 0x0，`CheckBufferConfig` 拒，请求回 `NATIVE_ERROR_UNKNOWN`（上轮已踩过，注释留在 `set_geometry`）。
3. **`set_format` 是硬覆盖**：24/35/34 都能设进去，handle 也照做（stride/size/planes 全跟着变）。
4. **`virAddr` 恒为 null**：CPU 写样本必须走 `OH_NativeBuffer_Map`；usage 是队列默认的 `0x4009`。

覆盖成十位却仍用 NV12 的 configure 去喂，P010 与 1010102 两组都在推完三帧后回 `OH_AVCodec input data error (10)`、0 包——这就是“口径不一致”的代价，上一轮已知。

## 三、八位能走：surface 出流是真八位

把 configure 与 buffer 都定成八位（`AV_PIXEL_FORMAT_RGBA=5` + buffer 12），sync 模式连写 8 帧：

```
request: ok 6ms · 1920x1080 stride=7680 size=8294400 format=12 (RGBA8888)
fill/flush 0..7 全 ok
eos: ok
packets: 10 · bytes: 6250 · eos true
```

10 个包，ffprobe 数出 8 帧画面（其余是参数集/带参数集的包）。桌面 ffprobe：

| 文件 | profile | pix_fmt | 帧数 | level | 字节 |
|---|---|---|---|---|---|
| `r16-surface-8bit-1080.h265` | Main | yuv420p | 8 | 120（4.0） | 6250 |
| `r16-surface-10bit-buf8-4k.h265` | Main | yuv420p | 8 | 150（5.0） | 18355 |

解回来的亮度落在 125–217（`signalstats` 的 YMIN/YMAX；合成画面是 128 灰 + 235 亮带，RGB→limited YUV 之后就是这一段）。也就是说：**surface 喂八位这条路是通的**，出的是标准八位 HEVC。

## 四、configure 的像素格式被 handle 覆盖

同一批跑里还有一档“configure 报十位、buffer 给八位”（`AV_PIXEL_FORMAT_RGBA1010102=6` + buffer 12）：

- 码流与八位基线 **字节完全相同**：两份 1080p 文件的 MD5 都是 `BB0A7DD5AF733F29F989D3665763E29D`；
- ffprobe 读出来还是 Main / yuv420p，没有 Main10 的影；
- 4K 那档同理：`r16-surface-10bit-buf8-4k.h265` 是 Main / yuv420p / 8 帧。

结论很干脆：**编码器按 buffer 的 handle 取样，configure 的 `pixel_format` 只影响它写进参数集的 profile 与 level**。两边不一致时不会报错，只会安静地按八位编。这解释了 docs/21 里“1080p Main10 + 队列给 RGBA8888 也能出 5 个包”的那一行——那不是十位成功，是十位被忽略。

也提醒一句：这条同样适用于生产路径。以后任何“我们要十位”的说法，都必须落到 `BufferHandle.format` 上，configure 不算数。

## 五、十位同口径：RequestBuffer 里把平台打崩

真要把十位交给 surface，只能让队列分配 34 的 buffer（`set_format(34)` 成功、handle 也确认 34）。这一档在真机上不是失败，是崩溃：

```
==== 360p 十位同口径（RGBA1010102·小尺寸先探） ====
（报告在这里断掉——进程已死）
```

崩溃现场（`r16-cppcrash-360p-10bit.log`，`Reason:Signal:SIGSEGV(SEGV_MAPERR)`）：

```
#00 libsurface.z.so  ProducerSurface::AddCacheLocked(...)+772
#01 libsurface.z.so  ProducerSurface::RequestBufferLocked(...)+556
#02 libsurface.z.so  ProducerSurface::RequestBuffer(...)+120
#03 libsurface.z.so  OH_NativeWindow_NativeWindowRequestBuffer+468
#04 libconcat_harmony.so          ← 我们的 request 线程
```

1080p 那档（`r16-cppcrash-1080p-10bit.log`）栈、偏移、出错地址的形状一模一样，只是进程寿命 59s/61s 不同。两条都死在**我们调 `NativeWindowRequestBuffer` 的请求线程**上，不是编码器推样本、也不是 `Map`：

- 尺寸无关：360p（640×360）已经崩，说明不是 stride/大 buffer 的对齐问题；
- 内存无嫌疑：崩溃时 Rss 160MB，设备可用 4.3GB；
- 可复现：两轮、两个尺寸、同一偏移。

这是平台 `libsurface` 在“视频编码器 producer surface + RGBA1010102 请求”这一组合上的空指针，不是我们能绕的配置错误——我们给出的请求参数只有 format=34、geometry、usage 默认，正是上一节八位那档原样换了个格式码。

**记账**：docs/21 §八.1 的“最小验证”到此有了结论——surface 口存在且八位可用，十位不可用。十位出口在这台机器上只剩软编一条路，见下一节。

## 六、这轮之后的三笔账

1. **十位出口只剩软编**：平台硬编的 buffer 路（docs/20 §三）十位不收，surface 路（本轮）十位崩，两条都断。要做十位导出只能引 10-bit 软编；但这套 FFmpeg 是 LGPL 构建，`config.h` 里 `CONFIG_LIBX265=0`、`CONFIG_LIBX264=0`——补 x265 就是 GPL 许可决策，不是排期问题。
2. **surface 作为八位零拷贝通路仍然值钱**：它能省掉 4K 每帧 12.4MB 的读回（docs/21 §八.2 想砍的那一刀），前提是把 `BufferHandle.format` 当唯一契约、configure 只用来定 profile。这条要真跑起来，得让 wgpu 直接渲染进 native buffer，而不是像现在这样 CPU 填样本。
3. **报告要逐档落盘**：这一轮把 `encoder_surface_10bit` 改成每跑完一档就写一次 `surface-10bit.txt`。若还按“函数返回再写”，崩在第 4 档时前三档的证据会一起消失——本轮的 360p 报告只留下一个标题，就是这么断的。

## 七、代码清单

| 文件 | 改动 |
|---|---|
| `concat-ohcodec/src/encoder.rs` | `surface_probe` 加 `sync_only`/`sink`；`drain_packets_to`：收参数集与每个包，按 Annex B 落成 `.h265`（首包 `0x00000001` 开头） |
| `concat-harmony/src/lib.rs` | 新增 `encoder_surface_10bit(dir)`：五档（八位基线 / 十位错口径 ×1080p、4K / 十位同口径 ×360p、1080p），逐档写盘；29 号探针的调用适配新签名 |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `encoderSurface10Bit(dir)` 声明（napi 把 `10_bit` 归一成 `10Bit`，写成 `10bit` 会 `undefined`） |
| `projects/entry/src/main/ets/pages/Index.ets` | 30 号按钮（五档·末档会崩）、结果文本、`surface-10bit.txt` 落盘 |
| `AppScope/app.json5` | `versionCode 1000020` |

## 八、下一轮清单

1. **十位软编兜底**：x265 10-bit 交叉编译（GPL 决策先拍板），或在许可范围内评估别的 10-bit 软编；目标是“能导出十位”而不是快。
2. **surface + GPU 直渲（八位）**：wgpu 渲染目标接 native buffer，按 handle 布局走；量出省掉读回之后 4K 合成段能落到多少毫秒。
3. **4K 合成段的下一刀**（docs/21 §八.2）：解码后的帧上传与 `map_async` 并进同一条队列。
4. **GPU YUV→RGB**（docs/21 §八.4）：预览侧仍在 CPU swscale。
5. **实拍 4K 素材的 720p/900p 对比**（docs/21 §八.3）：需要真细节素材与人眼判断。
6. **主观听感**（docs/21 §八.5）：机器替不了。

## 九、复现命令

```powershell
# 引擎 + HAP
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

cd ..\..\projects
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'; $env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:PATH='D:\Program Files\DevEco Studio\jbr\bin;'+$env:PATH
node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" --mode module -p product=default assembleHap --no-daemon

$hdc='D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 基准页 → 滚到底 → 30 号（末档会把应用打崩，属预期）
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..5 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 350 400; Start-Sleep -Milliseconds 500 }
.\drive.ps1 click "30 · 十位 surface 出口" 10

# 取证（应用崩了也能取，报告是逐档落盘的）
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/surface-10bit.txt" port\testdata\r16-surface-10bit.txt
& $hdc file recv "$base/surface-8bit-1080.h265" port\testdata\r16-surface-8bit-1080.h265
& $hdc file recv /data/log/faultlog/faultlogger port\testdata\crash

# 校验
ffprobe -hide_banner -show_entries stream=profile,pix_fmt,level,nb_read_frames -count_frames r16-surface-8bit-1080.h265
```
