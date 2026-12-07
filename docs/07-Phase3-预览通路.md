# Phase 3：预览通路（XComponent + wgpu 上屏）

> 2026-11-23 凌晨 · 承接 `docs/06-Phase2-硬编解码对接.md` §八 Phase 3 主线
> 「桥与预览」。本轮完成预览通路 MVP：ArkUI XComponent 的 surface 接到
> 引擎，真机（WEB-W00 / Kirin 9020 / Maleoon 920 / API 26）实时播放
> 640x360@30 的 bbb 样片，300 帧走完进入 ended；同时修掉了 Phase 2 硬解
> 输出一直存在、但基准测试没暴露的**色度平面偏移 bug**（见 §四.5）。

## 一、这一轮做成了什么

| # | 能力 | 状态 | 证据 |
|---|------|------|------|
| 1 | ArkTS `XComponent(SURFACE)` surfaceId → OHNativeWindow → wgpu GL 表面 | ✅ | `s2/s3` trace：surface created / adapter Maleoon 920 (GL) / surface 1920x1080 Rgba8Unorm |
| 2 | NAPI 预览命令面（open/play/pause/seek/stop/status/trace） | ✅ | `Index.d.ts`、Player.ets 轮询 |
| 3 | 专用预览线程解码 + 上传 + 全屏 blit 上屏 | ✅ | `s15`：playing · 176 帧 · 5.87s · 30.6fps |
| 4 | 硬解（OH_AVCodec）与软解（FFmpeg）可切换对照 | ✅ | `s12`（软解）/ `s14`（硬解），画面均正确 |
| 5 | per-frame 统计实时回填（decode/composite/present） | ✅ | `s15` 播放中即显示 解14.0 合1.2 屏1.7 ms/帧 |
| 6 | 硬解色度平面偏移修复（Phase 2 遗留） | ✅ | `s10`（修复前：顶边绿带+彩虹渗色）→ `s14`（修复后：正常） |
| 7 | GPU 合成器接入（淡入淡出/多轨/effects） | ❌ | GLES 上管线创建卡死，见 §四.3 |
| 8 | 音频播放、AAC 硬编 | ❌ | 下一阶段 |
| 9 | 暂停/停止/Seek 按钮的真机验证 | ⚠️ | 页面有控件，但 `uitest uiInput click` 打不进本应用窗口，见 §四.6 |

**一句话结论**：预览链路已经从 0 到 1 打通，硬解画面正确、节奏稳定在
30fps；剩下的都是「把合成器搬回 GPU」「音频」「seek 效率」这类增量。

## 二、设计

### 2.1 线程模型

NAPI 调用只做两件事：投递命令、读状态快照。解码、合成（本期省略）、
上屏全在一条名为 `concat-preview` 的 `std::thread` 上——EGL 上下文与
Surface 必须同线程（wgpu-hal 的 GLES 实现如此）。

```
ArkTS  ──previewOpen(surfaceId,path,w,h,hardware)──▶  spawn thread
        ──previewPlay/Pause/Seek/Stop────────────▶  Shared.commands (Mutex+Condvar)
        ──previewStatus()─────────────────────────▶  Shared.state 快照
                                                        │
预览线程：OHNativeWindow → wgpu Surface → Decoder → RGBA → queue.write_texture
          → 全屏三角形 blit → SurfaceTexture → present()
```

- `static PREVIEW: Mutex<Option<PreviewHandle>>` 单实例；新 open 先
  `stop_slot(3s)` 停旧线程（芯片会话不能强杀，超时则 detach 并记 trace）。
- `Shared { state: Mutex<State>, cv: Condvar, stop: AtomicBool }`。
- 播放节奏按源帧率排到墙上时钟（`clock + frame_interval × (index-clock_index)`），
  落后不睡、不丢帧。

### 2.2 surface 链路

```
ArkTS XComponentController.getXComponentSurfaceId()      // 十进制字符串
  → OH_NativeWindow_CreateNativeWindowFromSurfaceId()     // dlopen 运行时解析
  → raw-window-handle: RawWindowHandle::OhosNdk + DisplayHandle::ohos()
  → wgpu::Instance(backends=GL).create_surface_unsafe()
  → 与 surface 兼容的 adapter（Maleoon 920，GL）
  → device（Limits::default().or_worse_values_from(adapter.limits())）
  → surface.get_default_config + 非 sRGB 格式（Rgba8Unorm）+ Fifo + latency 2
  → configure
```

`getXComponentSurfaceRect()` 给的是物理像素（本机 960vp → 1920x1080），
所以 surface 配置与解码缩放目标都用 1920x1080。

### 2.3 NAPI 面（`concat-harmony/src/preview.rs`）

| 函数 | 作用 |
|------|------|
| `previewOpen(surfaceId, path, width, height, hardware)` | 绑定表面并起预览线程；`hardware=false` 强制软解 |
| `previewPlay()` / `previewPause()` | 继续 / 暂停（保留当前画面） |
| `previewSeek(positionMs)` | MVP：重开解码器 + 顺序丢帧到目标 |
| `previewStop()` | 置 stop、等线程退出（3s 超时后 detach） |
| `previewStatus()` | 返回 `PreviewStatus` 快照 |
| `previewTrace()` | 返回预览线程最近 120 行轨迹（hilog 被门控时的唯一可见通道） |

`PreviewStatus`：`status / playing / width / height / positionMs / durationMs /
frames / fps / decodeMs / compositeMs / presentMs / adapter / backend / error`。

### 2.4 ArkTS 页面（`pages/Player.ets`）

- 顶部标题 + 「基准页」按钮（`router.pushUrl('pages/Index')`，Phase1/2 基准页保留）。
- `XComponent(id:'preview', type:SURFACE, controller)` 固定 960×540vp；
  `onLoad` 里 `tryOpen(6)` 轮询 surfaceId/rect（300ms × 6）。
- rawfile `bbb.mp4` 首次拷到 `filesDir`，再 `previewOpen`。
- 播放/暂停、停止、「切软解/切硬解」、Slider（End/Click 时 seek）。
- 每 400ms `previewStatus()` 刷新状态行、统计行、surface 尺寸与 trace 末 4 行。
- `EntryAbility.loadContent` 改为 `pages/Player`；`main_pages.json` =
  `["pages/Player","pages/Index"]`。

## 三、真机数据

样片：`port/testdata/bbb-360p-10s.mp4`（640x360、30fps、10s、300 帧）。
表面：1920x1080（960vp，密度 2）。设备：WEB-W00 / Kirin 9020 / Maleoon 920 / API 26。

| 截图 | 场景 | 状态行 | 统计（解/合/屏 ms/帧） | 画面 |
|------|------|--------|------------------------|------|
| `s7` | 修复前·播放中 | playing · 30.2fps · 233 帧 · 7.8s | 0.0 / 0.0 / 0.0（当时只在结束时回填） | ❌ 顶边绿带 + 彩虹渗色 |
| `s8` | 修复前·结束 | ended · 300 帧 · 30.0fps · 10.00s | 14.3 / 1.3 / 1.8 | ❌ 同上 |
| `s10` | 修复前·硬解（加 trace 后） | ended · 300 帧 · 29.9fps | 14.6 / 1.4 / 1.9 | ❌ 同上；trace 首帧 `640x360 stride=640 slice_h=0 size=368640B` |
| `s12` | 软解对照 | ended · 300 帧 · 30.0fps | 12.0 / 1.2 / 1.7 | ✅ 正确 |
| `s14` | **色度修复后·硬解结束** | ended · 300 帧 · 30.1fps · 10.00s | 14.5 / 1.4 / 1.9 | ✅ 正确 |
| `s15` | **色度修复后·硬解播放中** | playing · 176 帧 · 5.87s · 30.6fps | 14.0 / 1.2 / 1.7 | ✅ 正确 |

补充：
- 软解（FFmpeg h264）在本机 640x360 上反而略快（12.0 vs 14.5 ms/帧）——
  与 docs/06 的 360p 结论一致（硬解价值在 1080p/4K）。
- per-frame 统计从 `s15` 起播放中就有数：`present_one` 每次更新 state 时
  写入 `avg(decode_total,presented)` 等三个平均值。

## 四、踩坑记录（按代价从大到小）

### 4.1 NDK 的 `libnative_window.so` 只是链接桩

NDK 里该库所有符号同一地址（0x20e0），设备 `/system/lib64` 与
`/system/lib64/ndk` 都查不到实体；`libnative_window_manager.so` 只有
`OH_NativeWindowManager_*`，**不含** `CreateNativeWindowFromSurfaceId`。
直接 NEEDED 直链有让整个 HAP 加载失败的风险，改为运行时 `dlopen/dlsym`，
候选：`libnative_window.so`、`libnative_window_manager.so`、
`libnative_window_adapter.so`、`libnative_window.z.so`（RTLD_NOW）。
当前构建 NEEDED 已不含 `libnative_window.so`；实际命中哪个候选仍未确认
（trace 首行应有 `preview: native window api from <name>`，截图 trace 区
被后续解码行挤掉）。

### 4.2 wgpu 30 的 API 变化

- `Surface::get_current_texture()` 返回 `CurrentSurfaceTexture` 枚举
  （Success/Suboptimal/Outdated/Timeout/Occluded/Lost/Validation），
  提交换 `queue.present(surface_texture)`。
- `RequestAdapterOptions` 需 `apply_limit_buckets: false`。
- `RenderPassColorAttachment` 有 `depth_slice`；`RenderPassDescriptor` 有
  `multiview_mask`；`PipelineLayoutDescriptor` 有 `immediate_size`；
  `RenderPipelineDescriptor` 有 `multiview_mask`/`cache`。
- 上传用 `TexelCopyTextureInfo` / `TexelCopyBufferLayout`。

### 4.3 `WgpuCompositor::with_device_adaptive` 在 Maleoon GLES 上卡死

为复用现有合成器，在 `concat-render/src/gpu.rs` 加了
`with_device_adaptive(device, queue, adapter)`（内部 `drawing_in(...)`）。
真机上调用后**不再返回**：trace 停在 `surface 1920x1080 Rgba8Unorm`
之后，没有 `compositor ready`，也没有错误。判断是合成器巨型 WGSL 在
Maleoon GLES 驱动上编译/链接卡住（非 wgpu 层死锁）。
**本期绕行**：预览跳过合成器，解码帧 RGBA 直接 `queue.write_texture`
到 `Rgba8Unorm` 纹理，再全屏三角形 blit 上屏。合成器问题原样留给下一轮
（先做「最小 WGSL 管线」逐步加回，定位是哪一段/多少个 binding 触发）。

### 4.4 ANR 自锁（已修复）

节奏等待里原本写成：

```rust
let _guard = shared.cv.wait_timeout_while(shared.state.lock()?, wait, ..)?;
// 之后又 shared.state.lock() 一次
```

`wait_timeout_while` 返回的 guard 已经持锁，std `Mutex` 不可重入，预览
线程自锁；UI 线程 `previewStatus()` 等 state 锁被卡死，系统弹
「label 没有响应」。修复为直接用返回的 `(state, _timeout)`，不再二次
lock。修复后播放流畅、UI 正常。

### 4.5 硬解色度平面偏移（本轮最重要的修复）

**现象**：硬解画面顶部约 70–80 显示像素的纯绿横带，下方整体彩虹渗色、
边缘像被斜切；结构可辨、但颜色不对。软解同一帧完全正常（`s12`）。

**定位**：把 OH 解码器的首帧轨迹透出到页面：

```
first out pts=0us flags=0x0 size=368640B 640x360 stride=640 slice_h=0
```

640x360 的 NV12 紧排大小是 345600B，实际 368640B = 640 × **384** × 1.5：
芯片把 luma 平面按 **384 行**（360 对齐到 384）存放，色度平面从第 384 行
开始。但 `OH_MD_KEY_VIDEO_SLICE_HEIGHT` 报 **0**，旧代码按 `height=360`
取色度 → 提前 24 行（24×3=72 显示像素），正好是顶部绿带；此后色度整体
错位 24 行，形成彩虹渗色。

**修复**（`concat-ohcodec/src/decoder.rs` 的 `DecodedPicture::chroma`）：
`slice_height` 非 0 时照旧用它；为 0 时从 `attr.size` 反推——
`size/stride` 是 Y+UV 的总行数，色度在 2/3 处开始：

```rust
let total_rows = attr.size / stride;
let implied = total_rows * 2 / 3;
if implied >= height + 8 && implied % 8 == 0 { slice = implied; }
```

约束「至少多 8 行 + 8 行对齐」是为了不把普通 buffer 尾部 slack 误判成
填充。修复后 `s14/s15` 硬解画面与软解一致。

> 这也是 docs/06 的遗留 bug：Phase 2 的基准只测了吞吐（帧数/耗时），
> 没看像素，所以 5.79ms/帧的「全通」掩盖了颜色错误。**导出链路同样走
> 这个解码器**，建议下一轮用一帧硬解 vs 软解的像素校验（或肉眼）复跑
> Phase 2 的渲染基准。

### 4.6 `uitest uiInput click` 打不进本应用

`s9`（点「停止」）与 `s11`（点「切软解」）截图都未变化。坐标按截图
1586×1057 → 物理 2880×1920（×1.816）换算，按钮中心计算无误，命令返回
`No Error` 但页面无响应；`uitest dumpLayout` 也看不到本应用窗口（第三方
窗口被 MDM 限制）。因此暂停/停止/Seek **只有代码路径，没有真机点击证据**。
下一轮加「自检模式」：页面启动后按脚本自动 play→pause→seek→stop，
把状态写进 trace，绕开 UI 注入。

## 五、下一轮清单

1. **[P0] 1080p/4K 硬解吞吐 + 色度修复回归**——用 `render_clip` 生成
   1080p 源，`decodeBench(input, frames, true)` 跑真实吞吐；同时确认
   1080p/4K 的 buffer 是否报 `slice_height=1088`（走正常分支）还是同样
   报 0（走 attr.size 反推分支），并抓一帧硬解/软解像素对比。
2. **[P0] GPU 合成器回到预览**——先隔离 `WgpuCompositor` 卡死：最小
   WGSL 管线 → 逐个 bind group/纹理加回；若 Maleoon 驱动就是不认大
   shader，退化为「CPU 合成 + GPU 上屏」的中间态，effects 后续再上。
3. **[P1] Seek 接 OH flush**——现在 seek 是重开解码器 + 顺序丢帧，
   10s 短片尚可，长片会慢；`VideoDecoder::flush()` 已存在，配合
   ReaderPool 帧寻址。
4. **[P1] 音频播放（OH_Audio）**——Phase 3 主线还差音频；先 PCM 播放，
   再接 AAC 解码。
5. **[P1] AAC 硬编（docs/06 §八 P0-2）**——`concat-ohcodec` 加
   `OH_AVCodec` 音频编码绑定，形状与视频对称。
6. **[P2] 零拷贝 / surface 模式**——解码器直接输出到 GPU 纹理
   （OH surface 模式或外部内存），消掉 `write_texture` 的 CPU 拷贝。
7. **[P2] 清理**——`Command::Stop` 变体未使用（stop 走 atomic），
   删掉或接进命令面；trace 里保留 `oh decode:` 首帧行便于现场排查。

## 六、构建与部署（复现用）

```powershell
# 1) 引擎（PATH 需含 cargo 与 dlltool-bin）
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# 2) HAP（必须补 System32/jbr/node，否则 spawn cmd.exe/java ENOENT）
$env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:NODE_HOME='D:\Program Files\DevEco Studio\tools\node'
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'
$env:PATH='C:\Windows\System32;D:\Program Files\DevEco Studio\jbr\bin;D:\Program Files\DevEco Studio\tools\node;'+$env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
& 'D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.bat' --mode module `
  -p product=default -p buildMode=debug assembleHap --no-daemon

# 3) 设备
$hdc='D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc install -r projects\entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell "aa force-stop com.concutharmony.editor"
& $hdc shell "aa start -a EntryAbility -b com.concutharmony.editor"
& $hdc shell "snapshot_display -f /data/local/tmp/x.jpeg"
& $hdc file recv /data/local/tmp/x.jpeg port\testdata\x.jpeg
```

## 七、变更留痕

- 新增：`port/engine/crates/concat-harmony/src/preview.rs`（预览线程、surface、
  上屏管线、命令/状态/trace，约 1000 行）
- 修改：`concat-harmony/src/lib.rs`（`hlog` 改 `pub(crate)`、`mod preview`）、
  `concat-harmony/Cargo.toml`（pollster 0.4、target-ohos 下 raw-window-handle 0.6）
- 修改：`concat-ohcodec/src/decoder.rs`（**色度平面 slice 反推修复**）、
  `concat-media/src/oh_decode.rs`（首帧轨迹补 width/height，便于现场定位）
- 修改：`concat-render/src/gpu.rs`（新增 `WgpuCompositor::with_device_adaptive`，
  本期未采用）
- 新增：`projects/entry/src/main/ets/pages/Player.ets`（预览播放页）
- 修改：`EntryAbility.ets`（入口改 `pages/Player`）、`main_pages.json`、
  `cpp/types/libconcat_harmony/Index.d.ts`（`PreviewStatus` + 7 个 `preview*`）、
  `AppScope/app.json5`（versionCode 1000004）
- 证据：`port/testdata/s1..s15.jpeg`、`ps1/ps2.txt`、`p1/p2/p4/layout0.json`
- 本文档：`docs/07-Phase3-预览通路.md`

## 八、第二轮收官更新（2026-11-23）

§五清单的前三项已完成，详见 `docs/08-Phase3-P0回归与合成器.md`：

- **[P0] §5.1 1080p/4K 硬解 + 色度回归**：1080p 17.96ms/帧、4K 35.17ms/帧（均硬解）；
  两档 `slice_h` 仍报 0，都走 `attr.size` 反推（1088/2176 行）；硬/软像素校验
  **均值 0、最大 0、完全一致**（1080p/4K 均 PASS）。**硬解比 FFmpeg 软解慢
  2.3~5 倍**，解码默认策略待改（docs/08 §二）。
- **[P0] §5.2 合成器回预览**：不再卡死。先建最小上屏管线再建合成器，
  真机 217ms 建成、300 帧 29.9fps、合 2.8ms/帧、零读回（docs/08 §三）。
  上一轮"巨型 WGSL 卡死"的判断被推翻——是构造顺序/空上下文问题（工作假设）。
- **[P1] §5.3 Seek 接 OH flush**：改走 `SeekableSource::seek`，5s 跳转 8.0ms
  （旧法约 2.2s），硬解与合成器路径均验证（docs/08 §四）。

剩余：音频、AAC 硬编、多轨/effects 预览、硬解成本优化（docs/08 §六）。

