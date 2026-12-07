# Phase 2 留痕：OH_AVCodec 硬编硬解对接（任务 06）

> **任务日期**：2026-11-22
> **目标**：按 docs/01 的编解码映射完成 Phase 2——OH_AVCodec 硬编（H.264/HEVC）FrameSink、
>   OH_AVCodec 硬解接入 decode.rs 开启路径、真机能力枚举与 1080p/4K 分段基准
> **设备**：MatePad Pro 13.2（WEB-W00 / HarmonyOS 7.0.0.111 / Kirin 9020 / API 26）

---

## 一、新增 crate：concat-ohcodec（手写 FFI，不用 bindgen）

`port/engine/crates/concat-ohcodec`——工作区唯一的 OH_AVCodec 知识面：

- **同步缓冲模式**（API 20+）：`QueryInputBuffer → GetInputBuffer → 填充 → PushInputBuffer`，
  输出对称。选同步不选回调的理由：导出/解码管线是同步调用方，回调模式会把管线
  变成跨线程状态机。每条 query 带短超时（2ms），卡死的芯片表现为 `TryAgain`
  返回值而非挂死——沿用上游 MediaCodec 的看门狗哲学。
- **关键坑：同步模式必须显式开启**。configure 阶段设
  `OH_MD_KEY_ENABLE_SYNC_MODE = 1`（键值用 NDK 链接符号而非硬编码字符串——
  猜错键名会让 codec 留在回调模式，所有 query 返回 `AV_ERR_OPERATE_NOT_PERMIT(2)`，
  且无从分辨）。这是本次真机第一坑（见 §四.1）。
- 链接 `native_media_core / native_media_codecbase / native_media_venc / native_media_vdec`，
  设备端从 /system/lib64 取，HAP 无需携带。
- 安全包装：`VideoEncoder`（configure/start/query_input/push_input/query_output/
  output_description/notify_end）、`VideoDecoder`（对称 + flush + 输出 stride 描述）。
  OutputBuffer/DecodedPicture 的 Drop 归还 buffer（借用规则防止双重归还）。
- 能力探测：`hardware_support(mime, w, h)`（OH_AVCapability_IsHardware +
  IsVideoSizeSupported），纯查询不开实例。

## 二、编码侧：encode/oh.rs（android_aac.rs 模式的视频版）

- `Encoder`（concat-media）持 `enum VideoBackend { Ffmpeg(..), Oh(oh::Encoder) }`；
  `Encoder::open` 在 ohos 上对 H264/HEVC（8bit、非 HDR、hardware、非 software_only）
  **先开 OH 编码器，失败才落 FFmpeg 候选**（ohos 上即 mpeg4 软编）。
  `VideoCodec::WORKING` 在 ohos = H264（与上游 Android 同构）。
- 码率驱动：CRF→`implied_kbps()` 换算成 bps（硬件编码器只认码率，与上游对
  MediaCodec 家族的处理一致）；CBR/Average 直传 target。
- **Profile 定策：H.264 Baseline / HEVC Main**。OH_AVBuffer 只带 pts 不带 dts，
  Baseline 从构造上排除 B 帧——movenc 需要 dts 单调，重排序流无法封装。
  （真机基准验证：HEVC Main 输出在设备默认低延迟配置下无 B 帧，见 §五。）
- **与 MP4 muxer 的契约**（照抄 FFmpeg mediacodec 编码器，libavformat/movenc.c:6840
  验证过）：包是 Annex B，参数集（SPS/PPS）随首包走——movenc 对无 extradata 的
  H.264/HEVC 轨「复制首包作 extradata → moov 时构建 avcC → 逐包 Annex B→AVCC」。
  参数集从 `AV_ERR_STREAM_CHANGED → GetOutputDescription → codec_config` 或
  `AVCODEC_BUFFER_FLAGS_CODEC_DATA` 缓冲收取，`take_packets` 把它垫在首包前。
- **MUX 契约的第二半：严格单调 pts**。EOS 冲刷伪包可能复用最后帧的 pts——
  `take_packets` 丢弃不前进的包（movenc 对非单调 dts 报 EINVAL，这是真机第二坑）。
- NV12 输入：wgpu 合成输出 RGBA → swscale 转 NV12（BT.709 系数，按 ColorRange）
  → 行拷成紧排 NV12 → OH input buffer。零拷贝路径（GPU 直出 NV12 纹理）留待
  Phase 3 XComponent 工作。
- 分段计时在 concat-harmony 渲染任务里做（decode/composite/encode 三段累计）。

## 三、解码侧：oh_decode.rs（feed::Codec 的 OH 后端）

- `feed.rs::Codec` trait（send/receive 契约，MediaCodec 时代的抽象）天然是接入点：
  `enum Backend { Ffmpeg(decoder::Video), Oh(oh_decode::Decoder) }` 实现 Codec，
  decode.rs 的 Decoder.decoder 字段换成 Backend，`next_frame` 无感知。
- **两个格式世界**：MP4 包是 AVCC 长度前缀，OH 解码器只吃 Annex B——
  FFmpeg 码流过滤器 `h264_mp4toannexb` / `hevc_mp4toannexb`（LGPL，已链接）转换，
  并把容器 extradata 的参数集重新注入——这正是 flush 后芯片丢参数集问题的
  标准解（与 MediaCodec 包装器同构）。
- **码流过滤器初始化的坑（真机第三坑）**：`av_bsf_init` 校验 `par_in->codec_id`
  必须在过滤器的 codec_ids 里——裸上下文（codec_id=NONE）直接 EINVAL。
  `Bsf::open` 必须先设 `par_in->codec_id`（H264/HEVC）。修复前所有 OH 解码
  请求都静默回落软解（表现为能力枚举 annexb=false、解码基准 hw=false）。
- 背压：转换后包队列 >8 时 send 返回 EAGAIN（feed 契约的标准拒绝），
  receive 每轮先 push_waiting 再查询——芯片两侧每轮都推进。
- 输出：NV12（芯片 stride，从 StreamChanged 读 VIDEO_STRIDE/VIDEO_SLICE_HEIGHT）
  行拷进 ffmpeg Video；pts 用 µs 桥接（流 time_base ↔ µs 往返，误差 <半 tick）。
- **会话预算与豁免**（照抄 MediaCodec 模式）：`HwDevice::Ohos` 变体、
  `OHOS_READERS=3` 座位、keyframes_only 读者豁免（胶片条缩略图场景芯片最差）。
  看门狗简化为能力探测（芯片拒绝=错误而非挂死，与 MediaCodec 包装器不同）。
- 软解兜底链完整保留：OH 打开失败/座位满/中途失败 → resume_in_software。

## 四、真机调试踩坑（HarmonyOS NEXT 特供，继 docs/05）

1. **同步模式键**：不设 `OH_MD_KEY_ENABLE_SYNC_MODE=1`，Query/Push 一律
   `AV_ERR_OPERATE_NOT_PERMIT(2)`。键名用链接符号（`extern static OH_MD_KEY_
   ENABLE_SYNC_MODE`）而非硬编码——NDK stub 无字符串，硬编码猜错无提示。
2. **EOS 尾包非单调 pts**：finish 阶段 `write packet failed: Invalid argument`。
   movenc 要求 dts 严格递增；冲刷伪包复用末帧 pts。守卫：take_packets 丢弃
   不前进的包。
3. **av_bsf_init 的 codec_id 校验**：裸 AVBSFContext 过不了 init（EINVAL），
   必须设 par_in->codec_id。症状是「OH 解码永远静默回落软解」。
4. **hvigor CMake file(COPY) 是 configure 期动作**：增量构建不重跑 configure，
   陈旧 .so 副本一直被打进 HAP 的 libs/arm64-v8a（加载器优先取它）——
   表现「ArkTS 改了、原生库永远是旧的」，连 uninstall+install+versionCode
   bump 都无效（bootloader 级迷惑）。解法：`add_custom_target +
   copy_if_different + DEPENDS 源文件`，并删 intermediates 下 cmake/libs/
   stripped_native_libs 三处缓存。**规则：改 .so 后部署，必须核对 HAP 内
   两个 ABI 目录的 .so 一致**（unzip 检查字符串标记）。
5. **hvigor 增量构建整体不可信**：ArkTS 的 modules.abc 也会陈旧（源码改了
   还打旧字节码）。**部署铁律：`rm -rf entry/build .hvigor` 全清后再
   assembleHap**，配合 bm clean -d → uninstall → install → aa start。
6. **Scroll() 吞点击**：uitest 点击落在 Scroll 容器上被手势仲裁拒绝
   （hilog InputKeyFlow: "Click gesture judge reject"）。测试页不要包 Scroll；
   结果文本压单行防按钮被挤出屏幕。
7. **hilog 被设备策略门控（Phase 1 遗留确认）**：OH_LOG_Print 与 log crate
   的输出在 `hdc shell hilog` 全部不可见（`-Q pidoff/domainoff` 无效，
   /data/log 权限拒绝，疑 MDM 管控）。解法见 §七 的轨迹汇模式。
8. **调试基建**：port/tools/bench-driver.js——按文本定位按钮（结果文本改变
   布局，固定坐标会漂移）、轮询 busy 状态、回收结果文本。uitest dumpLayout
   的 text/bounds 全自动驱动真机测试。

## 四.5、迭代轮次总览（按时间：每次尝试 → 症状 → 定位 → 结果）

> 真机证据链在 `port/testdata/`（l*-p2.json 布局、s*.jpeg 截屏、hilog-run.txt）。
> 每轮 = 一次「改码 → 全清重打 HAP → 部署 → uitest 驱动 → 读结果」闭环。

### 编码侧（oh_avc 首次点亮之路）

| 轮 | 尝试/动作 | 症状（真机证据） | 定位 | 解决 | 结果 |
|---|---|---|---|---|---|
| E1 | 硬编直连首次跑 1080p·H.264 | `input: OH_AVCodec operation not permitted (2)` | 查 NDK 头：sync 模式必须 configure 期显式开 `OH_MD_KEY_ENABLE_SYNC_MODE=1`（API 20+） | 硬编码键名设 1 | 错误依旧 |
| E2 | 仍设 sync 键（硬编码键名） | 错误文案一字不变（旧二进制特征） | unzip 核对 HAP 内 .so 字符串：HAP 是新的、设备跑旧的 → 部署链有诈 | 见 D1-D4 部署轮 | 错误文案变了但仍是 NOT_PERMIT |
| E3 | sync 键改**链接符号**（`extern static`）+ 拆分 query/push 错误前缀 | `query input: ... (2)` | sync 键此前未生效（键名/部署双重问题） | 符号链接保键名正确 | 300 帧全部编完 |
| E4 | finish 阶段收尾 | `finish: write packet failed: Invalid argument` | 读 movenc.c:6779——dts 非单调被拒；OH buffer 只带 pts，EOS 冲刷伪包复用末帧 pts | take_packets 单调守卫（丢弃不前进的包） | **首条硬编导出成功**（encoder=oh_avc hw=true） |
| E5 | 1080p/4K/HEVC 全矩阵 | — | — | — | 全通，HEVC 比 H.264 小 39% |

### 部署链（「改了码真机没变」的连环案）

| 轮 | 尝试/动作 | 症状 | 定位 | 解决 | 结果 |
|---|---|---|---|---|---|
| D1 | `install -r` 重装 | 真机行为不变 | 疑旧进程续用旧 lib | force-stop → aa start | 无效 |
| D2 | uninstall + install 全新装 | 真机行为不变 | — | — | 无效 |
| D3 | versionCode 1000000→1000002 | 真机行为不变（bm dump 确认新版本已装） | 排除版本/安装因素 | — | 无效 |
| D4 | 给错误文案加 `[v3]` 探针 + 页面标题加 v3 | 标题变了（ArkTS 新）、错误文案无 [v3]（原生旧） | **HAP 里有两份 .so**：libs/arm64（新）与 libs/arm64-v8a（旧，CMake 产物）——加载器优先取 arm64-v8a | 读 CMakeLists：`file(COPY)` 是 configure 期动作，增量构建不重跑 | 定位成功 |
| D5 | CMake 改 `add_custom_target + copy_if_different + DEPENDS 源文件`；删 intermediates 三处缓存 | — | — | 重建后两个 ABI 目录 .so 一致（unzip 验证） | **原生库更新生效** |
| D6 | 后续每次部署 | ArkTS 也会陈旧（modules.abc 时间戳停在旧构建） | hvigor 增量检测整体不可信 | **铁律：`rm -rf entry/build .hvigor` 全清重打** + bm clean -d → uninstall → install | 稳定 |

### ArkTS 测试面

| 轮 | 尝试/动作 | 症状 | 定位 | 解决 | 结果 |
|---|---|---|---|---|---|
| A1 | 新基准页跑渲染按钮 | 点击无效、无 busy 态 | hilog InputKeyFlow：`Click gesture judge reject`——外层 Scroll 吞点击 | 去掉 Scroll（平板一屏放得下） | 点击生效 |
| A2 | 结果文本多行 | 按钮 6/7 被挤出屏幕，uitest 定位不到 | 无滚动容器，超屏即裁剪 | 结果压单行 + 字号/间距收紧 | 按钮全可见 |
| A3 | 源码改动后构建 | 编译报错对不上当前源码（elapsed_ms、重复声明 stats 是旧病灶） | modules.abc 时间戳陈旧——hvigor 增量复用旧字节码 | 同 D6 全清铁律 | 干净 |

### 解码侧（oh_avc 首帧都出不来 → 三连坑）

| 轮 | 尝试/动作 | 症状（真机证据） | 定位 | 解决 | 结果 |
|---|---|---|---|---|---|
| V1 | 解码基准首跑（对硬编产物） | `hw=false`，静默回落软解（decoder=h264） | 硬编产物流是 NV12，`takes()` 只认 YUV420P | takes() 放行 NV12 | 仍回落 |
| V2 | 能力枚举加 annexb 探针 | `annexb=false`（BSF 明明在 .a 里） | 读 av_bsf_init 源码：校验 `par_in->codec_id`，裸上下文 EINVAL | Bsf::open 设 codec_id | annexb=true，**但仍无输出** |
| V3 | 分析 mp4toannexb init | 容器 avcC 未喂给过滤器（读不到 NALU 长度宽度、注入不了参数集） | Bsf::open 加 extradata 参数 | av_mallocz+padding 拷入 par_in | 1 帧诊断跑：`hw=true` **首帧出**（125ms 含预热） |
| V4 | 300 帧全量跑 | 卡死（25s 无返回） | hilog 被门控，无日志可看 | 诊断基建：工作线程 + `recv_timeout(25s)` + 共享轨迹汇（线程持 OH 会话杀不掉，超时后从汇里拿轨迹） | 拿到卡死前轨迹 |
| V5 | 轨迹逐条 note（每次 push 一条） | push #1..#300 全 ok（芯片只有 4 个输入缓冲 idx 1-4 循环），但无 EOS sent、只出 1 张图 | 尾部 11082 行 `end: bsf drain from queue=0` 重复 | end-drain 里 `bsf.next()` 的 AVERROR_EOF 被 `?` 传播 → `eos_seen` 设不上 → feed 的「End 听两遍当成功」让 send(End) 无限重发 | EOF 改为 drain 正常终止 |
| V6 | 修复后全量跑 | — | — | — | **300 帧 1736ms（5.79 ms/帧 ≈172fps）hw=true 全通** |
| V7 | 软解对照 | 300 帧 181ms（0.60 ms/帧） | 360p 8-bit H.264 软解快一个量级 | — | 与上游 hardware_wins 结论一致（硬解价值在 1080p/4K） |

### 基准方法学

| 轮 | 尝试/动作 | 症状 | 定位 | 解决 |
|---|---|---|---|---|
| M1 | 渲染基准用 ReaderPool（逐帧 seek） | OH 解码下 >5 分钟（管线重启地狱） | 每帧 seek→flush→重灌，芯片最差工况 | 基准切片改**顺序解码**（导出真实形态，ahead.rs 同款） |
| M2 | 固定坐标点击 | 点不到按钮（结果文本改变布局） | 坐标漂移 | bench-driver.js 按文本定位 + busy 轮询 |
| M3 | hilog 采集（`hilog > file`、`-x`、`-D 0xC0C0`、`-Q pidoff/domainoff`） | 全部 0 行——OH_LOG_Print 与 log crate 输出均被门控 | 设备策略（疑 MDM；/data/log 权限拒绝） | 轨迹汇模式（§七）为常驻诊断通道 |

## 五、真机能力枚举（Kirin 9020，codecCapability(3840,2160)）

| 项 | 结果 |
|---|---|
| 4K 硬编 | H.264 ✓ HEVC ✓（OMX.hisi.video.encoder.avc，**16 实例**） |
| 4K 硬解 | H.264 ✓ HEVC ✓ |
| mp4toannexb 过滤器 | ✓（codec_id 修复后） |

## 六、性能基线（v3 构建，release，BFS 修复前软解 / 修复后混合）

### 硬编导出（解码 → GPU 合成 → OH 硬编 → MP4 封装，源 bbb-360p 升采样）

| 场景 | 总耗时 | ms/帧 | 分段（解码/合成/编码 ms） | 输出 |
|---|---|---|---|---|
| 1080p·H.264·300帧 | 24.2s | 80.6 | 5938 / 7509 / 9653 | 14897 KB |
| 4K·H.264·120帧 | 24.8s | 206.6 | 6101 / 8612 / 9389 | 23632 KB |
| 4K·HEVC·120帧 | 25.7s | 214.1 | 6411 / 8954 / 9625 | **14451 KB** |
| 1080p·MPEG-4·300帧（软编对照） | 27.5s | 91.7 | 6115 / 6880 / **13937** | 10785 KB |

**解读**：
- **同尺寸同帧数下 OH 硬编比 FFmpeg 软编（MPEG-4）快 1.4×**（9.7s vs 13.9s @1080p300帧），
  且 H.264 兼容性/生态远好于 MPEG-4；HEVC 4K 比 H.264 4K 小 39%（14451 vs 23632 KB），
  验证 Main profile 码率特性符合预期。
- **当前瓶颈不在编码器**：三段中解码+合成占 60%+。80.6ms/帧的构成是
  逐帧 seek 解码（ReaderPool 帧寻址模式）+ 360p→1080p/4K 升采样 + RGBA→NV12
  两次拷贝 + 同步模式 2ms 轮询步进。这些都是 Phase 3 优化面：
  ① GPU 直出 NV12（消 RGBA→NV12 拷贝）；② 解码预取（concat-export 的
  ahead.rs 本来就有，基准切片没用上）；③ 轮询步进调优。
- 专利规避达成：H.264/HEVC 编码全部走系统芯片（OMX.hisi），FFmpeg 静态库
  仍不含任何视频编码器（软编对照用的是 MPEG-4，LGPL 无专利暴露面）。

### 解码基准（360p bbb.mp4 源，300 帧，BSF 修复后）

| 路径 | 结果 |
|---|---|
| **OH 硬解** | **300 帧 1736ms（5.79 ms/帧 ≈ 172fps），hw=true** |
| FFmpeg 软解对照 | 300 帧 181ms（0.60 ms/帧 ≈ 1666fps），hw=false |
| 渲染管线 1080p（硬编+顺序解码） | 总 20.6s / 68.8 ms帧（解 4608 · 合 6731 · 编 7972 ms） |

**解读**：360p 8-bit H.264 上 FFmpeg 多线程软解比芯片快一个量级——与上游
`hardware_wins` 的「8-bit H.264 软解更快」结论一致，硬解的价值在 1080p/4K
（CPU 软解 4K 单帧 100-270ms，芯片毫秒级）。渲染管线 1080p 的解码段含
360p→1080p 图内缩放（15.4ms/帧）。

## 七、真机解码对接：三连坑的完整破案记录（诊断基建的胜利）

OH 解码器首帧都出不来，最终定位为**三个叠加的 bug**，全部由
「工作线程 + 25s 超时 + 共享轨迹汇」的诊断基建破案（hilog 被设备策略门控，
ArkTS 错误文本是唯一可见通道，超时强制把轨迹带回宿主）：

1. **av_bsf_init 的 codec_id 校验**：裸 AVBSFContext（codec_id=NONE）过不了
   init → EINVAL → OH 解码永远静默回落软解。修复：par_in->codec_id 设流 id。
2. **BSF 缺容器 extradata**：mp4toannexb 要从 avcC 读 NALU 长度前缀宽度并把
   SPS/PPS 注回流里——不喂 extradata，芯片收到的是它永远解不开的流。
   修复：Bsf::open 收流的 extradata，av_mallocz+padding 拷入 par_in。
3. **`bsf.next()` 的 EOF 误传**：end-drain 循环里 `?` 把 AVERROR_EOF 当错误
   传播——eos_seen 永远设不上，feed 的「End 听两遍当成功」规则让 send(End)
   无限重发（真机轨迹 11082 行 "end: bsf drain from queue=0"）。
   修复：end-drain 循环把 EOF 当正常终止 break。

诊断轨迹里还能看到：芯片只有 **4 个输入缓冲**（idx 1-4 循环），input pts
按 B 帧解码序非单调（芯片正常接受），首个输出 9 轮到达（125ms 含管线预热）。
300 帧硬解的完整轨迹（300 条 push 记录全 ok）证明输入通路全通。

**可复用的诊断基建**（留在代码里）：
- `oh_decode::Decoder::share_trace(Arc<Mutex<Vec<String>>>)` —— 轨迹实时同步汇；
- concat-harmony 的 decodeBench 用工作线程 + `recv_timeout(25s)` 跑解码，
  超时后从汇里拿轨迹（线程持 OH 会话不能强杀，泄漏一个线程是可接受代价）；
- receive() 的 500 轮上限 + drain_rounds 上限，保证任何卡死都以错误/流结束
  收场，轨迹必然可见。

## 八、接下来该怎么做（Phase 3 行动清单，按优先级）

> Phase 2 收官状态：硬编硬解真机全通、专利规避达成（H.264/HEVC 全走系统芯片）。
> Phase 3 主线是「桥与预览」（docs/01 阶段计划）：NAPI 引擎面 + XComponent wgpu
> 渲染 + OH_Audio 播放 + ArkUI 骨架。下面按依赖顺序排列，前两项是 P0。

1. **[P0] OH 解码吞吐**——360p 上 5.79ms/帧 vs 软解 0.60ms/帧，同步模式 2ms
   轮询步进是主因（300 帧 ≈ 600+ 次 2ms 等待）。顺序：① 先在 **1080p/4K 源**
   上测（用硬编产出测试源，`decodeBench` 直接可用）——芯片的真实价值在 CPU
   软解 4K 单帧 100-270ms 的场景；② 若 4K 上轮询开销仍占比过高，改**异步回调
   模式**（`OH_MD_KEY_ENABLE_SYNC_MODE=0` + OH_AVCodecCallback，encode/oh.rs
   的队列模式可复用）；③ surface 模式直通 GPU 与 Phase 3 XComponent 合并做。
2. **[P0] AAC 走 OH_AVCodec 音频编码器**——照抄 audio/android_aac.rs 的模式
   （NDK 编码 → AVPacket → FFmpeg mux），`concat-ohcodec` 加 audio encoder
   绑定（native_avcodec_audioencoder.h，API 形状与视频对称）。Phase 3 预览
   带音频时一并进管线。
3. **[P1] GPU 直出 NV12**——消掉渲染管线里 RGBA→NV12 的 CPU 拷贝（wgpu 渲染
   到 NV12 平面纹理 + readback 或直接喂 OH 外部内存）。编码分段 7972ms 里
   相当部分是拷贝+轮询。
4. **[P1] 解码预取**——concat-export 的 ahead.rs 接入基准管线，消除解码段
   的串行等待；ReaderPool 场景的逐帧 seek 问题（§七 M1）同步解决。
5. **[P2] HEVC Main B 帧验证**——更多分辨率/帧率组合下确认芯片默认不出
   B 帧（B 帧会破坏「pts 即 dts」封装假设）；若出现，HEVC 编码加重排序或
   强制低延迟模式键。
6. **[P2] hilog 门控根因**——`-Q pidoff/domainoff` 无效、/data/log 权限拒绝，
   疑 MDM 管控；轨迹汇模式已可替代，仅在需要芯片侧系统日志（avcodec 服务端
   错误）时才值得深挖。
7. **[P2] UI 显示清理**——docs/05 收官清单里挂账的 keys= 探针行还原正式格式
   （Phase 3 重写 UI 时顺带）。

## 九、变更留痕

- 新增：`port/engine/crates/concat-ohcodec/`（FFI + 安全包装，手写绑定）
- 新增：`concat-media/src/encode/oh.rs`（OH 硬编后端）、`concat-media/src/oh_decode.rs`
  （OH 解码后端 + BSF 桥）
- 修改：`concat-media/src/encode.rs`（VideoBackend 枚举、open 分支、分段写入路径）、
  `decode.rs`（Backend 枚举 + Ohos 开启臂）、`hardware.rs`（HwDevice::Ohos + 座位）、
  `feed.rs`（send 提为 pub(crate)）、`lib.rs`（模块导出）
- 修改：`concat-harmony/src/lib.rs`（渲染任务分段计时 + codec/scale 参数 +
  codecCapability/decodeBench NAPI + hilog logger 桥）
- 新增：`port/tools/bench-driver.js`（真机测试驱动）、port/testdata/ 真机证据链
  （l*-p2.json 布局、s*.jpeg 截屏、hilog-run.txt）
- 修改：`projects/entry/`（CMakeLists 构建期拷贝修复、Index.ets 基准页 v3、
  Index.d.ts、AppScope versionCode 1000002）
- 本文档：docs/06-Phase2-硬编解码对接.md
- **补记（2026-11-23）**：OH 硬解输出的色度平面偏移 bug（Maleoon 920 报
  `slice_h=0`，实际 640x360 的 buffer 按 384 行存），Phase 3 预览时暴露并
  修复，见 `docs/07-Phase3-预览通路.md` §四.5。本文的吞吐基准只测了帧数/
  耗时，建议补一次硬解 vs 软解的像素校验后复跑 §六 渲染基准。
- **补记二（2026-11-23，详见 docs/08）**：像素校验已补——1080p/4K 硬解与软解
  **逐像素完全一致（均值 0、最大 0）**；色度反推分支在 1080p（1088 行）与
  4K（2176 行）都验证通过。复跑渲染基准：1080p 300 帧 19.0s（63.4ms/帧）、
  4K 120 帧 21.9s（182.2ms/帧），较本文分别快 21% / 12%。另：8-bit H.264 上
  硬解吞吐全面落后 FFmpeg 软解（1080p 17.96 vs 3.58ms/帧、4K 35.17 vs
  15.40ms/帧）——§八 P0-1 的"硬解价值在 1080p/4K"假设需按实测修正。

