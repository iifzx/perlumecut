# 第六十六轮：字段内物理键盘输入修复与 M1 快捷键矩阵

> 日期：2026-11-30（设备本地时间）· 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· 2880×1920
> 构建：SO 234,150,312 B `FBDE89FC…` · HAP 422,096,108 B `40F721F3…` · versionCode `1000084` · 证据 `port/testdata/r72/`
> 承接：`docs/61-Phase5-M0-设置媒体验证与诊断日志.md` §十二。官方 UI 资产 260 文件零改写。

## 一、结论

- **字段内物理键盘输入已补齐**：新建工程名称、导出文件名两个 Slint `LineEdit` 均验证了小写、Shift 大写、CapsLock 大写与 Backspace 删除。
- 新建工程对话框：输入 `abc` + Shift+A + CapsLock+D 得到 `abcAD`；按一次 Backspace 得到 `abcA`，恰好删除一个字符。
- 大写修复来自 Rust 侧 `key_from_ohos(code, shift, caps_lock)`：字母键用 `shift ^ caps_lock` 决定大小写，Caps+Shift 互相抵消；CapsLock 状态在 `concat-ohos` 的 `KEY_CAPS_LOCK` 按下沿翻转，并经 `uiStats.key_caps_lock` 暴露。
- 字段聚焦时，平台有时会在 JS 之前吃掉 Backspace 的 down，只送 up；本轮在 ArkTS 侧把这种“只有 up、没有 down”的孤儿 Backspace **合成一次 down 并吞掉该 up**，避免重复删除。`ime_deletes=0` 说明删除走键盘事件路径，不是 IME `deleteLeft`。
- 已删除上一轮无效的 `onKeyPreIme` 实验（两处挂载与 `preImeKey()`），不再保留死代码。
- 快捷键矩阵完成 7 项本轮验证：Ctrl+A（选中 5 个标题）、Delete（删除 5 个片段）、Ctrl+Z（撤销恢复）、Space（播放）、Home/End（播放头）、Ctrl+S（保存 toast，4/4 事件）、Ctrl+,（打开设置）。
- 未通过/未决：Ctrl+E 与 Ctrl+W 的按下仍在系统层被吞（Ctrl+E 无任何回调，Ctrl+W 仅 release）；Ctrl+= 事件能到但时间线/预览无可观测缩放；Ctrl+D 未见可见副本；Ctrl+B、Ctrl+C/V 未系统验证。
- 本轮是 M1 键盘输入的“可用”里程碑，不是“完整快捷键矩阵认证”。

## 二、代码改动

### 2.1 Rust：大小写、CapsLock 与 IME 删除区间

`port/engine/crates/i-slint-backend-ohos/src/input.rs`：

- `key_from_ohos(code, shift, caps_lock)` 增加第三个参数；`2017..=2042` 字母按 `shift ^ caps_lock` 输出大小写，数字/符号仍按 Shift 映射。
- 新增 `CAPS_LOCK: AtomicBool`、`caps_lock()`、`set_caps_lock()`；`reset_stats()` 清零。
- `uiStats` 增加 `key_caps_lock={true|false}`，位于 `key_repeat` 之后。
- 新增 `ime_delete_backward_range(text, cursor, utf16_length)` 与 `ime_delete_forward_range(...)`，返回**相对光标**的 `Range<i32>`（如 `-1..0`、`0..3`），替代原先错误的绝对字节区间。
- 新增单测 `shift_and_caps_lock_produce_the_same_letter_case`、`ime_delete_replacement_range_is_relative_to_the_cursor`。

`port/engine/crates/i-slint-backend-ohos/src/lib.rs`：

- `ime_event` 的 `DeleteLeft` / `DeleteRight` 使用上述相对区间；修复 Slint 再把 replacement_range 叠加当前光标造成的越界与删除无效。

`port/engine/crates/concat-ohos/src/input.rs`：

- 引入 `caps_lock` / `set_caps_lock`，新增 `KEY_CAPS_LOCK = 2074`；按下且非 repeat 时翻转 CapsLock。
- 调用 `key_from_ohos(code, shift, caps_lock())`；`cargo fmt -p concat-ohos` 通过。

### 2.2 ArkTS：Backspace 孤儿 up 补偿

`projects/entry/src/main/ets/pages/UiProbe.ets`：

- 移除 `preImeKey()` 与 XComponent / 隐藏 TextInput 上的 `.onKeyPreIme(...)`；真机证明 `onKeyPreIme` 拦不住字段内 Backspace 的 down。
- `forwardKeyEvent` 新增 `imeBackspaceSeen`：
  - 收到 `keyCode === 14` 的 down：置位；
  - IME 激活（`imeActive`）时收到 Backspace up：若未见过 down，先 `concatOhos.uiKeyEvent(KeyType.Down, 14, event.timestamp - 1)` 合成一次按下；随后无论是否合成，都 `stopPropagation()` 并吞掉这个孤儿 up，避免同一按键被 Slint 处理两次；
  - 其它键路径不变，Escape 与 Ctrl/Alt/Meta 组合继续在 ArkTS 层消费。
- 结果：一次 Backspace 恰好删除一个字符；不再出现上一版“合成 down + 转发真实 up”导致删除两个字符的问题。

## 三、真机功能证据

### 3.1 字段内文本输入

- 新建工程对话框（`r72-newproject-abcAD.png`）：名称为 `abcAD`，证明 `abc` 小写、Shift+A 大写、CapsLock+D 大写均正确。
- 同一对话框按一次 Backspace（`r72-newproject-abcA.png`）：名称变为 `abcA`，只删除末尾 `D`。
- 导出文件名（`r72-export-abAD.png` / `r72-export-abA.png`）：先输入 `abc`、Backspace 得到 `ab`，再 Shift+A、CapsLock+D 得到 `abAD`；按一次 Backspace 得到 `abA`，导出路径预览同步从 `...abAD.mp4` 变为 `...abA.mp4`。
- HUD 统计（`r72-hud-key-stats.png`）：`key_received=23`、`key_down=11`、`key_up=11`、`key_caps_lock=true`、`ime_deletes=0`，`input_errors=0`，`present_fails=0`，`gl_surface_error=none`。另有探底样本出现 `key_down` 比 `key_up` 多 1，是平台只送 up 时合成 down 的预期结果；两条路径均已验证只删一个字符。
- 结论：Backspace 删除走键盘事件路径，不是 IME 删除；真实 down 到达时走原生分支，孤儿 up 时走补发分支，两种路径均只删一个字符；`key_caps_lock` 与 CapsLock 实际状态一致。
- 注：`r72-newproject-*` 采于同版本的前一构建（Backspace 状态重置分支尚未收紧）；最终 HAP 在导出字段再次复验 `abAD → abA`，并覆盖“真实 down 到达”时不再重复补发的路径。

### 3.2 快捷键矩阵

| 快捷键 | 结果 | 证据 |
|---|---|---|
| Ctrl+S | 通过：4/4 键事件，`项目已保存` toast，标题回到 `saved` | `r72-ctrl-s-save.png` |
| Ctrl+, | 通过：打开官方设置页 | `r72-ctrl-comma-settings.png` |
| Ctrl+A | 通过：时间线选中 5 个标题，右侧显示“正在编辑 5 个标题” | `r72-ctrl-a-select-all.png` |
| Delete | 通过：删除全部 5 个片段，时长归零、显示 `unsaved changes` | `r72-delete-selected.png` |
| Ctrl+Z | 通过：撤销恢复 5 个片段与 3s 时长 | `r72-ctrl-z-undo.png` |
| Space | 通过：开始播放，时间码到 `00:00:01:02`，按钮变暂停 | `r72-space-play.png` |
| Home | 通过：播放头回到 `00:00:00:00` | `r72-home.png` |
| End | 通过：播放头到 `00:00:03:00` | `r72-end.png` |
| 字段 Backspace | 通过：`abcAD → abcA`，一次一键 | `r72-newproject-abcA.png` |
| Shift / CapsLock | 通过：`abc` + Shift+A + Caps+D = `abcAD` | `r72-newproject-abcAD.png` |
| Ctrl+E | 未通过：按下无回调，导出对话框不打开 | `r72-ctrl-e-no-op.png` |
| Ctrl+W | 未通过（r71 结论延续）：仅收到 release，系统层吞按下 | r71 `ctrl-w.png` |
| Ctrl+= | 未决：键事件到达，但时间线/预览未观察到缩放变化 | r71 `zoom-in*.png` |
| Ctrl+D | 未决：选中 5 个标题后按 Ctrl+D，时间线仍为 5 个片段、无可见副本 | 本轮过程图 `w5.png`（未入正式证据） |
| Ctrl+B | 未验证：播放头在片段外，未构造有效分割位置 | — |
| Ctrl+C / Ctrl+V | 未验证 | — |

参照全表：`r72-shortcuts-reference.png`（官方设置“快捷键”页，含 Ctrl+Shift+Z、Shift+Del、F/Q/W/B/M/H/N/S、Ctrl+-、方向键、Up/Down 跳剪辑点等）。

## 四、构建与验证

- `cargo test -p i-slint-backend-ohos --lib`：12 passed / 0 failed（新增 2 个测试通过）。
- `rustfmt --check`：本轮改动的 `input.rs` 通过；`cargo fmt -p concat-ohos` 通过。仓库既有 `egl.rs` / `lib.rs` 格式差异未顺手改动。
- `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`：成功。
- HAP 构建：`hvigorw.bat --mode module -p product=default -p buildMode=debug assembleHap --no-daemon`，成功。
- SO：234,150,312 B，SHA256 `FBDE89FCFFA0646DD94C512D0E7EB0741694697958F187F9BDC8FBC98256B96F`。
- HAP：422,096,108 B，SHA256 `40F721F31437BF120111761FFEC1459F82B6FFA8300ED35F11288168C6C292D3`，versionCode `1000084`。
- HAP 内 `libs/arm64-v8a/libconcat_ohos.so` 与 `libs/arm64/libconcat_ohos.so` 均为 165,866,040 B；真机实际加载 `arm64-v8a` 条目，因此覆盖 `projects/prebuilt/libconcat_ohos.so` 才会生效。
- 官方资产：260 文件零 diff。

## 五、边界与未决

1. Backspace 补偿依赖“平台只送 up”的现状：若后续系统版本开始送 down，合成逻辑会走“已见 down”分支而不再补发，不会双删；若平台改为完全不送 up，则补偿失效，需要改走 IME `deleteLeft`。
2. Ctrl+E / Ctrl+W 的按下被系统层吞掉，应用侧无法通过 `onKeyPreIme` 或 ArkTS `onKeyEvent` 拦截；需评估是否接受为平台限制，或改由原生 XComponent `on_key` 在窗口层接收。
3. Ctrl+= 的事件已到达 Rust，但未观察到缩放效果；可能是焦点在时间线而非预览，或快捷键作用域为预览画布，需单独定位。
4. Ctrl+D 未见副本，可能被“保存”语义占用（按后标题变 `saved`），也可能复制到重叠位置不可见；需用“先移动播放头再复制”或检查工程 JSON 片段数确认。
5. 完整矩阵仍缺 Ctrl+B、Ctrl+C/V、Ctrl+Shift+Z、Shift+Del、F/Q/W/B/M/H/N/S、上下方向键跳剪辑点等；本轮只覆盖高频入口。
6. Ctrl+S 的 4/4 事件断言沿用 r71 脚本口径，本轮只做 toast 与标题的视觉复核；脚本 `port/tools/keyboard72.ps1` 已加入同样的 4 事件断言，可复跑。

## 六、下一轮

1. 先定位 Ctrl+D 与 Ctrl+= 的真实作用域：分别把焦点放到预览画布/时间线，读取 `key_*` 统计并检查工程 JSON 片段数。
2. 补齐 Ctrl+B、Ctrl+C/V、Ctrl+Shift+Z、Shift+Del 与字母工具键（F/Q/W/B/M/H/N/S）的矩阵，按“通过 / 平台吞键 / 焦点依赖 / 未实现”四类归档。
3. 评估 Ctrl+E / Ctrl+W 是否改由原生 XComponent `on_key` 在窗口层接收，避免继续依赖 ArkTS 焦点。
4. 进入 M2 媒体导入闭环前，先用 `port/tools/keyboard72.ps1` 在干净安装上复跑一次字段输入与 Ctrl+S 断言，确保补偿逻辑不回归。
