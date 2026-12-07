# Phase 5 · M4 · 检查器滚动修复与调色曲线（r107）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（代码已改，二进制更新）
> SO `C58063239BB74B90…` / 234,453,448 B · HAP `2A6EC74E95226433…` / 422,433,804 B
> 结论：**r106 的滚动卡点清掉**，Adjust 的 Curves 图区完整可达，加控制点落盘为
> `videoEffects[concat.adjust].params.luma.N`，曲线是平滑贝塞尔且预览实时生效。

## 一、改了什么（2 个文件，3 处）

| 文件 | 位置 | 改动 | 原因 |
| --- | --- | --- | --- |
| `ui/inspector/grading.slint` | `disc`（色轮） | `height: self.width` → `min-height: self.width` | `VerticalLayout` 不会用「依赖自身宽度的 height」算首选高度，色轮因此不算进页面高度 |
| `ui/inspector/grading.slint` | `graph`（曲线图） | 同上 | 同因。图区画在父级之外，检查器根本没有「可滚的余量」 |
| `ui/workspace/pane.slint` | `PaneScroll` | 滚动改为增量累计：每次 `moved` 把位移加在当前 `at` 上，`press-at/press-y` 换成 `last-y` + `grabbing` | 原实现每次从按下点重算，事件稀疏时会丢掉中间位移 |

编译 `cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos`：**15 m 08 s**。
（中途 `CARGO_TARGET_DIR` 指到新目录导致全量重编、撞上 `dlltool.exe` 缺失；回到默认 target 缓存即正常。）

## 二、真机结果

| 项 | 结果 | 证据 |
| --- | --- | --- |
| Adjust 页滚到底 | ✅ 一次 swipe 约 700 px（原 ~30 px） | `r107-02-scroll1`、`r107-03-scroll2` |
| Curves 图区完整可见 | ✅ Luma/Red/Green/Blue 分段 + 432 px 正方形图区 | `b.png` |
| 点图区加控制点 | ✅ `luma.2 = (0.5114, 0.5455)` | `r107-curve.json` |
| 再加一点 | ✅ `luma.3 = (0.5585, 0.7549)` | `r107-curve-drag.json` |
| 曲线为平滑贝塞尔 | ✅ 截图呈 S 形平滑曲线，四点连成 | `r107-06-curve-drag` |
| 预览实时生效 | ✅ 绿色带明显提亮，画面随曲线变化 | `r107-06-curve-drag` |
| 滚动热区 | ⚠️ 只在最右 ≈16 px 有效（x=2865 有效，x=2855/2700 无效） | `a→b` 有差异、`b→c` 无差异 |

**第 7 条是剩余可用性缺陷**：`PaneScroll` 只在「按下没有被任何控件接住」时滚动，而检查器几乎
被 `NumberField` 的 TouchArea 铺满，能滚的只剩最右侧滚动条旁那一条。功能上曲线已可达，
但用户手指不太可能正好落在那一列。UI 偏差 #9 因此保留，描述改为「滚动热区只在右缘」。

## 三、坐标（1000107 · 2880×1920，滚到底后）

| 控件 | 坐标 |
| --- | --- |
| Curves 分段（Luma/Red/Green/Blue） | y≈1304，Luma 中心 `(2470,1304)` |
| 曲线图区 | x 2270..2852，y 1304..1840（≈432 正方形） |
| 已加的控制点 | `(2587,1498)`、`(2645,1355)` 附近 |

## 四、证据

`port/testdata/r107/`：`r107-00-open`、`r107-01-adjust`、`r107-02-scroll1`、`r107-03-scroll2`、
`r107-04-scroll3`、`r107-05-curve-point`、`r107-06-curve-drag`，滚动前后对照 `a/b/c.png`，
回读 `r107-curve.json`、`r107-curve-drag.json`；脚本 `port/tools/keyboard107.ps1 -Mode probe`。
改动前原件备份在 `tmp-tools/r107-backup/`。

## 五、遗留

1. **滚动热区只在右缘**（#9）：下一步让 PaneScroll 在「纵为主」的位移上主动接管，
   或在检查器两侧留出可滚边带。
2. **曲线控制点拖动**未单独证实：两次「拖」的起点都偏出 8 px 小圆，被当成加点（和 Speed handle 同因）。
   `CurvePoint` 的拖动回调存在，需按 handle 中心起手复验。
3. 滤镜层参数滑杆仍不落盘（r105 §六.1）。
4. 关键帧曲线编辑器（`keyframes-pane`）现在有滚动前提，可排下一轮。
