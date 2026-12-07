# Phase 5 · M4 · 键入归因与声音页（r102）

> 2026-12-02 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码）· 设备 `45P0225805000443`
> 结论：**数值框键入可用，r101 遗留 1 的凶手是 Ctrl+A**；声音页音量/淡入/人声分离/响度/降噪五项全部落盘。

## 一、结论总表

| 交互 | 结果 | 判定依据（保存后的工程） | 截图 |
| --- | --- | --- | --- |
| Rate 键入（不按 Ctrl+A） | ✅ | `speed 1.0→2.0`、`duration 6.0→3.0` | `r102-typeA-01..03` |
| Opacity 键入（对照） | ✅ | `opacity 1.0→0.59` | `r102-typeB-01/02` |
| 音量滑杆 | ✅ | 150 px 左拖 → `volume 1.0→0.0891` | `r102-sound-01-volume` |
| Fade in 值框 | ✅ | 40 px → `fadeIn 0.52` | `r102-sound-02-fadein` |
| Voice isolation | ✅ | `voice {kind "speech", voice 1.0, background 0}` | `r102-sound2-01-voice` |
| Normalize loudness | ✅ | `filters [{id "concat.loudness", enabled true}]` | `r102-sound3-01` |
| Reduce noise | ✅ | `filters [{id "concat.denoise"}]`（要等约 12 s） | `r102-sound4-01` |
| 文本预设拖入 | ✅ | `clips 2→3 kinds=video,video,text`，`text{content "New title", fontSize 0.09}` | `r102-text3-01` |
| 文本片段点选 | ❌ | 卡范围 900..1010 × 1635..1692，点中心不选中，检查器停在 DETAILS | `r102-text9-01` |
| Enhance voice | ❌ 未写 | 上一行展开后行位下移，点 1097 落空 | `r102-sound4-02` |

## 二、键入归因（r100 / r101 遗留 1 关闭）

同一组件 `NumberField`，同一 `uinput -K` 路径，差一件事：

| 步骤 | r101（失败） | r102（成功） |
| --- | --- | --- |
| 点击字段 | `Click 2745 832` | `Click 2745 832` |
| 等待 | 600 ms | **1500 ms** |
| **Ctrl+A** | **有（`Chord 29 30`）** | **无** |
| 键码 | 3（数字 2） | 4（数字 3） |
| 结果 | 仍 1.0 | **2.0** |

`NumberField` 的 `scrub` 在按下—抬起后自己 `ti.focus()` 并 `select-all()`，再按 Ctrl+A 等于把全选交给
全局键位（时间线的"全选片段"），焦点离开字段，后面的数字进了别处。r100 那次 Opacity 能成，是运气
（同一 Ctrl+A 但当场焦点未失）。**结论：点字段后直接键入，禁止 Ctrl+A。**

## 三、声音页几何（Video/Audio 分段在 `y=112`，Audio 中心 `2655`）

| 控件 | 坐标 |
| --- | --- |
| Video / Audio 分段 | `(2383,112)` / `(2655,112)` |
| Volume Level 滑杆 | x 2280..2833，y 332 |
| Volume 数值框 | (2630, 272) |
| Fade in / Fade out 值框 | (2417, 548) / (2687, 548) |
| Voice isolation 开关 | (2813, 654) |
| Change pitch 开关 | (2813, 735) |
| Normalize loudness | (2813, 882) |
| Reduce noise | (2813, 989) |
| Enhance voice | (2813, 1097) |

注意：**Voice isolation 打开后整页下移**（多出 Speech/Song 分段、Voice/Background 滑杆、"Separating the
voice… 5%" 进度），之后所有行的 y 都要重新量。Reduce noise 的 denoise 通道要几秒才写进 `filters`，
2.5 s 就保存读不到。

## 四、文本

媒体页 `Text & Captions` 页签 `(258,120)` → 预设卡 `Title` 中心 `(335,307)` → 拖到时间线 `(900,1700)`：

```json
{"kind":"text","text":{"content":"New title","fontFamily":"Hanken Grotesk","fontSize":0.09,
 "fontWeight":600,"color":"#ffffff","shadow":true,"align":"center","lineHeight":1.2,...}}
```

片段落在最上面一条空闲轨（`clips` 变 3，`tracks` 4 不变），卡片画在 `900..1010 × 1635..1692`。
**但点这张卡选不中**：点中心 `(955,1664)`、左边缘 `(850,1658)`、`(905,1652)` 三种都只得到无选中的
`DETAILS` 页；同一时刻点视频卡 `(450,1750)` 立刻出 Video/Basic。差在"文本轨在 T3 但命中区"还是
"文字片段要双击"，下一轮先 dump 时间线的命中区再定。

## 五、证据

`port/testdata/r102/`：`r102-typeA-*`、`r102-typeB-*`、`r102-sound*-*`、`r102-audio2-*`、`r102-text*-*`、
`r102-diag-*` 与对应 `-summary.txt` / `.log`；裁剪 `crop-*.png`。

脚本：`port/tools/keyboard102.ps1`，模式 `probe / typeA / typeB / audio / audio2 / sound / sound2 / sound3 /
sound4 / text / text2 / text3 / text4 / text5 / text6 / text7 / text8 / text9 / text10 / diag / pane`。

## 六、遗留

1. **文本片段选不中**（本节 §4）：卡坐标已量准，仍无选中；Shape / Transition / Layer / Filter 面板同样
   要"先选中特殊片段"，这是一条共用前置，下一轮先解决。
2. Enhance voice 未写（Voice isolation / Reduce noise 展开后行位下移，重测坐标即可）。
3. 未验：Shape 面板、Transition 面板、Layer/Filter、Beats、关键帧曲线编辑器、Speed 曲线图形拖点、
   Adjust Curves 图区拖点。
