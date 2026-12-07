# Phase 5 · M5 · 增强（Enhance）落地：模型进包、预览可跑，但 63.4 s/帧

> 2026-12-04 21:50–22:05 · 包 `com.concutharmony.editor`（versionCode 1000110，无 Wi-Fi）
> 结论：`realesr-general-x4v3.onnx`（4,866,417 B，sha `1940a93…f112`）随 HAP 的 rawfile
> 种进 `cutout-models` 后，检查器 **Video → Enhance → Preview this frame** 一次点通：
> 出 Before/After 对照条、`After · 75% strength`、`Estimated time 3 h 10 min / 180 frames /
> 63.4 s per frame / 2560×1440`。**功能成立，性能不可用**——这是 M5 最后一项检查器缺口，
> 也是 M8 的第一个性能靶子。

## 一、模型怎么进的设备

`cutout-models` 是 app uid 的 660 目录，`hdc file send` 一律 permission denied；
沿用 r132 的思路，把模型放进 HAP 的 `rawfile/selftest/`，由 `UiProbe.stageVoiceSelftest()`
在启动时 `copyFileSync` 到 `${filesDir}/app.concat.editor/cutout-models/`：

- `projects/entry/src/main/resources/rawfile/selftest/realesr-general-x4v3.onnx`（新，4.87 MB）
- `seeds` 加 `['realesr-general-x4v3.onnx', 'realesr-general-x4v3.onnx']`；目标已存在则跳过。
- 重新 `hvigorw assembleHap`（15.5 s；`JAVA_HOME` 指 DevEco `jbr`，否则 `spawn java ENOENT`）
  → `aa force-stop` → `hdc install -r` → 启动。
- 真机 `cutout-models`：`realesr-general-x4v3.onnx 4,866,417 B 21:54`，与 Spleeter 两网并列。

模型本体（PC 侧用 `onnx` 读）：IR 8 / opset 17，71 节点，`Conv/PRelu/DepthToSpace/Resize`；
输入 `input [1,3,'height','width']`、输出 `output [1,3,'height_x4','width_x4']`，
与 `concat_vision::runtime::Model` 的 `input`/`output` 命名和 `from_file_fixed` 对得上。

## 二、真机操作与结果

1. 打开 `r116fx`（29 段，T4 上 `d6a.mp4` 4 s / 1280×720 / 30 fps）。
2. 点片段**缩略图** `(480,1760)` 选中（标题条 `1705` 仍在片段上方空白，会只移播放头）。
3. DETAILS：Video → **Enhance** 页（`2486,194`）：Scale Auto (2x)、`1280×720 → 2560×1440`、
   Strength 75%、`Preview this frame`、`Enhance`。
4. 打开 **Enhance** 开关（`2275,263`）后点 `Preview this frame`（`2376,563`），约 20 s 出结果。

真机日志（22:03:59）：

```
INFO enhance  on the GPU, in half floats  [concat_host::enhance, concat-background-0]
```

面板随后的读数：

| 项 | 值 |
| --- | --- |
| 输出 | 2560 × 1440（Auto 2x，上限 2K） |
| Strength | 75% |
| Frames | 180（4 s × 30 fps，含首尾余量） |
| **Time per frame** | **63.4 s** |
| **Estimated time** | **3 h 10 min** |

Before/After 对照条正常：左「a plain enlargement」、右「After · 75% strength」，中间拖拽分隔。

## 三、怎么读 63.4 s/帧

- 日志说 GPU（half floats），但 4.87 MB / 71 节点 / 2.5K 一帧不该 63 s；更像
  **GPU 路径退化成软件光栅**（Slint 是 software renderer，concat-render 的 GL 上下文
  在 OHOS 上可能拿到的是软件实现），或每 tile 的回读/上传把时间吃光。
- 63.4 s × 180 = 11,412 s ≈ 3.17 h，与面板「3 h 10 min」一致。注意 `steady_tile_seconds`
  取的是**三次里最快的一次**（warm），不是冷启动抖动——4.2 s/512 tile 是这台机器上的稳态。
- 结论：**能力可交付，默认必须关**；开之前要给「预计 3 小时」的明确警告（现在 UI 已给）。
  优化方向：先确认 GL 是不是软件实现、再量 tile 的 `glFinish`/回读、最后才谈 half float
  与算子融合。

## 四、坑

1. `JAVA_HOME`/PATH 不加 DevEco `jbr`，`PackageHap` 会在 `spawn java ENOENT` 失败（20 s）。
2. `cutout-models` 不能 `hdc file send`；只能走 HAP rawfile + app 进程拷贝。
3. 片段命中：标题条在片段外 20–30 px 时只会移播放头；点缩略图区最稳（这次 `1760` 命中）。
4. Enhance 开关一开，`Enhance` 主按钮就变亮；**别在 63 s/帧的机器上点它**（会排 3 小时）。
5. Preview 在开关关闭时是灰的，先开开关再点。

## 五、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r133/38-enhance.png` | Enhance 页：Auto 2x、2560×1440、Strength 75 |
| `port/testdata/r133/40-on.png` | 开关打开，Enhance 主按钮变亮 |
| `port/testdata/r133/41-preview2.png` | Before/After 对照 + 3 h 10 min / 63.4 s 每帧 |
| `tmp-tools/r133model/realesr-general-x4v3.onnx` | PC 侧模型，sha256 与 `models.rs` 一致 |
| 设备 `cutout-models/realesr-general-x4v3.onnx` | 21:54 种入，4,866,417 B |
| `projects/entry/.../rawfile/selftest/` + `UiProbe.ets` | 模型进包与 seeds 表 |

## 六、M5 状态

- 已完成：媒体库 10 页、132 效果包、45 预设、15 形状、25 音效、LUT、模板、字幕（Whisper）、
  系统 TTS、旁白录制、人声分离、**增强（功能）**、离线 Choose file。
- 仍缺：增强性能（M8 靶子）、公网模型源复测（平板无 Wi-Fi）、粤语（模型仍普通话化）、
  系统 TTS 原生英文音色（本机缺 en-US 包）/试听、人声分离导出混音取证、2.63 GiB 全量下载。
