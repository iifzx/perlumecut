# 第六十三轮：GL 持久帧缓冲 + PartialRenderer 实验否决（v80）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 稳定构建：`1000072` · HAP 254,847,950 B `6f21bcbb…` · SO 234,091,840 B `811175af…` · 证据 `port/testdata/r64/`
> 承接：docs/59 §七。官方 `ui/`、`locales/`、`cards/`、`text-presets/` 260 文件零改写。

## 一、结论

- **局部重绘实验否决**：Slint 1.18.1 `PartialRenderer` 在官方组件树的 `render_component_items` 遍历中死锁。
  首帧全量直绘可出图，第二帧进入 PartialRenderer 后帧计数停止，所有应用线程休眠。
- **失败点已定位**：持久纹理创建、脏区域计算、脏区域 clear 都成功；卡在组件遍历之前。
  增加阶段计数后确认 `gl_partial_stage=5` 不再前进，且没有可用 Rust panic 证据。
- **稳定基线已恢复**：移除 vendor patch、诊断计数和临时 panic hook，重新构建安装；
  `gl_binds=1`、`gl_surface=2880x1920`、`gl_surface_error=none`，启动页 34 帧正常。
- **不保留半成品**：`patches/i-slint-renderer-femtovg` 已删除，Cargo 恢复官方 1.18.1；
  官方 UI 与 CPU 回退路径均未改动。

## 二、实验内容

在 Femtovg vendor patch 中：

1. 为 OpenGL 屏幕路径创建持久 `RGBA8 + PREMULTIPLIED + FLIP_Y` 离屏纹理。
2. 使用 `PartialRenderingState::apply_dirty_region` 计算脏矩形，只 clear 脏区域。
3. 每帧把持久纹理 blit 到 EGL screen，再 `eglSwapBuffers`。
4. 快照、渐变背景、渲染通知器和变换路径自动回退全量绘制。
5. 增加 `gl_partial_frames/full/dirty_rects/stage` 诊断计数。

## 三、真机证据

### 3.1 初始实现

- `gl_partial_frames=1`、`gl_partial_stage=3`、`frame_count=0`，黑屏。
- 初始实验 SO `45276973…`，HAP `a4a40b46…`。

### 3.2 阶段拆分

- stage 3：脏区域计算完成，1 个矩形。
- stage 4：脏区域 clear 完成。
- stage 5：进入 `render_component_items` 之前。
- 阶段 never 超过 5；`top -H` 显示应用线程全部 sleeping。

### 3.3 首帧全量直绘

- 首帧绕过 PartialRenderer，直接渲染到底层 `GLItemRenderer`：`frames=1`，render 59.997ms。
- 第二帧进入 PartialRenderer：`gl_partial_frames=1`、`gl_partial_stage=5`，`frame_count` 保持 1。
- 诊断 HAP：254,883,605 B，`212e05fb…`。

完整记录见 `port/testdata/r64/r64-summary.txt`，黑屏/HUD 截图见同目录。

## 四、恢复与验证

- 删除实验 patch 与 `Cargo.toml` patch 项，重新编译官方 Femtovg 1.18.1。
- 真机恢复：启动页 34 帧，render p50 8ms / p95 16.7ms，`present_fails=0`。
- `cargo test -p i-slint-backend-ohos --lib`：8 passed（结果见本轮最终记录）。
- 官方资产：`TOTAL fork_files=260 diff_entries=0`。
- 稳定 HAP 254,847,950 B，包内仅一份 `libconcat_ohos.so`。

## 五、决定与下一轮

**决定：否决 Slint `PartialRenderer` 接入，不在当前代码树保留该路径。**

下一轮不再直接使用 `PartialRenderer::render_component_items`。可选方向：

1. 在 Slint core 层修复 `PartialRenderer::do_rendering` 的缓存借用/重入问题后，再评估 GL 接入；
2. 或实现只负责脏区域计算、实际绘制使用底层 `GLItemRenderer` + canvas scissor 的包装器，
   但必须先解决属性依赖 tracker 的注册，不能只做 GPU 裁剪；
3. 若两者成本过高，优先完成设置/媒体各页逐屏验证与 GL 30 分钟长稳，性能门禁保留为未完成项。

---

## 六、r67 归因修正：更可能是 `todo!` panic，而非操作系统死锁

- 静态复核发现 `ItemRenderer::current_transform()` 默认实现是 `todo!`（`tmp-tools/slint-src/i-slint-core-1.18.1/item_rendering.rs:667-668`）。
- `PartialRenderer::item_is_drawn()` 会调用该方法（`partial_renderer.rs:740-745`），而 Femtovg `GLItemRenderer` 未实现 `current_transform`，也未声明 `ItemRendererFeatures`。
- 因此 r64 的“停在 `render_component_items` 前、阶段不再前进、无线程锁证据”更可能是 panic 被误判为死锁；需要 panic hook/栈确认，不能把 `RefCell` 重借风险与操作系统死锁混为一谈。
- 下一轮性能方案优先补齐后端变换跟踪与 `ItemRendererFeatures`，再重试 PartialRenderer；`do_rendering` 持有 `partial_cache.borrow_mut()` 执行实际绘制的重入风险需同时用 `try_borrow` 验证。
