# Phase 5 · M4 · 抠像三线与遮罩六形（r112）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码、无编译）
> 结论：**Remove background 三条腿全部接通**（Auto r101、Custom 笔刷、Chroma key），
> **Mask 六形全部落盘**。M4 检查器清单只剩 Enhance（等 M5 模型）与 LUT（媒体库导入，M5）。

## 一、真机结果

| 项 | 结果 | 证据 |
| --- | --- | --- |
| 中栏回预览 | ✅ pane 切换器 `(2187,116)` → **Preview** `(2007,231)`，舞台恢复 | `r112-03-preview` |
| Custom removal 开关 | ✅ 勾 `(2288,1237)` 后出现四支笔、Size 6%、Feather 1%、`0 strokes`、Apply；总开关变绿 | `r112-05-custom-on` |
| **画布笔刷（触屏）** | ✅ 选普通 Brush `(2455,1306)`，舞台 swipe `(1090,726)→(1635,1271)` → **1 stroke**；Apply `(2804,1469)` | `r112-06-stroke` |
| 笔刷落盘 | ✅ `cutout.mode="custom"`、`strokes[0]`：`tool="brush"`、`size 0.06`、`at 1.1632`、**216 点** | `r112-custom-saved.json` |
| Chroma key 开关 | ✅ c5 勾 `(2288,1297)` → `videoEffects:[concat.chroma-key]`，预览把蓝条抠透明（出现黑底与竖条溢出） | `r112-09-chroma-on` |
| Strength 改动 | ✅ 100→79（字段横拖 80 px），落盘 `params.strength=79` | `r112-11-strength` + `r112-chroma5-saved.json` |
| 键色改绿 | ✅ 调色板选 `#cbf53f`，落盘 `params.color=3421847551`；预览改抠绿条、蓝条保留 | `r112-15-colour3` |
| **Mask 六形** | ✅ 六次点击同一行图标（y=1229），得到 `linear / mirror / circle / rectangle / heart / star`，均 `mode:"add"` | `r112-17-masks6` |
| 保存往返 | ✅ 六形写进 `timelines[0].clips[c5].masks[]`；同工程里 c4 的 custom cutout 与 c5 的 chroma 都还在 | `r112-masks-saved.json`（59,522 B） |

键色十进制 `3421847551` 对应调色板读数 `#cbf53f`（Slint 打包顺序与 R/G/B 展示不同，判据以弹层读数为准）。

## 二、几何（1000107 · 2880×1920）

| 控件 | 物理坐标 |
| --- | --- |
| pane 切换器 / Preview 菜单项 | `(2187,116)` / `(2007,231)`（Inspector 280 / Keyframes 329） |
| Preview 舞台 | x 396..1507，y 154..1026 |
| 时间线 c4 / c5 片体 | `(400,1783)` / `(759,1783)` |
| 折叠 Transform / Remove background | `(2760,273)` / `(2760,1093)` |
| Custom removal 勾选框 | `(2288,1237)` |
| 画笔行：smart brush / smart eraser / brush / eraser | `(2290,1306)` / `(2353,1306)` / `(2455,1306)` / `(2516,1306)` |
| Apply | `(2804,1469)` |
| Chroma 勾选框（c5、Remove 收起前） | `(2288,1297)` |
| Color 行：调色板 / 吸管 | `(2802,1375)` / `(2838,1375)` |
| Strength 字段 | x 2706..2848，y 1429 |
| Mask 六形图标（linear→star） | `(2290,1229)` `(2350,1229)` `(2410,1229)` `(2472,1229)` `(2532,1229)` `(2592,1229)` |

## 三、三条坑

1. **驱动末尾那一击会落在 Keyframes 图上。** `drive108.ps1` 的 `StartApp` 固定点
   `(1440,1143)`；r111 之后中栏停在 Keyframes，这一点就落进曲线图。r112 用新脚本
   `port/tools/drive112.ps1`，把这一击去掉，其余动作串与 r108 相同。
2. **调色板弹层的色块只有 22 px（逻辑），间距 27 px。** 差 2 px 就点空：
   第一次点 `(2817,1896)` 落在方格下缘、第二次 `(2715,1832)` 落在黑/绿交界，
   第三次 `(2737,1832)` 才命中 lime。另：`(2802,1375)` 打开的是**调色板**，
   吸管在 `(2838,1375)`——本轮没有验吸管。
3. **Custom removal 一开就进入 painting。** `cutout-mode(2)` 直接把 `painting=true`，
   之后任何落在舞台上的按下都会画一笔（想点画面取消选中会脏数据）。换片段要用时间线点。

## 四、模型与像素的边界

Custom removal 的 `Analysis` 行从勾选起一直是 **Fetching the model... 0%**，
笔刷数据照常写进工程，但预览没有出现 matte —— 抠像模型（SlimSAM / RVM）属于 M5 的
2.63 GiB 模型包，本轮只验收 UI 与工程往返。Chroma key 是着色器效果，不依赖模型，
所以预览能立刻看到蓝条/绿条被抠掉。

## 五、M4 清单收口

| 节 | 状态 |
| --- | --- |
| 变换 / 混合 / 速度 / 变速曲线 / 稳定 / 转场 / 图层 / 音频 / 音效 / 关键帧曲线 / 动效 / 文本 / 形状 | ✅ r100–r111 |
| 裁剪 | ✅ r101（Left；其余三边同组件未逐点） |
| 抠像 · 自动 / 笔刷 / 色度 | ✅ r101 / **r112** / **r112** |
| 遮罩 6 形 | ✅ **r112** |
| 调色 · 色轮 / 曲线 / LUT | ✅ r101 / r107–r108 / ❌ LUT 在媒体库导入，归 M5 |
| 增强 | ⚠️ 开关可勾、`enhance` 不落盘（缺模型，归 M5） |

结论：**M4 可按「检查器全量」收口**，Enhance 与 LUT 两项作为 M5 的模型/素材依赖挂账。

## 六、遗留

1. **Smart brush / Smart eraser 未验**：走模型，等 M5 模型包；本轮只验了普通 Brush。
   普通 Eraser 同组件，也未单点。
2. **Chroma 吸管未验**：`chain-pick-colour` 的入口在 `(2838,1375)`；调色板路径已通。
3. **Mask 的编辑动作未验**：列表上/下移、删除、Mode 下拉（Add/Subtract/Intersect/None）、
   Invert、舞台把手拖拽都还没点；本轮只验「加六形 + 落盘」。
4. r111 的三条仍在：`KeyHandle` 14 px 命中区、`value=1` 把手贴顶被裁、点时间线钻石不开 Keyframes 页。
5. 工程被笔刷点集撑到 59.5 KB（216 点/笔）；后续若要做长笔刷，考虑抽稀或压缩点集（未做）。

## 七、证据与脚本

`port/testdata/r112/`：`r112-01-state` … `r112-17-masks6`、`crop-picker.png`；
回读 `r112-custom-saved.json`（笔刷）、`r112-chroma5-saved.json`（键色+强度）、
`r112-masks-saved.json`（六形 + 前述两项共存），中间态 `r112-chroma{,2,3,4}-saved.json`。
脚本 `port/tools/drive112.ps1`（`click / swipe / shot / wait / ctrl-s / dump`，无收尾点击）。
