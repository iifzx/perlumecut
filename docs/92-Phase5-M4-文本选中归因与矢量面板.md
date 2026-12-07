# Phase 5 · M4 · 文本片段选中归因与 Vector Image（r103）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：r102 遗留 1/2 关闭；**拖入后的第一次按下被吞**是"点不中"的真因（不是几何、不是双击）；
> 键入的真路径是**软键盘点击 + 失焦提交**，`uinput` 与 `uitest inputText` 都到不了字段。

## 一、结论总表

| 交互 | 结果 | 判定依据 | 截图 |
| --- | --- | --- | --- |
| 文本片段选中 | ✅ | 拖入后**同一点按两次**，`selection_count 0→1`，检查器出 Text | `r103-scan2-01` |
| 文本 Size 键入 | ✅ | 软键盘点 `12` + 点画布失焦，`fontSize 0.09→0.12` | `r103-pad3-01` |
| Enhance voice | ✅ | `filters=[concat.enhance-voice]` | `r103-enhance-02` |
| 形状拖入 | ✅ | `kinds=video,video,shape`，片段落在 T2 | `r103-shape3-02/-03` |
| 形状改 Figure | ✅ | `shape.kind circle→triangle`（点的是 Triangle 行） | `r103-shape5-01` |
| `uinput` 数字键 | ❌ | `-d 2` 触发 **onBackPressed**，应用退到后台（不是崩溃） | — |
| `uitest inputText` | ❌ | 字段仍 `9`，一字未进 | `r103-type3-01` |

## 二、文本片段"点不中"归因（r102 遗留 1 关闭）

卡的真实范围 `900..1010 × 1638..1698`（`port/tools/card.py` 按 `#cf5a99` 取包围盒，不是肉眼估的
57px 块）。命中判定与几何**无关**，只与"这是拖入之后的第几次按下"有关：

| 次序 | 点 (955,1642) | `selection_count` |
| --- | --- | --- |
| 拖入后第 1 次 | 同一点 | **0** |
| 拖入后第 2 次 | 同一点 | **1** |
| 第 3 次起 | 1642 / 1652 / 1660 / 1670 / 1680 / 1690 / 930,1665 / 990,1665 | 全 **1** |

所以 r102 的 `text3..text10` 七次全部"点不中"，是因为每次都只点了一次；等价修法：**拖入后先点一下
（空轨或同一张卡都行），第二次才生效**。这条对 Shape / Transition / Filter 一切"拖入后选中"通用。

判据用的是探针而不是截图：任何解析成功的键位在派发前都会 `note_selection`（`src/lib.rs` 2114/2179），
所以"点一下 + `Ctrl+S`"就能把实时选择数读到 `uiProbe` 行里。

## 三、键入归因（**修正 r102 §2 的结论**）

r102 说"点字段后禁止 Ctrl+A 就好"，不成立。本轮逐项拆开：

| 路径 | 现象 |
| --- | --- |
| `uinput -K -d 2` | 应用收到 `onBackPressed`（`UIAbility call js, name: onBackPressed` → `NotifySessionBackground`），退到桌面。小键码被当成 **OHOS** 键码（2=BACK、3=CALL、4=ENDCALL），不是 Linux 的 `1/2/3` |
| `uinput -K -d 2001 -d 2002`（OHOS 数字） | 字段值不变，键盘不响应 |
| `uitest uiInput inputText 2739 781 12` | 字段仍 `9` |
| **点软键盘**：`123` → `1` → `2` | 字段显示 `12`（`r103-pad2-01`） |
| 再 `完成` / 直接 `Ctrl+S` | 文档仍是 `0.09`——**NumberField 只在失焦时提交** |
| 点画布失焦 | `fontSize 0.09→0.12` 落盘（`r103-pad3`） |

软键盘几何（physical）：`123` 键 `(312,1787)`；数字 `1` `(192,1221)`、`2` `(421,1221)`；
`完成` `(2587,1784)`。r102 记的 Rate `1.0→2.0`、Opacity `0.59` 由 `-d 4` 造成，而 4=ENDCALL，
数字根本没进字段——**那两次数值变化来源待重测，键入本身当时并未成立**。

## 四、面板几何与内容

### Text（选中文本片段后整页）

| 控件 | 坐标（physical） |
| --- | --- |
| Content 多行框 | `(2600,352)` |
| Font 下拉 / 字号 / 字重 | `(2600,455)` / `(2739,781)` / `(2600,538)` |
| 分段 | Text / Animate，`(2390,146)` / `(2720,146)` |

版面：Content → Typography（Font、Font Weight、Size、Style B/I/U/S、Letter case、Color、Opacity、
Drop shadow、Background）→ Stroke → Layout（Text Align、Width、Height、Line height 1.2、Tracking、
Position 横/纵）。

### Vector Image（选中形状片段）

`Figure`（下拉 9 形：Square / Circle / Triangle / Polygon / Star / Heart / Parallelogram / Trapezoid /
Line）→ `Width 35` / `Height 35` → `Fill`（Color、Gradient none/Linear/Radial）→ `Outline` → `Shadow`。
Figure 下拉首行 `(2616,339)`，行高 56，Circle 在 `y=456`、Triangle `y=512`、Star `y=568`。

落盘字段是 `shape.kind`（`circle`/`triangle`…），不是 `figure`；改完 `name` 仍是拖入时的
`"Circle"`（显示名不跟随，待观察是否上游如此）。

### 媒体页签

一排五页 + `>` 翻页（`(600,127)`）：Media / Audio / Text & Captions / Stickers / Transitions →
Effects / Filters / Adjustments / Templates。**没有独立的 Shapes 页**：形状是 Stickers 页里唯一的货架
（`ui/workspace/media-pane.slint` 2277）。形状卡 `Square` 中心 `(347,480)`，拖到 `(900,1700)` 落在 T2。

## 五、证据

`port/testdata/r103/`：`r103-scan*`、`r103-scan2*`、`r103-panel*`、`r103-type1..3*`、`r103-pad*`、
`r103-enhance*`、`r103-shape*`、`r103-saved-shape.json`（`shape.kind=triangle`）与各自 `-summary.txt` / `.log`；
裁剪 `crop-*.png`。

脚本：`port/tools/keyboard103.ps1`，模式 `probe / scan / scan2 / hit / chip / panel / enhance / text2 /
type1 / type2 / type3 / pad / pad2 / pad3 / shape / shape2 / shape3 / shape4 / shape5 / trans`。
像素定位：`port/tools/card.py`（按片段色取包围盒）。

## 六、遗留

1. **键入到底能不能进 `NumberField`**：软键盘路径可写，但每次要 3 次点击；若要在 M4 剩余面板上批量改值，
   先给 `NumberField` 找出一个"注入即到"的通道（`uitest uiInput inputText` 不行、`uinput` 不行），
   否则每个数值字段都要 4 步。
2. 转场面板：需要把转场拖到片段头上；`r103-trans` 骨架已写，未跑。
3. 未验：Layer/Filter 面板、Beats、关键帧曲线编辑器、Speed 曲线图区拖点、Adjust Curves 图区拖点、
   Shape 的 Outline/Shadow 子项、Gradient 三段、Text 的 Animate 页。
4. r102 的 Rate/Opacity 两次"键入成功"需按本轮结论重测（见 §三末）。
