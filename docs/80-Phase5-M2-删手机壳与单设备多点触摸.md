# Phase 5 · M2/M3 交界：删手机壳、单 GL 设备、真多点触摸（r90）

> 2026-12-01 · WEB-W00（45P0225805000443，2880×1920，Maleoon 920 / Mali-G920）
> 包：`com.concutharmony.editor` versionCode **1000103** · HAP `85FBE806…` · SO `7C66638D…`
> 构建：`cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos`（改动后 8m30s；后续增量 13–17s）· `hvigorw assembleHap` 18.5s
> 上一轮：docs/79（r89 GL 唯一设备腿、4K/HDR 出口）

## 一、结论

| # | 事项 | 结果 | 证据 |
|---|---|---|---|
| 1 | **产品形态只做平板 + PC** | 手机壳从规划、代码、验收里**删除**：OHOS `phone()` 恒 false，`CONCAT_PHONE` 不再读，窄窗口不切手机壳 | §2.1；`platform_ohos.rs` |
| 2 | **卡片与预览合并成一台 GL 设备** | 启动只有 **1 条**开设备日志，107 张卡片画在同一台 `Maleoon 920 (Gl)` 上 | `testdata/r90/r90-devices-summary.txt` |
| 3 | **真多点触摸** | 触摸走 Slint 的 `InternalEvent::Touch`（带 finger id），第二根手指不再被丢；**双指捏合把时间线放大 2 倍** | §3.2、§3.3 |
| 4 | 单指路径未被改坏 | 点片段能选中（检查器切到 Video/Transform）、拖时间线 273 个 move 事件、抬手后 `active_touch_id=-1` | §3.4 |
| 5 | 导出仍走同一台设备 | 6 s / 720p：**180 帧 1.04 s（173 fps）**，`drawn on Maleoon 920 (Other, Gl)`，oh_avc 硬编 | §3.5 |
| 6 | **长按 = 右键菜单**（平板没有右键） | 片段上按住 480 ms → 官方上下文菜单弹出（Copy/Duplicate/Split/Delete/Freeze frame/Mute/Lock track…） | §3.6、`r90-hold-02-menu.png` |
| 7 | 官方静态资源 | 260 文件 `diff=0` | `official-assets.ps1` |

## 二、改动

### 2.1 手机版整体删除（口径见 docs/50 修订）

`concat/src/platform_ohos.rs`：

```rust
/// This product is a tablet's and a PC's: **there is no phone shell here**
/// (2026-12-01, docs/50 §3.2). `CONCAT_PHONE` is not read on OHOS, so the
/// official phone UI under `ui/phone/` is never worn and a narrow window
/// keeps the desk's dock rather than switching to it.
pub fn phone() -> bool {
    false
}
```

- 上游 `ui/phone/` 4 文件仍原样留在仓库（官方资产零改写），但**不打包、不引用**；`platform::phone()`
  在 OHOS 恒 false，`App::phone` / `Studio::phone` 都跟着 false。
- 规划侧同步删：§3.2 双壳→单壳、§五 现状「手机壳」行、§六 M7 里程碑（编号留空）、§七 逐屏清单、
  §九 应用接续改成「平板 ↔ 鸿蒙 PC」、§11.4 设备矩阵、§十四 排期（50 → **46 轮**）。

### 2.2 一台 GL 设备：卡片借预览的那台

之前是两台：预览/导出用 `concat-export` 的 headless 设备，卡片 `Monitor::off_thread()` 拿不到设备就
`WgpuCompositor::new()` 再开一台（第二个 EGL context，Mali 上多一份驱动状态、多一个崩点）。

```rust
// concat-host/src/preview.rs
pub fn off_thread(&self) -> Option<concat_render::WgpuCompositor> {
    if let Some(gpu) = self.gpu.as_ref() {
        let gpu = gpu.lock()...;
        return (gpu.adapter_info().backend != wgpu::Backend::Vulkan).then(|| gpu.sibling());
    }
    // 没有窗口设备：预览画在共享 headless 设备上，就借它的 sibling。
    concat_export::headless_off_thread()
}

// concat-export/src/lib.rs
pub fn headless_off_thread() -> Option<WgpuCompositor> {
    let sibling = headless_sibling()?;
    (sibling.adapter_info().backend != concat_render::wgpu::Backend::Vulkan).then_some(sibling)
}
```

Vulkan 仍被排除（`#324`：Skia 绕过 wgpu 直提 Vulkan 队列，不能两线程同提）；OHOS 只剩 GL，所以
卡片、预览、导出、consolidate 全在同一台设备上。

### 2.3 触摸改成运行时自己的 touch point

Slint 1.18 的 `PointerPressed` 不带 finger id，第二根手指只能被当成"第二次点击"，所以老桥在
`concat-ohos` 里**主动丢弃第二指**（`set_active_touch_id` 失败即 drop，`input_dropped_down` 计数）。
官方 UI 的时间线是靠 `ScaleRotateGestureHandler` + `event.touch-finger-id` 工作的
（`ui/timeline/lanes.slint` 1473–1762、1597–1620），必须走多指通道。

后端新增一种输入动作，并派发成 `InternalEvent::Touch`（与 winit 后端同一条路）：

```rust
// i-slint-backend-ohos/src/input.rs
PointerAction::Touch { id: i32, phase: TouchPhase }

pub fn to_internal_event(self, scale_factor: f32) -> Option<WindowEvent> {
    let PointerAction::Touch { id, phase } = self.action else { return None };
    ...
    Some(WindowEvent::internal(InternalEvent::Touch { id, position, phase }))
}

// i-slint-backend-ohos/src/lib.rs
match queued.event.to_internal_event(input_scale) {
    Some(event) => target.dispatch_event(event),
    None => target.dispatch_event(queued.event.to_window_event(input_scale)),
}
```

`concat-ohos/src/input.rs` 重写 `on_touch`：

- **手指表**：`Fingers { platform[10], x[10], y[10] }`，把 ArkUI 的 finger id 映射成 Slint 的
  0..n（0 = 鼠标那根"指针"，1 起 = 捏合的第二根），抬手释放槽位、可复用；槽位满 10 指就丢弃并告警。
- **DOWN / MOVE**：按 event.id 取点；**MOVE 还会把其它手指这一帧内的位移一并上报**——ArkUI 一次
  只送一个变化点，而捏合需要两根手指同时动。
- **UP / CANCEL**：先按原 id 报 `Ended/Cancelled` 再释放槽位；全部抬起时 `active_touch_id = -1`。
- `reset_all_touch()` 把后端队列与手指表一起清（surface 重建、切后台、退出三处调用），
  避免"上一根手指没抬"导致下一根从 1 开始。
- 夹具：`#[napi] ui_test_pinch(x1,y1,x2,y2,steps)`（`uitest uiInput` 注不进多点），HUD 新增
  **「双指夹具」**按钮，坐标 `(1200,1771)+(1280,1771)`（时间线轨道区，物理像素），两指对中拉开 2 倍。

### 2.4 长按 → 右键菜单

官方 UI 的片段菜单挂在 `pointer-event` 的 **right 键抬起**上（`ui/timeline/lanes.slint:637–645`：
`if (event.button == PointerEventButton.right) { if (event.kind == up) root.context-requested(); }`），
平板没有右键，所以按住不动就是右键：

- `Fingers` 增 `consumed[10]`；`HOLD: Mutex<Option<Hold>>` 记住"哪根手指、落点、什么时候"。
- 单指 **DOWN** 起一个 `concat hold` 线程，睡 **480 ms**；到点复核同一根手指仍在、仍在 `HOLD_SLOP=20 px` 内，
  就把它变成一次右键：先给该指发 `TouchPhase::Cancelled`（把按下的指针收回去，避免松手时变成第二次点击），
  再发 `Pressed(Right)` + `Released(Right)`，同时把槽位标 `consumed`，真正的 UP 到达时不再上报。
- **MOVE 超 20 px、第二根手指落下、或提前抬手**都会撤掉监听（日志 `a tap, not a hold`），
  所以点击/拖动/捏合都不受影响。

### 2.5 诊断

HUD 的 `uiStats` 每秒把 `input_*` 段单独写一行 hilog（`uiProbe: input running=… input_down=…`），
无障碍树读不到 HUD 或日志被心跳挤掉时仍有一条取证通道。

## 三、真机

### 3.1 冷启动：只有一台设备

```
cards:  16:58:51.673 INFO cards  drawing 107 cards on Maleoon 920 (Gl)          [concat_host::cards, concat cards]
gpu:    16:58:51.650 INFO gpu    memory of Maleoon 920 (Gl) as the compositor's device opened   [concat_render::memory, thread-1]
gpu:    16:58:51.663 INFO gpu    previews draw on Maleoon 920 (Other, Gl)       [concat_render::ladder, thread-1]
crash_reports=0   PASS
```

对照 r89：同一段日志里卡片与预览各开一台，`cards` 线程那次是第二台设备。现在整份日志只有一条
`device opened`，卡片线程直接用预览那台（`[concat cards]` 线程，共享 device/queue）。

### 3.2 双指捏合 → 时间线放大

```
mode=pinch zoom 0 -> 42  spp - -> 0.0129   PASS
touch: 17:01:01.941 INFO input concat-ohos input pinch fixture: (1200,1771)+(1280,1771) steps=12
```

`zoom_calls 0 → 42`、`timeline_spp` 从"未动过"变成 **0.0129**（≈ 1 秒 77 像素，放大后一屏只装 6 s），
截图 `r90-pinch-02-zoomed.png` 里标尺从 `00:00:05…00:00:45` 变成 `00:00:18…00:00:30`，片段被拉宽。
这条链是 `InternalEvent::Touch`(2 指) → Slint `ScaleRotateGesture` → `lanes.zoomed()` → `TimelinePane::pinch`
→ `timeline_spp`，全部走产品代码，只有"手指从哪来"是夹具。

### 3.3 第二根手指不再被丢

`input_dropped_down=0`（老桥每次第二指都会 +1）；日志里 `fingers=1 → fingers=0` 成对出现，
`active_touch_id` 收尾必为 `-1`。

### 3.4 单指回归（点 + 拖）

```
after tap:  input_down=2 input_up=2 input_errors=0 active_touch_id=-1
after drag: input_received=279 input_down=3 input_move=273 input_up=3 input_dropped_down=0 input_errors=0
PASS down=3 up=3 errors=0 active=-1 dropped=0
```

点 `(450,1775)` 命中时间线第一个片段：检查器切到 **Video / Transform**，预览出现变换手柄
（`r90-touch-02-selected.png`）；横拖 `(2400→1200, 1775)` 产生 273 个 move，播放头跟着走，
进程未换、无 input error。

### 3.5 导出（合并设备后仍走 GPU）

```
export done in 1.04 s · 180 frames at 173.1 fps · 1280x720 at 30 fps,
       encoded with oh_avc (hardware), drawn on Maleoon 920 (Other, Gl) …
export finished · ~/Movies/r87cpu.mp4
```

导出与预览共用同一台设备后，`drawn on Maleoon 920` 仍在，帧率比 r89 的 CPU 回退（97–101 fps）
高一档，和 r87 之前"设备导出"同量级。

### 3.6 长按 → 片段菜单

```
mode=hold  clips=1
hold: 17:15:03.539 INFO input concat-ohos input long press: a tap, not a hold (moved or lifted early)
hold: 17:15:24.626 INFO input concat-ohos input long press: a right click at (450,1775) after 480 ms
PASS the hold became a right click
```

`uitest uiInput longClick 450 1775`（片段正中）→ 官方菜单整块弹出：Copy / Duplicate / Paste /
Split at playhead / Delete left / Delete right / Merge selected clips / Freeze frame / Enhance /
Fit to frame / Fill frame / Detach audio / Save Audio As… / Generate captions / Keep voice only /
Remove voice / Mute / Lock track / Delete（`r90-hold-02-menu.png`）。同一轮里前一次普通点击被正确
判成 `a tap, not a hold`，说明 480 ms 的门槛没有把点击吃掉。

### 3.7 官方资源

`ui 82 / locales 26 / cards 107 / text-presets 45`，`TOTAL fork_files=260 diff_entries=0`。

## 四、测试口径（本轮起生效）

按付先生 2026-12-01 的口径，本轮**每个功能点只验 1 次**，四场景各跑一遍全过即收工，不再堆
soak/长稳；遇到不阻断主流程的问题只记"遗留"。`keyboard90.ps1` 的四个模式就是这条口径的模板：

| 模式 | 验什么 | 判定 |
|---|---|---|
| `devices` | 冷启动只有一台设备、卡片画在它上面、进程活着、无崩溃报告 | `cards_lines=1` + 一条 `device opened` |
| `touch` | 单指点选、单指拖时间线 | `input_down/up ≥ 2`、`errors=0`、`active=-1`、`dropped=0` |
| `pinch` | 双指捏合缩放 | `zoom_calls` 增长 + `timeline_spp` 变化 |
| `export` | 导出一个工程 | `export_done` +1、`export_fails=0` |
| `hold` | 长按出片段菜单 | 日志 `a right click at` + 截图里有菜单项 |

## 五、构建与产物

| 产物 | 大小 | SHA256 |
|---|---|---|
| `libconcat_ohos.so` | 234,468,048 B | `7C66638D816E23B44DA50ADF3C8536188C218922C9582419FF02F29AEE2AA333` |
| `entry-default-signed.hap` | 422,417,422 B | `85FBE80615C691BC984D5F6892E3CE2DD64ED694692FC0E355B700EC4C047805` |

## 六、遗留

1. **捏合只有 1 次夹具验证**：真手指的双指（尤其两指不同步移动、第三指落下）没在真机上试过；
   夹具走的是同一个 `InternalEvent::Touch` 入口，但 ArkUI 多点投递的时序没覆盖。
2. **长按只验了片段**：轨道头、媒体卡、预览画面三处的右键菜单没逐个试（同一段合成逻辑，
   但落点元素不同）；长按后不松手继续拖，那一下拖会被 cancel 掉。
3. `uiStats` 的 `input_*` 段只在 HUD 可见时刷新（1 s 定时器），熄屏/后台读不到；日志里的
   `uiProbe: input …` 行会被心跳挤出 hilog。
4. 手机壳代码没删（上游 `ui/phone/` 4 文件仍在），只是 OHOS 不再引用；上游升级时随官方一起走。
5. `clip_count` / `selection_count` 这两个探针只在"键盘选中"路径更新，鼠标/触摸选中不会刷新，
   所以本轮改用 `input_*` 与截图判定（不影响产品，只是探针缺口）。
