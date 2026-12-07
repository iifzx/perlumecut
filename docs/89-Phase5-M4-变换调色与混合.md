# Phase 5 · M4 · 检查器变换、调色与混合（r100）

> 2026-12-02 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：**变换三值、调色六值、混合透明度**都能写进工程并被保存；**速率字段三次未提交**，记遗留。

## 一、结论总表

| 交互 | 结果 | 判定依据 | 截图 |
| --- | --- | --- | --- |
| 缩放拖数值 | ✅ | 70 px 拖动 `scale 1.0→1.187000036239624` | `r100-transform-01-scale.png` |
| 位置 X 拖数值 | ✅ | 50 px → `offsetX 0.0→0.06599999964237213` | `-02-x.png` |
| 旋转拖数值 | ✅ | 50 px → `rotation 0.0→13` | `-03-rot.png` |
| 调色（色温/曝光/亮度） | ✅ | 拖动后保存出现 `"temperature":7161`、`"exposure":0.66`、`"brightness":13` | `r100-adjust-01-scrubbed.png` |
| 调色（饱和/锐化/暗角） | ✅ | `"saturation":16`、`"sharpen":16`、`"vignette":16`（各 60 px） | `r100-adjust2-01.png` |
| 混合透明度 | ✅ | 键盘输入 60 → `opacity 1.0→0.5899999737739563` | `r100-blend4-01-typed.png` |
| 速率 | ❌ 未提交 | 三次尝试（拖字段 / 点字段+键入 2 / 换字段中心 y=776）`speed` 恒 1.0 | `r100-speed3-01.png` |

调色不是 `clip` 上的散字段，而是 **`clip.videoEffects` 里一条 `concat.adjust`**：

```json
"videoEffects": [{"enabled": true, "id": "concat.adjust",
                  "params": {"exposure": 0.66, "temperature": 7161, "brightness": 13,
                             "saturation": 16, "sharpen": 16, "vignette": 16}}]
```

## 二、几何（物理像素）

| 量 | 值 |
| --- | --- |
| 检查器标签行 y | 203：Basic 2327 / Enhance 2490 / Adjust 2653 / Animate 2792 |
| Video/Audio 分段 | 2384 / 2650，y=120 |
| 数值字段列（高字段） | 中心 x≈2630，宽约 100（2580…2680） |
| Basic 行中心 | Transform 273 / Scale 339 / PosX 400 / PosY 462 / Rotation 524 / Width 586 / Height 649 / Size 709 / Speed 771 / Rate 833 / Canvas 936 / Blend 1083 / Opacity 1148 / Mode 1210 |
| Adjust 行中心 | Temperature 403 / Tint 466 / Saturation 526 / Lightness 589 / Exposure 651 / Brightness 715 / Contrast 774 / Highlights 838 / Shadows 898 / Whites 960 / Blacks 1021 / Sharpen 1150 / Fade 1212 / Vignette 1276 |
| Rate 字段实际框 | x 2688…2842、y 760…792，中心 (2740,776) |

行中心是**标签文字**聚类出来的（x 2210…2450 的亮像素按行聚类，间隔 >8 px 断开）；但 Rate 这类
贴右边、字段更宽的行，标签中心比字段框低约 25 px，命中要用框的实测边界。

## 三、两个发现

1. **被打了关键帧的属性，改字段写的是"关键帧"不是常量。** 第一次跑混合时 `$Local` 还指着 r97 的关键帧夹具
   （`tmp-tools/r96kf`，opacity 有 3 个键），把透明度从 100 改到任何值，保存回来 `opacity` 仍是 1.0，
   而 `keys` 里多一笔——绿钻石（`keyframed`）就是这个状态。换回无键夹具（`tmp-tools/r95au`）后才写常量。
   这条与 `model.rs` 的注释一致：键会"替换常量而不是骑在上面"。
2. **透明度那一行的横向拖动没有反应，键盘输入可以。** 同行其他字段（Scale/PosX/Rotation、Adjust 全列）拖一下就动；
   Opacity 拖 60/100 px、点右侧步进 `<` `>` 三次，界面都停在 100。键入路径：`click 字段 → Ctrl+A → 数字键 → Enter`
   （键位 6=7、0=11、2=3、Enter=28），一次就写进 0.59。结论按"键入可用"记录，拖动留待后面查。

## 四、证据

`port/testdata/r100/`：`r100-probe-clip.png`、`r100-transform-01..03`、`r100-adjust-01-scrubbed`、
`r100-adjust2-01`、`r100-blend4-01-typed`、`r100-speed3-01`、`crop-*.png`，以及 `r100-*-summary.txt` 与日志。

脚本：`port/tools/keyboard100.ps1`（`probe` / `transform` / `probe2` / `adjust` / `adjust2` / `blend*` / `speed*`）。

## 五、遗留

1. **速率不提交**：拖动、键入、换字段中心都不动 `speed`。可能是 Rate 需要先选"变速曲线"段、或该命令要求时长同步，
   下一轮从 `Command::SetClipSpeed` 一侧查。
2. 透明度拖动无反应的根因未查（键入可用）。
3. 未验：Size Fit/Fill、Canvas 背景、Blend Mode 选择、Flip、Stabilize、Remove background、调色 Wheels、Curves。
4. 检查器横向拖动之所以对多数字段有效，对 Opacity 无效——怀疑 `Blend` 区在 `Theme.touch` 下被 `PaneScroll` 抢了手势，
   需要事件级探针。
