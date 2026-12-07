# Phase 5 · M3 · 转场（r98）

> 2026-12-02 · 包 `com.concutharmony.editor` versionCode **1000107**（复用 r95 构建，未改代码）· 设备 `45P0225805000443`
> 结论：**从媒体页 Transitions 拖/点都能落成转场片段**。判定用保存回读的片段种类，不看画面。

## 一、结论总表

| 交互 | 结果 | 判定依据 | 截图 |
| --- | --- | --- | --- |
| 转场页 | ✅ | 左侧 9 组（All/Basic/Dissolve/Zoom/Slide/Spin/Glitch/Wipe/Light）+ 卡片网格，首卡 Dissolve | `r98-probe-transitions.png` |
| 点卡片落转场 | ✅ | 保存回读 `clips 2→3`，`kinds=video,video,transition` | `r98-apply-01-page.png`、`-02-laid.png` |
| 落点 | ✅ | 转场自己占一条泳道、压在 8 s 的切口上（x≈786 物理），检查器切成 **Filter / Layer**（Strength、Ramp in / Ramp out） | `r98-apply-02-laid.png` |

M3 未验证项减到：行高菜单、轨道删除、多时间线 tabs、拖入素材。

## 二、路径与几何

1. 媒体页签第五格 **Transitions**，物理 **(522, 110)**（`r97-key-03-pane.png` 量的页签行）。
2. 首卡 **Dissolve** 在物理 x 213…437、y 189…456，中心 **(325, 322)**。
3. 夹具两刀 `c4@0`、`c5@8`；先点第二刀（物理 770,1750）再点卡片。

官方语义（`studio/placing.rs:578` `apply_transition`）：转场是**普通片段**（`kind=transition`），
按 `transition_cut()` 找最近的切口落位，长度 `TRANSITION_DURATION`，落完自动选中。
所以"有没有生效"最直接的证据就是 `clips` 多一条且 `kind=transition`；`transitionIn` 那条老路径本轮没碰。

## 三、证据

`port/testdata/r98/`：`r98-probe-transitions.png`、`r98-apply-01-page.png`、`r98-apply-02-laid.png`、
`r98-apply-summary.txt`（`clips 2->3 kinds=video,video,transition` / `PASS`）、`r98-*.log`。

脚本：`port/tools/keyboard98.ps1`（`probe` / `apply`）。

## 四、遗留

1. 只验了 Dissolve；分组筛选（Zoom/Slide/…）、卡片拖到时间线而不是点、转场参数（Strength/Ramp）没验。
2. 转场片段能否再拖动/裁剪/删除没验（它按设计是普通片段，风险低）。
3. 行高菜单、轨道删除、多时间线 tabs、拖入素材。
