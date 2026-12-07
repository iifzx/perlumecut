# 第六十八轮：M1 剪贴板闭环与缩放链路定位（r74）

> 日期：2026-11-30（设备本地时间）· 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· 2880×1920
> 构建：SO 234,157,880 B `428249B6…` · HAP 422,099,661 B `85E17CF2…` · versionCode `1000085` · 证据 `port/testdata/r74/`
> 承接：`docs/63-Phase5-M1-快捷键矩阵收口与作用域定位.md` §五。官方 UI 资产 260 文件零改写。

## 一、结论

- **Ctrl+C / Ctrl+V 通过**：单选 1 个片段后 Ctrl+C，`clipboard_len=1`、`copy_calls=1`；Ctrl+V 后 `pasted_clips=1`，时间线新增 1 个片段（r74-02/03）。全选 11 个片段再复制，`clipboard_len=11`；粘贴 `pasted_clips=11`（r74-06/07）。r73 的“无新片段”是点击标尺清空选择/浮层占用所致，不是剪贴板缺陷。
- **Ctrl+Y 重做通过**：Ctrl+Z 撤销粘贴后片段 11 → 10，Ctrl+Y 回到 11，日志出现 `studio.edit: Redo (shortcut)`（r74-04/05）。
- **Up / Down 跳剪辑点可用**：播放头 0 时按 Down 到 `00:00:01:03`（下一剪辑点）；Up 在 0 处不动（已是最前剪辑点），需从中间位置再验一次（r74-13）。
- **Shift+Left / Shift+Right 十帧步进通过**：`00:00:01:03 → 00:00:00:18 → 00:00:01:03`，24fps 下恰为 10 帧（r74-14/15）。
- **Ctrl+= / Ctrl+- 从“UI 不可见”收窄为“未派发”**：本轮新增 `zoom_calls` / `timeline_spp` 探针，连按 Ctrl+= 与 Ctrl+- 后 `zoom_calls=0`、`timeline_spp` 始终为 `-`；键事件本身到达（2058 `'='`、2057 `'-'`）。即 `zoom()` 从未执行，不是 recentre 抵消或渲染无变化；断点在 chord→菜单派发之间，下一轮用 `on_key_chord` 探针定位。
- **Shift+Backspace 未取得通过证据**：键码 2055 到达，但工程时长保持 `00:00:09:16`、无波纹闭合；是选择态为空还是 chord 未派发待下一轮用片段计数探针区分（r74-10）。
- 统计：`input_errors=0`、`present_fails=0`、`gl_surface_error=none`、`key_repeat=0`；最终 `key_received=61`、`key_down=27`、`key_up=34`（Backspace 与修饰键的孤儿 up 造成偏差）。
- 本轮把 r73 的两项未决各自推进：Ctrl+C/V 收口为通过，Ctrl+=/- 从“UI 不可见”收窄为“未派发”；另新增 Ctrl+Y、Down、Shift+Left、Shift+Right 四项通过。Ctrl+E/W 的平台吞键结论不变。

## 二、代码改动（仅探针，不改官方前端行为）

### 2.1 `concat`：运行时探针模块

`port/engine/crates/concat/src/probe.rs`（新增）：

- 原子计数：`copy_calls`、`clipboard_len`、`paste_calls`、`pasted_clips`、`zoom_calls`、`timeline_spp`（f32 bits，未缩放过为 `-`）。
- `note_copy` / `note_paste` / `note_zoom` 在编辑路径写入，`stats()` 输出一行 `uiStats` 字段；单测 `probes_read_back_what_was_noted`。
- `lib.rs` 增加 `pub mod probe;`。

接线：

- `studio/menus.rs`：`copy_clips` 在空选择早退与写入 clipboard 后调用 `note_copy`；`paste_clips` 在空剪贴板早退与结束时调用 `note_paste(created.len())`。
- `panes/timeline.rs`：`zoom()` 在写入 `seconds_per_pixel` 后调用 `note_zoom(after)`，覆盖 Ctrl+=/-、双指缩放与所有 `TimelineMsg::Zoom*` 路径。

### 2.2 `concat-ohos`：`uiStats` 前置探针

`ui_stats()` 的格式串在 `running=` 之后加入 `concat::probe::stats()`，保证 HUD 文本被截断时探针仍可读；`stats.ps1` 的过滤键增加 `copy_calls=`、`clipboard_len=`、`paste_calls=`、`pasted_clips=`、`zoom_calls=`、`timeline_spp=`。

### 2.3 构建

- `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`：通过。
- SO：234,157,880 B，SHA256 `428249B67A99B34CCC62A384850D7BFA155711F5128A5C2E972B8261CB8F1502`。
- HAP：422,099,661 B，SHA256 `85E17CF2C8AA8ACABAE051902E32528CCB1EFCEBFE174816DE1CC2E6AC0A2FB5`，versionCode `1000085`。
- 装机：`hdc install -r` 成功；官方资产 260 文件零 diff。

## 三、真机证据（r74）

| 快捷键 | 结果 | 观察 / 探针 | 证据 |
|---|---|---|---|
| Ctrl+C（单选 1） | 通过 | `clipboard_len=1`、`copy_calls=1` | `r74-02-ctrl-c-one.png` |
| Ctrl+V（无选中） | 通过 | `pasted_clips=1`，时间线 10 → 11 | `r74-03-ctrl-v-one.png` |
| Ctrl+Z（撤销粘贴） | 通过 | 片段 11 → 10，时长回 `00:00:04:20` | `r74-04-undo-paste.png` |
| Ctrl+Y（重做） | 通过 | 片段 10 → 11，日志 `Redo (shortcut)` | `r74-05-ctrl-y-redo.png` |
| Ctrl+A + Ctrl+C（全选） | 通过 | `clipboard_len=11`、`copy_calls=2` | `r74-06-ctrl-a-c-five.png` |
| Ctrl+V（粘贴 11） | 通过 | `pasted_clips=11`，时长 `00:00:09:16` | `r74-07-ctrl-v-five.png` |
| Ctrl+= ×2 | 未通过（未派发） | `zoom_calls=0`、`timeline_spp=-`，标尺不变；键码 2058 到达 | `r74-08-ctrl-equal-zoom-in.png` |
| Ctrl+- ×4 | 未通过（未派发） | `zoom_calls=0`、`timeline_spp=-`，标尺不变；键码 2057 到达 | `r74-09-ctrl-minus-zoom-out.png` |
| Shift+Backspace | 未决 | 键码 2055 到达，时长保持 `00:00:09:16`，无波纹闭合 | `r74-10-shift-backspace-ripple.png` |
| Down（跳剪辑点） | 通过 | 播放头 `00:00:00:00 → 00:00:01:03` | `r74-13-down-next-edit.png` |
| Shift+Left（-10 帧） | 通过 | `00:00:01:03 → 00:00:00:18` | `r74-14-shift-left-10.png` |
| Shift+Right（+10 帧） | 通过 | `00:00:00:18 → 00:00:01:03` | `r74-15-shift-right-10.png` |

补充：`r74-11-playhead-1s.png` 为 Up 前基线（播放头在 0）；`r74-12-up-prev-edit.png` 在 0 处按 Up 不动，符合“已是最前剪辑点”，Up 的有效性需从中间位置补测。

## 四、边界与未决

1. 探针是测试口径的运行时计数，不进入产品 UI，也不改变官方快捷键语义；`clipboard_len` 是应用内剪贴板，不涉及系统剪贴板。
2. Ctrl+=/- 的断点已从“渲染不可见”收窄到“派发未到达 `zoom()`”：下一轮在 `on_key_chord` 记录 chord 与 resolve 结果（或记录 `on_shortcut` 的 action），一次构建即可判定是“未解析”还是“被 `typing/sheet_open` 拦截”。
3. Shift+Backspace 的 keymap 默认已含 `shift+backspace`，键码 2055 亦到达；未生效更可能是按下时选择为空。下一轮增加 `clip_count` 探针并在明确单选态复测。
4. Up 在播放头 0 处不移动属正常，需把播放头放到中间再验证；Down 已证明跳剪辑点生效。
5. Ctrl+E / Ctrl+W 仍为平台吞按下，结论沿用 r72/r73，未在本轮重复。
6. 本轮打开的工程继承了上一轮未保存的分割状态（10 个片段），因此绝对片段数不是从 5 起算；所有结论均以探针增量与截图对照为准。

## 五、下一轮

1. 在 `on_key_chord` 增加 `chord_calls` / `last_chord` / `last_action` 探针，定位 Ctrl+=/- 的断点；若 chord 未解析，修 `keymap::chord` 对 `=`/`-` 的处理。
2. 增加 `clip_count` 探针，明确单选后复测 Shift+Backspace，并与 Shift+Del 对齐。
3. 从中间播放头复测 Up/Down 两个方向，补齐 F/Q/W 破坏性验证与 Ctrl+O/Q 的平台行为归档。
4. 重新评估 Ctrl+E/W 是否改走原生 XComponent 窗口层 `on_key`，或在 M1 结论中明确记为平台限制。
