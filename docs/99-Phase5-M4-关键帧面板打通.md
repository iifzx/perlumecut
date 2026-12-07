# Phase 5 · M4 · 关键帧面板打通（r110）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码、无编译）
> 结论：Keyframes 面板可进入；**行内钻石按播放头加点并落盘**，曲线视图可切换并绘制，
> **Clear all keys 清空并落盘**。曲线把手拖拽未验（value=100% 时把手贴顶边、半截被裁）。

## 一、真机结果

| 项 | 结果 | 证据 |
| --- | --- | --- |
| 面板进入 | ✅ 预览页头 `(2187,116)` 开 pane 切换器 → **Keyframes** `(2007,326)`，中间栏变 Keyframes | `r110-05-kf2` |
| 选片段后出行 | ✅ Scale/Position X/Y/Rotation/Width/Height/Opacity/Level 八行 | `r110-08-sel` |
| 行内钻石加点 | ✅ Opacity 行钻石 `(1168,683)`：两次点击得两键 `at=0.2554 / 0.3657`、`value=1`、`ease=0,0,1,1` | `r110-09-twokeys` + `108-k1-saved.json` |
| 保存往返 | ✅ Ctrl+S 后 `timelines[0].clips[c4].keys` 两键都在，值不丢 | `108-k1-saved.json` |
| 曲线视图 | ✅ 视图切换右格 `(835,207)` → 曲线页；纵轴刻度 **800% 顶 / 5% 底**，当前行曲线画成顶部直线 | `r110-13-curves` |
| Clear all keys | ✅ `(2119,203)` 后 `keys` 变 null（键全清），保存后仍为空 | `r110-14-cleared` + `108-k2-saved.json` |

播放头用图表标尺点 `(1534,246)` 移动（≈2 s）；曲线页与 dopesheet 用同一播放头。

## 二、坐标（1000107 · 2880×1920）

| 控件 | 物理坐标 |
| --- | --- |
| 预览页头 pane 切换器 | `(2187,116)`；菜单项 Keyframes `(2007,326)` |
| 视图切换：dopesheet / curves | `(760,207)` / `(835,207)` |
| 工具条 Clear all keys | `(2119,203)` |
| 行钻石（Opacity） | `(1168,683)` |
| 图表标尺 | y=246，2 s ≈ x 1534（8 s 片段，lane 726..1209 逻辑） |
| 行 Param 值框（Opacity） | `(1170,683)` 附近 |

## 三、坑：外部替换 concat.json 不生效

本轮想把 `tmp-tools/r96kf`（c4 6 s、3 个 opacity 键）直接推进
`picked/r78proj/concat.json` 再 Ctrl+O，三次都被**旧会话状态覆盖**：

- 第一次：打开后 c4 仍是 8 s、带 `concat.adjust`（r109 状态），Ctrl+S 把夹具盖掉；
- 清 `concat.opened.json`+`cache`、`aa force-stop` 后重推再开：文件变成 3709 B，
  c4 8 s、`keys` 全无——应用启动时按 `app.concat.editor/recents.json` 恢复旧工程，
  Open 同一路径时直接沿用在内存里的旧状态并回写。

**下一轮起**：换夹具要么改目录名（`r11xproj`）+ 先删 `recents.json`，要么不碰夹具、
在面板里直接加点（本轮采用后者，反而更贴近用户路径）。

## 四、遗留

1. **曲线把手拖不动（本轮未验）**：两键 `value=1` 落在纵轴顶端，`KeyHandle` 的
   14 px 命中框有一半被图表 `clip: true` 裁掉，手指没有可抓的落点。要先有一个
   `value<1` 的键（例如在 50% 处把 Opacity 调到 70%）再拖。
2. `KeyHandle` / `EaseHandle` 仍是 14 / 12 px 命中区，r109 只放大了调色曲线与速度把手，
   关键帧面板没吃到同一处理。
3. 工具条的 ease 预设 Select 在本栏宽（约 840 px 显示宽）里没画出来，只看到视图切换、
   前后键与 Clear all keys；需确认是被裁还是 `ease-key` 条件不满足。
   **r111 更正**：Select 只在「键行被激活（active）」时才画；点行内标签与值框之间的空档即可。
4. 点时间线钻石不再自动开 Keyframes 页（本轮点钻石只移播放头/掉选），入口改为 pane 切换器；
   r97 的结论在当前布局下不成立。

## 五、证据

`port/testdata/r110/`：`r110-01-open`…`r110-14-cleared`、`108-k1-saved.json`（两键）、
`108-k2-saved.json`（清空后）、`now.json`（被旧状态覆盖的 3709 B 版本）；备份 `r109-state.json`。
