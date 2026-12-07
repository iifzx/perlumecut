# 第七十轮：M1 窗口级快捷键归属与干净工程复跑（r77）

日期：2026-11-30
上一轮：`65-Phase5-M1-吞键归因与补按下修复.md`（r76，50 项里 42 直达、8 需要绕）
验收条件：仍在真机 HarmonyOS PC 上跑官方 `app.slint` 前端；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据全部落盘。本轮把 r76 留下的三个尾巴（Ctrl+O 断点、Ctrl+E 整键不到、Ctrl+W 的窗口语义）用探针定位，并用新建的干净工程把片段绝对数复跑一遍。

## 一、结论先说

1. **Ctrl+O 不是被 Slint "吃掉"，而是官方窗口级 KeyBinding 先执行。** 真机 `menu_calls 8→9`、`last_menu=open`、`chord_calls 11→11`：键到了 Rust，窗口级绑定命中并派发 `open`；随后 `start.rs::open()` 调 `platform::pick_folder()`（`pick_folder_calls 0→1`），但 `platform_ohos::pick_folder` 目前是返回 `None` 的桩，所以界面没有任何选择器。键盘链路是完整的，缺的是平台目录选择钩子（U2.1）。
2. **Ctrl+W 是应用自己的 close-project，不是系统关窗。** 真机 `menu_calls 9→10`、`last_menu=close-project`、`chord_calls` 不动；按下后立即回到欢迎页，应用仍在前台（r77-10/11）。r76 记的"窗口语义/退到后台"要修正：那是脏工程 + 脚本/息屏叠加出来的现象。
3. **Ctrl+E 的 E 整键不到，但导出功能本身可用。** 标题栏"导出"按钮打开的是官方完整导出对话框（分辨率/帧率/编码器/码率/10-bit/目标位置/Movies 路径/摘要/导出·~3 MB），只是没有一条能到应用的键。快捷键表里应把它记成"平台限制 + 等价入口"，不再追补按下。
4. **干净工程复跑通过。** 新建 `r66chc`（0 媒体、1 个 3 s 文本片段）后：Ctrl+D `1→2`、Ctrl+Z 回 `1`；Shift+Backspace `1→0`、Ctrl+Z 回 `1`；Up/Down 在 2 s 处双向；Ctrl+=/Ctrl+- 双向（`timeline_spp 0.0255↔0.0500`、`zoom_calls 2→4`）。绝对片段数与文档一致，不再依赖 r76 那个 20 片段的脏工程做增量。
5. 本轮只改了 `concat/src/probe.rs`、`concat/src/lib.rs` 的菜单入口、`concat/src/platform_ohos.rs` 的 pick_folder 桩；**官方前端资产 260 文件仍零 diff**。

## 二、r76 的 Ctrl+W 结论怎么修正

r76 的现场是"20 片段、选中 0、文本面板开着"的脏状态。按 Ctrl+W 后它先回欢迎页，紧接着窗口被切到后台，于是记成"系统窗口语义"。

r77 在干净工程上复跑，步骤与判定分开：

| 观测 | r76（脏工程） | r77（干净工程） |
|---|---|---|
| `chord_calls` | 不动 | 不动（11→11） |
| 窗口绑定 | 未测 | `menu_calls 9→10`，`last_menu=close-project` |
| 界面 | 回欢迎页后退后台 | 立即回欢迎页，应用仍前台 |
| 再 `aa start` | — | 仍是欢迎页（`chord_gate=start`） |

结论：Ctrl+W 在非 macOS 上就是 `app.slint` 的 `Control+W → app-menu-selected("close-project")`，先把工程保存关闭、回欢迎页；r76 的"退后台"是外部状态（息屏/窗口切换），不是这个键的语义。

## 三、机制与改动点

### 3.1 为什么 Ctrl+O / Ctrl+W 永远不进 `on_key_chord`

官方 `app.slint` 的键盘 `FocusScope` 里，窗口级 `KeyBinding` 比 `key-pressed` 先匹配：

- `Control+O` → `root.app-menu-selected("open")`（启动页也启用）——约 1560 行
- `Control+W` → macOS 是 `close-window`，其他平台且不在启动页是 `close-project`——约 1580/1588 行

所以这两条键的 `chord_calls` 不动是**设计使然**，不是漏事件。r76 把它们记成"待归因"是对的，本轮把归因补上。

### 3.2 探针扩展（只加字段，不改 UI）

- `probe.rs` 新增 `MENU_CALLS`、`LAST_MENU`、`PICK_FOLDER_CALLS` 三个原子/锁，新函数 `note_menu(action)`、`note_pick_folder()`；`stats()` 在 `chord_gate` 之后输出 `menu_calls`、`last_menu`、`pick_folder_calls`。原有字段顺序不动，ArkTS 的 `copy_calls=` → `frames=` 抽段照旧能取到。
- `lib.rs` 的 `on_app_menu_selected` 闭包第一行记 `note_menu(action)`。菜单行、快捷键派发、窗口绑定三条入口都会经过这里，`last_menu` 因此能区分 `open` / `close-project` / `zoom-in` / `undo`。
- `platform_ohos::pick_folder` 先 `note_pick_folder()` 再返回 `None`。这样"键到了没有""绑定命中了没有""平台钩子到了没有"三件事可以在一条探针里分开看。
- 单测断言随之补三条（`menu_calls=1`、`last_menu=open`、`pick_folder_calls=1`）。主机侧 `cargo test` 本轮被 Windows GNU 工具链缺 `dlltool` 挡住（环境问题，见 §六），设备侧证据不受影响。

### 3.3 Ctrl+O 的完整链路

```
uinput Ctrl+O
  → ArkTS onKeyEvent → forwardKeyEvent → Rust raw input（r76 已证按下/抬起都到）
  → app.slint KeyBinding Control+O（先于 key-pressed）
  → app-menu-selected("open") → lib.rs on_app_menu_selected → probe note_menu("open")
  → Msg::Start(StartMsg::Open) → start.rs open()
  → platform::pick_folder() → platform_ohos 桩 note_pick_folder() → None
  → after_dialog(None) → 无界面变化
```

所以 r76 的"Ctrl+O 已到 Rust 但未到 chord —— Slint 侧消费"可以定稿为：**窗口绑定按官方设计消费，并已派发到 open；真正的断点是平台目录选择器没接**。M1 记平台限制，M2 接 `DocumentViewPicker` 后这条键自然复活。

### 3.4 Ctrl+E 的边界

r76 已测：`Ctrl+E` 的按下/抬起里 E 的 code 一次都不出现（`e` 整键不到，modifier 只有一个 `t=1 c=17`）。补按下的前提是"收到按下、丢了抬起"或"收到抬起、丢了按下"，一个从未出现的键补不出来。因此：

- 快捷键表：Ctrl+E = 平台限制（E 整键不到）。
- 等价入口：标题栏"导出"按钮（本轮取证）/ `文件 → 导出` 菜单行。
- 导出对话框能力不受影响；真正导出到 Movies 仍属 M2（本轮只验入口与对话框）。

## 四、真机结果（r77，版本 1000087）

设备：HarmonyOS PC，`uitest screenCap` 1586×1057 逻辑、点击坐标 2880×1920 物理（1.816×）。

| # | 键 | 观测（探针） | 界面 | 判定 |
|---|---|---|---|---|
| 1 | 单选 + Ctrl+= | `clip_count=1 sel=1 zoom=2 spp=0.0357` | 片段选中 | 干净基线 |
| 2 | Ctrl+D | `last_chord=ctrl+d action=duplicate clips=1→2` | 时间线两段、总长 6 s | 直达 |
| 3 | Ctrl+Z | `clips=2→1` | 回到一段 | 直达 |
| 4 | Shift+Backspace | `action=ripple-delete clips=1→0` | 时间线空、总长 0 | 直达 |
| 5 | Ctrl+Z | `clips=0→1` | 恢复 | 直达 |
| 6 | Up / Down（2 s 处） | `up=prev-edit`、`down=next-edit` | 播放头 2 s→0→3 s | 直达 |
| 7 | Ctrl+- ×2 | `action=zoom-out zoom_calls 2→4 spp 0.0255→0.0500` | 时间线拉远 | 直达 |
| 8 | Ctrl+O | `chord 11→11 menu 8→9 last_menu=open picker 0→1` | 无变化（桩） | 窗口绑定 + 平台缺钩子 |
| 9 | Ctrl+E | `chord 11→11 menu 9→9` | 无变化 | 平台整键不到 |
| 10 | 标题栏导出按钮 | `chord 11→11`、menu 不动 | 官方导出对话框完整打开 | 等价入口可用 |
| 11 | Ctrl+W | `chord 11→11 menu 9→10 last_menu=close-project` | 立即回欢迎页，前台 | 应用关工程 |
| 12 | 关后 `aa start` + Ctrl+= | `chord_gate=start` | 仍欢迎页 | close-project 生效 |

补充：本轮 `blur_calls 0→6`（点时间线/关面板时清焦点），`focus_typing=0`，`sheet_open` 相关没再挡快捷键；`dispatch_calls 10`，`chord_calls 12`。

## 五、干净工程复跑的绝对数

工程：`r66chc`，1920×1080/24 fps，4 轨、0 媒体、1 个文本片段（3 s）。新建后未导入媒体，只放官方"Title"文本预设——这样片段数、时长、轨道都是确定值，不依赖旧工程。

| 操作 | 文档期望 | 实测 | 差异 |
|---|---|---|---|
| 初始 | 1 片段 / 3 s | `clip_count=1` / 总长 3 s | 0 |
| Ctrl+D | 2 片段 / 6 s | 2 / 6 s | 0 |
| Ctrl+Z | 1 / 3 s | 1 | 0 |
| Shift+Backspace | 空 / 0 s | `0` | 0 |
| Ctrl+Z | 1 / 3 s | 1 | 0 |
| Ctrl+O | 打开项目入口 | 绑定命中、钩子 None | 平台限制 |
| Ctrl+W | 回欢迎页 | 回欢迎页、前台 | 0 |

## 六、构建、脚本与证据

- 设备 SO：`libconcat_ohos.so` **233,970,976 B**，SHA256 前 8 位 **C6F2107F**。
- HAP：`entry-default-signed.hap` **421,971,640 B**，SHA256 前 8 位 **6AB9E1CB**，`versionCode 1000087`。
- 官方资产核对：`ui 82 + locales 26 + cards 107 + text-presets 45 = 260` 文件，`diff=0`。
- 新脚本 `port/tools/keyboard77.ps1`：干净工程矩阵 + 窗口绑定探针 + 导出按钮取证；截图 13 张、summary/log/steps 各 1。
- 新脚本 `port/tools/ui-regress.ps1`：UI 键盘回归入口，跑 `keyboard77`（可换 `keyboard76`），校验 `KEYBOARD77_DONE` 与官方资产零 diff；像素/PSNR 仍归 `regress.ps1`，两者分开。本轮已实跑通过：`UI_REGRESS_PASS suite=keyboard77 out=port/testdata/ui-regress/20261130-190930`，该目录里是机器判定的干净 summary。
- 证据目录 `port/testdata/r77/`（主跑）与 `port/testdata/ui-regress/20261130-190930/`（wrapper 复跑）：
  - `r77-00-base.png`（干净工程、1 片段）
  - `r77-01-clean-select.png`
  - `r77-02-ctrl-d-duplicate.png`（两段/6 s）
  - `r77-03-ripple-empty.png`（空/0 s）
  - `r77-04-up-down.png`
  - `r77-05-ctrl-minus.png`
  - `r77-06-ctrl-o.png`（无变化，探针在 summary）
  - `r77-07-ctrl-e.png`
  - `r77-08-export-dialog.png`（官方导出对话框）
  - `r77-09-editor-after-export.png`
  - `r77-10-ctrl-w.png` / `r77-11-after-ctrl-w.png`（欢迎页、前台）
  - `r77-12-welcome-after-ctrl-w.png`
  - `r77-keyboard-summary.txt` / `r77-keyboard.log`
- 稳定性：无 `Cpp Crash` / `FaultLogger` / `AppRecovery` / `SIGSEGV` 标记，进程存活（pid 40615）。

### 6.1 本轮踩的坑：设备熄屏

第一次跑脚本时 `Ctrl+=` 落在 `chord_gate=start`，截图是桌面：设备默认熄屏时间很短，脚本跑到一半熄屏，`power-shell wakeup` 唤醒后落在桌面，后面的键全进了启动器。修法：`StartApp` 开头 `power-shell timeout -o 600000`（10 分钟），再 force-stop/start。这条必须保留在脚本里，否则长矩阵必挂。

### 6.2 主机单测

`cargo test --profile quick -p concat --lib probe::` 在 Windows GNU 工具链下报 `error calling dlltool 'dlltool.exe': program not found`，`windows-*` / `libloading` 编译失败——这是本机缺 MinGW `dlltool`，不是代码问题。设备侧探针与断言已经覆盖本轮新增字段；补 `dlltool` 或在 DevEco 自带终端里跑，单测即可恢复。

## 七、边界与没做的事

1. Ctrl+O 只在"键 → 绑定 → 钩子"三段取证，**没有目录选择器 UI**；在 M2 接上 `DocumentViewPicker` 前，不能写"Ctrl+O 可用"。
2. 导出按钮只验证对话框打开，**没有真的点"导出"**；编码/落盘/媒体库入库属 M2。
3. 干净工程只有 1 个文本片段，没有媒体/音频；复制/粘贴、音频、字幕、转场等键仍以 r76 的 20 片段工程为准。
4. Ctrl+W 的保存语义只验证到"回欢迎页"，没有断电/强杀验证落盘完整性。
5. `menu_calls` 会把快捷键派发（如 `zoom-in`、`undo`）和窗口绑定一起计数，所以判读必须同时看 `last_menu` 和 `chord_calls`，不能只看增量。
6. 官方资产零改写仍是硬约束；本轮没有为了埋点在 `app.slint` 里加任何记录，所有归因都在 Rust 侧完成。

## 八、下一轮（r78）建议

1. **U2.1 接平台钩子**：`platform_ohos::pick_folder` 用 `DocumentViewPicker`（或系统文件选择器）实现；Ctrl+O、开始页"打开项目"、文件菜单三处一起复活。这是 M1 最后一条真限制。
2. **导出落盘**：标题栏导出 → 对话框 → `导出` 按钮 → encoder 写 Movies → 媒体库可见；补 `export` 的探针（`export_calls`、`last_export_path`）和失败提示。
3. **UI 回归固定化**：`ui-regress.ps1` 本轮已 PASS（`testdata/ui-regress/20261130-190930`）；下一步把 `keyboard77` 的干净工程造法抽成 `make-clean-project.ps1`（新建 + Title 预设），避免每次手点。
4. **剩余键清尾**：Ctrl+Q / Alt+F,E,V / F10 / Tab,Shift+Tab / Escape 的窗口语义；仍按"键 → ArkTS → Rust raw → 门"四层记录。
5. **资产与字体**：确认新包仍零 diff；如果要动 `app.slint` 的 KeyBinding，必须先登记偏离并在 `official-assets.ps1` 白名单里说明，不能默默改。
