# r139 — M6 第四轮：关键帧面板与面板拖拽（部分）

> 2026-12-07 · 包 `com.concutharmony.editor` versionCode **1000111**（未改代码，不重打包）
> 证据 `port/testdata/r139/`

## 一、结论

- **关键帧面板**：作为席位视图停靠后，选中片段即列出 8 条通道（Scale / Position X / Position Y /
  Rotation / Width / Height / Opacity / Level），每行有数值、单位、菱形按钮；点菱形落
  `Set keyframe at x.xx s`，再点同位置 `Remove keyframe`；两端各一个键后曲线区出现连线，片段左缘出现键标记。
- **面板拖拽**：席位右上角那个「图标+⌄」芯片本身就是 `DragArea` 的抓手；从芯片拖到另一席位**中间**，
  两个席位**交换内容**（`dock-dropped` 的 centre）。实测预览与媒体库互换、再换回。
- **窗口尺寸 / 分屏**：本轮未做（需要系统手势或手工操作，见 §五）。

## 二、关键帧面板

1. 媒体库 Stickers 页点 Square → 时间线落一个 3 s 形状片段（`Shape`），检查器自动显示 Vector Image。
2. 标题栏 add-panel `(2653,26)` → Keyframes → 新席位（`03`）。
3. 选中片段：点片段矩形 **`(411,1835)`**（x 358–465 / y 1805–1865，按颜色扫描得来）→ 日志
   `press: clip c5 additive=false edge=-1`，关键帧面板由空态变为通道表（`06`）。
4. 点 Opacity 行菱形 `(1940,686)` → `Set keyframe at 0.49 s`；View→Go to start 后再点 → `Set keyframe at 0.00 s`；
   两键之间画出连线，片段左缘出现两个菱形标记（`13-kf-two`）。

通道行（裁剪 x1480 / y280 起，1:1）：Scale 31、Position X 94、Position Y 157、Rotation 219、
Width 281、Height 344、Opacity 406、Level 468；菱形 x≈460（绝对 x≈1940）。

## 三、面板拖拽（换位）

- 抓手是席位芯片本身（`PaneSwitcher` 的 `DragArea`，`allow-move`，payload `pane:<seat>:<name>:<slug>`）。
- 从预览芯片 `(2203,117)` 拖到媒体库中部 `(200,700)`（swipe 800 ms）→ **两个席位交换**：
  布局变 Preview│Library│Inspector（`20-drag-chip`）。
- 从新位置的预览芯片 `(659,117)` 拖回 `(1200,700)` → 恢复 Library│Preview│Inspector（`21`）。
- 拖到席位**边缘**才是分割（`side-at`：四分之一边、上限 72 px），本轮只验了中间交换。
- 拖动后媒体库宽度由 267 变为 290（重建分割时按最小宽重算），属预期内的比例微调。

## 四、Geometry（本轮实测，物理像素）

- 形状卡片 Square `(304,328)`；片段矩形 `(411,1835)`（标题条 y 1805–1865）。
- 关键帧面板通道菱形 x=1940；行 y 311/374/437/499/561/624/686/748（按 63 px 行距）。
- 席位芯片：预览 `(2203,117)`、关键帧席 `(2163,117)`、左席 `(659,117)`。
- View 菜单 `(157,51)`；Go to start y=362、Go to end y=409、prev cut 457、next cut 504。
- 标尺点按：x=558 → 5.51 s（约 27.5 px/s，0 s 在 x≈420）。

## 五、未完成（下一轮）

1. **窗口尺寸变化 / 分屏：作废（不适用）**。2026-12-07 只上架平板版本，鸿蒙 PC 直接装平板包；
   声明 2in1 反而失去小窗与分屏。`deviceTypes` 已只留 `tablet`。
2. **边缘分割**：r140 已验 left 分支（`docs/130`），right/top/bottom 未验。
3. **关键帧曲线编辑**：贝塞尔把手拖动、关键帧列表右键未验（M4 的 docs/99、100 已覆盖曲线编辑器本体）。

## 六、证据

`port/testdata/r139/`：`01` Stickers 页、`02` 投放形状、`03` 加 Keyframes 席、`04` 未选中、
`06` 选中后通道表、`07` 单键、`08` 播放头、`09` 菜单误点、`10` 移除键、`12` Go to end、
`13` 两键曲线、`14/15` 席位菜单、`16` 回四席、`17/18/19` 从标题拖拽无效、`20` 芯片拖拽换位、`21` 换回。
