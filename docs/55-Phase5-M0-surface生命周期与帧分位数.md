# 第五十八轮：M0 生命周期与帧时间分位数（v75）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000072` · HAP 254,327,906 B `58ee8305…` · SO 233,303,696 B `1967ae7d…` · 证据 `port/testdata/r59/`
> 承接：docs/54 §五第 2、4 条（surface 生命周期、延迟分位数）。官方 `ui/`、`locales/`、`cards/` 260 文件零改写。

## 一、结论

- 输入、IME、渲染+上屏、帧间隔四张直方图落地，`uiStats` 直接输出 p50/p95/p99/max 与 jank 占比。
- surface 生命周期状态机接通：created/changed/destroyed 都能让 Slint 窗口同步尺寸、重建原生窗口或停摆等待。
- 发现并修掉一个致命性能问题：Slint 默认 `NewBuffer` 全量重绘 + 原生缓冲每帧出租，
  导致每帧 5.5MP 全量光栅化。改为「常驻后备缓冲 + 脏矩形」后，弹窗场景 p50 从 100ms 降到 12.5ms。
- **UI 帧率仍未过 M0 门禁**：1.0 光栅 p95 25–33ms（门禁 ≤16.7ms）。已定位为 5.5MP 软件光栅的单帧上限。
  追加实验：内部光栅化 0.75（2160×1440 → 合成器放大）同场景 p50 6–10ms、p95 12.5–16.7ms、jank 0–3%，
  **门禁可达**；但画质略软，是否设为默认需先做画质对比并登记偏差，见 §九。
- 前后台暂停接通：后台不再空转出帧；Home 7 秒再回来，帧数只增 8 帧。

## 二、改了什么

### 2.1 直方图（`port/engine/crates/i-slint-backend-ohos/src/metrics.rs`，新增）

- 15 段对数桶（0.5/1/2/4/6/8/10/12.5/16.7/25/33.3/50/100/250/1000ms）+ 溢出桶，
  记录为 `AtomicU64` 累加，分位值取桶上界（保守值，不会小于真实值）。
- 四张表：`INPUT_LATENCY`、`IME_LATENCY`、`FRAME_US`、`FRAME_INTERVAL`；
  `FRAME_LAST_NS` 交换法算帧间隔；`jank = FRAME_US.above(16_700)`。
- `report()` 输出 `<name>_count/_avg_us/_p50_us/_p95_us/_p99_us/_max_us` + `frame_jank/jank_pct/present_skips`。
- 单元测试 2 条（分位保守性、空表零值）；后端 `cargo test --lib` 8 passed。

### 2.2 常驻后备缓冲（`native_window.rs` + `lib.rs`）

- `OhosWindow` 改 `RepaintBufferType::ReusedBuffer`：Slint 只重绘脏矩形。
- `NativeSurface` 增 `back: Vec<u8>`（2880×1920×4 = 22MB）；每帧 `render_to_strided` 进后备缓冲，
  再整块拷进原生 buffer：同 stride 一次 `copy_from_slice`，异 stride 逐行拷。
- 目标缓冲尺寸变化时重建后备缓冲并清黑，配合 `apply_resize` 的 `request_redraw` 做全量重绘。
- 为什么这样改：原生窗口每帧 `RequestBuffer` 给的是**新** buffer，内容不保留；
  直接用 `ReusedBuffer` 会花屏，直接全量重绘又太慢。后备缓冲是唯一同时满足「正确」和「脏矩形」的形态。

### 2.3 surface 生命周期

- Rust：`SURFACE_REQUEST { generation, current: Option<(id,w,h)> }`。
  presenter 每帧比对 generation，变化则 `NativeSurface::new` 重建并 `request_resize`；
  `current=None` 时不上屏，累加 `present_skips`。NAPI：`uiSurfaceReady/uiSurfaceChanged/uiSurfaceDestroyed`。
- ArkTS：`SlintSurfaceController extends XComponentController` 覆写三个回调——**该 API 版本不上抛**
  （hilog 只有 native `AceXcomponent ... triggers onLoad and OnSurfaceCreated callback`，
  我们的 ArkTS 回调一次都没执行），改为 300ms 轮询 `getXComponentSurfaceId()` +
  `getXComponentSurfaceRect()` 兜底；id 或矩形变化即转发，id 变空视为 destroyed。
- 窗口尺寸：`request_resize` 写入全局槽，事件循环每轮 `apply_pending_resize` →
  `OhosWindow::apply_resize`（同步 size、`window.set_size`、`request_redraw`）。

### 2.4 前后台（`uiPause/uiResume`）

- `PAUSED` 原子标志；后台时事件循环只跑定时器与 50ms 等待，不渲染不上屏。
- ArkTS 用 `onPageShow/onPageHide` 驱动。改前后台仍以约 2fps 空转，每帧 20–50ms 无效上屏。

## 三、measured 结果（真机 HUD 读数）

| 场景 | frames | p50 | p95 | p99 | max | jank |
|---|---|---|---|---|---|---|
| 冷启动到启动页 | 29 | 16.7 | 25.0 | 25.0 | 24.8 | 37.9% |
| 打开 New project 弹窗（动画） | 21 | 12.5 | 33.3 | 33.3 | 31.8 | 33.3% |
| 弹窗+键盘+滑动（**改前**） | 45 | 100 | 250 | 250 | 107.9 | 97.8% |
| 弹窗+键盘+滑动（后备缓冲） | 76 | 16.7 | 33.3 | 50.0 | 37.9 | 40.8% |

- 输入延迟：启动页滑动 3 次 / 1197 事件，p50 16.7 · p95 16.7 · p99 25.0 · max 19.0ms，errors=0
  （门禁 ≤50ms p95 通过）。延迟≈事件循环 16ms tick，说明唤醒分发还没做到「入队即出队」。
- 改前/改后用同一个弹窗+键盘场景对照，p50 从 100ms 降到 12.5ms，jank 从 97.8% 降到 40.8%。
- idle 单脏矩形帧 p50 5ms：证明后备缓冲方案本身不慢，慢的是整屏重绘。

## 四、surface 生命周期实测

| 动作 | 结果 |
|---|---|
| XComponent 100%→72% | surface 2073×1392，status 行实时更新，UI 按新 vp 重排，`surface_binds` +1，无花屏/残影（`r59-size72.jpeg`） |
| 还原尺寸 | 回到 2880×1920，重排正常 |
| 模拟重建（destroyed→ready，不换节点） | `surface_events=4`、`surface_binds=2`、`present_skips=1`，帧恢复；重建后点击 `input_received 2→4` |
| 节点级重建（换 if 分支销毁 XComponent） | surface 换新 id，但原生输入回调绑在旧对象上，重建后 `input_received` 恒 0 → 列为下一轮输入重绑 |
| Home 键 7 秒再回前台 | frames 21→29（仅 8 帧），弹窗与画面完整（`r59-resume.jpeg`） |

## 五、坑

1. **`onSurfaceCreated/Changed/Destroyed` 不上抛**：`XComponentController` 的这三个方法在
   HarmonyOS 7.0.0.111 上只到 native 层，ArkTS 覆写不执行；轮询 `getXComponentSurfaceId` 才可靠。
2. **节点重建杀输入**：`__NATIVE_XCOMPONENT_OBJ__` 在模块注册阶段捕获一次，XComponent 重建后
   旧对象销毁，回调不再触发。要么重建时重新取原生对象，要么输入改走 ArkUI `onTouch`。
3. **`hdc file recv` 的 Git Bash 路径转换**：`/data/local/tmp/...` 会被改写成 Windows 路径，
   回拉必须用 PowerShell 或 `MSYS2_ARG_CONV_EXCL='*'`（本轮两种都踩了）。
4. **hvigor `spawn java ENOENT`**：`PATH` 首位加 `DevEco Studio/jbr/bin` 才能 `SignHap`。
5. **`uiteest uiInput drag` 不产生 move 事件**：只有 down/up；要 move 用
   `uiInput swipe x1 y1 x2 y2 <velocity>`（本轮 3 次 swipe 拿到 1191 个 move）。
6. **Back 键直接退到桌面**：根页没有导航栈，弹窗已关时按 Back 即退出 Ability，测试时容易误判「崩溃」。

## 六、边界

- 帧时间门禁未过（p95 25–33ms）；本轮只做测量与后备缓冲，不动渲染器选型。
- 分位值是桶上界；末桶返回实测 max。样本量 20–1200 帧不等，弹窗场景样本偏少。
- IME 延迟本机无样本（弹窗名称未聚焦，键盘未真正输入中文）。
- surface 生命周期只覆盖尺寸变化与 destroyed→ready；真正的 OS 级销毁（后台）在 OHOS 上不触发，
  节点级重建的输入重绑未做。
- 长按右键、双指缩放、外接键盘按键、音频焦点仍未做。

## 七、下一轮

1. **UI 帧门禁**：先量 0.5/0.75 内部光栅化（Slint scale ×k，物理 buffer 缩小，合成器放大），
   给出画质/帧时间曲线，再决定是否作为设置项（登记 docs/50 §7.1 偏差）。
2. 输入零延迟：入队即唤醒 + 事件循环首帧优先分发；目标 p95 ≤ 8ms。
3. 节点级重建的输入重绑（NAPI 重新取原生对象，或 ArkUI onTouch 兜底）。
4. 长按合成右键、双指缩放、外接键盘 → `keymap.rs`。

## 八、证据

`port/testdata/r59/`：

- `r59-cold-start.jpeg`：冷启动干净启动页（与 `r59-modal3.jpeg` 逐字节同 JPEG，
  说明多次 surface 重建后渲染仍确定）。
- `r59-final-clean3.jpeg`：无 HUD 的 New project 弹窗（尺寸/比例/帧率/背景全套字段）。
- `r59-size72.jpeg`：surface 2073×1392 重排；`r59-rebuild-gap.jpeg`：destroyed→ready 空档。
- `r59-resume.jpeg`：后台 7 秒回前台。
- `r59-hud.jpeg` / `r59-hud3.jpeg`：HUD 上的分位数与 surface 计数。
- `r59-results.txt`：完整数值与遗留；`r59-hashes.txt` / `r59-sizes.txt`：SO 与 HAP。
- `r59-raster075-start.jpeg` / `r59-raster075-modal.jpeg` / `r59-raster075-modal2.jpeg`：
  0.75 内部光栅化下的启动页与弹窗（合成器放大后无黑边、无错位）。

## 九、追加实验：内部光栅化 0.75（同日）

- 做法：ArkTS 把物理尺寸 ×0.75、density ×0.75 传给 `uiOpenOfficial`
  （`renderScale` 字段，默认 1.0）；Slint 以 2160×1440 渲染，原生 buffer 同尺寸，
  合成器把 2160×1440 放大到 2880×1920。引擎与后端零改动。
- 结果（同一 2880×1920 窗口）：

| 光栅化 | 场景 | frames | p50 | p95 | p99 | max | jank |
|---|---|---|---|---|---|---|---|
| 1.0 | 冷启动 | 29 | 16.7 | 25.0 | 25.0 | 24.8 | 37.9% |
| 1.0 | New project 弹窗 | 21 | 12.5 | 33.3 | 33.3 | 31.8 | 33.3% |
| 0.75 | 冷启动 | 29 | 6.0 | 12.5 | 16.7 | 26.3 | 0.0% |
| 0.75 | New project 弹窗 | 33 | 10.0 | 16.7 | 25.0 | 23.5 | 3.0% |

- 像素：布局、间距、断行与 1.0 完全一致（同一份 .slint、同一 vp 尺寸），只有字形边缘变软
  （2160→2880 双线性放大）。`r59-raster075-start.jpeg` / `r59-raster075-modal2.jpeg` 可查。
- 结论：0.75 是「过门禁」的最小改动，但属于 docs/50 §10.1 的「降内部光栅化分辨率」档，
  必须做成设置项并登记 §7.1 偏差；默认先保持 1.0。下一轮做 1.0/0.85/0.75/0.5 的画质-帧时间曲线，
  再决定默认值与偏差登记。
