# Phase 3 第二轮：P0-1 解码回归 · P0-2 合成器接入 · P1-1 Seek 提速

> 2026-11-23 凌晨 · 承接 `docs/07-Phase3-预览通路.md` §五「下一轮清单」
> 设备：WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 本轮完成 **P0-1（1080p/4K 硬解吞吐 + 色度像素回归）**、
> **P0-2（WgpuCompositor 接回预览）**、**P1-1（Seek 走 OH flush）**。
> 一句话结论：**合成器在预览 GL 设备上 217ms 建成并 30fps 出图；
> 硬解色度修复在 1080p/4K 上逐像素与软解完全一致（均值 0、最大 0）；
> 但 8-bit H.264 上硬解比 FFmpeg 软解慢 2.3~5 倍——解码默认策略需要改。
> **后续：第三轮见 `docs/09-Phase3-解码策略与多轨预览.md`（策略定案 + 多轨预览）。****

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|------|------|----------|------|
| 1 | 1080p 硬解吞吐 + 色度 | ✅ | 300 帧 5387ms（17.96 ms/帧，hw=true） | `[1080p 硬解]` |
| 2 | 4K 硬解吞吐 + 色度 | ✅ | 120 帧 4221ms（35.17 ms/帧，hw=true） | `[4K 硬解]` |
| 3 | 硬解 vs 软解像素校验 1080p | ✅ | 均值 0.00 / 最大 0 / >24 占比 0.00%（PASS） | `[1080p 像素校验]` |
| 4 | 硬解 vs 软解像素校验 4K | ✅ | 均值 0.00 / 最大 0 / >24 占比 0.00%（PASS） | `[4K 像素校验]` |
| 5 | 渲染基准回归（色度修复后） | ✅ | 1080p 300 帧 19.0s（63.4 ms/帧）；4K 120 帧 21.9s（182.2 ms/帧） | `[bench-1080p-h264]` / `[bench-4k-h264]` |
| 6 | GPU 合成器接回预览 | ✅ | 构造 217ms；300 帧 29.9fps；合 2.8ms / 屏 1.8ms | `p3-compose3.jpeg` |
| 7 | Seek 走解码器 flush | ✅ | 5s 跳转 **8.0ms**（旧法约 2.2s）；合成器下 3.7ms | `preview: seek 5000ms ... 8.0ms` |

## 二、P0-1：1080p/4K 硬解与色度回归

### 2.1 解码基准（顺序解码，`decodeBench`）

| 源 | 路径 | 帧数 | 总耗时 | ms/帧 | 等效 fps |
|---|---|---|---|---|---|
| 1080p H.264 | OH 硬解 | 300 | 5387ms | **17.96** | 55.7 |
| 1080p H.264 | FFmpeg 软解 | 300 | 1073ms | **3.58** | 279 |
| 4K H.264 | OH 硬解 | 120 | 4221ms | **35.17** | 28.4 |
| 4K H.264 | FFmpeg 软解 | 120 | 1848ms | **15.40** | 64.9 |
| 360p H.264（docs/06 基线） | 硬解 | 300 | 1736ms | 5.79 | 172 |
| 360p H.264（docs/06 基线） | 软解 | 300 | 181ms | 0.60 | 1666 |

**结论（与 docs/01/06 的预期相反）**：Kirin 9020 的 OH 硬解在本轮**全部输给
FFmpeg 多线程软解**——1080p 慢 5.0×、4K 慢 2.3×、360p 慢 9.6×。硬解没有赢的
场景不是"分辨率不够高"，而是同步模式的固定开销随帧数线性叠加：

- 每次 `query_input/query_output` 带 2ms 超时，300 帧 × 2 次 ≈ 1.2s 的纯等待；
- 芯片只给 4 个输入 buffer（`idx 1-4` 循环），管线深度浅，喂一帧收一帧；
- 每帧 NV12 的 luma/chroma 各做一次 `to_vec()`（1080p 3.1MB、4K 12.5MB），
  再经 BSF 与 swscale 转 RGBA——CPU 拷贝与转换占了剩余大头；
- 4K 上 12.5MB/帧的拷贝 × 120 帧 ≈ 1.5GB，软解只读压缩码流（~200KB/帧）。

这不是"硬解没价值"，而是**当前同步封装方式的成本结构不适合 8-bit H.264**。
真正的硬解收益要到 10-bit/HEVC/HDR 或 CPU 已被合成/编码占满时才显现——本轮
未测 10-bit，列进下一轮。

### 2.2 色度平面：1080p/4K 都报 `slice_h=0`，反推分支正确

```
# 1080p
first out pts=0us flags=0x0 size=3133440B 1920x1080 stride=1920 slice_h=0
# 4K
first out pts=0us flags=0x0 size=12533760B 3840x2160 stride=3840 slice_h=0
```

- 1080p：`3133440 / 1920 = 1632` 行 → 2/3 = **1088** 行（360→384 同款对齐）；
- 4K：`12533760 / 3840 = 3264` 行 → 2/3 = **2176** 行（2160→2176 对齐）。

两档都走 docs/07 §四.5 的 `attr.size` 反推分支，`slice_height` 属性本身
在这颗芯片上等于没有。**1080p/4K 不是"正常分支"，是同一个 bug 的放大版。**

### 2.3 像素校验：逐像素与软解完全一致

新增 NAPI `decodeCompare(input, frames)`：同一文件硬解、软解各顺序解
`frames` 帧，取末帧逐通道比对（RGBA8，均值 / 最大值 / 差值>24 的像素占比）。

| 源 | 帧数 | 硬解耗时 | 软解耗时 | 均值 | 最大 | >24 占比 | 判定 |
|---|---|---|---|---|---|---|---|
| 1080p | 60 | 646ms | 239ms | **0.00** | **0** | **0.00%** | PASS |
| 4K | 30 | 688ms | 517ms | **0.00** | **0** | **0.00%** | PASS |

不是"接近"，是**完全相同**：两条路径最终都落到同一份 NV12→YUV→RGBA 的
swscale 转换，色度平面一旦对齐，像素就逐位相等。这同时证明：

1. docs/07 的 `attr.size` 反推修复在 1080p/4K 上都正确；
2. **导出链路（render_clip）用的就是这份解码器**，Phase 2 的渲染基准
   从此可以认为颜色正确（本轮已复跑，见 2.4）；
3. 硬解的 NV12 与软解的 YUV420P 在这颗芯片上输出一致，没有色彩矩阵/range 偏差。

### 2.4 渲染基准回归（硬解 + GPU 合成 + 硬编）

| 场景 | 总耗时 | ms/帧 | 解码/合成/编码 ms | 输出 | 对比 docs/06 |
|---|---|---|---|---|---|
| 1080p·H.264·300帧 | 19.0s | 63.4 | 4470 / 6298 / 7345 | 14897 KB | 24.2s（80.6）→ **-21%** |
| 4K·H.264·120帧 | 21.9s | 182.2 | 5445 / 8061 / 7635 | 23632 KB | 24.8s（206.6）→ **-12%** |

提速来自色度修复后行拷贝不再跨平面错位（同尺寸 memcpy 更连续）与系统负载差异；
编码段仍是最大单项（1080p 7.3s / 4K 7.6s），与 docs/06 的"瓶颈不在编码器"
结论一致。4K HEVC 未复跑（本轮无代码变更影响编码器）。

## 三、P0-2：WgpuCompositor 接回预览

### 3.1 结果：217ms 建成，30fps 出图

`previewOpen(..., compose=true)` 在**承载 XComponent 表面的同一个 GL 设备**上
构造 `WgpuCompositor::with_device_adaptive`，每帧：

```
解码 Frame(CPU) → FramePlan → compositor.render_texture（GPU 合成，Rgba8Unorm 留在 GPU）
  → 全屏三角形 blit → SurfaceTexture → present()
```

真机（360p 样片升采样到 1920x1080 表面）：

```
ended · gpu · Maleoon 920 Gl · 1920x1080 · 29.9 fps · 300 帧
10.00s / 10.00s · 解 15.9 合 2.8 屏 1.8 ms/帧
```

对照直传路径：`解 14.5 合 1.0~1.3 屏 1.6~1.8`、30.3fps。合成器每帧多约
1.5ms（Rgba16Float 画布 + resolve），换来多轨/淡入淡出/effects 的完整合成能力，
且**没有任何 GPU→CPU 读回**（`render_texture` 的纹理直接在 GPU 上被 blit）。

### 3.2 构造阶段轨迹（首次把"卡死"变成可读数）

给 `concat-render` 加进程级轨迹钩子 `set_gpu_trace`，`drawing_in` 每个阶段
回报耗时。真机输出（`p3-compose3.jpeg` 底部）：

```
gpu: work format Rgba16Float
gpu: compositor build start (work=Rgba16Float)
gpu: pool budget 0ms
gpu: main shader module 1ms
gpu: bind group layouts 1ms
gpu: layer pipelines 34ms
gpu: ground pipelines 89ms
gpu: copy pipelines 159ms
gpu: deep pipelines 217ms
gpu: blank texture and vertex buffer 217ms
gpu: compositor build done 217ms
preview: compositor built in 217ms
```

也就是 docs/07 §四.3 的"巨型 WGSL 卡死"并不成立：主着色器模块 1ms、全部
管线 217ms。Maleoon 920 的 GL 驱动能吃下这套 shader，`WORK` 也支持
（Rgba16Float 可 blend/filter）。

**为什么上一轮会卡住 / 本轮怎么绕开的**：本轮把构造顺序改成
**先建最小上屏管线（PRESENT_WGSL），再建合成器**。上一轮的轨迹停在
`surface 1920x1080 Rgba8Unorm` 之后、没有任何管线就绪行——最可能的解释是
GL 设备在"还没有任何管线/绘制"的空上下文中，第一次做合成器那 20+ 条
pipeline 的批量编译/链接时，驱动内部状态没被初始化，卡在链接阶段；
先建一条最小管线把上下文"预热"后，合成器 217ms 完成。**这是工作假设，
但顺序是可复现的**，代码里按这个顺序固定下来（合成器构造前有一条
`preview: present pipeline ready`）。

诊断钩子保留在 `concat-render::gpu::set_gpu_trace`，预览页把 `gpu:` 行单独
显示——以后任何设备上再出现"不返回"，最后一行就是卡住的阶段。

### 3.3 预览状态面扩展

`PreviewStatus` 新增 `mode`（`direct` / `gpu`），Player 页显示在状态行；
`previewOpen` 新增 `compose: bool`，页面上"切合成器 / 切直传"可现场对照。
合成器构造失败/未启用时自动回落到直传，`mode` 如实反映。

## 四、P1-1：Seek 走 SeekableSource（OH flush）

旧实现：重开解码器 + 顺序丢帧到目标——10s 片跳到 5s 要解 150 帧，
1080p 硬解约 2.2s（14.5ms/帧），长片不可用。

新实现：`reader.seek(rate.time_of_frame(target))`（`SeekableSource`）：
容器 seek 到目标前关键帧 + 解码器 flush，OH 后端把队列/EOS 状态清零，
BSF 重新注入参数集；随后的 `next_frame` 返回目标处或之前最近一帧。

| 场景 | 结果 |
|---|---|
| 直传·暂停中跳 5s | `preview: seek 5000ms (frame 150) in 8.0ms`，位置 5.03s / 151 帧 |
| 合成器·播放中跳 5s | `preview: seek 5000ms (frame 150) in 3.7ms`，mode=gpu 正常续播 |

硬解 + flush 后参数集不丢（BSF 的 extradata 重注入生效），无需重开 OH 会话。

## 五、本轮变更

- `concat-render/src/gpu.rs`：新增 `GpuTrace` / `set_gpu_trace` / `gpu_trace` /
  `traced`；`with_device_adaptive` 与 `drawing_in` 每个构造阶段回报耗时
  （主着色器、四组布局、layer/ground/copy/deep 管线、资源、完成）。
- `concat-harmony/src/preview.rs`：
  - `PreviewConfig.compose`、`PreviewStatus.mode`、`previewOpen(..., compose)`；
  - **先建上屏管线、后建合成器**（固定顺序，见 §3.2）；
  - 合成器路径：`plan_frame` 单片段时间线 + `render_texture` + 全屏 blit；
  - `Command::Seek` 改 `SeekableSource::seek` + 耗时轨迹；
  - 新增单片段 `single_clip_timeline`（与 render_clip 一致）。
- `concat-harmony/src/lib.rs`：新增 `DecodeCompareStats` / `decodeCompare`（硬/软
  各解 N 帧、末帧逐通道比对，60s 超时 + 轨迹回传）。
- `projects/entry/src/main/ets/pages/Index.ets`：v7；新增按钮 8（1080p 像素校验）、
  9（4K 硬解）、10（4K 软解）、11（4K 像素校验）。
- `projects/entry/src/main/ets/pages/Player.ets`：合成器/直传切换、跳 5s、
  `mode` 显示、`gpu:` 轨迹单独透出。
- `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts`：同步新面。
- `projects/AppScope/app.json5`：versionCode 1000005。
- `port/tools/drive.ps1`：PowerShell 版真机 UI 驱动（文本定位 + busy 轮询 +
  截图），替代依赖 `sleep` 的 bench-driver.js。
- 证据：`port/testdata/p3-boot*.jpeg`、`p3-index-final.jpeg`、`p3-compose1/2/3.jpeg`、
  `p3-compose-seek.jpeg`、`live.json`；原始数值汇总见
  `port/testdata/phase3-round2-results.txt`；页面文本与 `previewTrace()`。

## 六、下一轮清单（更新版）

1. **[P0] 解码默认策略**——8-bit H.264 上软解完胜：预览/导出默认 `in_software`，
   硬解仅在 10-bit / HEVC / HDR / CPU 高负载时启用；先补 **HEVC Main10 + HDR**
   的硬/软基准，确认硬解真正赢的场景。
   **→ 第三轮已完成（`docs/09` §二）：HEVC 8-bit 也输给软解 3.2×，
   默认策略改为 OH 上全软解；10-bit/P010 留到下一轮。**
2. **[P0] 多轨/effects 预览**——当前 `plan_frame` 是单片段；下一步把工程时间线
   （多 Clip/轨道/淡入淡出/wipe）接进预览命令面，用合成器出多图层画面；
   同时验证 effects 包管线在 Maleoon GLES 上的编译/运行（本轮只建了内置管线）。
   **→ 第三轮已完成多轨/淡入淡出/变换/混合（`docs/09` §四）；
   effects 包与 wipe 蒙版留到下一轮。**
3. **[P1] 音频播放（OH_Audio）**——Phase 3 主线还差音频；`OH_AudioStreamBuilder`
   先 PCM 后 AAC，时钟对齐 concat-host playback 的设备采样计数。
4. **[P1] AAC 硬编**——`concat-ohcodec` 加 audio encoder（`native_avcodec_audioencoder.h`），
   形状与视频对称，接进导出管线。
5. **[P1] 硬解成本优化**——① 异步回调模式（去掉 2ms 轮询）；
   ② 输入批量预喂（4 buffer 满喂再收）；③ NV12 零拷贝（surface/外部内存）；
   目标：4K 硬解 ≤10ms/帧，才有资格和软解比。
6. **[P2] 合成器性能**——`render_texture` 每帧建 view/bind group；可缓存；
   1080p 合成 2.8ms 里包含上传+resolve，4K 预览需重测。
7. **[P2] 清理**——`Command::Stop` 仍未使用；trace 长度/过滤做成可配置。

## 七、复现命令（本轮增量）

```powershell
# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# HAP（全清；装的时候可以 install -r 保留 files/ 里的基准产物）
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
Remove-Item -Recurse -Force entry\build,.hvigor -ErrorAction SilentlyContinue
$env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:NODE_HOME='D:\Program Files\DevEco Studio\tools\node'
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'
$env:PATH='C:\Windows\System32;D:\Program Files\DevEco Studio\jbr\bin;D:\Program Files\DevEco Studio\tools\node;'+$env:PATH
& 'D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.bat' --mode module `
  -p product=default -p buildMode=debug assembleHap --no-daemon

# 真机驱动（文本定位，不依赖固定坐标）
Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "2 ·" 5        # 1080p 渲染基准
.\drive.ps1 click "6 ·" 5        # 1080p 硬解
.\drive.ps1 click "8 ·" 5        # 1080p 像素校验
.\drive.ps1 click "切合成器" 6    # 预览合成器
.\drive.ps1 click "跳5s" 2        # Seek
.\drive.ps1 shot p3-xxx
```
