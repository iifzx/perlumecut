# 第六十五轮：设置/媒体页面验证、运行时日志与 GL 稳定性巡检

> 日期：2026-11-29 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· 2880×1920
> 构建：SO 234,094,632 B `106b0e5e…` · HAP 254,852,061 B `ad63c28c…` · 证据 `port/testdata/r65/`
> 承接：`docs/60-Phase5-M0-GL局部重绘实验否决.md`。官方 UI 资产 260 文件零改写。

## 一、结论

- 保持官方 Slint 1.18.1 与 Femtovg 全量直绘基线；未重新引入被否决的 `PartialRenderer` 或 vendor patch。
- 给 `concat-ohos` 增加仅保留最近 16 条日志的内存环形缓冲，并通过 `uiStats.log_tail` 暴露最近 6 条；不写沙箱外文件，不改变渲染路径。
- 真机确认“Create 后没有工程”是自动化误判：隐藏 HUD、等待输入法退出后点击 Create，成功创建并打开编辑器，项目状态为 `saved`，4 tracks / 0 clips。
- 设置页取得 6 张有效逐页证据：General、Appearance、Transcriber、Automation、Version、About。Shortcuts 与 Speech 旧图分别同 General、Appearance 完全重复，未计入通过项。
- 关于页仍显示 `Renderer=Skia`、`Graphics=none`，与实际 R1-GL/Femtovg 不符，登记为显示信息缺陷；Version 更新检查仍受设备 GitHub DNS 失败影响。
- 媒体分类批量点击证据被 Text & Captions 页面污染，不能作为媒体页通过证据；需用精确坐标重新采集。
- 30 分钟长稳因本轮用户时限未完成；改为 5 分钟 GL 稳定性巡检，结果见 §四。模态 16.7ms 性能门禁继续未完成。

## 二、代码改动

### 2.1 运行时日志环形缓冲

`port/engine/crates/concat-ohos/src/lib.rs`：

- 新增 `LOG_TAIL: Mutex<Vec<String>>` 与 `RingLog`，最多保留 16 条。
- `open_logging` 改用 `RingLog`，原日志输出目标不变。
- `ui_stats()` 增加 `log_tail=` 字段；空格替换为下划线，便于 HUD 单行展示。

`port/tools/stats.ps1`：

- `-Keys` 提取列表加入 `log_tail=`。

### 2.2 稳定性脚本修复

`port/tools/soak65.ps1`：

- 截图命令由不存在的 `snapshot_display` 改为 `uitest screenCap`。
- Home 键改用字面量 `Home`。
- 移除不稳定的 Settings 坐标点击，保留唤醒、回桌面、重启应用、HUD 统计与表面重建按钮。

## 三、真机功能证据

- 新建工程：`r65b-created.jpeg`，编辑器正常显示 Media、Preview、Timeline、Details。
- 编辑器运行时统计：`frames=1539`、`present_fails=0`、`input_errors=0`、`gl_binds=1`、`gl_surface=2880x1920`、`gl_surface_error=none`。
- 日志尾部确认工程打开：`project: opened Untitled project in 9.3 ms · 4 tracks, 0 clips, 0 µs`。
- 设置页联系表：`r65b-settings-contact-sheet.jpeg`；Shortcuts、Speech 两个重复旧图位置已明确标注，未冒充有效证据。
- 本轮早期 `r65b-media-*` 与部分 `r65b-settings-*` 为自动化过程文件，结论以本节列出的有效证据为准。

## 四、GL 稳定性巡检

- 脚本：`port/tools/soak65.ps1 -Minutes 5 -OutDir port/testdata/r65`。
- 日志：`port/testdata/r65/r65-soak-5min.log`。
- 会话中断前最后有效样本为 `t+267s`：同一 PID `63202`，`frames=521`、`present_fails=0`、`gl_surface_error=none`、`input_errors=0`；render p95 25ms、swap p95 4ms。
- 后台 PowerShell 进程随会话中断退出，未产出 `SOAK_DONE`，因此本次 5 分钟巡检记为“部分完成、无观测失败”，不记为完整通过。
- 30 分钟长稳未完成；模态 16.7ms 性能门禁继续未完成。

## 五、验证与构建

- `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`：通过。
- `cargo fmt -p concat-ohos -- --check`：通过。
- `cargo test -p i-slint-backend-ohos --lib`：8 passed / 0 failed。
- OHOS target 单测在 Windows 仅编译，不可执行（`os error 193`）。
- 官方资产：`TOTAL fork_files=260 diff_entries=0`。
- HAP 包内仅一份 `libs/arm64-v8a/libconcat_ohos.so`。
- 完整哈希：`port/testdata/r65/r65-hashes.txt`。

## 六、下一轮

1. 用有效 Settings 窗口精确补采 Shortcuts，八页联系表全部去重。
2. 从编辑器 Media 标签重新逐页验证 All media / Video / Audio / Images / Generated / Speech / Processed。
3. 修正关于页 Renderer/Graphics 展示信息，并复测 Version 网络失败提示。
4. 在无人值守条件下补做 30 分钟 GL 长稳；性能门禁仍单独跟踪脏区域/scissor 包装器方案。

---

## 七、r66 增补：关于页渲染器信息修正与设置八页证据

- 日期：2026-11-29；设备 `45P0225805000443`；证据 `port/testdata/r66/`。
- 修正 `concat::gpu` 的 OHOS 运行时信息槽：入口壳在 GL 初始化后注入 `Femtovg / OpenGL ES` 与真实 EGL/GL 描述；CPU 回退路径注入 `Slint Software` 与 `CPU rasteriser · OHNativeWindow`。系统信息页不再写死 `Skia` / `none`。
- GL 真机 About：`EGL OpenHarmony / 1.4 OpenHarmony EGL | Maleoon 920 / GL OpenGL ES 3.2 B312.c42a19c9862541c1979a8f370a4a3f75ec3ffb8d`。
- CPU 真机 About：`Slint Software` / `CPU rasteriser · OHNativeWindow`；验证后已恢复默认 GL。
- 设置八页有效证据齐备：General、Appearance 沿用 r65；Shortcuts、Speech、About 使用 r66 新截图；Transcriber、Automation、Version 沿用 r65。联系表：`r66-settings-contact-sheet.jpeg`。
- 构建：SO 234,098,720 B，SHA256 `86ba8a5e…`；HAP 254,856,252 B，SHA256 `fb29e5f3…`；包内仅一份 UI SO。
- `cargo fmt` 通过；backend host tests 8/8 通过；官方资产 260 文件零 diff。
- 最终 GL 运行样本：`present_fails=0`、`gl_surface_error=none`、`input_errors=0`、render p95 16.7ms、swap p95 2ms。样本仅 67 帧，不作为长稳或性能门禁通过证据。
- 媒体七页重采、30 分钟 GL 长稳、模态 ≤16.7ms 门禁仍未完成。

---

## 八、r67 增补：媒体七页重采与长稳脚本修复

- 日期：2026-11-29；设备 `45P0225805000443`；证据 `port/testdata/r67/`。
- 媒体栏有效证据齐备：All media、Video、Audio、Images、Generated（默认展开态）、Speech、Processed。联系表：`r67-media-contact-sheet-final.jpeg`；逐图哈希：`r67-media-hashes.txt`。
- 采集过程中确认 Generated 组折叠后可通过重启恢复默认展开态；最终 Speech/Processed 截图来自重启后的默认展开状态，未使用污染截图。
- 修复 `port/tools/soak65.ps1`：`OutDir` 统一为 Windows 绝对路径，避免 HDC 将正斜杠本地路径重复拼接；`dumpLayout`/文件传输增加 3 次重试与明确失败。
- 长稳采样改为前台连续执行：每分钟隐藏 HUD 后交替点击 All media / Video，再显示 HUD 读取统计；每 10 分钟模拟 surface 重建。避免 Home/前后台切换后原生输入未重绑导致 0 帧，也避免 HUD 覆盖层拦截媒体点击。
- 1 分钟冒烟测试取得 15 个真实 GL 帧、`present_fails=0`、`input_errors=0`；完整 30 分钟编辑器巡检通过：`SOAK_DONE minutes=30 iterations=26`，同一 PID `38926`，帧数 7→326，`present_fails=0`、`input_errors=0`、`gl_surface_error=none`，两次模拟 surface 重建（`surface_events=4`、`gl_binds=2`），frame p95 10.0ms / p99 12.5ms / jank 0.61%。原始日志 `r67-soak-30min.log`，汇总 `r67-soak-summary.txt`，最终截图 `r67-soak-final.png`。
- 长稳准备期间发现原生输入在多次生命周期切换后完全失效（应用内点击与 HUD 按钮均无响应，但桌面点击与按键注入正常）；重装同一 HAP 后输入恢复，最近工程打开且触摸统计正常。该问题登记为 M1 输入重绑缺陷。
- 该结果是稀疏交互稳定性通过（约每分钟一次媒体分类点击），不等同于持续 60fps 性能认证；模态 ≤16.7ms 门禁仍未完成。

---

## 九、r68 增补：PartialRenderer 复验否决与 M1 输入重绑修复

- 日期：2026-11-29；设备 `45P0225805000443`；证据 `port/testdata/r68/`。
- 复验确认 docs/60 §六的 `current_transform()` 归因成立：补齐 GL 变换跟踪、`ItemRendererFeatures` 与 core tracker 借用释放后，PartialRenderer 可连续运行，不再出现 r64 的停滞。
- 实现使用持久 RGBA8 FBO、官方脏区域计算、实际绘制仍走官方 `GLItemRenderer`；画面恢复后 `gl_partial_frames` 确实增长。中间黑屏已定位为 FemtoVG target 缓存导致未切回默认帧缓冲，改为显式 `set_render_target(Screen)` 后恢复。
- 最终单次脏区包围盒绘制仍为 modal-open render p95 25.0ms / jank 25.0%，idle p95 25.0ms / jank 13.33%；与稳定基线同量级，未达到 ≤16.7ms 门禁。按 docs/60 的保守原则**否决并移除**整套 Femtovg/core vendor patch，不在产品树保留半成品。
- M1 输入重绑：`reset_touch_state()` 在 attach、pause、surface destroyed、close 时清除残留触点 ID 与待派发指针队列；DOWN 被旧 ID 拒绝时计入 `input_dropped_down`，stats 暴露 `active_touch_id`。没有改成强制覆盖旧 ID，保留现有多指忽略语义。
- 入口线程增加 panic hook，panic 同时进入 hilog 与内存日志环形缓冲，避免再把 panic 误判为死锁。
- 真机 8 次 Home→前台循环后，原生触摸仍能打开新建工程弹窗；30 个指针事件全部派发，`input_dropped_down=0`、`active_touch_id=-1`、`input_errors=0`、`present_fails=0`、`gl_surface_error=none`。这是修复后的回归通过，不等于在修复前稳定复现了旧缺陷。
- 构建：SO 234,103,952 B `e9adb8d8…`；HAP 254,861,214 B `0ce05463…`；versionCode `1000081`；包内仅一份 UI SO。
- 验证：quick build 通过；fmt 通过；backend host tests 9/9；官方资产 260 文件零 diff。
- 边界：M0 模态性能门禁仍未完成；下一轮若要继续性能优化，应先针对全屏 dim 的静态背景缓存/分层方案做收益验证，不再直接重复接入 PartialRenderer。

---

## 十、r69 增补：静态背景缓存实验否决与稳定基线恢复

- 日期：2026-11-29；设备 `45P0225805000443`；证据 `port/testdata/r69/`。
- 在 Femtovg vendor renderer 中实验“最底层主界面缓存到持久 RGBA8 纹理、仅重绘上层弹窗”；官方 UI 260 文件保持零改写。
- 真机黑屏定位为离屏绘制后 FemtoVG 仍缓存 Image target，显式 `set_render_target(Screen)` 后恢复；该约束与 r68 FBO 黑屏归因一致。
- 直接 Rectangle、ComponentContainer 子树和递归识别均未可靠命中真实 Modal Rectangle；最终实验退化为“存在全屏上层节点即缓存”，有编辑器动态背景变旧风险。
- 缓存样本 render p95 可到 16.7ms，但 jank 为 5.0% / 7.32% / 19.23%；idle 样本 p95 25ms、jank 34.62%，未达到稳定 ≤16.7ms 且 jank <1% 的门禁。
- 按保守原则**否决并移除**产品树补丁；实验补丁与源码归档 `r69-femtovg-*.patch`、`rejected-femtovg-source/`，不保留半成品。
- 稳定 SO 恢复到 r68 同哈希 `e9adb8d8666c29576a156002bd99d4fce2767188be213c6676d7ea4655090583`；HAP 254,861,213 B `acb27150…`，versionCode `1000082`，包内仅一份 UI SO。
- 验证：quick build、fmt、backend host tests 9/9、官方资产 260 文件零 diff 均通过。
- 稳定包 8 次 Home→前台回归：136 帧，30 个指针事件全部派发，`input_dropped_down=0`、`active_touch_id=-1`、`input_errors=0`、`present_fails=0`、`gl_surface_error=none`。
- 边界：M0 模态性能门禁仍未完成；下一轮不再直接重复 PartialRenderer 或当前背景缓存方案，M1 可继续更长生命周期与多指回归。

---

## 十一、r70 增补：24 次生命周期与双指输入回归

- 日期：2026-11-29；设备 `45P0225805000443`；证据 `port/testdata/r70/`。
- 扩展 `port/tools/lifecycle68.ps1`：支持 24 次 Home→前台循环、6 轮 `uinput` 双指注入、每轮恢复单击，以及 `input_dispatched`、`input_dropped_down`、`active_touch_id`、`input_errors`、`present_fails`、`gl_surface_error` 断言。
- 修复验证脚本自身问题：HUD 顶层容器会拦截启动页点击；脚本改为按布局显式隐藏/显示 HUD，并增加应用启动等待、HUD 自动隐藏竞态重试和绝对路径证据输出。
- 单测扩展：同一触点状态测试覆盖“第二触点被拒绝→取消释放→新触点可接管”，避免只验证生命周期重置。
- 真机结果：24/24 次前后台切换后触摸均派发；6/6 轮双指均恰好拒绝 1 个第二触点 DOWN，随后恢复单击派发。最终 `input_received=369`、`input_dispatched=369`、`input_dropped_down=6`、`active_touch_id=-1`、`input_errors=0`、`present_fails=0`、`gl_surface_error=none`；353 帧，frame p95 12.5ms / p99 16.7ms / jank 0.85%。
- 稳定包未变：SO `e9adb8d8666c29576a156002bd99d4fce2767188be213c6676d7ea4655090583`；HAP 254,861,213 B `acb271504f13a4016ee813e482aa7428088574f06878845475eabb1b008d5de0`，versionCode `1000082`。
- 验证：backend host tests 9/9；本轮 `input.rs` 单独 `rustfmt --check` 通过；官方资产 260 文件零 diff。全仓 `cargo fmt --check` 仍报告既有 `egl.rs`/`lib.rs` 格式差异，本轮未顺手改动。
- 边界：这是原生输入状态机与生命周期回归通过，不等同于真实双指缩放手势功能认证；M0 模态 ≤16.7ms 门禁仍未完成。下一轮转 M1 键鼠/快捷键或真实双指缩放验证。

---

## 十二、r71 增补：原生键盘桥接与官方快捷键真机验证

- 日期：2026-11-29；设备 `45P0225805000443`；证据 `port/testdata/r71/`。
- `i-slint-backend-ohos` 新增键盘事件队列、OHOS keycode→Slint `Key` 映射、ArkTS Linux keycode→OHOS keycode 归一化、修饰键/重复键统计，以及生命周期重置时的合成修饰键释放。
- `concat-ohos` 注册 XComponent 原生 key callback，并新增 `uiKeyEvent` ArkTS 回退；两路事件按规范化后的类型/键码/时间戳去重。`UiProbe` 仅 IME 激活时允许隐藏 TextInput 聚焦，Escape 与 Ctrl/Alt/Meta 组合键在 ArkTS 层消费，普通文本键继续交给 IME。
- 真机自动回归：Ctrl+S 产生 4/4 键盘事件并触发 `project: saved Untitled project in 12 ms`；Ctrl+, 产生 4/4 键盘事件并打开官方设置页，随后可通过设置页关闭按钮返回编辑器。最终 `key_received=8`、`key_dispatched=8`、`input_errors=0`、`present_fails=0`、`gl_surface_error=none`。
- 键盘改动后的触摸回归：8/8 次 Home→前台循环触摸全部派发，2/2 轮双指均拒绝第二触点并恢复；最终 126/126 指针事件派发、0 运行错误。
- 构建：SO 234,145,200 B，SHA256 `58c44ac5a553cb8b3db651bf997f7274ac1ee389a4c3bdc484a35c25aaee394a`；HAP 254,883,941 B，SHA256 `cb4350b3f7eb0023f6d0d05583b5201f05d6f245ea54e26ace556b5f7b9709be`，versionCode `1000083`，包内仅一份 UI SO。
- 验证：backend host tests 10/10；本轮 Rust 输入文件 `rustfmt --check` 通过；官方资产 260 文件零 diff。
- 边界：设备对 `uinput` 注入的 Linux ESC 按系统 Back 处理，无法用当前注入手段验证 Escape 只关闭弹窗；Ctrl+E 未进入应用回调，疑似系统/输入法保留。完整快捷键矩阵、外接键盘重复键和字段内文本输入仍待扩展。M0 模态 ≤16.7ms 门禁仍未完成。
- 下一轮：优先补 M1 快捷键矩阵与字段内物理键盘输入，或进入 M2 媒体导入闭环；不再回到已否决的弹窗缓存方案。
