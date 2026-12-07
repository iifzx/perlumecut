# Phase 5 · M4 · 基本页收口与速度曲线（r101）

> 2026-12-02 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：**r100 三条遗留关掉两条**——Rate 可拖、Opacity 可拖（原判"无反应"是方向错）；
> 新增 Basic 全量 8 项、速度曲线 3 项、稳定 2 项、自动抠像、Canvas 背景、色轮 2 个，全部落盘。

## 一、结论总表

| 交互 | 结果 | 判定依据（保存后的工程） | 截图 |
| --- | --- | --- | --- |
| Rate 拖动 | ✅ | 70 px → `speed 1.0→1.8`、`duration 6.0→3.333` | `r101-rate2-01-scrubbed.png` |
| Rate 键入 | ❌ | 点框有焦点环 + `1` 全选高亮，键入 `2` 后仍 `1` | `r101-rate3-01..04` |
| Opacity 向左拖 | ✅ | 110 px → `opacity 1.0→0.703` | `r101-opacity2-01-scrubbed-left.png` |
| Opacity 向右拖 | ✅ 无效合理 | 值已在上限 1.0，同 r100 结论作废 | `r101-opacity2-summary.txt` |
| Blend Mode 选 Multiply | ✅ | `blend ''→'multiply'` | `r101-blend2-01-multiply.png` |
| Flip vertical | ✅ | `flipV → true` | `r101-flip-01-vertical.png` |
| Size · Fill | ✅ | 先拖 Scale 到 `0.882`，点 Fill 回 `1.0` | `r101-size2-01/02` |
| Speed 切 Curve | ✅ | `speedCurve` 出现 2 点 `at 0/1, speed 1, slope 0` | `r101-curve-01-curve.png` |
| Shape 预设 Montage | ✅ | 曲线换成 8 点（`0.6/3.0` 交替） | `r101-curve3-02-picked.png` |
| Bends 切 Straight | ✅ | `slope` 字段从曲线上消失 | `r101-curve2-02-straight.png` |
| Stabilize 节开关 | ✅ | `stabilize {maxZoom 1.2, smoothness 0.5}` | `r101-stab2-01-on.png` |
| Stabilize · Tripod | ✅ | 追加 `"tripod": true` | `r101-stab2-02-tripod.png` |
| Remove background · Auto | ✅ | `cutout {feather 0.01, mode "auto"}` | `r101-lower-02-autorbg.png` |
| Canvas 背景 = Color | ✅ | `background {kind "color", color "#ffffff"}` | `r101-canvas3-01-color.png` |
| 调色色轮 Lift | ✅ | `lift.x 0.455, lift.y 0.891` | `r101-adjust3-01-lift.png` |
| 调色色轮 Gain | ✅ | `gain.x 0.408, gain.y 0.300` | `r101-adjust3-02-gain.png` |
| Crop · Left | ✅ | 45 px → `crop.left 0.058` | `r101-crop5-01-left.png` |
| Mask · 星形 | ✅ | `masks[{source.shape "star", mode "add", ...}]` | `r101-crop5-02-mask-star.png` |
| Animate · In = Fade | ✅ | `motion.in {kind "fade", seconds 0.5}` | `r101-animate-01-fade.png` |
| Animate · Loop = Pulse | ✅ | 追加 `motion.loop {kind "pulse", seconds 1.0, amount 1.0}` | `r101-animate-02-out.png` |
| Enhance 节开关 | ⚠️ 只到勾选 | 开关打勾可见，`enhance` 未落盘（clip 无该字段） | `r101-enhance2-01-on.png` |
| 曲线编辑器拖点 | ❌ 未验 | 图区被窗口底边切掉，滚不到 | `r101-adjust4-01` |

## 二、r100 遗留的清算

1. **Rate 三次点空，不是引擎不提交。** r100 点过 `(2650,833)`、`(2740,801)`、`(2740,776)`；
   r101 量出字段框 **`x 2687..2805`、`y 808..857`（中心 2745,832）**，三次全在框外。
   拖动 `(2700,832)→(2760,832)` 一次写进 1.8。r100 推断的"要变速曲线"不成立。
2. **Opacity 拖动无反应，是拖向了上限。** 该行值 1.0 已是 `maximum`，向右拖/右步进天然不动。
   向左拖 110 px → 0.703。r100 的"被 PaneScroll 抢手势"假设不必再查。
3. **r100 两次保存 `opacity 1.0` 的真正原因是关键帧夹具**（已在其报告 §三 记过），本次用无键夹具复验通过。

## 三、几何（物理像素，1000107 · 2880×1920）

| 控件 | 范围 | 中心 |
| --- | --- | --- |
| Rate 字段（Basic 页） | x 2687..2805，y 808..857 | (2745, 832) |
| Opacity 字段 | x 2580..2691，y 1124..1173 | (2635, 1148) |
| Blend Mode 下拉 | 行 y 1210 | (2640, 1210) |
| Flip H / Flip V 开关 | 行 y 1273 / 1336，开关x≈2730..2800 | (2790, 1336) |
| Size Fit / Fill | 行 y 709；Fill 右半 | (2730, 709) |
| Speed 分段 Constant / Curve | 行 y 772，段 x 2394..2450 / 2450..2480 | (2465, 772) |
| Canvas 节标题 / Background 下拉 | 936 / 1001 | (2260,936)、(2600,1001) |
| Size·Stabilize 节开关 | 节标题左侧圆角块 | (2285, 1415) |
| Tripod 开关 | 行 y 1605 | (2790, 1605) |
| Auto removal 行 | y 1751 | (2400, 1751) |
| Adjust 页 Lift / Gamma / Gain 轮心 | y≈1448 / 1470 / 1450 | (2346,1448)、(2546,1470)、(2745,1450) |

Canvas Background 菜单项：`None 1063 / Blur 1110 / Color 1156 / Image 1202`（x 2600）。
Speed Shape 菜单项：`Montage 907 / Hero 943 / Bullet 979 / Jump cut 1016 / Flash in 1052 / Flash out 1088`。

## 四、检查器滚动（新坑）与折叠这条正路

`docs/82 §3.1` 说的 `(2700,1750)→(2700,950)` 现在**不再有效**（该 x 已落在 Rate 字段 2687..2805 上，
手势被 NumberField 拿去当 scrub）。实测能起手的空白带是 **x=2855**：

- 单次 `swipe 2855 1750 2855 950 1000` 有效（区域哈希 `b22efde4d31f → 007e74928469`）；
- 之后连续 swipe 或 `fling` 都不再位移（哈希三帧一致），整栏只上移约 100–130 px；
- Basic 页只能看到 `Mask` 标题，`Crop` 与 Adjust 页 `Curves` 图区始终在窗口下沿之外。

**正路是折叠，不是滚动。** 点节标题最右端的折角箭头（`2760,273` 折 `Transform`，行内标签上点没用），
整节收起后 Basic 页内容一次装进窗口：`Mask`（六形图标行 y=1452）与 `Crop`（四边 y 1600/1671/1742/1813）
直接进入视野，`Crop · Left` 与 `Mask · star` 就是这样验过的。后续所有"页面底部"的节都按这个顺序：
先折 `Transform`，再按截图定位目标行。

## 五、证据

`port/testdata/r101/`：`r101-probe-basic`、`r101-rate*`、`r101-opacity2-01`、`r101-blend*`、`r101-flip-01`、
`r101-size2-01/02`、`r101-curve*`、`r101-stab2-*`、`r101-lower-*`、`r101-canvas2/3-*`、`r101-adjust3/4-*`，
各自的 `-summary.txt` 与 `.log`；裁剪图 `crop-*.png`。

脚本：`port/tools/keyboard101.ps1`，模式 `probe / rate / rate2 / rate3 / rate4 / opacity / opacity2 / blend / blend2 /
flip / size / size2 / canvas / canvas2 / canvas3 / curve / curve2 / curve3 / stab / stab2 / lower / crop / scroll* / adjust*`。

## 六、遗留

1. **Rate 键入不接收**：点击后焦点环与全选都在（`r101-rate3-01`），但 `uinput -K` 的数字键不进 TextInput
   （同法在 Opacity 上成功过）。下一步开事件级探针，比较两行在 `key-pressed` 前的差异。
2. **检查器滚不动到底**：x=2855 只给一次有效位移，反复无效。`Crop` 四边、`Mask` 六形、`Curves` 图区
   全在窗口下方。需先定"手能够到"的滚动带，或按 docs/82 遗留 1 的思路给节间留非交互带（要登记 §7.1）。
3. 未验：Custom removal（笔刷）/ Chroma key / Mask 其余五形 / Filter / Beats / Audio 页 /
   Text 面板 / Shape 面板 / Transition 面板 / 关键帧曲线编辑器。
4. Speed 曲线的**图形拖点**未生效（预设、Bends 已过），留待与 Curves 一起在有完整图区后复验。
5. **Enhance 不落盘**：开关能勾上（`r101-enhance2-01` 绿勾），点 `Enhance` 按钮 9 秒无进度、无错误，
   保存后 clip 与 media 都没有任何 enhance 字段（`filters`/`videoEffects` 均为空）。怀疑它要 M5 的模型包，
   或按钮只代表"预览本帧"的回退。下一轮先看按钮点下后进程与 hilog，再判是缺模型还是没接线。
6. Mask 的另外五形（三角/梯形/圆/矩形/心）与 Crop 其余三边同组件，未逐一点；`mask` 真正落在
   `clip.masks[]`（`source.shape`/`mode`），不是顶层的 `mask` 字段，脚本判据要改。
