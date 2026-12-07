# 第五十六轮：M0 输入门 —— XComponent 触摸/鼠标/滚轮接入官方 Slint（v72）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000069`（HAP `42846170…`，254,234,055 B）· 证据：`port/testdata/r56/`
> 承接：docs/52 §七第 1 条。官方 `concat 0.2.12` 前端零改写。

## 一、结论

- `OH_NativeXComponent` 的触摸、鼠标、滚轮回调已接入 Slint `WindowEvent`。
- 触摸单击、拖动和鼠标滚轮均进入 Rust 输入队列，并由 Slint 事件循环线程分发。
- 官方 “New project” 按钮可点击；随后点击 “Create” 成功创建空工程并进入官方编辑器。
- 最终包输入错误数为 0；点击分发延迟 8.174 ms，拖动最大分发延迟 22.366 ms。
- 官方 `ui/`、`locales/`、`text-presets/`、`cards/` 共 260 个文件仍逐字节一致。

## 二、接入方式

### 2.1 ArkUI / NAPI

- `projects/entry/src/main/ets/pages/UiProbe.ets` 的 XComponent 增加
  `libraryname: 'concat_ohos'`。这是关键：未设置库名时，ArkUI 不会向原生模块注入
  `__NATIVE_XCOMPONENT_OBJ__`，后续 `napi_unwrap` 必然失败。
- `concat-ohos` 增加 `#[napi(module_exports)]` 钩子，在 NAPI 模块注册阶段直接从原始
  `exports` 捕获 XComponent 原生对象。
- ArkTS 只在初始化时调用一次 `uiAttachInput()`；后续触点不经过 JS/NAPI。
- 诊断 HUD 的所有节点设置 `HitTestMode.None`，显示期间也不拦截产品触摸；6 秒后自动隐藏。

### 2.2 原生回调

`port/engine/crates/concat-ohos/src/input.rs`：

- `dlopen("libace_ndk.z.so")` 获取 XComponent 与 ArkUI 输入 API，避免 NDK 链接桩问题。
- 注册 `DispatchTouchEvent`、`DispatchMouseEvent` 与 axis 回调。
- 单指活动 ID 用原子 CAS 管理；第二个触点暂忽略，取消事件结束当前触点。
- 触摸坐标按物理像素处理；鼠标与滚轮坐标按逻辑像素处理。
- 鼠标滚轮角度增量按 `value / 2` 转成 Slint 逻辑像素；触控板保持像素增量。

### 2.3 Slint 事件循环

`port/engine/crates/i-slint-backend-ohos/src/input.rs` 与 `src/lib.rs`：

- 原生回调只做坐标/事件类型转换并追加到 `Mutex<VecDeque<_>>`，不触碰 Slint 线程局状态。
- `Condvar` 唤醒事件循环；循环在 UI 线程 drain 后调用 `Window::dispatch_event`。
- 物理坐标除以 `scale_factor`；逻辑鼠标/滚轮坐标不再除。
- `uiStats()` 增加 received/dispatched/down/move/up/cancel/wheel/errors 与 last/max 延迟。

## 三、真机结果

| 项 | 结果 | 证据 |
|---|---|---|
| v71 点击基线 | `click 200 95` 前后截图 SHA256 完全相同 | `r56-v71-*.jpeg`、`r56-baseline.txt` |
| v72 最终点击 | received=2 / dispatched=2 / down=1 / up=1 / errors=0 | `r56-v72-final2-click-hud.jpeg` |
| 点击延迟 | last=8174 us，max=9973 us | 同上 |
| 点击结果 | 官方 New project 对话框打开 | `r56-v72-final2-modal.jpeg` |
| 拖动 | received=34 / dispatched=34 / move=30 / errors=0 | `r56-v72-drag-stats.jpeg` |
| 拖动最大延迟 | 22366 us | 同上 |
| 鼠标滚轮 | received=12 / dispatched=12 / wheel=2 / errors=0 | `r56-v72-wheel-stats.jpeg` |
| 滚轮最大延迟 | 64217 us（单次峰值） | 同上 |
| 空工程导航 | New project → Create → 官方编辑器四区正常显示 | `r56-v72-editor3.jpeg` |
| 稳定性 | 交互完成后 pid `60964`，60 秒复查仍存活 | `r56-results.txt` |
| 官方资产 | 260 files，diff bytes=0 | `r56-official-assets-check.txt` |

最终干净启动页 SHA256：
`df61e2fe63c075b396f57b328d158a2e2320c6640561228687cda8b75e7aefa9`。

## 四、构建与包体

- `cargo test -p i-slint-backend-ohos --lib`：2 passed / 0 failed。
- OHOS `cargo check` 与 quick build：通过。
- 未 strip SO：233,038,432 B，SHA256 `faa3a2e1…`。
- HAP 内 stripped SO：165,280,168 B，SHA256 `ca5fa5c7…`。
- HAP：254,234,055 B，SHA256
  `42846170dfa5d21bb4b710e8589c19b38e0bce6e947b41f57a248ba891732a9b`。
- HAP 构建：`BUILD SUCCESSFUL in 17 s 463 ms`。

## 五、边界

1. **键盘、中文 IME、surface 生命周期**仍未接入。
2. **长按合成右键、双指缩放**尚未实现；当前只跟踪一个活动触点。
3. 滚轮回调已验证，但当前 New project 对话框没有可滚动溢出内容，未验证可见滚动位移。
4. 延迟统计是 last/max，不是 p50/p95/p99；滚轮测试出现一次 64.2 ms 分发峰值。
5. 系统信息仍显示 Linux，cpal 仍使用 null host。

## 六、下一轮

1. IME：记录 Slint `InputMethodRequest` 时机，接 ArkUI 输入法，验证 3 个汉字输入。
2. surface 变化/销毁 → `request_quit` + 重建，补 NAPI 生命周期状态机。
3. 输入延迟与滚动/拖动帧时间 p50/p95/p99、jank 比例。
4. 修正 OHOS 系统信息与音频输出桥接。

## 七、证据清单

`port/testdata/r56/`：

- `r56-results.txt`：最终构建、输入、导航、稳定性汇总。
- `r56-v72-final2-start.jpeg` / `r56-v72-final2-modal.jpeg`：最终包干净截图。
- `r56-v72-final2-click-hud.jpeg` / `r56-v72-drag-stats.jpeg` /
  `r56-v72-wheel-stats.jpeg`：输入计数 HUD。
- `r56-v72-editor3.jpeg`：官方空工程编辑器。
- `r56-cargo-test.txt` / `r56-build-so-final.txt` / `r56-build-hap-final2.txt`：构建日志。
- `r56-so-sha256.txt` / `r56-hap-sha256.txt` / `r56-hap-size.txt`：最终哈希与体积。
- `r56-official-assets-check.txt` / `r56-official-assets-diff.txt`：260 个官方资产零差异。
- `r56-v72-attempt1.txt` / `r56-hilog-attempt4.txt`：首次未设置 `libraryname` 的失败与修复证据。
- `r56-hilog-final.txt`：最终交互后的 hilog，未发现 RuntimeError、CppCrash、Fatal signal 或输入注册错误。
