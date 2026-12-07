# 第六十九轮：M1 吞键归因与“补按下”修复（r76）

> 日期：2026-11-30（设备本地时间）· 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· 2880×1920
> 构建：SO 233,969,744 B `028384FC…` · HAP 421,973,530 B `E9AD0C0E…` · versionCode `1000086` · 证据 `port/testdata/r76/`
> 承接：`docs/64-Phase5-M1-剪贴板闭环与缩放链路定位.md` §五。官方 UI 资产 260 文件零改写。

## 一、结论

- **r74 的“Ctrl+=/- 未派发”不是快捷键表的问题，是平台少送一个按下。** 逐键实测：`=`(2058)、`-`(2057)、`w`(2039)、退格(2055) 只把**抬起**交到页面，按下在 ArkUI 到达页面之前就没了；`e`(2021) 连抬起都没有。`a / b / c / f / [ / , / o / 方向键` 按下抬起齐全。也就是说 chord 永远拼不出来，`zoom()`/`ripple` 当然一次都没执行。
- **修法在 HAP 的 ArkTS 转发层，不动官方前端**：记住本次按压已到过的键码，抬起时若集合里没有它，就用 `ts-1` 补一个按下再转发。与 r72 给 IME 退格做的补按是同一手法，本轮把它推广到所有键，并对“同一抬起被 XComponent 与输入框各送一次”按 `(键码, 时间戳)` 去重。
- **修复后本轮 6 类键位真机通过**：Ctrl+= ×2（`zoom_calls` 0→2、`timeline_spp` `-`→`0.0255`）、Ctrl+- ×2（回到 `0.0500`）、Shift+Backspace（片段 20→19、撤销回 20）、Up/Down 从播放头中段双向跳剪辑点、Q（`delete-left`，日志 `Trim a clip's start by +1.43 s`）、W（`delete-right`，日志 `Trim a clip's end by -0.41 s`）。整轮 `chord_calls=12`、`dispatch_calls=12`，无崩溃标记。
- **还剩三个键没落地，归属已量清**：Ctrl+E 整键不到（ArkTS 一行记录都没有）；Ctrl+W 只有 `W` 的抬起（`t=1 c=17`），按下被吞，且这一按之后界面退回欢迎页、应用随后退到后台，属窗口层语义；Ctrl+O 的按下/抬起都到了 ArkTS **并转发进 Rust**（`src=arkts type=0/1 code=2031`），但 `on_key_chord` 没被调用——断点在 Slint 侧消费，留待下一轮。
- 观测补充：本轮所有按键的 `src` 都是 `arkts`，**XComponent 的原生 key 回调一次都没有投递**。r71 记录的“双路去重”在本配置下实际只剩 ArkTS 一路，这解释了为什么补按只能落在 ArkTS 层。

## 二、为什么 r75 的结论不能沿用

r75 那轮读到的是假数据，两个原因：

1. `UiProbe.ets` 里 `hudTimer` 在 surface 建好 15 秒后把 HUD 收起来（`hudVisible = false`），而探针原本只能从无障碍树里读 HUD 文本；熄屏时整棵树也读不到。r75 的“`clips=0`、`chord_calls=0`”多数是关屏/收起后的空读数，最后一行的 `HUD unavailable` 就是这么来的。
2. r75 的点击落进了“选中文本片段 → 文本面板打开”的状态里，Shift+Backspace 的按下又被平台吞掉，两者叠加导致“键到了但没动作”的假象。

本轮把探针通道换掉了：`UiProbe.ets` 的 1 秒统计定时器除了原来的 `ime_requests=` 段，再把 `copy_calls=…` 到 `frames=` 之间的**探针段**写进系统日志：

```
uiProbe: probe copy_calls=0 … zoom_calls=2 timeline_spp=0.0255 chord_calls=2 … last_chord=ctrl+= last_action=zoom-in chord_gate=dispatch clip_count=20
```

读取变成 `hdc shell "hilog -x" | 取最后一行 probe`，不依赖屏幕、不依赖 HUD 是否显示、也不受 15 秒收起影响。`port/tools/keyboard76.ps1` 整轮都走这条通道。

## 三、逐键归因（r76 前置实验）

同一台设备、同一个工程、`uinput -K` 注入，一次一个键，读 `key_received / key_down / key_up` 的增量：

| 键 | OHOS 码 | 到达情况 | chord 结果 |
|---|---|---|---|
| `a` / `b` / `f` / `c` / `[` / `,` / 单按 `o` | 2017 / 2018 / 2020 / 2019 / 2059 / 2043 / 2031 | 按下 + 抬起 | 正常进 chord（`[` 与 `,` 落到 `unresolved`，符合无绑定） |
| `=` | 2058 | 只有抬起 | 修前拼不出 chord |
| `-` | 2057 | 只有抬起 | 修前拼不出 chord |
| `w` | 2039 | 只有抬起 | 修前拼不出 chord |
| 退格 | 2055 | 只有抬起 | 修前拼不出 chord（Shift+Backspace 因此永远不成立） |
| `e` | 2021 | 完全没有 | Ctrl+E 无法成立 |

ArkTS 侧的 `hilog` 是决定性证据：按 Ctrl+= 时只有一行 `key t=1 c=13`（`t=1` 是抬起，`c=13` 是 evdev 码，还没过 `key_code_from_arkts` 归一化）；Rust 侧 `input raw: src=arkts type=1 code=2058` 与之对应。按下侧两边都是零记录——所以丢在 ArkUI 把事件交给页面之前，跟 App 逻辑无关。

## 四、代码改动

### 4.1 HAP 转发层：补按下（`projects/entry/src/main/ets/pages/UiProbe.ets`）

- 新增三个状态：`pendingDown`（本次按压已到过按下的键码集合）、`lastUpCode` / `lastUpTs`（最近一次抬起的键码与时间戳）。
- `forwardKeyEvent` 里：`Down` 入集合；`Up` 时先按 `(键码, 时间戳)` 丢掉重复投递，再检查集合——不在集合里就用 `concatOhos.uiKeyEvent(KeyType.Down, code, ts-1)` 补一个按下，然后照常转发抬起。
- 原来只服务 IME 退格的补按分支合并进这条通用逻辑，退格不再单独分支；输入态的退格仍吞掉孤儿抬起，删除只发生一次。
- 补按的时间戳取 `ts-1`：与抬起不同 `type`，不会被 Rust 的 `LAST_KEY`（按 `type+code+ts` 判重）吃掉；同时补的按下排在抬起之前，修饰键还没释放，`ctrl+=` / `shift+backspace` 仍能取到修饰状态。

### 4.2 Rust 输入层：分源与原始记录（`port/engine/crates/concat-ohos/src/input.rs`）

- `key_event(src, …)` 增加来源参数：`native_key_event` → `src=native`，`arkts_key_event` → `src=arkts`。
- 入口先记一条 `input raw: src=… type=… code=…`，映射失败记 `input arkts unmapped: code=…`。这两行让“到了 Rust 没到 chord”和“没到 Rust”第一次能分开看。

### 4.3 取证脚本（`port/tools/keyboard76.ps1`，新增）

- 读数走 hilog 的 `probe` 段；每一步用断言卡住 `last_chord / last_action / chord_gate`，并用 `clip_count`、`zoom_calls`、`timeline_spp` 的增量证明确实改动了工程。
- 启动带重试（熄屏时 `aa start` 会静默失败，r76 第一次跑就踩到）；不开 HUD 热区（那个热点在时间线地板上，一点就清空选中）。
- 输出 `r76-keyboard-summary.txt` 与 13 张步骤截图。

### 4.4 构建

`cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`（9 分 33 秒）→ 复制到 `projects/prebuilt/libconcat_ohos.so` → `hvigorw assembleHap`（25 秒）。`hvigorw` 必须把 `DEVECO_SDK_HOME`、`JAVA_HOME` 与 JBR 的 `bin` 一起给到，否则 `SignHap` 报 `spawn java ENOENT`。

## 五、真机结果（r76）

| 快捷键 | 结果 | 观察 / 探针 | 证据 |
|---|---|---|---|
| Ctrl+= ×2 | 通过 | `chord=ctrl+=`、`action=zoom-in`、`gate=dispatch`；`zoom_calls` 0→2，`timeline_spp` `-`→`0.0255`；标尺 0→50s 占宽变短 | `r76-01-ctrl-equal-zoom-in.png` |
| Ctrl+- ×2 | 通过 | `chord=ctrl+-`、`action=zoom-out`；`timeline_spp` 回到 `0.0500` | `r76-02-ctrl-minus-zoom-out.png` |
| Shift+Backspace | 通过 | `chord=shift+backspace`、`action=ripple-delete`、`gate=dispatch`；`clip_count` 20→19，Ctrl+Z 回 20 | `r76-03-shift-backspace-ripple.png` |
| Up（播放头在 `00:00:02:00`） | 通过 | `chord=up`、`action=prev-edit`、`gate=dispatch` | `r76-05-up-prev-edit.png` |
| Down（同上位置） | 通过 | `chord=down`、`action=next-edit`、`gate=dispatch` | `r76-06-down-next-edit.png` |
| Q（选中 1 个片段） | 通过 | `chord=q`、`action=delete-left`；日志 `studio.edit: Trim a clip's start by +1.43 s (shortcut)` | `r76-07-q-delete-left.png` |
| W（选中 1 个片段） | 通过 | `chord=w`、`action=delete-right`；日志 `Trim a clip's end by -0.41 s (shortcut)` | `r76-08-w-delete-right.png` |
| Ctrl+E | 平台吞键 | `chord_calls` 12→12，ArkTS 无任何 `c=18` 记录 | `r76-09-ctrl-e.png`、`r76-13-ctrl-e-in-editor.png` |
| Ctrl+W | 平台吞键 + 窗口语义 | 只有 `key t=1 c=17`；补按后 chord 未落地；随后界面退回欢迎页、应用退到后台 | `r76-10-ctrl-w.png` |
| Ctrl+O | 未落地（待定位） | ArkTS 收到 `t=0/t=1 c=24`（拉开到 120ms 间隔、时间戳不同），Rust `raw` 也收到 `src=arkts type=0/1 code=2031`；`chord_calls` 12→12，`on_key_chord` 未调用 | `r76-11-ctrl-o.png`、`r76-17-ctrl-o-in-editor.png`、`r76-18-ctrl-o-spaced.png` |

对照项（同一轮同法注入，用于排除“Ctrl 组合整体不可达”）：Ctrl+R → `chord=ctrl+r`、`gate=unresolved`；Ctrl+A → `select-all`；Ctrl+C → `copy`；单按 `o` → `chord=o`、`gate=unresolved`。所以 Ctrl+O 的断点不是修饰键，也不是键码映射，而是 Slint 侧把这一对事件吃掉了。

统计：`chord_calls=12`、`dispatch_calls=12`、`blur_calls=6`、`selection_count` 在选中态为 1；`pid=15211` 存活，hilog 无 `Cpp Crash / FaultLogger / SIGSEGV` 标记。

## 六、边界

1. 补按下是 ArkTS 侧的兜底，不是修平台：真机上“按下被吞”的现象仍在，只是应用侧用抬起把它补回来。动作发生在抬起时，比正常按下晚一个抬指的距离。
2. 长按重复（`type=2`）不在这次补按的判断范围里；补按只对“这一次按压完全没见过按下”生效，长按产生的重复事件不改变结论。
3. 本轮工程沿用 r75 留下的未保存状态（20 个片段、已被 Q/W 修剪过两次），所以片段绝对值只用于增量比较，不作为“从 5 个起算”的证据。
4. `native` 一路本轮零记录，不能据此判定原生回调“坏了”；只说明当前焦点在 ArkTS 组件上时它不触发。r71 的双路去重逻辑保留，等下一次 XComponent 获得焦点的场景再验。
5. 探针只进 hilog 与 HUD，不进产品 UI；官方 `shortcuts` 语义未改，`settings` 页的键位表仍是唯一事实来源。

## 七、下一轮

1. Ctrl+O 定位：在 `app.slint` 的 `key-pressed` 入口加一条“到达窗口”的记录，与 `on_key_chord` 的 `chord_calls` 对照，一次构建即可分成“Slint 之前被吃”还是“字段焦点消费”。若是后者，先查 `slint-ime-input` 是否抢了焦点。
2. Ctrl+E 改走菜单“导出”入口取证（平台已证整键不到，`E` 连抬起都没有），在 M1 结论里按平台限制登记，并给出等价入口。
3. Ctrl+W 的窗口语义要确认：是系统把 Ctrl+W 当“关窗”，还是应用侧 `on_shortcut` 的 `start` 分支误判。若是前者，M1 不试图拦截，改在离开编辑器前做保存提示。
4. 换一个干净样例工程（或重新导入）再跑一遍 r76 脚本，把片段绝对数与文档对齐。
5. 把 `keyboard76.ps1` 接进 `regress.ps1`：hilog 读数 + 断言 + 截图三段一起跑，作为 M1 的日常回归。

> 以上 1–5 已由 r77 完成并定稿：Ctrl+O/W 归因为官方窗口级 KeyBinding、Ctrl+E 记平台限制并用标题栏导出按钮取证、干净工程复跑通过、`ui-regress.ps1` wrapper 已 PASS。见 `66-Phase5-M1-窗口级快捷键归属与干净工程复跑.md`。
