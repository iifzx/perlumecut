# Phase 3 第三轮：解码策略定案 · 多轨预览 · 渲染去 CPU 缩放

> 2026-11-23 凌晨 · 承接 `docs/08-Phase3-P0回归与合成器.md` §六「下一轮清单」
> 设备：WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 本轮完成 **P0-1（解码默认策略 + HEVC 基准）**、**P0-2（多轨/淡入淡出/变换预览）**，
> 并顺带把渲染管线的每帧 CPU 缩放去掉（P2 提前收益）。
> 一句话结论：**HEVC 的硬解同样输给软解（14.66 vs 4.59 ms/帧，3.2×），
> 8-bit 全解码默认改回软解，渲染总耗时再降 33~35%；
> 三条视频轨、screen 混合、画中画在 Maleoon 上稳定 30fps（2 层时 解 3.2 / 合 1.4 / 屏 1.0 ms）。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|------|------|----------|------|
| 1 | 解码默认策略定案 | ✅ | `hardware_wins` 在 OH 上对 8-bit 一致返回 false；`Preference` 永不选芯片 | §2.1 / §2.2 |
| 2 | HEVC 1080p 硬/软基准 | ✅ | 硬 4399ms（14.66） vs 软 1377ms（4.59），**软快 3.2×** | `[1080p HEVC 硬/软]` |
| 3 | 1080p/4K H.264 硬/软复测 | ✅ | 14.03 vs 4.03 ms/帧（3.5×）；4K 已有 35.17 vs 15.40 | `[1080p 硬解]` |
| 4 | 渲染回归（软解 + 去 CPU 缩放） | ✅ | 1080p 12.4s（41.4 ms/帧，-34.6%）；4K 14.8s（123.2，-32.5%） | `[bench-*-h264]` |
| 5 | 1080p HEVC 渲染 | ✅ | 300 帧 11.8s（39.3 ms/帧）；解 402 / 合 5142 / 编 5892 | `[bench-1080p-hevc]` |
| 6 | 多轨预览命令面 | ✅ | `previewOpenTimeline` + clips JSON；每片段一条轨道 | §4.1 |
| 7 | 3 轨真机播放 | ✅ | 300 帧 10s 30.0fps；5.03s/8.03s 均 **2 层**；解 3.2 / 合 1.4 / 屏 1.0 | `p3r3-final-5s/8s.jpeg` |
| 8 | 多轨 Seek | ✅ | 5s **8.4ms**、8s **11.5ms**（清会话后按层重开） | `preview: seek ...` |

## 二、P0-1：解码默认策略——芯片在 HEVC 上也输

### 2.1 数据：HEVC 8-bit 也不例外

本轮新增按钮 12/13：先用 OH 硬编生成 1080p HEVC 300 帧（`bench-1080p-hevc.mp4`），
再用 `decodeBench` **强制**硬解/软解各跑一遍（`hardware=true` 现在走
`HwPolicy::Device(HwDevice::Ohos)`，不再受默认策略影响，见 §六.1）。

| 源（1080p，300 帧） | 硬解 | 软解 | 倍数 |
|---|---|---|---|
| H.264 | 4208ms（**14.03 ms/帧**） | 1210ms（**4.03**） | 3.5× |
| HEVC 8-bit | 4399ms（**14.66**） | 1377ms（**4.59**） | 3.2× |
| H.264 上一轮复测 | 4961ms（16.54） | 1048ms（3.49） | 4.7× |
| HEVC 上一轮复测 | 5133ms（17.11） | 1216ms（4.05） | 4.2× |

与 docs/08 的怀疑一致但更彻底：**不是"HEVC 能赢"，而是同步封装的固定成本
（每帧 query 2ms ×2、4 个输入 buffer、NV12 3.1MB to_vec、stride 补齐）在
8-bit H.264/HEVC 上都高于 FFmpeg 多线程软解的收益**。软解 4~4.6ms/帧
（≈220~250fps）已经远超 30/60fps 预览与 4K 导出的喂帧需求。

### 2.2 策略落地

`concat-media/src/hardware.rs` 的 `hardware_wins` 在 `HwDevice::Ohos` 分支
直接返回 `false`，注释里钉死本轮两组数与复现条件。效果：

- 预览/导出/缩略图全部走 `HwPolicy::Preference` → 恒选软解；
- `HwPolicy::Device(HwDevice::Ohos)` 仍可强制芯片（基准、像素校验、CPU 饱和场景）；
- `oh_decode::takes` 保留给强制路径的格式校验；
- 10-bit/HDR 仍未接：`takes` 只认 8-bit 4:2:0 NV12/YUV420P，P010 输出路径
  属于"下一轮再说"（§七.4）。

### 2.3 渲染管线：解码不再做 CPU 缩放

`render_clip` 原来用 `DecodeOptions::scaled_to(1920,1080)` 把 360p 源在 CPU 上
拉到输出尺寸，再交给 GPU 合成——等于每帧多做一次 swscale。本轮把解码保持
源尺寸，放大交给合成器（`FramePlan` 的 transform 自动适配），1080p 的
`解` 从 4470ms 掉到 **415ms**。

| 场景 | docs/08 | 本轮（冷机） | 变化 | 解 / 合 / 编（本轮） |
|---|---|---|---|---|
| 1080p·H.264·300帧 | 19.0s（63.4） | **12.4s（41.4）** | **-34.6%** | 415 / 5091 / 6596 ms |
| 4K·H.264·120帧 | 21.9s（182.2） | **14.8s（123.2）** | **-32.5%** | 178 / 6070 / 8173 ms |

同一构建/相邻构建连跑会热节流：1080p 三次为 34.2 / 41.4 / 45.7 ms/帧（10.3~13.7s）、
4K 两次 90.4 / 123.2；**表里取冷机值，变化区间仍成立**。编码段仍是最大单项
（1080p 6.6s、4K 8.2s），与 docs/06 "瓶颈不在编码器"的结论一致；编码耗时
随温度波动 ±20%，不是本轮代码引入。

## 三、导出侧：1080p HEVC 跑通

`bench-1080p-hevc`：300 帧 11.8s（**39.3 ms/帧**），9020KB。解 402ms 说明
源仍是 360p 软解（与 HEVC 编码器无关），编码段 5892ms 比 H.264 的 6.6s 略低。
至此导出侧 H.264/HEVC + 1080p/4K 四格都有本轮构建的数据。

## 四、P0-2：多轨/淡入淡出/变换预览

### 4.1 命令面：`previewOpenTimeline(surfaceId, clipsJson, w, h, hardware, compose)`

JSON（单位毫秒，缺省字段有默认）：

```json
{"fps":30,"clips":[
  {"path":"…/bbb.mp4","startMs":0,"durationMs":10000,"sourceStartMs":0,
   "fadeInMs":300,"fadeOutMs":800},
  {"path":"…/bbb.mp4","startMs":4000,"durationMs":3000,"sourceStartMs":1000,
   "opacity":0.55,"blend":"screen","fadeInMs":1200},
  {"path":"…/bbb.mp4","startMs":7000,"durationMs":3000,"sourceStartMs":3000,
   "scale":0.36,"offsetX":0.28,"offsetY":-0.24,"fadeInMs":300}]}
```

- 每个片段一条视频轨（自下而上叠加）；`plan_frame` 解算
  `opacity` / `video_fade_in/out` / `Transform(scale, offset)` / `Blend`；
- 单片段 `previewOpen` 走同一条路径（`ClipSpec::single`），不再有第二套时间线；
- 源时长做兜底裁剪（`durationMs` 缺省读源尾）；
- 合成器路径解码**不缩放**（源尺寸纹理直接上传，GPU 放大），直传路径仍按表面尺寸解。

### 4.2 多层解码器：按 ClipId 各持一路

`plan.layers` 的每个 `layer.clip` 对应一个 `LayerSession`（自己的 `Decoder`、
源帧率、上次帧号/帧缓存）。规则：

1. 首次出现：开解码器 → 若 `source_time > 0` 先 seek；
2. 下一帧正好是 `+1`：顺序 `next_frame`；相同帧号：复用缓存；
3. 跳变/回退：`SeekableSource::seek` + 更新帧号；
4. `previewSeek`：清空全部会话，暂停时立刻按新位置重开并出图（所以多轨 seek
   只需按层重开，不用逐层丢帧）。

### 4.3 真机：3 轨 30fps，2 层合成

```
preview: timeline 3 clips / 3 tracks · 30.000fps 10000ms, 300 frames expected, decode=preference
paused · gpu · Maleoon 920 Gl · 1920x1080 · 30.2 fps · 151 帧 · 2 层
5.03s / 10.00s · 解 3.2 合 1.4 屏 1.0 ms/帧
preview: seek 5000ms (frame 150) in 8.4ms
paused · gpu · … · 241 帧 · 2 层
8.03s / 10.00s · 解 4.5 合 1.4 屏 1.0 ms/帧
preview: seek 8000ms (frame 240) in 11.5ms
```

- 5.03s：V1（0-10s）+ V2（screen 0.55，1.2s 淡入）→ **2 层**；
- 8.03s：V1 + 右上画中画（scale 0.36，offset 0.28/-0.24）→ **2 层**；
- 10.00s 收尾：底层淡出、PIP 保持，300 帧整。

**演示局限**：样片是同一段 10s 单镜头（bbb 开场推拉），三条片段只是源内
时间错开，交叉溶解的画面内容高度相似，肉眼上"溶解"不明显；证据以
`2 层` 状态、几何画中画、混合亮度为准。下一轮换两段不同素材再拍一版。

### 4.4 UI 入口与坑

Player 页新增 `多轨演示 ↔ 单片段`、`跳8s`；`@State` 修饰 `multiTrack /
useHardware / useCompositor` 后按钮文案与状态联动（此前是普通字段，点了没反应）。
`多轨` 强制 `compose=true`（直传只认单层，代码里会报错而不是静默降级）。

## 五、本轮变更

- `concat-media/src/hardware.rs`：OH 的 `hardware_wins` 恒 `false`（8-bit H.264/HEVC
  均实测输给软解），注释带本轮两组数。
- `concat-harmony/src/lib.rs`：
  - `DecodeTask` / `decode_last_frames`：`hardware=true` 改为
    `HwPolicy::Device(HwDevice::Ohos)`（真强制），`false` 仍 `in_software`；
  - `RenderTask`：解码去掉 `scaled_to`，放大交给合成器。
- `concat-harmony/src/preview.rs`：
  - `ClipSpec` / `TimelineSpec` / `parse_timeline` / `build_timeline`；
  - `previewOpenTimeline` NAPI；`previewOpen` 收敛到同一条 `open_impl`；
  - `LayerSession`（按层解码、缓存、seek）与 `present_one` 多图层改造；
  - `PreviewStatus.layers`（当前帧图层数）；`build_timeline` 源时长裁剪。
- `projects/entry/.../Player.ets`：多轨演示/单片段、跳8s、强制软解/切自动、
  `N 层` 显示；`@State` 修正。
- `projects/entry/.../Index.ets`：v8；按钮 12（1080p HEVC 渲染）、13（HEVC 硬/软）。
- `projects/entry/.../Index.d.ts`：`previewOpenTimeline`、`PreviewStatus.layers`。
- `projects/AppScope/app.json5`：versionCode 1000007。
- 证据：`port/testdata/p3r3-final-boot.jpeg`、`p3r3-final-5s.jpeg`、
  `p3r3-final-8s.jpeg`、`p3r3-multi-end.jpeg`、`p3r3-index-final.jpeg`；原始数值
  `port/testdata/phase3-round3-results.txt`。

## 六、踩坑与经验

1. **`hardware=true` 的语义变了**：上一轮它等于"Preference"，策略改成软解后
   两个基准都会变成软解，数据看起来"硬解不硬"。基准/校验必须走
   `Device(...)` 强制；默认路径用 `Preference`。这是本轮最先修的坑。
2. **缩放位置决定 10% 的总耗时**：解码端 `scaled_to` 是 CPU swscale，合成器
   transform 是 GPU 采样；同一帧数据搬两次不如让 GPU 一次采到目标尺寸。
3. **多轨样片要有内容差异**：同源错位在单镜头上肉眼不可辨；验收要"几何差异
   （PIP）+ 状态层数"，不要只看截图是否"像合成"。
4. **`drive.ps1 click` 自身会等待 busy 文案**，连续点击的墙钟时间不等于时间线
   位置；要定位某一帧就 `暂停 + 跳N s + 截图`，别靠 sleep。
5. **热节流是真实变量**：同轮构建 1080p 34~46 ms/帧，4K 90~123；比较方案时
   同轮相邻跑，跨轮只比趋势。

## 七、下一轮清单

> 第四轮已完成第 1、2 项（effects 管线 + 线性 wipe），见
> `docs/10-Phase3-特效管线与线性擦除.md`；其余项顺延。

1. **[P0] effects 包管线**——本轮只跑了内置 layer/ground/copy 管线，`concat-effects`
   的 132 个包尚未进 `plan.layers[].effects`；先用 `WgpuCompositor::trial` 在
   Maleoon 上编一个 shader 包，再挑 2~3 个（模糊/锐化/色彩）接进预览。
2. **[P0] wipe/蒙版**——`RidingMask` + keyframes 的线性 wipe 接进 clip JSON
   （`mask` 字段），补一个"左右擦除"演示；同时换两段不同素材做可读的溶解。
3. **[P1] 音频播放（OH_Audio）**——Phase 3 主线还差音频；
   `OH_AudioStreamBuilder` 先 PCM 后 AAC，时钟对齐 `concat-host playback` 的
   设备采样计数，预览与导出共用时间线。
4. **[P1] 10-bit/HDR 路径**——决定是否给 `oh_decode` 加 P010 输出；只有 P010 +
   异步模式跑出 < 4ms/帧 才值得把 HDR 交给芯片，否则 HDR 也软解。
5. **[P1] AAC 硬编**——`concat-ohcodec` 加 audio encoder，形状与视频对称。
6. **[P2] 合成器缓存**——`render_texture` 每帧重建 view/bind group/纹理池；
   1080p 2 层 1.4ms 里还有可省，4K 预览需补测。
7. **[P2] 真·工程时间线**——当前 JSON 是演示面；下一步让 `concat-project` 的
   工程文件直接序列化成 clips（含轨道顺序、混合、蒙版、关键帧）。
8. **[P2] 清理**——`Command::Stop` 仍未使用；trace 长度/过滤可配置。

## 八、复现命令（本轮增量）

```powershell
# 引擎 → HAP → 安装（同 docs/08，全清）
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# 真机
Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "12 ·" 5      # 生成 1080p HEVC
.\drive.ps1 click "13 ·" 8      # HEVC 硬/软
.\drive.ps1 click "2 ·" 5       # 1080p 渲染
.\drive.ps1 click "多轨演示" 1
.\drive.ps1 click "暂停" 1
.\drive.ps1 click "跳5s" 1 ; .\drive.ps1 shot p3r3-final-5s
.\drive.ps1 click "跳8s" 1 ; .\drive.ps1 shot p3r3-final-8s
```
