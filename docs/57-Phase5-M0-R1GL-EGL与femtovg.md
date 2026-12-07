# 第六十轮：R1-GL spike —— EGL + femtovg 在鸿蒙跑通官方前端（v77）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000072` · HAP 254,840,398 B `b824f292…` · SO 234,080,032 B `e621d6ac…` · 证据 `port/testdata/r61/`
> 承接：docs/56 §七第 1 条。官方 `ui/` 260 文件零改写；默认后端仍为 CPU，GL 走 HUD 开关。

## 一、结论

- **GPU 渲染打通**：`EGL OpenHarmony 1.4` + `Mali-G920 / OpenGL ES 3.2`，官方 `start.slint`、
  New project 对话框、系统键盘全部正常，字体边缘比软件路径更锐利（同一份 `.slint`）。
- 帧时间（弹窗动画）：GL `p50 8–12.5ms / p95 16.7–25ms / jank 3–9%`；
  软件 1.0 档对照 `p50 12.5ms / p95 33–50ms / jank 19–27%`。**GL 好一档，但未稳定过 16.7ms。**
- 输入不受后端影响：p50 8–12.5ms、p95 12.5–16.7ms、errors=0。
- 本轮定位为 spike：GL 未接 surface resize/destroy，默认仍 CPU；切换方式是
  `files/render-mode.txt`（`cpu`/`gl`）+ HUD「渲染」按钮，重启生效。

## 二、实现

### 2.1 EGL（`src/egl.rs`，新）

- 全符号 `dlopen`：`libEGL.so` 必选，`libGLESv3.so` 作为 `eglGetProcAddress` 失败时的回落。
- 显示：`eglGetPlatformDisplay(EGL_PLATFORM_OHOS_KHR = 0x34E0)`，取不到时回落 `eglGetDisplay`。
- 配置：`EGL_SURFACE_TYPE=WINDOW_BIT`、`EGL_RENDERABLE_TYPE=OPENGL_ES2_BIT`、RGBA 8/8/8/8。
- surface：`eglCreateWindowSurface(display, config, OHNativeWindow*, [EGL_NONE])`。
- 上下文：`EGL_CONTEXT_CLIENT_VERSION=2`，`eglMakeCurrent` 后即用。
- 实现 Slint 的 `i_slint_renderer_femtovg::opengl::OpenGLInterface`：
  `ensure_current` → `eglMakeCurrent`；`swap_buffers` → `eglSwapBuffers`；
  `resize` → no-op（几何由 native window 的 buffer geometry 决定）；
  `get_proc_address` → `eglGetProcAddress` 再回落 `dlsym(GL ESv3)`。

### 2.2 GL 窗口（`src/gl.rs`，新）

- `GlWindow`：`WindowAdapter`，`renderer()` 返回 `FemtoVGRenderer<OpenGLBackend>`；
  `renderer.render()` 内部完成绘制 + swap，**没有 CPU 后备缓冲、没有整块拷贝**。
- `GlPlatform::run_event_loop`：输入派发（复用 `dispatch_events`）→ 定时器 → 回调 →
  `needs_redraw` 时 `render()`，记录 `frame_us` 并回调 `on_frame`。
- IME 复用 `emit_ime_request/refresh_ime`（lib.rs 抽出，软件/GL 共用），光标矩形同样按
  `surface_scale` 换算。

### 2.3 入口与开关

- `native_window.rs` 增 `NativeWindowHandle`：只建 `OHNativeWindow*`（设 buffer 几何 + RGBA8888），
  交给 EGL，进程内 `mem::forget` 保活。
- `concat-ohos` 增 `ui_open_official_gl(surfaceId,w,h,scale)`：`gl::init` → `register_fonts`
  → `set_ime_handler` → `concat::run()`。
- ArkTS：`render-mode.txt` + HUD「渲染 cpu/gl」；`uiOpenOfficialGl` 与 `uiOpenOfficial` 二选一。
- Cargo：`i-slint-renderer-femtovg = "=1.18.1"`（`opengl`）只在 ohos target 下拉入，
  SO 从 233.3MB 涨到 234.1MB（+0.78MB）。

## 三、数据

| 场景 | 后端 | frames | p50 | p95 | max | jank |
|---|---|---|---|---|---|---|
| 弹窗动画 | CPU 1.0 | 19–22 | 12.5 | 33.3–50.0 | 35.9 | 19–27% |
| 弹窗动画 | GL | 22–32 | 8.0–12.5 | 16.7–25.0 | 18.3–44.4 | 3–9% |
| 启动页滑动 | GL | 34 | 10.0 | 25.0 | 61.3 | 5.9% |
| 输入（802–822 事件） | GL | — | 8.0–12.5 | 12.5–16.7 | 19.1 | 0 |

- 进程占用（top 单次采样）：GL 11.1% / RES 264MB；CPU 3.7% / RES 217MB —— 采样噪声大，不作结论。
- CPU 时钟（同一“打开弹窗”交互，`/proc/<pid>/stat` utime+stime）：CPU 37 ticks、GL 36 ticks（100Hz）。
  即这条交互没测出 CPU 差异：GL 的 swap 在 vsync 上阻塞，CPU 时间不是好指标；
  真正的收益体现在帧时间分布与字形锐度。

## 四、坑（本轮最贵的三个）

1. **`shared_collection()` 需要先装 Slint 平台**：GL 路径若先 `register_fonts()` 再 `gl::init`，
   会 panic `No default Slint platform was selected`（slint-1.18.1/lib.rs:784），
   现象是黑屏 + `frames=0` + `fonts=pending`，且 `uiStats.last_error=none`（因为 panic 在 set_error 之前）。
   正确顺序：`NativeWindowHandle` → `gl::init`（内部 `set_platform`）→ `register_fonts` → `concat::run`。
2. **Rust 日志不进 hilog**：`concat::open_logging` 把日志写进
   `files/app.concat.editor/logs/concat-*.log`；黑屏时先看这个文件，比 hilog 有用。
3. **femtovg 首次编译 ~15 分钟**（quick profile，含 swash/glow），之后增量 30s；
   `cargo build` 放后台跑，避免前台超时。

## 五、边界

- GL 未接 surface resize/destroy/重建：尺寸变化时会拉伸（CPU 路径已实现，GL 未做）。
- 未做 GL 与 CPU 的像素级对齐：`r60-final-start` 与 `r61-gl2` 的 PSNR 21.7dB，
  但两张图的悬停态/内容不同，不能当“画质差异”结论；只做肉眼对照（布局/颜色/文案一致，字形更锐）。
- 弹窗 p95 仍有 25ms 的样本：怀疑 femtovg 对 `box-shadow`/背景模糊每帧重建纹理，未定位。
- 缩略图占位、音频 toast 等既有问题与后端无关。

## 六、下一轮

1. 拆 GL 帧时间：render 与 swap 分开计时（改 femtovg 的调用点或用 GL timer query），
   确认 25ms 样本来自阴影纹理还是 vsync 对齐。
2. GL 补 surface resize/destroy：native window 几何变化时重建 `EGLSurface`，
   对齐 CPU 路径的 `SURFACE_REQUEST` 代际重建。
3. GL 作为默认前：260 官方资产零改写检查 + 10 屏截图对照 + 与 CPU 同屏 PSNR（固定内容）。
4. 输入 p95 进 8ms 仍卡在 ArkUI 投递侧（docs/56），需要换原始触摸回调。

## 七、证据

`port/testdata/r61/`：

- `r61-gl2.jpeg`：GL 模式启动页（HUD 打出 `EGL OpenHarmony / 1.4` 与 `Mali-G920 / OpenGL ES 3.2`）。
- `r61-gl-modal.jpeg` / `r61-gl-modal2.jpeg`：GL 模式 New project 对话框（含系统键盘）。
- `r61-final-cpu.jpeg`：切回 CPU 模式的干净启动页（122,654B，与 r60 的 122,656B 仅差 2B，属 JPEG 编码抖动）。
- `r61-results.txt`：完整数值；`r61-hashes.txt` / `r61-sizes.txt`：SO 与 HAP。
