# Phase 5 · M4 · 转场落点、Ramp 与滤镜层（r105）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：**r104 的三条遗留全部关闭**——转场落在真实切口（start 7.5 / 8 s 切口中点）、
> Ramp in/out 拖值框生效（各 0.5）、Layer/Adjust/Effects 三页可开且 Effects 开关可落盘。
> 新验出滤镜（layer）片段与它的问题：**拖能落层，触屏双击与 `+` 都不可用**。

## 一、结论总表

| 交互 | 结果 | 判定依据（保存回读的工程） | 截图 |
| --- | --- | --- | --- |
| 转场落点（选中 8 s 前的片段） | ✅ | `kind=transition, start=7.5, duration=1, track=T2` | `r105-cut-02-laid` |
| Ramp in 拖值框 | ✅ | `fadeIn 0 → 0.5` | `r105-cut-03-rampin` |
| Ramp out 拖值框 | ✅ | `fadeOut 0 → 0.5` | `r105-cut-04-rampout` |
| 检查器 Layer 页 | ✅ | 标题 Filter，页签 Layer / Adjust / Effects；Strength 100、Ramp in/out 0 | `r105-cut-02-laid` |
| Adjust 页 | ✅ 可开 | 仅一个 `Adjust` 节，转场无参数可改 | `r105-cut-05-adjust` |
| Effects 页 | ✅ | `Effects` 下列 `Dissolve`，带开关、垃圾桶、折叠箭头 | `r105-cut-06-effects` |
| Effects 开关 | ✅ | 点 `(2293,341)` → `"enabled":false` | `r105-effsw` |
| Effects 垃圾桶 | ✅ | 点 `(2757,340)` 效果被删，面板转为 “No effect on this clip yet.” | `r105-fint3` |
| 滤镜卡拖入落层 | ✅ | `kind:"layer", videoEffects:[{id:"concat.fresh",params:{}}]`，落在 T2 播放头 14.93 s | `r105-fdrag` |
| 滤镜层面板 | ✅ | 同一个 **Filter** 面板，Effects 下 Fresh：Intensity 100 / Pop 50 / Brightness 40 | `r105-fdrag` |
| 滤镜参数滑杆 | ❌ | 从 `(2618,410)` 左拖 250 px，`params` 仍 `{}` | `r105-fint5` |
| 滤镜卡双击 / 触屏 `+` | ❌ | 单击只 audition；两击 150/450 ms 都不落层；`+` 只在 hover 出现 | `r105-filterclick`、`r105-fl4` |

## 二、r104 三条遗留的清算

1. **落点 0 s 不是“选不中切口”，是夹具没有切口。** `transition_cut()` 对“一个选中片段”
   要求该片段前面有紧邻的 outgoing；`r95au` 的 c4 只到 6 s，8 s 是个空档，因此退回播放头
   （r104 什么都没选，播放头在 0，`nearest_cut(0, 0.5)` 又把 0 当切口）。新夹具
   `tmp-tools/r105cut` 把 c4 改成 0–8 s、c5 8–14 s，点 c5 后落位得到 **start 7.5**，
   即 1 s 转场居中压在 8 s 切口上。
2. **Ramp 不是“拖点无效”，是拖的起点在标签区。** Ramp 两行都是普通 `Param`（只有一个
   NumberField，不是整行滑杆）；r104 从 `x=2360` 起手，落在标签与读数之间。改从值框内
   `(2750,484)` 起手，向右 85 px，一次写进 0.5；Ramp out 同法。与 r102 的 Fade in 值框一致。
3. **Layer / Adjust / Effects 三页都正常**。转场只有 Effects 有内容（Dissolve 一条）；
   Adjust 是空节。Effects 开关与垃圾桶都已落盘/生效，页签不是摆设。

## 三、滤镜（layer）片段

媒体页 `>` `(600,127)` → 第二排 **Filters** `(355,120)`（注意不是 `(397)`，那是
Adjustments 的命中区）。Fresh 卡中心 `(324,370)`：

- **单击 = audition**：卡片出黄框，顶部 toast “Preview · double-click the card to add it”，
  底部 toast “Showing the look over the picture. Double-click the card, or its plus, to lay it
  on the timeline”。工程不变。
- **双击不成立**：`uitest uiInput doubleClick` 与两次 `click`（间隔 150 / 450 ms）都没有落层。
  `+` 是 `card.has-hover` 才显示的子控件（`media-pane.slint:1036`），触屏没有 hover，因此
  平板用户**只有拖**这一条路。
- **拖入成立**：`(324,370) → (900,1700)` 落成 `kind:"layer"`，`start` 取播放头
  （14.93 / 17.93 s），`trackId=T2`，`videoEffects` 一条 `concat.fresh`，`params {}`。
- **面板**：自动选中新层，检查器仍是 **Filter**，Effects 页展开 Fresh 的三个参数滑杆
  （Intensity 100、Pop 50、Brightness 40）。滑杆从 `(2618,410)` 左拖 250 px 不动，
  `params` 保持 `{}`；点 `(2757,340)` 实际命中垃圾桶，效果被删，面板转为
  “No effect on this clip yet. Pick one from the Library's Effects page.”——删除路径反而成立。

## 四、几何（物理像素，1000107 · 2880×1920）

| 控件 | 坐标 |
| --- | --- |
| 媒体页签 Transitions（冷启） | `(552,120)` |
| 首卡 Dissolve | `(347,387)` |
| Ramp in / Ramp out 值框中心 | `(2765,485)` / `(2765,567)`；起拖点 x≈2750 |
| 检查器 Layer / Adjust / Effects | `(2357,195)` / `(2533,195)` / `(2739,195)` |
| Effects 行开关 / 垃圾桶 / 折叠 | `(2293,341)` / `(2757,340)` / `(2790,340)` |
| Filters 页签（`>` 之后） | `(355,120)` |
| Fresh 卡 / 拖入落点 | `(324,370)` / `(900,1700)` |
| Fresh 参数杆 y | Intensity 410 / Pop 475 / Brightness 540 |

## 五、证据与脚本

`port/testdata/r105/`：`r105-cut-00-open`…`-06-effects`、`r105-effsw`、`r105-ramp-try`、
`r105-ramps.json`、`r105-adjust-try`、`r105-effects-try`、`r105-fdrag`、`r105-fint3`、
`r105-fint5`、`r105-fl4`、`r105-filterclick`、`r105-filters2`、`r105-effsw.json` 与
`r105-cut-summary.txt`、`r105-effsw-summary.txt`；裁剪 `crop-effect.png`、`crop-tabs.png`。

脚本：`port/tools/keyboard105.ps1`（`cut`）。夹具：`tmp-tools/r105cut`（c4 duration 8.0）。
脚本跑通一次；首次把夹具放 `Documents/r105cut` 时文件选择器停在上次目录 `r78proj`、
找不到行而打开了旧工程，改回把夹具覆盖 `Documents/r78proj` 后一次过。`picked/` 下只出现
`r78proj`，与 docs/62 的“同名工程复用 picked/<name>”一致。

## 六、遗留

1. **滤镜参数滑杆不落盘**：Intensity/Pop/Brightness 拖了不动，`params` 恒 `{}`。先查
   EffectPanel 的 `changed` 是否写回 `videoEffects[].params`，再判是命中区还是未接线。
2. **触屏落滤镜层只有拖**：`+` 依赖 hover、双击又不认。产品上应给常显 `+`（候选登记
   §7.1），否则平板用户发现不了。
3. 转场 Adjust 页为空；非转场 layer 的 Adjust 页（调整层参数）未验。
4. 转场两片段多选（band）路径未验；单片段 + outgoing 的路径已证。
5. NumberField 键入仍是软键盘 4 步；本轮批量改值改用拖动（Ramp 已证），键入通道留 M4 尾。
