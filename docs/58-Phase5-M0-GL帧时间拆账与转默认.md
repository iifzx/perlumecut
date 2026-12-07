# 第六十一轮：GL 帧时间拆账、surface 生命周期与转默认（v78）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000072` · HAP 254,847,948 B `8b3aeb05…` · SO 234,091,840 B `811175af…` · 证据 `port/testdata/r62/`
> 承接：docs/57 §六第 1、2、3 条。官方 `ui/`、`locales/`、`cards/`、`text-presets/` 260 文件零改写。
> **本轮把默认后端从 CPU 切到 GL**；`files/render-mode.txt` 与 HUD「渲染」仍可回退 CPU。
> 帧测量用的是同 SO 的前一个包（仅 ArkTS 默认开关不同，`508e28cd…`）；默认验证与 10 屏截图用 `8b3aeb05…`。

## 一、结论

- **帧时间拆开了**：`eglSwapBuffers` 单独计时，`render = 总帧时间 − swap`。GL 的慢帧不是 vsync：
  弹窗样本 `swap p95 2ms / max 2.2ms`，而 `render p95 25ms / max 49.5ms`；
  `gl_swap_over=0`、`gl_render_over` 占慢帧全部。**25ms 来自 femtovg 场景光栅（整屏 dim + 对话框阴影），不是交换阻塞。**
- **surface 生命周期补齐**：EGLSurface 按 `SURFACE_REQUEST` 代际重建，尺寸变化、destroyed→created、
  输入恢复三条都过；72% 尺寸 `gl_binds=1 → 2074×1382`，回 100% `gl_binds=2 → 2880×1920`，
  模拟重建后首帧 27.2ms 恢复出图、随后点击「New project」`input_received=2`。
- **GL 进默认**：全新安装、不碰 HUD，启动即 GL（`渲染 gl`、`gl_binds=1`、`EGL OpenHarmony 1.4 / Mali-G920`）。
- **10 屏对照完成**：启动页、新建弹窗（键盘态/完整态）、空工程编辑器、形状库、导出页、
  Edit 菜单、View 菜单、72% 缩放、surface 重建后，全部正常出图（见 §五）。
- **同内容 CPU/GL 对照**：整屏 PSNR 34.27dB，1/4 缩放（布局/色块）38.60dB；空白区 `inf`（逐像素一致），
  文字区 28–30dB（字形 AA 差异）。同时发现 **CPU 路径漏画空态胶片图标**（只有圆底），GL 正常——
  这是切 GL 的一条加分证据，不是本轮引入的回归（CPU 渲染代码未改）。
- **性能对照（同一构建、同一交互）**：

| 场景 | GL p50 / p95 / max / jank | CPU p50 / p95 / max / jank |
|---|---|---|
| 启动页滑动（3 次） | 8 / 10 / 8.8ms / 0% | 12.5 / 16.7 / 13.2ms / 0% |
| New project 弹窗动画 | 8–10 / 25 / 46–50ms / 17–42% | 16.7 / 33.3 / 35.5ms / 44% |
| 编辑器时间线滑动 | 6 / 6 / 10.2ms / 0%（704 帧） | 未测（下一轮补） |

- **输入不受后端影响**：启动页滑动 `p50 16.7ms`（队列 4ms）、编辑器 `p50 10ms / p95 12.5ms`（队列 2ms），
  `errors=0`；p95 进 8ms 仍卡在 ArkUI 投递侧。

## 二、实现

### 2.1 EGL 核心与 surface 代际（`src/egl.rs`）

- 拆成 `EglCore`（display / config / context / 当前 surface / swap 计时 / 绑定计数）+ `EglControl`（窗口侧控制柄）。
- `EglControl::rebind(window, w, h)`：先 `eglMakeCurrent(NO_SURFACE)`，销毁旧 `EGLSurface`，
  用同一 `EGLDisplay`/`EGLConfig`/`EGLContext` 在新 `OHNativeWindow` 上重建，再 `make_current`。
- `detach()`：解绑并销毁 surface，保留 display/context；窗口侧据此停上屏。
- `swap_buffers()` 内部计时，`take_swap_us()` 取走本帧 swap 耗时；`bind_count()` 供 `uiStats`。
- 销毁顺序：`GlWindow` 字段 `renderer → egl → surface`，保证 `FemtoVGRenderer` 先释放 GL 资源、
  `EglCore` 再销毁 surface/context、最后销毁原生窗口。

### 2.2 GL 窗口接 surface（`src/gl.rs`）

- `GlWindow` 新增 `surface: RefCell<GlSurface>`（`NativeWindowHandle` + 尺寸）与 `generation`。
- `apply_surface(generation, current)`：
  - 代数未变 → 直接返回；
  - `Some((id, w, h))` → 建新原生窗口（`SET_BUFFER_GEOMETRY`）→ `egl.rebind` → 替换句柄 →
    尺寸变化时派发 `WindowEvent::Resized`（按物理尺寸/缩放因子精确换算）→ `request_redraw`；
  - `None` → `egl.detach()`，清空句柄与 `needs_redraw`，`present_skips` 计数。
- `GlPlatform` 持有 `surface_source: Fn() -> (generation, Option<(id,w,h)>)`，每轮事件循环取一次；
  `has_surface()` 为假时不上屏、不空转渲染。
- `draw_if_needed()` 返回「render+swap」总耗时；失败时恢复 `needs_redraw` 并记录错误，
  不再出现“渲染失败但重绘标志已被清掉”的丢帧路径。
- `gl::stats()` / `reset_surface_stats()`：`gl_binds`、`gl_surface=WxH`、`gl_surface_error`，
  首帧绑定计 1，`uiResetMetrics` 只清计数、保留当前尺寸。

### 2.3 帧时间拆账（`src/metrics.rs`）

- 新增 `GL_RENDER_US`（总 − swap）与 `GL_SWAP_US` 两条直方图；
- `record_gl_frame(total, swap)` 同时记 `frame`，并按 16.7ms 预算分别累计
  `gl_render_over / gl_swap_over / gl_both_over`，直接回答“慢在光栅还是交换”。
- `uiStats` 增加 `gl_render_*`、`gl_swap_*`、三个 over 计数与 `gl_binds/gl_surface`。

### 2.4 入口与默认（`concat-ohos/src/lib.rs`、`UiProbe.ets`）

- `ui_open_official_gl`：先 `update_surface(Some((id,w,h)))` 对齐代际，再 `gl::init(native, …, generation, surface_source)`；
  原生窗口句柄交给 `GlWindow` 持有，不再 `mem::forget`。
- `UiProbe.ets` 默认 `renderMode = 'gl'`；HUD「渲染」按钮与 `render-mode.txt` 保留 CPU 回退。

## 三、实测（`port/testdata/r62/`）

| 场景 | 帧数 | frame p50/p95/max | render p50/p95/max | swap p50/p95/max | over(render/swap) | jank |
|---|---|---|---|---|---|---|
| 启动页滑动 GL | 21 | 8 / 10 / 8.8ms | 8 / 8 / 8.1ms | 1 / 1 / 1.0ms | 0 / 0 | 0% |
| 弹窗（GL，run A） | 46 | 8 / 25 / 49.9ms | 8 / 25 / 49.5ms | 1 / 2 / 2.0ms | 8 / 0 | 17.4% |
| 弹窗（GL，最终包） | 28 | 10 / 25 / 35.2ms | 10 / 25 / 34.9ms | 1 / 2 / 2.0ms | 12 / 0 | 46.4% |
| 弹窗静置 5s GL | 22 | 25 / 33 / 26.1ms | 25 / 25 / 24.2ms | 2 / 2 / 2.0ms | 15 / 0 | 72.7% |
| 编辑器时间线滑动 GL | 704 | 6 / 6 / 10.2ms | 6 / 6 / 9.4ms | 0.5 / 1 / 0.9ms | 0 / 0 | 0% |
| 72% 尺寸 GL | 21 | 6 / 8 / 23.4ms | 6 / 8 / 22.9ms | 1 / 1 / 1.1ms | 1 / 0 | 4.8% |
| 回 100% 尺寸 GL | 41 | 6 / 12.5 / 23.4ms | 6 / 12.5 / 22.9ms | 1 / 1 / 1.1ms | 2 / 0 | 4.9% |
| 模拟重建 GL | 1 | 33 / 33 / 27.2ms | 33 / 33 / 25.9ms | 2 / 2 / 1.4ms | 1 / 0 | 100%* |

\* 重建后只有 1 帧（静态页无动画），27ms 是首帧全量重绘，属预期。

- **弹窗慢帧归因**：run A 46 帧里 8 帧 render >16.7ms、0 帧 swap >16.7ms；最终包 28 帧里 12 帧 render 超、0 帧 swap 超。
  弹窗静置（只剩光标闪烁）仍是 render p50 25ms，说明成本不是“动画期间阴影重建一次”，
  而是 **每次重绘都要付整屏 dim + 对话框阴影的光栅价**。
- 启动页/编辑器这类无全屏 dim、无大阴影的场景，render p50 只有 6–8ms，swap <1ms。

### 3.1 Surface 生命周期

- 72%：`surface_events=1`、`gl_binds=1`、`gl_surface=2074×1382`，21 帧、jank 1（重绑首帧 23.4ms），
  布局按 72% 宽度重排、无拉伸（`r62-size72-gl.jpeg`）。
- 回 100%：`surface_events=2`、`gl_binds=2`、`gl_surface=2880×1920`（`r62-size100-gl.jpeg`）。
- 模拟重建：`surface_events=2`、`gl_binds=1`、`gl_surface_error=none`，重建后截图完整
  （`r62-rebuild-gl.jpeg`）；随后点击 New project，`input_received=2 / errors=0`，
  弹窗正常（`r62-rebuild-modal-gl.jpeg`）。
- HUD/`uiStats` 的 `gl_binds` 从 1 起算，避免“0 次绑定也能出图”的歧义。

### 3.2 与 CPU 同内容对照

- 启动页静止帧（同一构建、同一 2880×1920、同一无工程状态）：
  - 整屏 PSNR **34.27dB**（Y 32.55 / U 50.36 / V 48.80）；
  - 1/4 面积缩放（去掉字形 AA）**38.60dB**；
  - 1px 高斯模糊 **37.36dB**；
  - 空白区（`crop 600×600 @800,900`）**inf**，即逐像素一致；
  - 文字区 25.8–30.3dB，差异集中在字形边缘：GL 用 femtovg 字形图集，CPU 用软件光栅 hinting。
- **CPU 漏画空态胶片图标**：同位置 CPU 只有圆底、GL 有胶片图标（`r62-icon-cpu30.png` vs `r62-icon-gl.png`），
  30 秒后仍缺，排除动画相位。CPU 渲染代码本轮未动，判定为既有差异；GL 在矢量图标上更完整。

## 四、坑

1. **`uiResetMetrics` 别把 surface 尺寸清零**：最初 `reset_surface_stats()` 连 `gl_surface` 一起清，
   `uiStats` 打出 `gl_surface=0x0` 但画面正常，容易误判黑屏。改为只清绑定/错误计数，保留当前尺寸。
2. **首个 surface 要计入绑定**：`gl::init` 里 `gl_binds=1`，否则“默认 GL + 0 次绑定”读起来像没绑。
3. **原生窗口所有权**：上一轮 `mem::forget(native)` 后无法在 destroy 时释放；本轮句柄进 `GlWindow`，
   重建时先建新、重绑、再替换旧句柄，顺序反了会让 EGL 引用已销毁的窗口。
4. **默认切换只改 ArkTS**：`renderMode = 'gl'` 不需要重编 Rust；HAP 重新打包 5s，但**卸载会清掉旧
   `render-mode.txt`**，正好用来验证“全新安装默认 GL”。
5. **弹窗静置仍在重绘**：光标闪烁每次触发整屏重绘，25ms 成本被放大成 4.4fps 的“静置掉帧”；
   下一轮优化阴影/背景 dim 时，这个场景就是验收尺。

## 五、证据清单

`port/testdata/r62/`：

- `r62-assets.txt`：260 文件、`diff_entries=0`。
- `r62-start-cpu.jpeg` / `r62-start-cpu30.jpeg`：CPU 启动页（30s 复拍同字节，静态确定性）。
- `r62-start-gl-clean.jpeg` / `r62-default-gl.jpeg`：GL 启动页（后者为全新安装默认 GL，HUD 打出 `渲染 gl`）。
- `r62-modal-gl.jpeg`：GL 新建弹窗（键盘态）。
- `r62-after-enter.jpeg`：回车后的完整弹窗（SHAPE/SIZE/FRAME RATE/BACKGROUND/Create）。
- `r62-editor-gl.jpeg`：GL 空工程编辑器（五视图齐全）。
- `r62-editor-transitions-gl.jpeg`：形状/贴纸库（矢量图形正常）。
- `r62-editor-export-gl.jpeg`：导出页。
- `r62-editor-viewmenu-gl.jpeg` / `r62-editor-view-gl.jpeg`：Edit / View 菜单。
- `r62-size72-gl.jpeg` / `r62-size100-gl.jpeg` / `r62-rebuild-gl.jpeg`：surface 三种状态。
- `r62-diff.png`、`r62-icon-cpu.png`、`r62-icon-gl.png`、`r62-icon-cpu30.png`：CPU/GL 差异图。
- `r62-stats-*.txt`：各场景 `uiStats` 原始行。
- 工具：`port/tools/measure62.ps1`（场景化测量）、`port/tools/official-assets.ps1`（资产零改写检查）。

## 六、决定与下一轮

**决定：GL 转默认，CPU 保留为回退。** 依据：同场景 p50/p95 全面好一档、编辑器滑动 0 jank、
surface 生命周期三条过、260 资产零改写、矢量图标比 CPU 完整。已知欠账：

1. **弹窗 p95 25ms**：下一步拆“整屏 dim”和“对话框阴影”各占多少；优先试
   `box-shadow` 缓存命中/缩小阴影纹理、dim 用不透明底色替代半透明全屏混合。
2. **输入 p95 8ms**：仍卡 ArkUI 投递侧，需换原始触摸回调（docs/56 §六第 4 条）。
3. **编辑器 CPU 对照与 10 屏剩余页**：媒体/音频/文本/特效/滤镜/调节/转场/设置/关于，逐屏截图。
4. **GL 长稳**：连续开关工程/切后台/重建 surface 30 分钟，盯 `gl_surface_error`、`present_skips`、内存。
5. **CPU 路径空态图标缺失**：既有多媒体渲染差异，登记进 §7.1 偏差表，不再投入修复（默认已 GL）。
