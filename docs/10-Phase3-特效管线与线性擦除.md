# Phase 3 第四轮：效果包管线 · 线性擦除 · 可读溶解

> 2026-11-23 傍晚 · 承接 `docs/09-Phase3-解码策略与多轨预览.md` §七「下一轮清单」
> 设备：WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 本轮完成 **P0-1（effects 包进 `plan.layers[].effects`）**、**P0-2（`mask` 字段 +
> 线性 wipe + 不同素材溶解）**，并把 `trial` 结果直接抬到预览状态面。
> 一句话结论：**4 个效果包 / 4 个效果项在 Maleoon 上全部试编译通过，
> 冷启动最慢的 gaussian-blur 95ms，稳定后整段 300 帧 30.0fps（合 2.3ms/帧）；
> 线性蒙版按片段内关键帧左→右擦除，2 层时合 1.3~1.5ms、30.0~30.2fps；
> 换用测试图做第二素材后，溶解/PIP/擦除都能肉眼验收。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|------|------|----------|------|
| 1 | 效果包进预览时间线 | ✅ | `ClipSpec.effects` → 每帧 `shader_passes_at` → `layer.effects` | §2 |
| 2 | Maleoon 试编译 4 包 | ✅ | vignette 20 / sharpen 30 / mono 20 / blur 52 ms（首次）；缓存后 3~6ms | `p3r4-effects-full.jpeg` |
| 3 | 特效整段播放 | ✅ | 300 帧 10.0s **30.0fps**；解 2.6 / 合 **2.3** / 屏 0.9 ms | `p3r4-effects-full.jpeg` |
| 4 | `mask` 字段 + 关键帧 | ✅ | 线性 `rotation=-90`，`x` -0.5→0.5（片段内 0→25%） | §4 |
| 5 | 线性擦除真机 | ✅ | 4.53s 边缘 **35.3%**、5.23s **82.0%**、8.03s 全开；2 层 30.0fps | `p3r4-wipe-45/52/8s.jpeg` |
| 6 | 不同素材溶解 + PIP | ✅ | 5.03s 2 层 30.1fps 合 1.4ms；8.03s 2 层 30.1fps 合 1.4ms | `p3r4-multi-5s/8s.jpeg` |

## 二、P0-1：effects 包管线

### 2.1 数据流

```
clips JSON "effects":[{id,params,enabled}]
  → serde 成 concat_project::model::AppliedFilter
  → build_timeline 存 HashMap<ClipId, Vec<AppliedFilter>>
  → present_one 每帧按 clip.fraction_at(plan.time) 调
    Catalogue::builtin().shader_passes_at(chain, at, None)
  → plan.layers[].effects = Vec<ShaderPass>
  → WgpuCompositor::render_texture（原有 effect 通道）
```

- 效果目录仍是 `concat-effects` 的 132 个包，按 id 查；未知 id 或驱动拒绝时
  `shader_passes` 返回空/合成器画原片，不阻塞预览。
- `concat-harmony` 新增 `concat-effects`、`concat-project` 两个 path 依赖；
  只取效果目录和工程模型，不拉 FFmpeg 导出链。交叉编译一次通过，
  `.so` 34.3MB（HAP 63.7MB）。
- 参数与导出共用同一套 `AppliedFilter`/`shader_passes_at`，预览里看到的就是
  导出会算的值。

### 2.2 演示时间线

底片：`vignette(strength=65)` + `sharpen(amount=1.6)`；
4s 起右上画中画（`scale=0.42, offset=0.27/-0.23`）：
`mono(contrast=55)` + `gaussian-blur(radius=12)`。

```json
{"fps":30,"clips":[
 {"path":"…/bbb.mp4","startMs":0,"durationMs":10000,
  "effects":[{"id":"concat.vignette","params":{"strength":65}},
             {"id":"concat.sharpen","params":{"amount":1.6}}]},
 {"path":"…/bbb.mp4","startMs":4000,"durationMs":6000,"sourceStartMs":1000,
  "scale":0.42,"offsetX":0.27,"offsetY":-0.23,
  "effects":[{"id":"concat.mono","params":{"contrast":55}},
             {"id":"concat.gaussian-blur","params":{"radius":12}}]}]}
```

画面证据：底片正常彩色，PIP 明显黑白 + 模糊；状态面 `2 层 · 特效 4`。
`vignette`/`sharpen` 在底片上肉眼弱（场景本身边缘多），以 trial 成功 +
`特效 4` 计数为准。`PreviewStatus.effects` 统计的是**效果项数**
（`layer.effects.len()`），不是内部 stage 数；`gaussian-blur` 一项内部展开 3 个
stage，所以这一帧实际是 4 项 / 6 次 stage draw。

### 2.3 试编译：4 包全过，最慢 95ms

`run_preview` 在时间线建好后、第一帧前，对每个包跑一次
`WgpuCompositor::trial(pass, 15s)`（16×16 一帧，真的编 pipeline，不是只解析 WGSL）。
结果写进 `PreviewStatus.trial`，页面橙字显示。

| 包 | 首次构建（首版） | 加 sharpen 后首次 | 进程重启后 |
|---|---:|---:|---:|
| `concat.vignette` | 39 ms | 20 ms | 3 ms |
| `concat.sharpen` | — | 30 ms | 4 ms |
| `concat.mono` | 30 ms | 20 ms | 6 ms |
| `concat.gaussian-blur` | **95 ms** | 52 ms | **5 ms** |

- 全部 `ok`，没有 FAIL、没有触发 15s 超时；`gaussian-blur` 一项内部 3 个
  stage，trial 一次把 3 条 pipeline 都编了。
- 驱动 shader 缓存跨进程保留：同一构建 force-stop 再开，四个包都跌到 3~6ms。
  **首开 52~95ms 才是诚实冷数据**，不能用重启后的 5ms 宣传。
- `trial` 失败的包会进合成器 refused 集，后续帧画原片；超时才会把设备判死。
  这里 15s 是安全阀，不是预期耗时。

### 2.4 整段播放：4 个效果项只多 0.9ms

```
ended · gpu · Maleoon 920 Gl · 1920x1080 · 30.0 fps · 300 帧 · 2 层 · 特效 4
10.00s / 10.00s · 解 2.6 合 2.3 屏 0.9 ms/帧
试编译: concat.vignette ok 20ms · concat.sharpen ok 30ms · concat.mono ok 20ms · concat.gaussian-blur ok 52ms
```

同轮 2 层无特效基线（多轨演示）合 1.4ms；4 个效果项（其中 blur 内部 3 个
stage，实际 6 次 stage draw）加约 **0.9ms/帧**（1.4 → 2.3），仍然 30fps 满帧。
效果不是跑在源尺寸上：`needs_preparing` 为真时先按片段在画布里的 fitted size
做 `make_picture`，再 `run_passes`——底片是 **1920×1080**，PIP 约 **806×454**
（scale 0.42）。这是比"原片 640×360 上做"更贵的路径，仍只多 0.9ms，说明
Maleoon 的 1080p 效果 + 3 stage blur 有足够余量。

## 三、P0-2：`mask` 字段与线性擦除

### 3.1 JSON 形状

`ClipSpec.mask` 只接**一个** `ShapeMask`（演示面），几何字段与 `concat-core`
一一对应；`keys` 是片段内进度 0..1 的数值轨道，支持 `linear/in/out/inout`。

```json
"mask":{"shape":"linear","rotation":-90,"x":-0.5,"y":0,
        "feather":0.02,"mode":"add","opacity":1,
        "keys":{"x":[{"at":0,"value":-0.5},{"at":0.25,"value":0.5}]}}
```

- `rotation=-90` 时线性遮罩保留**边缘左侧**；`x` 从 -0.5（画面左缘）走到 0.5
  （右缘），1.5s 完成左→右揭开。`feather` 按短边比例，0.02 ≈ 1080p 10.8px。
- 单蒙版、`mode=add`、`opacity=1`、`expand=0` 走 `MaskStack::analytic`，直接进
  顶点属性；没有额外 mask pass。多蒙版/减法/半透明仍走原 mask pipeline，未改。
- `RidingMask { base, scale:1.0, tracks }` 由 `ClipSpec.mask.riding()` 构造，
  `plan_frame` 每帧取 `masks_at`，与导出同一套关键帧插值。

### 3.2 真机：边缘位置与公式一致

底片 `wipe-b.mp4`（testsrc2 640×360 10s，1.24MB），上层 `bbb.mp4` 4s 起、
源内 1s 起、6s 时长；关键帧 `x` 0→0.25 线性。理论边缘 =
`0.5 + (-0.5 + 1.0 × min(t_local/6 / 0.25, 1))`：

| 时间线 | 片段内进度 | 公式 x | 理论边缘 | 截图边缘（1920 宽） | 状态 |
|---|---:|---:|---:|---:|---|
| 4.53s | 8.8% | -0.147 | **35.3%** | ~34%（650px） | 2 层 · 蒙版；合 1.3ms |
| 5.23s | 20.5% | +0.320 | **82.0%** | ~82%（1574px） | 2 层 · 蒙版；合 1.3ms |
| 8.03s | 67.2% | +0.500 | **100%** | 全屏 bbb | 2 层 · 蒙版；合 1.5ms |

- 4.53s：左侧 bbb、右侧彩条，边缘竖直；5.23s：只剩右端一条彩条；
  8.03s：上层完全盖住。三次都是 30.0~30.2fps，解 2.5~3.7ms。
- 状态面的 `蒙版` 表示"该片段带 mask 对象"，不是"当前一定遮住了像素"；
  8.03s 全开时仍显示 `蒙版`，这是有意的字段语义。

### 3.3 换素材后的溶解/PIP

多轨演示改成：V1 `bbb` 全程；V2 `wipe-b` 4~7s、`fadeInMs=2000`（普通混合，
5.03s 时约 50/50）；V3 `wipe-b` 7~10s `scale=0.36 / offset=0.28,-0.24`。

```
5.03s · 2 层 · 30.1 fps · 解 2.7 合 1.4 屏 0.9
8.03s · 2 层 · 30.1 fps · 解 3.4 合 1.4 屏 0.9
```

5s 帧能同时看到彩条和树/草纹理（真溶解），8s 帧右上彩条 PIP 与底片内容
完全不同——上一轮"同源错位看不出来"的局限已消掉。

## 四、本轮变更

- `port/engine/crates/concat-harmony/Cargo.toml`：新增 `concat-effects`、
  `concat-project`（只取效果目录/工程模型）。
- `concat-harmony/src/preview.rs`：
  - `ClipSpec` 增 `effects: Vec<AppliedFilter>`、`mask: Option<MaskSpec>`；
  - `MaskSpec`/`parse_mask`/`mask_track`/`ease_of`；`build_timeline` 把 mask
    推进 `clip.masks`、把效果链存 `HashMap<ClipId, Vec<AppliedFilter>>`；
  - `present_one` 按 `clip.fraction_at(plan.time)` 解析 `ShaderPass`；
  - `trial_effects`：每个包 `WgpuCompositor::trial(15s)`，结果进状态；
  - `PreviewStatus.effects/masked/trial`（`layers` 之后新增）。
- `projects/entry/.../Player.ets`：单片段/多轨/特效/擦除四个入口；
  `wipe-b.mp4` 按需准备；`跳4.5s/跳5.2s`；状态面显示 `特效 N · 蒙版` 与试编译行。
- `projects/entry/.../rawfile/wipe-b.mp4`：testsrc2 640×360/30fps/10s，
  1.24MB（ffmpeg libx264，main@3.1，yuv420p）。
- `Index.d.ts`：`PreviewStatus.effects/masked/trial`；`previewOpenTimeline` 注释。
- `AppScope/app.json5` versionCode `1000008`；`Index.ets` 标题 v9。
- 证据：`port/testdata/p3r4-boot.jpeg`、`p3r4-effects-full.jpeg`、
  `p3r4-effects-8s.jpeg`、`p3r4-wipe-45.jpeg`、`p3r4-wipe-52.jpeg`、
  `p3r4-wipe-8s.jpeg`、`p3r4-multi-5s.jpeg`、`p3r4-multi-8s.jpeg`；原始数值
  `port/testdata/phase3-round4-results.txt`。

## 五、踩坑与经验

1. **试编译必须在预览线程/真 surface 上做**：headless EGL 在 OH 上拿不到
   Maleoon 适配器；`trial` 挂在 `Presenter.compositor` 上才有意义。失败要
   区分"编译被拒"（记 refused、画原片）和"超时"（设备判死），前者可降级，
   后者只能整轮重开。
2. **驱动缓存跨进程**：force-stop 再开，四个包从 20~52ms 掉到 3~6ms。
   性能结论必须写清"首开/缓存后"，否则下一轮复现会以为数据造假。
3. **蒙版旋转方向容易反**：`rotation=-90` 保留左侧；要"左→右揭开"是
   `x` 从 -0.5 到 0.5，不是反过来。先拿 4.5s/5.2s 两帧对边缘百分比，
   比肉眼"看起来像擦除"可靠。
4. **`masked` 字段不是"正在遮"**：mask 对象存在即 true，全开后仍 true；
   要做"是否有像素被裁"需要另算覆盖率，别拿它做逻辑门。
5. **效果参数范围要照 manifest**：`gaussian-blur.radius` 1~50、`vignette.strength`
   10~100、`sharpen.amount` 0.2~3；超范围会被 `resolve` 夹住，试编译数据
   就失去意义。
6. **自动化点击的文案冲突**：状态面出现 `特效 4` 后，`drive.ps1 click "特效"`
   可能先命中右侧标签而不是按钮。每个演示前 force-stop/start 回单片段，
   再点入口，最稳。

## 六、下一轮清单

> 第五轮已完成第 1 项（音频播放 + 设备采样时钟），见 `docs/11`；第 2/3 项（10-bit/HDR、AAC 硬编）仍在清单里。

1. **[P1] 音频播放（OH_Audio）**——Phase 3 主线仍缺音频；先 PCM 后 AAC，
   时钟对齐 `concat-host playback` 的设备采样计数，预览/导出共用时间线。
2. **[P1] 10-bit/HDR 路径**——给 `oh_decode` 评估 P010 输出；只有 P010 +
   异步模式跑出 < 4ms/帧 才值得把 HDR 交给芯片，否则 HDR 也软解。
3. **[P1] AAC 硬编**——`concat-ohcodec` 加 audio encoder，形状与视频对称。
4. **[P2] 132 包驱动矩阵**——用本轮 `trial_effects` 扩成全目录 sweep，
   产出"包 id × ok/FAIL × 冷/热耗时"表；驱动拒绝的包在 UI 标灰。
5. **[P2] 多蒙版/蒙版模式**——当前只接一个 `add` 蒙版；把 `subtract/intersect`、
   多 mask 堆叠、`scale/rotation` 轨道补齐，接 `concat-project` 的 mask 模型。
6. **[P2] 合成器缓存 / 真工程时间线 / 清理**——`render_texture` 每帧重建
   view/bind group/纹理池；JSON 演示面改成工程文件序列化；`Command::Stop`
   仍未使用。4K 预览需补测效果帧成本。

## 七、复现命令（本轮增量）

```powershell
# 引擎 → HAP → 安装
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so `
  D:\MyData\Mywork_Files\concutharmony\projects\entry\libs\arm64\libconcat_harmony.so -Force

# 每个演示前先回单片段，避免 "特效" 文案命中状态标签
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc shell "aa force-stop com.concutharmony.editor"
& $hdc shell "aa start -a EntryAbility -b com.concutharmony.editor"

Set-Location D:\MyData\Mywork_Files\concutharmony\port\tools
.\drive.ps1 click "特效" 2 ; .\drive.ps1 click "暂停" 1
.\drive.ps1 click "跳8s" 1 ; .\drive.ps1 shot p3r4-effects-8s

.\drive.ps1 click "擦除" 2 ; .\drive.ps1 click "暂停" 1
.\drive.ps1 click "跳4.5s" 1 ; .\drive.ps1 shot p3r4-wipe-45
.\drive.ps1 click "跳5.2s" 1 ; .\drive.ps1 shot p3r4-wipe-52

.\drive.ps1 click "多轨" 2 ; .\drive.ps1 click "暂停" 1
.\drive.ps1 click "跳5s" 1 ; .\drive.ps1 shot p3r4-multi-5s
```
