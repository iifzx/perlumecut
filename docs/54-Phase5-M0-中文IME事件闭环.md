# 第五十七轮：M0 中文 IME 事件闭环与字形阻塞（v73）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000070` · HAP `2db45f32…`，254,295,212 B · 证据：`port/testdata/r57/`
> 承接：docs/53 §六第 1 条。官方 `ui/`、`locales/`、`text-presets/`、`cards/` 260 个文件零改写。

## 一、结论

- Slint `InputMethodRequest`、ArkUI `InputMethodController.attach`、系统键盘、中文候选提交、退格已打通。
- 中文 Unicode 真实进入官方 Slint 文本模型：`红` 的 codepoint 32418；`鸿蒙和` 使文本长度 18→21、光标 17→20。
- **仍未通过可见输入验收**：Slint 软件渲染器不显示中文提交字形，只显示拉丁文字。字形问题已定位为独立阻塞项，不能把事件闭环误报为完整通过。
- 6 项后端单元测试通过；最终 HAP 全量构建成功；最终包真机键盘冒烟通过。

## 二、实现

### 2.1 Slint OHOS 后端

- `i-slint-backend-ohos` 新增 `OhosWindow`，实现 `WindowAdapterInternal::input_method_request`。
- `Enable/Update/Disable` 转成 ArkTS 回调；字节光标偏移转换为 UTF-16，逻辑光标矩形乘以 `scale_factor`。
- `WindowEvent::internal(InternalKeyEvent)` 承接组合串、提交、删除、移动、回车与选择。
- 删除范围按 Unicode scalar 边界计算，不拆分中文或代理对；新增 UTF-16、中文、emoji 删除边界测试。

### 2.2 NAPI / ArkTS

- `concat-ohos` 新增 `uiAttachIme/uiDetachIme/uiImeEvent`，NAPI 线程安全回调把 Slint 请求送到 ArkTS。
- 隐藏 `TextInput` 只负责焦点绑定；`InputMethodController.attach` 负责系统键盘。
- `setPreviewText/finishTextPreview` 在 attach 前注册；`insertText/deleteLeft/deleteRight/moveCursor/selectByRange/handleExtendAction` 在 attach 成功后注册。
- 中文候选通过 preview→finish/insert 提交到 Slint；退格走删除范围事件。

### 2.3 字体

- 官方 UI 启动前调用 `register_fonts()`，并显式注册设备简体中文与 Noto CJK 字体。
- HUD 已确认 `register 16 faces; 206 families; SC=true`，但 software renderer 仍输出空白中文。

## 三、真机结果

| 项 | 结果 | 证据 |
|---|---|---|
| 官方启动页 | 正常 | `r57-final-start.jpeg` |
| New project → 名称字段 | 系统键盘弹出 | `r57-final-keyboard.jpeg` |
| 中文 codepoint | 32418 = U+7EA2 `红` | `r57-trace.jpeg` |
| 三字提交 | 文本 18→21，光标 17→20，ime_chars=3 | `r57-chinese-visible2.jpeg` |
| 退格 | 文本 21→18，光标恢复 | `r57-backspace.jpeg` |
| 中文可见性 | **失败，字形空白** | `r57-name-crop2.png` |
| 最终进程 | pid 1229 | `r57-pid.txt` |
| 官方资产 | 260 files，diff bytes=0 | `r57-official-assets-*.txt` |

## 四、构建

- `cargo test -p i-slint-backend-ohos --lib`：6 passed / 0 failed。
- OHOS SO：233,087,584 B，SHA256 `a9577654a5fb89707f4ed90ae98d8843fb218a37011a0dffa8a298bcf8a09e71`。
- HAP 内 stripped SO：165,314,680 B。
- HAP：254,295,212 B，SHA256 `2db45f3296b71212531d8fc1684bb1ef299c054c3447c32ec1691e5503b22d2c`。
- HAP：`BUILD SUCCESSFUL`。

## 五、边界与下一轮

1. **第一优先：CJK 字形回退**。文本模型与 IME 已正确，问题在 fontique/Slint software renderer 的字形选择；需用最小 TextInput 渲染用例分别验证系统字体、显式注册字体和 fallback query。
2. surface 变化/销毁重建、键盘/IME 生命周期状态机仍未完成。
3. 长按右键、双指缩放未实现。
4. 延迟统计仍为 last/max；后续补 p50/p95/p99 与 jank。
5. OHOS 系统信息与音频输出桥接未修正。

## 六、证据

`port/testdata/r57/`：

- `r57-results.txt`：最终结果与阻塞说明。
- `r57-final-start.jpeg` / `r57-final-keyboard.jpeg`：最终包冒烟。
- `r57-trace.jpeg` / `r57-chinese-visible2.jpeg` / `r57-name-crop2.png`：中文 codepoint、文本长度与空白字形。
- `r57-backspace.jpeg`：中文退格回归。
- `r57-cargo-test-final.txt` / `r57-build-so-final.txt` / `r57-build-hap-final.txt`：最终构建。
- `r57-so-sha256.txt` / `r57-hap-sha256.txt` / `r57-pid.txt`：最终哈希与进程。
- `r57-official-assets-diff.txt` / `r57-official-assets-count.txt`：官方资产零差异。

## 七、后续修复验证（v74，2026-11-28）

- **根因**：官方 `concat` 编译产物内嵌了仅覆盖拉丁字符的 Hanken `BitmapFont`。OHOS software renderer 优先匹配 bitmap 字体，因此文本永远不会进入 Parley 的矢量字体覆盖度回退；fontique 注册、CJK fallback 链和 swash 光栅化本身均正常。
- **修复**：新增 `port/engine/patches/i-slint-renderer-software`，在 OHOS 目标上跳过 `register_bitmap_font`，统一使用已注册的矢量 Hanken 与系统/内置 CJK fallback。官方 `ui/`、`locales/`、`text-presets/`、`cards/` 仍为零改写。
- **验证**：`cargo test -p i-slint-backend-ohos --lib` 6 passed / 0 failed；OHOS SO 与 HAP 构建成功；真机通过同一 `uiImeEvent` 提交路径输入“红鸿蒙和”，四个汉字清晰可见，输入错误为 0，最终进程稳定存活。
- **最终包**：versionCode `1000071`；SO 233,270,776 B，SHA256 `5aef8cef…`；HAP 内 stripped SO 165,299,848 B；HAP 254,277,278 B，SHA256 `c50b0669…`。
- **证据**：`port/testdata/r58/r58-final-cjk-visible.jpeg`（中文可见）、`r58-final-clean-modal.jpeg`（无测试注入的最终包）、`r58-cargo-test-final.txt`、`r58-build-so-final.txt`、`r58-build-hap-final.txt`、`r58-hashes.txt`、`r58-sizes.txt`、`r58-official-assets-diff.txt`（260 files / diff 0）、`r58-hilog-final.txt`。
- **边界**：本轮只封口 CJK 字形可见性；surface 生命周期、长按右键、双指缩放、延迟分位数与系统信息/音频桥接仍按原计划继续。
