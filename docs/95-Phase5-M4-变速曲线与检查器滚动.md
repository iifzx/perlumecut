# Phase 5 · M4 · 变速曲线闭环与检查器滚动边界（r106）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：**r101 遗留 4 关闭**——Speed 图区点击加点、拖动改速都落盘，且平均速度/时长一起重算
> （6 s → 1.808 s）。同时定位到一个硬边界：**检查器每次只能滚 ~30 px、切页签即回顶**，
> Adjust 的 Curves 图区因此摸不到，M4「曲线编辑器贝塞尔可用」还差这一处。

## 一、结论总表

| 交互 | 结果 | 判定依据（保存回读 `concat.json`） | 截图 |
| --- | --- | --- | --- |
| Speed → Curve | ✅ | `speedCurve` 从 `[{0,1.0},{1,1.0}]` 变成三点 | `r106-curve-on` |
| 图区点击**加点** | ✅ | 点 `(2596,918)` → 新点 `at 0.5056, speed 2.5008`；`speed 1→1.7504`、`duration 6→4.5704` | `r106-point-add` |
| 图区**拖点改速** | ✅ | 抓 `(2595,925)` 上拖 80 px → `speed 2.5008→7.8490`；`speed 1.7504→4.4245`、`duration 4.5704→1.8081` | `r106-point-drag2` |
| Fastest 读数 | ✅ | 曲线顶点旁字段 `7.85` 同步 | `r106-point-drag2` |
| 双击点删除 | ❌ | `speedCurve` 三点不变 | `r106-point-del` |
| Adjust 页 Curves 图区 | ❌ 不可达 | 页面滚 30 px 即停，切页签回顶（见 §三） | `r106-adjust-page`、`r106-adjust-scroll2` |

## 二、Speed 曲线（r101 遗留 4 的答案）

r101 记的是「图形拖点未生效」，实际是**起手点没落在 handle 上**：`SpeedHandle` 是 16 px 的
`TouchArea`（`speed-ramp.slint:88`），命中区只有半径 8 px；r101 从图区中心起手，落在空白处，
于是要么什么都不发生，要么被当成加点。本轮用两点证据把它拆开：

1. **点图区 = 加点**（官方注释“Click the graph to put a point down”）。点 `(2596,918)`
   → 三点曲线，`speed` 变成曲线均值 1.7504，`duration` 按 `原时长 / speed` 重算成 4.5704 s。
2. **抓 handle 上拖 = 改这一点的速**。handle 中心由裁剪放大定位在 `(2595,925)`（第一次拖
   `(2552,927)` 偏 43 px，毫无反应——这就是“拖点无效”的真相）。拖到 `(2595,845)` 后：
   `speed 2.5008→7.8490`、`speed 4.4245`、`duration 1.8081`。

也就是说**变速曲线是通的**：图区点击加点、拖 handle 改速、均值与时长时间线都跟着变。
双击删点没生效（`r106-point-del` 三点仍在），留作遗留；官方另有「拖到图外松手删除」，
`SpeedHandle.off` 逻辑在，但同一精度问题，需按 handle 命中区再验。

## 三、检查器滚动边界（M4 的新卡点）

本轮想在 Adjust 页验 Luma 曲线，页面结构是
`Adjust → Color(9 值) → Effects(3 值) → Wheels(3 轮) → Curves(Luma/Red/Green/Blue)`。
在 2880×1920 的桌面壳里，Curves 分段落在 y≈1552，图区只剩顶部一条露在窗口底。

实测滚动行为：

| 操作 | 位移 |
| --- | --- |
| 第一次 `swipe 2855 1750 → 2855 950` | ≈30 px（Color 上移到顶） |
| 第二次同向 swipe | 0 |
| `dircFling down 600` | 0 |
| 切 Basic 再切回 Adjust | **回到顶部**（滚动静默重置） |

`uinput -M -s`（滚轮）不可用——`uinput -M -q` 报 `no mouse device`，设备是纯触屏平板。

结论：**Adjust 的 Curves、以及任何位于页面下半部的节，触屏上都到不了**。这不是 r106 的
操作问题，是 `PaneScroll` 在桌面壳里的滚动实现问题（与已登记的 #7 `PaneScroll.finger` 同源）：
单指拖动只被消费一次且不累积，页签切换重建内容时滚动位置没有保留。

因此 M4「曲线编辑器贝塞尔可用」**尚未达标**，卡点不在曲线控件本身，而在检查器的滚动。

## 四、几何（物理像素，1000107 · 2880×1920）

| 控件 | 坐标 |
| --- | --- |
| 检查器页签 Basic / Enhance / Adjust / Animate | `(2352,195)` / `(2485,195)` / `(2617,195)` / `(2762,195)` |
| Speed 段 Constant / Curve | `(2424,683)` / `(2497,683)` |
| Speed 图区 | x 2352..2840，y 725..1110；1x 线 y≈978；0%/100% 在 x≈2367/2826 |
| 曲线 handle（2.5x 时） | `(2595,925)`，命中半径 8 px |
| Adjust 页 Curves 分段 | y≈1552（图区被窗口底切掉） |

## 五、证据与文件

`port/testdata/r106/`：`r106-now`、`r106-adjust-top`、`r106-adjust-page`、`r106-scroll1`、
`r106-scroll2`、`r106-basic`、`r106-curve-on`、`r106-point-add`、`r106-point-drag2`、
`r106-point-del`、`r106-adjust-scroll2`，裁剪 `crop-handle.png`；
回读 `r106-point-add.json`、`r106-point-drag2.json`、`r106-point-del.json`。

## 六、遗留与下一步

1. **检查器滚动（优先级最高，M4 出门条件）**：`PaneScroll` 单指拖动只生效一次、切页签回顶。
   修好后 Adjust Curves / Crop / Mask / Enhance 深部全部可达，一次解锁十余项验收。
2. 曲线双击删点、拖出图外删除：按 handle 命中区复验。
3. 关键帧曲线编辑器（`keyframes-pane`）与 Adjust Curves 共用滚动前提，排在同一修复之后。
4. 滤镜层参数滑杆（r105 §六.1）仍未落盘，与 EffectPanel 的 `changed` 接线一并查。
