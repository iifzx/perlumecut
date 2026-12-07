# 第六十七轮：M1 快捷键矩阵收口与作用域定位

> 日期：2026-11-30（设备本地时间）· 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· 2880×1920
> 构建：沿用 r72（本轮无源码改动）SO 234,150,312 B `FBDE89FC…` · HAP 422,096,108 B `40F721F3…` · versionCode `1000084` · 证据 `port/testdata/r73/`
> 承接：`docs/62-Phase5-M1-字段键盘与快捷键矩阵.md` §六。官方 UI 资产 260 文件零改写。

## 一、结论

- **Ctrl+D 的作用域已定位**：官方 `duplicate` / `mute` 只在“唯一选中”时执行（`studio/keyboard.rs` 的 `sole_selection()` 分支）。本轮单选 1 个标题后 Ctrl+D 通过：5 个片段 → 6 个，时长 3s → 6s，副本落在源片段之后同轨；Ctrl+Z 回到 5。r72 的“无可见副本”是因为当时 5 个标题全选，动作被静默跳过。
- **Ctrl+B 分割通过**：无选中时在播放头 1s 处切开全部 5 条轨（5 → 10 片段）；有选中时只切选中项，与 `split_at(at, true)` 一致。
- **Shift+Del 波纹删除通过**：10 → 9，空隙被闭合；日志 `Ripple delete: 1 clip (shortcut)`。
- **Ctrl+Z / Ctrl+Shift+Z 通过**：撤销 9 → 10，重做 10 → 9。
- **字母工具键 B / H / N / S 均通过**：剃刀、手形、吸附（磁铁由绿转灰）、预览轴线（铅笔）工具栏状态均可见切换。
- **Ctrl+= / Ctrl+- 仍未决**：事件到达（键码 `2058 '='` / `2057 '-'`），连按 4 次后时间线标尺仍为 5s/181px。官方链路是 `zoom-in → TimelineMsg::ZoomIn → zoom(1/1.4)`（`panes/timeline.rs`），但界面无可观测变化，需下一轮在 `zoom()` 内加 `seconds_per_pixel` 探针定位。
- **Ctrl+C/V 本轮未取得通过证据**：两次尝试均无新片段。第一次点击标尺清空了选择；第二次点击片段弹出“删除”浮层，`sheet_open()` 为真时除 `save` 外所有 chord 都不派发。代码侧 `copy_clips` 使用进程内 `clipboard`，为空时 `paste_clips` 直接 return。需在无浮层、纯键盘选中态下重测。
- **Ctrl+E 仍被系统吞按下**：`received=2 / down=1 / up=1`，只有 Ctrl 的一对事件；E 的按下与释放均未到应用，导出对话框不出现。r72 结论维持。
- **Ctrl+W 部分到达**：`received=3 / down=1 / up=2`，工程未关闭；与 r72“仅 release”不同，说明该键的吞键行为与焦点/路径有关，不能按固定结论归档。
- 本轮把矩阵从“7 项通过”推进到“12 项通过 + 3 项未决/部分到达”，但仍不是“≥50 项快捷键认证”。

## 二、代码定位（本轮只读，不改源码）

- `port/engine/crates/concat/src/studio/keyboard.rs:53` — `"duplicate" | "mute" => { if let Some(id) = self.sole_selection() { ... } }`，这是 Ctrl+D 的“唯一选中”门槛。
- `port/engine/crates/concat/src/studio/menus.rs:498` `copy_clips` / `:540` `paste_clips` — 进程内 `self.clipboard`，空剪贴板直接 return，不落系统剪贴板。
- `port/engine/crates/concat/src/lib.rs:2059` — `if action != "save" && (typing(&app) || shell.studio.borrow().sheet_open()) { return; }`，浮层/输入态会吞掉除保存外的全部 chord，直接解释了 Ctrl+C/V 第二次尝试。
- `port/engine/crates/concat/src/lib.rs:2671` — `zoom-in` / `zoom-out` → `Msg::Timeline(TimelineMsg::ZoomIn/ZoomOut)`。
- `port/engine/crates/concat/src/panes/timeline.rs:30,199-207,258` — `ZOOM_STEP = 1.4`，`zoom()` 修改 `seconds_per_pixel` 后 `recentre(playhead)`。

## 三、真机功能证据（r73）

| 快捷键 | 结果 | 观察 | 证据 |
|---|---|---|---|
| Ctrl+D（单选 1 个标题） | 通过 | 片段 5 → 6，时长 3s → 6s，副本紧随源片段同轨 | `r73-02-ctrl-d-duplicate.png` |
| Ctrl+Z（撤销复制） | 通过 | 片段 6 → 5，时长回 3s | `r73-03-ctrl-z-after-dup.png` |
| Ctrl+B（播放头 1s） | 通过 | 5 条轨全部在 1s 切开：5 → 10 | `r73-05-ctrl-b-split.png` |
| Shift+Del（选中左半段） | 通过 | 10 → 9，波纹闭合；日志 `Ripple delete: 1 clip (shortcut)` | `r73-06-shift-del-ripple.png` |
| Ctrl+Z（撤销波纹删） | 通过 | 9 → 10 | `r73-07-undo-before-redo.png` |
| Ctrl+Shift+Z（重做） | 通过 | 10 → 9 | `r73-08-ctrl-shift-z-redo.png` |
| B | 通过 | 剃刀图标黄色高亮 | `r73-12-key-b-split-tool.png` |
| H | 通过 | 手形平移图标黄色高亮 | `r73-13-key-h-pan.png` |
| N | 通过 | 磁铁吸附由绿转灰 | `r73-14-key-n-snap.png` |
| S | 通过 | 预览轴线（铅笔）图标高亮 | `r73-15-key-s-preview-axis.png` |
| M（单选片段） | 事件到达，效果未确认 | 无可视静音标记 | `r73-16-key-m-mute.png` |
| Ctrl+= ×4 / Ctrl+- ×4 | 未决 | 键码 2058 `'='`、2057 `'-'` 到达；标尺间距不变（5s/181px） | `r73-10`、`r73-11`、`r73-21`、`r73-22` |
| Ctrl+C / Ctrl+V | 未取得通过证据 | 两次尝试均无新片段（选择被清空 / 浮层占用） | `r73-04`、`r73-20`、`r73-23/24` |
| Ctrl+E | 未通过（平台吞键） | `received=2 down=1 up=1`，无导出对话框 | `r73-17-ctrl-e-export.png` |
| Ctrl+W | 部分到达 | `received=3 down=1 up=2`，工程未关闭 | `r73-18-ctrl-w.png` |

统计：`input_errors=0`、`present_fails=0`、`gl_surface_error=none`；最终 `key_received=65`、`key_down=30`、`key_up=35`（含 Ctrl+E/W 缺 up、Backspace 合成路径的既有偏差）、`key_repeat=0`。
注：证据图带 HUD 覆盖层（读取统计时 HUD 处于展开态），布局与工具栏状态仍可辨；下一轮可在采样后收起 HUD 重拍关键帧。

## 四、边界与未决

1. Ctrl+D / M 的“唯一选中”门槛是官方行为，不是移植缺陷；多项选中时应改用复制粘贴或逐项操作。
2. Ctrl+C/V 需要用键盘选中（Ctrl+A 后取消其余、或方向键跳剪辑点）在不弹浮层的状态下重测；若仍失败，再查 `clipboard` 写入分支与 `paste` 的空剪贴板早退。
3. Ctrl+= / Ctrl+- 建议在 `zoom()` 增加 `uiStats.timeline_seconds_per_pixel` 或 `log::info!` 探针，一次构建即可判定“未派发 / 派发但被 recentre 抵消 / 缩放极限”。
4. Ctrl+E / Ctrl+W 的按下被平台吞，ArkTS 侧 `onKeyPreIme` 已证明无效；下一步按 docs/62 的计划评估原生 XComponent `on_key` 在窗口层接收。
5. 完整矩阵仍缺：Ctrl+O/Q、Ctrl+Y、Shift+Backspace、Ctrl+Shift+S、F/Q/W 的破坏性验证、Up/Down 跳剪辑点、Shift+Left/Right 十帧步进。
6. 本轮未改源码，构建哈希与 r72 相同；所有结论均可由 `port/tools/keyboard73.ps1` 复跑。

## 五、下一轮

1. 用键盘选中态重测 Ctrl+C/V，并把 `clipboard.len()` 暴露到 `uiStats`，区分“未复制”与“未粘贴”。
2. 给时间线缩放加探针，定位 Ctrl+=/Ctrl+- 的真实断点。
3. 归档 Ctrl+E/W 为“平台吞按下”，或改走窗口层 `on_key`；二者先做小实验再决定。
4. 补 Ctrl+O/Q、Ctrl+Y、Shift+Backspace、Up/Down、Shift+Left/Right；按“通过 / 平台吞键 / 焦点依赖 / 未实现”四类收口。
