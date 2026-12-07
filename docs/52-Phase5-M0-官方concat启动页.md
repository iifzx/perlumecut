# 第五十五轮：M0 第二门 —— 官方 concat 启动页在鸿蒙运行（v71）

> 日期：2026-11-27 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000068`（HAP `5aa84317…`，252,582,210 B）· 证据：`port/testdata/r55/`
> 承接：docs/51 §七第 1 条。官方 `concat` crate 原样挂载，第一屏 `start.slint`。

## 一、结论

- 官方 `concat 0.2.12` 前端已在 OHOS 上完整编译并运行；不是探针页，也不是 ArkUI 重画。
- 真机全屏 **2880×1920 @1.816（1586×1057vp）** 显示官方启动页：New project、Open project、
  Welcome to Concat、No projects yet、What's new in 0.2.12 均为官方 UI。
- 最终优化版首屏 **643 ms**；HUD `frames=12 / frame_ms=14.0 / present_fails=0 / last_error=none`。
- 优化前后干净截图 **SHA256 完全相同**：`282198a3…`。
- 官方 `ui/`、26 个语言包、文本预设、效果卡片共 **260 个文件逐个哈希一致，0 改写**。
- HAP **252,582,210 B（243 MiB）**，低于 docs/50 的 260 MB 门禁。

## 二、接入方式

### 2.1 官方源码进入移植工作区

新增：

- `port/engine/crates/concat/`：官方前端 fork。
- `port/engine/crates/concat-speech/`：官方语音依赖。
- `port/engine/crates/concat-mcp/`：官方 MCP 依赖。
- `port/assets/icons/concat_logo_256.png`：保持官方 UI 的相对资源路径，字节与上游一致。

`concat-upstream/` 保持只读。OHOS 改动集中为：

- `Cargo.toml`：OHOS 关闭 winit / Skia / system-tray / Wayland / rfd / opener，只保留
  `renderer-software`、fontique、图片解码、SVG 和 wgpu 30 图像转换。
- `build.rs`：自定义 `concat_ohos` cfg；OHOS 用 `EmbedForSoftwareRenderer` 预解码嵌入资源。
- `src/platform_ohos.rs`：窗口、文件、链接、麦克风、导出发布等平台钩子的最小 OHOS 实现。
- `src/lib.rs`：OHOS 禁用桌面 drop、safe-start、编码器 helper 和进程 `_exit`；保留官方
  `concat::run()` 与 `app.run()` 主流程。
- `src/gpu.rs`：OHOS 不请求 Slint 共享 GPU，仍允许引擎独立使用 Vulkan 合成器。
- `src/panes/start.rs`：OHOS 新工程默认目录走沙箱，不依赖桌面 `dirs`。
- `concat-speech`：OHOS 暂不交叉编译 whisper.cpp，`transcribe_ohos.rs` 保留官方模型元数据与
  语言表，调用返回“暂不可用”，不静默降级。

补丁存档：`port/engine/patches/ohos/concat-m0.patch`。已用
`git apply --check -p1 --ignore-space-change` 验证可顺序重放。

### 2.2 Slint OHOS 后端补全

`i-slint-backend-ohos` 新增：

- `Platform::run_event_loop`：定时器、动画、事件队列、重绘与 16ms pacing。
- `EventLoopProxy`：`invoke_from_event_loop` 与 `quit_event_loop`，官方 worker 回调和关闭流程不再 panic。
- `Backend::set_presenter`：官方 `app.run()` 与原生 surface 呈现连接。
- 每次成功上屏调用 `concat::window_drew()`。

### 2.3 NAPI / ArkTS

- 新增 `uiOpenOfficial(surfaceId,w,h,scale)`：同线程设置沙箱 HOME/XDG → 官方日志 → backend →
  presenter → `concat::run()`。
- `UiProbe.ets` 改调官方入口；旧 `uiProbe/uiOpen` 保留作平台回归。
- `AppScope/app.json5` versionCode → `1000068`。

## 三、顺带修复的既有编译缺口

官方前端首次拉入完整 `concat-host` / `concat-export` 后，发现既有移植代码有 5 处
`EncodeOptions` 初始化遗漏后加的 `quality` 与 `oh_input` 字段。均补为默认值：

- `quality: None`
- `oh_input: OhInput::Nv12`

不改变既有码率、Saver 或编码路径。

## 四、包体治理

第一版 HAP 622 MiB，原因有两个：

1. 预编译库同时在 `entry/libs/arm64` 与 CMake 输出 `libs/arm64-v8a` 各打包一份。
2. 官方 UI 的 quick profile 使用 opt-level=0，剥离后 SO 仍达 221 MiB。

处理：

- 预编译库移到 `projects/prebuilt/`，CMake 只输出到 HAP 的 `arm64-v8a`。
- `profile.quick.package.concat` 改为 `opt-level=1 / codegen-units=16`。
- NDK `llvm-strip --strip-unneeded` 后 SO **165,254,080 B**。
- 两份仅旧调试页使用的样片移到 `projects/prebuilt/media/`，不再随生产 HAP 打包：
  `bench-4k-h264.mp4`、`hdr10-audio-20s.mp4`。

最终 HAP：**252,582,210 B / `5aa843177f0634cec1eb670b2338018eb6cc6bdcd2ac629c6cf2334b6a8f4f4d`**。

## 五、真机结果

| 项 | 结果 |
|---|---|
| 官方启动页 | 完整显示，非探针页 |
| 窗口 | 2880×1920 @1.816 |
| 最终首屏 | 643 ms |
| HUD | `frames=12 fps=0.0 frame_ms=14.0 present_fails=0 last_error=none` |
| 优化前 HUD | `frames=12 fps=24.0 frame_ms=12.5 present_fails=0` |
| 截图 | 优化前后干净截图逐字节一致 |
| 页面像素 | page `#0E0D0F`、panel `#161517`（JPEG 采样，相对令牌 #0E0E10 / #161619 有 1–2 压缩误差） |
| 进程 | pid `60562`，多次复查存活 |
| 音频 | cpal null host 提示 `audio output unavailable`，不崩溃，提示数秒后消失 |
| 引擎 | Maleoon 920 Vulkan 合成器正常打开 |

日志：`r55-official-final.log`。最终版无 panic、无 present 错误；有一条“上一轮未干净结束”提示，
是安装更新直接替换运行中的旧包导致，不是本轮运行崩溃。

## 六、边界

1. **输入未接**：触摸、鼠标、键盘、长按、滚动仍是下一轮第一件。
2. **IME 未接**：中文标题输入闭环尚未开始。
3. **surface 生命周期未接**：旋转、分屏、销毁重建尚未验证。
4. **Whisper 暂不可用**：OHOS 分支保留 UI 和模型元数据，调用明确报错。
5. **系统信息显示 Linux**：`target_os=linux` 的既有分支，留待平台信息修正。
6. **音频输出未接**：当前使用 cpal null host，官方 UI 会短暂提示无设备。
7. **PC 黄金对照未做**：本轮证明官方同一份 UI 在 OHOS 出图；PC 同逻辑尺寸截图对照在 U0.6。
8. **性能分位数未测**：本轮只有首屏与单帧耗时，p50/p95/p99 随输入/滚动测试补采。

## 七、下一轮

1. `OH_NativeXComponent` 触摸回调 → Slint `WindowEvent`，先做单击、拖动、滚轮。
2. surface 变化/销毁 → `request_quit` + 重建，NAPI 状态机。
3. IME：先记录 `InputMethodRequest` 时机，再接 ArkUI `inputMethod.attach`。
4. 输入到画面延迟与滚动 p50/p95/p99、jank 比例。
5. 修正 OHOS 系统信息与音频输出桥接。

## 八、证据清单

`port/testdata/r55/`：

- `r55-final2.jpeg`：最终优化版官方启动页干净截图。
- `r55-final-hud.jpeg`：最终优化版 HUD。
- `r55-hud.jpeg` / `r55-final.jpeg`：优化前对照。
- `r55-official-final.log` / `r55-official.log`：两版官方运行日志。
- `r55-ui-hashes.txt`：260 个官方资产零改写校验。
- `r55-source-diff.txt`：官方源码最小差异清单。
- `r55-pixels.txt`：截图像素采样。
- `r55-results.txt`：哈希、体积、首屏、帧统计汇总。
- `r55-build-so*.txt`：11 次 SO 构建日志（含失败与修复过程）。
- `r55-build-hap*.txt`：3 次 HAP 构建日志（622 MiB → 307 MiB → 243 MiB）。
- `r55-so-symbols.txt`：剥离后 NAPI 动态符号。
- `r55-pid.txt`：最终进程号。
