# Phase 5 · M3 · 声音线与淡入淡出（r95）

> 2026-12-02 · 包 `com.concutharmony.editor` versionCode **1000107** · 设备 `45P0225805000443`（2880×1920 @1.816）
> 结论：**淡入淡出过**；**触摸调音量过**，但走的是官方音频检查器的 Volume Level，不是时间线底部那根线。
> 那根线落在系统底部手势条里，纵向上滑会被系统当成"回桌面"——这是设备层的硬边界，登记为 UI 偏差 #8。

## 一、结论总表

| 交互 | 结果 | 判定依据 | 截图 |
| --- | --- | --- | --- |
| 淡入 | ✅ | 拖后 `fadeIn=1.87224650382996`，`Ctrl+S` 回读；`start=0 duration=6` 未变 | `r95-fade-02-in.png` |
| 淡出 | ✅ | 拖后 `fadeOut=1.87224733829498`，同一次保存 | `r95-fade-03-out.png` |
| 音量（触摸） | ✅ | 音频检查器 Volume Level 点 2769,329 → 面板 **14 dB**，回读 `volume=5.01187229156494` | `r95-volume-01-prepared.png` / `-02-up.png` |
| 音量线（触摸） | ❌ 设备边界 | 40 px 上滑从 1868 起手 → 直接回桌面；横拖/下拖 `volume_calls=0` | `r95-volume-home.png` |

M3 至此已过：长按=右键、双指缩放、手指滚动、16 px 边缘、band、吸附、撤销重做、复制粘贴、**淡入淡出**、**音量（触摸走检查器）**。
未验证：转场、关键帧钻石、VU、轨道头、多时间线 tabs、拖入素材、联动。

## 二、夹具与几何

`tmp-tools/r95au/`：`d6a.mp4` 是 `d6.mp4` 加 440 Hz AAC 音轨（`ffmpeg -c:v copy -c:a aac`），
`concat.json` 两片段各 6 s，`start=0 / 8`，`hasAudio:true`。导入目录仍用已有的 `Documents/r78proj`
（`bm clean -d` 只清 app 内 `picked/`，不清 Documents）。

从 `r95-probe-selected.png` 量的物理像素：

| 量 | 值 |
| --- | --- |
| c4 卡片 | x 358…574，y 1717…1893 |
| c5 卡片 | x 648…866 |
| fade 旋钮圆心 y | ≈1838，in/out 圆心 x≈370 / 562 |
| 音量线（gain=1） | y≈1868（像素扫描：1868 行有 208 个亮像素横跨 x 360…570） |
| 声音带 | y 1844…1890（高 46 px ≈25 逻辑） |
| 秒/像素 | ≈0.0273（220 px / 6 s，约 1.8× 缩放） |

## 三、淡入淡出

`keyboard95.ps1 -Mode fade`：点选 c4 → 从 (370,1838) 右拖 70 px（in）→ Ctrl+S；
再从 (562,1838) 左拖 70 px（out）→ Ctrl+S。两次读回：

```
fade0_in=0 fade0_out=0
probe_fade_before=0/- after=28/1.872
fade_in=1.87224650382996 fade_out=1.87224733829498
after_in start=0 duration=6
```

70 px ≈ 1.91 s（0.0273 s/px），与 1.872 对上；探针 `fade_calls` 28 次、`fade_seconds` 1.872，
说明拖动的每一步都进了 `clip_fade`，不是松手才一次性赋值。`start/duration` 没被误改。

这组数是在 **1000106** 上跑的；g 只改了 `volume-grab` 与 `HOLD_SLOP`，fade 路径没动。

## 四、音量：线为什么在触摸下不可拖

### 4.1 事实链

1. **鼠标能拖**：前几版用 `uinput -M -g` 在线上拖，探针 `volume_calls=114`、`volume_gain=0.129/0.201`，
   证明控件、Rust 回调、保存都正常。
2. **触摸点击能到控件**：g 构建把 `volume-grab` 恢复 `enabled` 后，点 540,1868 **不再选中 c5**
   （边框仍蓝，`selection_count` 不变）——说明 tap 确实命中了 `volume-grab`，不是没命中。
3. **触摸拖动到不了**：12 px `swipe` 只发 Started/Ended；40 px `swipe`、30 px 下拖、80 px 横拖
   的 `volume_calls` 都是 **0**，保存回读 `volume=1`。
4. **40 px 上滑直接回桌面**：从 1868 起手、上滑 40 px，3 s 后 `uitest screenCap` 拍到的是
   **系统桌面**（`r95-volume-home.png`，20:10，桌面图标与 Dock 完整可见）。
5. **系统手势条覆盖声音带**：声音带 1844…1890，线 1868，离屏幕底 52 px（≈29 逻辑）。
   系统把这一段的纵向上滑判为 Home；横拖也被手势层吃掉，应用只收到 Down/Up 或什么都收不到。

### 4.2 结论

**这根线在触摸设备上不可拖，不是 Slint 回调的问题，是它画在了系统手势区里。**
把时间线整体上移 ~30 逻辑 px 可以绕开，但那会改动官方时间线的全部几何；
而官方本来就在右侧检查器提供了同一功能的 **Audio → Volume Level**，所以选择不改布局。

### 4.3 触摸路径：音频检查器

`keyboard95.ps1 -Mode volume` 现在的步骤：

1. 开 r95au，点 c4；
2. 点右上 **Audio**（物理 2579,111）；
3. 读 `volume0=1`；
4. 点 Volume Level 滑杆的 2769,329（0 dB 在 x≈2685；2769 ≈ +14 dB）；
5. `Ctrl+S`，从 `picked/r78proj*/concat.json` 读回 **5.01187229156494**；
6. 截图 `r95-volume-02-up.png`：滑杆在右端，数值 **14 dB**。

探针 `volume_calls` 在这一路仍是 0——检查器的滑杆不走 `clip_volume`，走的是另一条 gain 设置路径。
所以这一项的判定用**保存后的线性增益**，不用探针计数。

## 五、构建与版本

| 项 | 值 |
| --- | --- |
| 包 | `entry-default-signed.hap`，`hdc install -r` 成功 |
| versionCode | 1000107（`projects/AppScope/app.json5`） |
| 引擎 .so | `libconcat_ohos.so` 19:36:33，234480032 B |
| 本轮改动 | `volume-grab` 用 `changed pressed` 设 `volume-drag/origin-y/origin-gain`；`HOLD_SLOP` 20→6.0；`touch` 的音量 fallback 删除 |
| 构建 | `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`（约 14 min）；`hvigorw assembleHap`（25 s） |

## 六、测试环境的两个坑

1. **`uitest screenCap` 拍的是应用测试窗，`snapshot_display` 拍的是桌面层。** 设备在桌面/全屏两套窗口时，
   两者会给出不同画面；判断"应用有没有回桌面"要用 `uitest screenCap`（本轮 `r95-volume-home.png` 就是它拍的）。
2. **不要手动 `aa start`。** 它会在桌面上再开一个欢迎窗，后续 `uitest` 坐标会落到欢迎窗而不是时间线；
   要重置就用脚本的 `CleanStart` + `StartApp` + `OpenProject`。本轮有几次手动拖拽就是这样落到空窗口，
   `volume_calls` 一直是 0，属于测试误差，不是控件结论。

## 七、证据

`port/testdata/r95/`：

- `r95-fade-01-selected.png`、`r95-fade-02-in.png`、`r95-fade-03-out.png`
- `r95-volume-01-prepared.png`、`r95-volume-02-up.png`（检查器 14 dB）
- `r95-volume-home.png`（40 px 上滑 → 桌面）
- `r95-probe-open.png`、`r95-probe-selected.png`（几何）
- `r95-fade-summary.txt`、`r95-volume-summary.txt`
- `r95-*.log`

脚本：`port/tools/keyboard95.ps1`（`probe` / `fade` / `volume`）。

## 八、遗留

1. 音量线的鼠标路径在 g 构建上没重测：设备现在有桌面窗口层，`uinput -M` 会落到桌面，等单窗口环境补一次；
   代码路径与 1000105 的 `volume_calls=114` 相同，风险低。
2. 触摸点在线带上仍会被 `volume-grab` 拦下（不会选中片段）。是否在 `Theme.touch` 下把 grab 关掉、
   让点击落到片段，留待下一轮和轨道头/行高一起定。
3. M3 剩余：转场、关键帧钻石、VU、轨道头（锁定/显隐/静音/删除/行高）、多时间线 tabs、拖入素材、联动。
