# Phase 5 · M5 · 媒体库九页与图层投放（r114）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码、无编译）
> 结论：**媒体库 9 个主页面全部出图**（媒体 / 音频 / 文本与字幕 / 贴纸 / 转场 / 特效 / 滤镜 / 调节 / 模板），
> 标签条横向滚动可用；**特效卡与调节层拖入时间线**分别落成 `concat.impact` 与 `concat.adjust`
> 的 `kind:"layer"` 片段。M5「目录」第一块立住。

## 一、九页清单（真机截图）

| 页 | 左栏 | 内容 | 证据 |
| --- | --- | --- | --- |
| Media | Media / All media / Video·Audio·Images·Generated(Speech·Processed) | 1 张卡 `d6a.mp4`，Import 在顶 | `r114-01-media` |
| Audio | Sounds / My sounds / Voices(Voices·Styles) | 空态「No sounds of your own yet…」+ Import sounds | `r114-02-audio` |
| Text & Captions | Text(Styles·Languages) / Captions(Auto captions) | 预设网格：Title / Poster / Bold caption / Comic / Editorial / Retro… | `r114-03-text` |
| Stickers | Stickers / Shapes | 15 形货架：Square / Rounded square / Circle / Ring / Triangle / Pentagon / … / Star | `r114-04-stickers` |
| Transitions | All / Basic / Dissolve / Zoom / Slide / Spin / Glitch / Wipe / Light | Dissolve、Blur Dissolve、Fade to Black/White、Film Burn、Zoom… | `r114-06-transitions` |
| Effects | **Video Effects**(All·Shake·Color·Basic·Blur·Stylize·Distort·Cutout·Light·Retro·Film) + **Audio Effects**(All·Voice·Tone·Space·Clean) | Shake / Impact / Beat Shake / Prism Shake / Exposure / Contrast… | `r114-09-effects` |
| Filters | All / Everyday / Portrait / Cinematic / Color / Retro / Stylized / Food / Scenery / Film / Black & White / Vibe | Fresh / Vivid / Clean / Soft Light / Golden Hour / Cloudless Sky… | `r114-10-filters` |
| Adjustments | Adjustment layer / LUTs | 一张 Adjustment layer 卡 + LUT 货架 | `r114-11-adjust` |
| Templates | My templates | 空态 + 「Save this project as a template」 | `r114-12-templates` |

## 二、图层投放（工程往返）

| 动作 | 落盘 | 证据 |
| --- | --- | --- |
| Effects → Impact 拖到时间线 | `c6 kind="layer" start=14.9297 effects=[concat.impact]` | `r114-13-effectdrop` |
| Adjustments → Adjustment layer 拖到时间线 | `c7 kind="layer" start=14.9297 effects=[concat.adjust]` | `r114-14-adjustdrop` |
| 保存往返 | 两条图层与原 c4/c5（笔刷、chroma、5 遮罩）共存 | `r108-fx-saved.json` / `r108-adj-saved.json` |

时间线观感：Impact 是橙卡「Imp…」，Adjustment 是紫卡「Adju…」，都落在投放处的轨道上。

## 三、几何（1000107 · 2880×1920）

| 控件 | 物理坐标 |
| --- | --- |
| 标签条首屏六页 | Media `(71,112)`、Audio `(158,112)`、Text & Captions `(248,112)`、Stickers `(366,112)`、Transitions `(484,112)`、`>` `(598,112)` |
| 滚动后七页 | `<` `(60,112)`、Transitions `(168,112)`、Effects `(273,112)`、Filters `(350,112)`、Adjustments `(456,112)`、Templates `(565,112)`、`>` `(600,112)`、格子菜单 `(669,112)` |
| 卡片（两列） | 左列 x≈282、右列 x≈591；首行 y≈427，卡片高约 270、行距约 300 |
| 时间线投放点 | 视频轨 `(900,1700)`、下一轨 `(900,1815)` |

## 四、三条坑

1. **标签条只露 6 页，其余藏在 `<` `>` 后面**，而且滚动后**同一页的 x 会变**（Transitions 从 484 变 168）。
   先截图定位再点，别记死坐标。
2. **Templates 被 `>` 压掉一半**（裁到「Temp…」）：要么先滚到头，要么点 `(565,112)` 的残段；
   本轮点 430 时空条还没滚，落到了 Transitions 上，白拍一张。
3. **投放点决定轨道**：y=1700 落视频轨上一层，y=1815 又下一层；两次都在播放头 14.93 处落位
   （拖入起点不决定 start，落点 x 才决定）。

## 五、遗留

1. **LUT 导入未验**：仓库里没有 `.cube`，下轮造一个（identity + 一条强对比）再走系统选择器。
2. **模板保存未验**：`Save this project as a template` 会写用户模板库，留到 M5 目录轮一起看。
3. **132 个效果包未逐类抽帧**：本轮只抽了 Impact 一条（r105 抽过 Fresh 滤镜、r104/105 抽过 Dissolve）。
4. **Audio Effects 25 条未逐条拖**：货架在 Effects 页的下半段（Voice/Tone/Space/Clean 四类），未拖过音频效果。
5. 音频页 `My sounds` 是空的（没有导入过音效），`Voices` 子页未点。

## 六、证据与脚本

`port/testdata/r114/`：`r114-01-media` … `r114-14-adjustdrop`、`c-*.png`（左栏裁剪放大）、
`c-tabs.png`（标签条放大）、`c-timeline.png`（投放后的时间线）、
`r108-fx-saved.json` / `r108-adj-saved.json`。脚本沿用 `drive112.ps1`。
