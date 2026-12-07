# r138 — M6 第三轮：五视图停靠、分割与布局记忆

> 2026-12-07 · 包 `com.concutharmony.editor` versionCode **1000111**（未改代码，不重打包）
> 证据 `port/testdata/r138/`

## 一、结论

工作区按上游 Blender 式「席位（seat）」模型工作，四项都通：

- **加面板**：标题栏右上第一个图标（`(2653,26)`）是 add-panel 列表，选一项就给布局**新增一个席位**；
- **换视图**：每个席位右上角的 `图标+⌄` 是席位下拉（Library/Preview/Inspector/Keyframes/Timeline +
  `Remove panel`），当前视图带勾；换过 Library→Keyframes 生效；
- **关席位**：下拉末行 `Remove panel`，邻席位吞掉空间，回到默认四席；
- **分割线**：竖（媒体/预览）与横（上/下）都能拖，比例实时变；
- **记忆**：`Remember layout` 默认开，拖动后杀进程重启，媒体库宽度与时间线高度**原样恢复**。

默认布局是**四席**：Library | Preview | Inspector（右栏整列） + 底部 Timeline；Keyframes 是一个可停靠的
**视图类型**（不在默认布局里，换席位即可调出）。

## 二、逐项结果

| 动作 | 结果 | 证据 |
| --- | --- | --- |
| 标题栏布局图标 `(2653,26)` | 弹出 add-panel 列表：Library / Preview / Inspector / Keyframes / Timeline，各项带勾（表示该席当前视图） | `02-toggle-layout` |
| 选 Library | **新增**一个 Library 席位插在预览右侧，布局变 Library│Preview│Library│Inspector（`dock-add`） | `03-library-off` |
| 新席位右上 `(2180,120)` | 席位下拉：Library ✓ / Preview / Inspector / Keyframes / Timeline / Remove panel | `06-seat-menu` |
| 选 Keyframes | 该席位变 Keyframes（`Select a clip to edit its keyframes`、`Clear all keys`），`dock-set` 生效 | `10-keyframes-seat` |
| Remove panel | 席位消失、邻席吞空间，布局与起始状态**逐字节相同**（`12` ≡ `00`） | `12-after-remove` |
| 竖分割线 `(736,533)` → `(990,533)` | 媒体库宽 267→370（逻辑 px 比例 0.32→0.44），标签条多露出 Effects/Filters/Adjust | `14-splitter-x` |
| 横分割线 `(1067,1160)` → `(1067,1400)` | 时间线顶 445→540（预览变高） | `15-splitter-y` |
| `force-stop` + 重启 + 开工程 | 媒体库仍宽、时间线仍矮，比例原样（`Remember layout` 开） | `21-filemenu` |
| 拖回默认 | 竖 987→736、横 1437→1160，回到 00 的布局 | `23`、`24-restored2` |

## 三、Geometry

- 标题栏 add-panel 图标 `(2653,26)`；右侧第二个图标 `(2695,26)`；Export `(2797,25)`。
- 席位右上角下拉按钮：席位右边缘内缩约 40 px、标题行 y≈120；示例 `(2173,123)`、`(2180,120)`。
- 席位下拉行距 **47 px 物理**（26 px 逻辑 × 1.816）：以弹层首行 y0 计，Library y0、Preview +47、
  Inspector +94、Keyframes +141、Timeline +188、`Remove panel` +235 左右（实测 `(2070,311)` 命中 Keyframes）。
- 分割线热区只有 3 px 逻辑（≈5 px 物理），**起点必须压在线上**：竖线在媒体库右边缘（默认 x≈736），
  横线在时间线顶（默认 y≈1160）；差 3 px 就会变成拖内容或点空白。
- 弹层/菜单点空白即关；截图与点击都用物理坐标，勿按 1590 缩略图换算。

## 四、发现（遗留）

1. **重启后打开工程截图停在欢迎页**（r140 已降级为工具现象）：日志
   `project opened Untitled project in 6.4 ms`（07:48:59）之后，07:49:22 / 07:49:28 / 07:49:53 三次截图
   仍是欢迎页；再点一次 File 菜单（07:50）画面才切到编辑器。r140 用 HOME 键与底部上滑两种后台往返
   复测，`aa start` 后截图都与前台逐字节相同（`docs/130` §四），故更像 `snapshot_display` 在无新合成时
   返回上一帧，而不是产品没画。待有录屏再判。
2. 席位可重复：同一视图能出现在多个席位（设计如此，`pane-switcher.slint` 注释「Picking is an assignment」），
   但 add-panel 列表的勾只表示「该席当前视图」，**不表示全局唯一**，容易误读成开关。
3. `Remove panel` 在只剩一个席位时禁用（`pane-removable`），实测未到该边界。

## 五、证据

`port/testdata/r138/`：`00-editor` 起始四席、`01` 误点、`02` add-panel 列表、`03` 新增 Library 席、
`05` 关菜单、`06` 席位下拉、`07` 误选 Inspector、`09` 复开菜单、`10` 换 Keyframes、`11` 再开下拉、
`12` 移除后（≡00）、`13` 复核、`14/15` 两条分割线、`16` 重启欢迎页、`17–20` 首帧不刷新、
`21` File 菜单（布局已恢复）、`22` 拖回、`23/24` 回默认。
