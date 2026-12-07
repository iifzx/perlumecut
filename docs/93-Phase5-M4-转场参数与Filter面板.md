# Phase 5 · M4 · 转场参数与 Filter 面板（r104）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：转场落位后自动选中，检查器是 **Filter / Layer** 面板；**Strength 滑杆可用**，值以片段
> `opacity` 落盘（100 → 7%）；Ramp in 的拖点没生效。

## 一、结论总表

| 交互 | 结果 | 判定依据 | 截图 |
| --- | --- | --- | --- |
| 点转场卡落位 | ✅ | `kinds=video,video,transition`、`name=Dissolve`、`videoEffects=[concat.dissolve]` | `r103-trans2-02-laid` |
| 自动选中 + 面板 | ✅ | 检查器标题 **Filter**，页签 Layer / Adjust / Effects，Layer 下 `Strength 100`、Ramps 下 `Ramp in 0` / `Ramp out 0` | 同上 |
| Strength 滑杆 | ✅ | 条 `x 2347..2747 @ y=338`，左拖 → `Strength 7`，落盘 `opacity 0.069` | `r103-trans2-03-strength` |
| Ramp in 拖点 | ❌ | `(2360,485)→(2560,485)` 后仍 0，落盘无 ramp 字段 | `r103-trans2-04-ramp` |
| 转场落点 | 注意 | 本次 `start=0.0`、`trackId=T2`（r98 落在 8 s 切口），最近切口的选取依赖落位前的播放头/选择 | `r103-trans2-02-laid` |

## 二、几何

| 控件 | 坐标（physical） |
| --- | --- |
| 媒体页签 Transitions | `(552,120)` |
| 首卡 Dissolve | `(347,387)` |
| Filter 面板标题 / 视图菜单 | `(2300,110)` / `(2820,110)` |
| Layer / Adjust / Effects | `(2357,195)` / `(2533,195)` / `(2739,195)` |
| Strength 条 | x `2347..2747`，y `338`；值框 `(2765,338)` |
| Ramp in / Ramp out | 值框 `(2765,485)` / `(2765,567)` |

## 三、落盘结构

```json
{"id":"c6","kind":"transition","name":"Dissolve","start":0.0,"trackId":"T2",
 "opacity":0.069,"videoEffects":[{"id":"concat.dissolve","enabled":true,"params":{}}]}
```

转场是普通片段（`kind=transition`），**Strength 就是 `opacity`**；`Ramps` 没有独立字段时整段省略。

## 四、证据与脚本

`port/testdata/r103/r103-trans2-01..04*`、`r103-trans2-summary.txt`、`r103-trans2.log`、`crop-r103-trans2-*`。
脚本 `port/tools/keyboard103.ps1 -Mode trans2`。

## 五、遗留

1. Ramp in / Ramp out 的条不是从条头起拖（值框本身要 scrub 或键入），下一轮换 `NumberField` 的软键盘路径。
2. `Layer` 的 Adjust / Effects 两页、以及 Filter 类片段（非转场）的面板未验。
3. 转场落点为什么是 0 s 而非 8 s 切口：需要在落位前把播放头停到切口再点卡，下一轮固定这个前置。
