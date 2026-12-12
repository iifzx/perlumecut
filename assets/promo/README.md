# 宣传素材库

PerlumeCut 鸿蒙版对外宣传素材的统一存放处：界面截图、宣传海报、实拍照片、宣传视频都放这里。

原则：**这里存母版**（原始分辨率、未经压缩）。需要发 README、发商店、发社媒时再从这里导出对应尺寸，不反过来把压缩件当母版。

## 目录结构

```
assets/promo/
├─ images/
│  ├─ ui/        应用界面截图（原始分辨率 PNG，仅本地保留）
│  ├─ posters/   宣传海报 2160×3840（PNG 母版 + JPG 发布版）
│  ├─ banners/   宽幅主视觉 / 横幅（2400×1000 起）
│  └─ photos/    实拍照片、场景图、产品照
├─ videos/       宣传视频、录屏、动效
└─ README.md     素材清单与命名规范
```

配套的宣传站源码在 `site/`，海报网页版在 `site/assets/posters/`（1080×1920 WebP）。

## 命名规范

```
PerlumeCut-<类型>-<序号>-<内容>-<宽x高>.<ext>
```

- 类型：`UI`（界面截图）、`POSTER`（海报）、`BANNER`（横幅）、`PHOTO`（照片）、`VIDEO`（视频）
- 序号：两位递增，同类素材内连续
- 内容：中文短词，能一眼看出画面主体
- 尺寸放结尾：同一画面有多版尺寸时不会互相覆盖

## 清单 · 界面截图

采集于鸿蒙版 1.0.0，设备横屏 2979×2016，演示工程「海风与盐」。

| 文件 | 内容 | 采集时间 | 大小 |
| --- | --- | --- | --- |
| `PerlumeCut-UI-01-首页-最近工程-2979x2016.png` | 首页：欢迎回来、最近工程卡片、版本说明、文档入口 | 2026-12-04 22:31 | 3.76 MB |
| `PerlumeCut-UI-02-编辑器主界面-2979x2016.png` | 编辑器全貌：媒体库、预览、三轨时间线、属性详情 | 2026-12-04 22:31 | 2.41 MB |
| `PerlumeCut-UI-03-片段检查器-2979x2016.png` | 选中片段后的检查器：图像、变换、特效 | 2026-12-05 21:37 | 2.37 MB |
| `PerlumeCut-UI-04-调色-轮盘与曲线-2979x2016.png` | 调色页：色温/曝光/饱和度参数、三路色轮、曲线 | 2026-12-04 22:31 | 2.47 MB |
| `PerlumeCut-UI-05-文字与字幕-2979x2016.png` | 文字与字幕：样式、位置、字号、SRT 导入导出 | 2026-12-05 21:36 | 2.47 MB |
| `PerlumeCut-UI-06-遮罩形状-2979x2016.png` | 遮罩：方形、圆、三角、五边形等形状库 | 2026-12-05 21:36 | 2.42 MB |
| `PerlumeCut-UI-07-滤镜库-2979x2016.png` | 滤镜库：Everyday、Portrait、Cinematic 等分类缩略图 | 2026-12-05 21:37 | 3.02 MB |
| `PerlumeCut-UI-08-视频效果抠像-2979x2016.png` | 视频效果：Chroma Key、Luma Key、Remove Background | 2026-12-05 21:37 | 2.62 MB |
| `PerlumeCut-UI-09-转场库-2979x2016.png` | 转场库：Dissolve、Zoom、Slide、Spin 等 | 2026-12-05 21:37 | 3.03 MB |
| `PerlumeCut-UI-10-动画预设-2979x2016.png` | 动画预设：入场、出场、组合三类缩略图 | 2026-12-05 21:37 | 3.15 MB |
| `PerlumeCut-UI-11-导出默认设置-2979x2016.png` | 导出面板：分辨率、编码器、码率、10 位色彩 | 2026-12-05 21:37 | 1.04 MB |
| `PerlumeCut-UI-12-导出帧率60fps-2979x2016.png` | 导出面板：帧率下拉展开（24–60 fps） | 2026-12-05 21:38 | 1.06 MB |
| `PerlumeCut-UI-13-设置通用-2979x2016.png` | 设置·通用：语言、重建日志、下载项、代理文件等 | 2026-12-04 22:31 | 3.97 MB |
| `PerlumeCut-UI-14-设置外观-2979x2016.png` | 设置·外观：界面材质、缩放、主题、强调色 | 2026-12-05 21:38 | 4.07 MB |
| `PerlumeCut-UI-15-设置版本-2979x2016.png` | 设置·版本：1.0.0 与更新说明 | 2026-12-05 21:38 | 3.48 MB |

## 清单 · 宣传海报

2160×3840 竖版，15 张 UI 系列 + 5 张风格海报。PNG 为母版（仅本地），JPG 为对外发布版（约 0.5–1.2 MB，仓库跟踪）。

### UI 系列 15 张

| 编号 | 标题 | 画面 | JPG 文件 |
| --- | --- | --- | --- |
| 01 | 从最近，接着剪。 | 首页 · 最近工程 | `PerlumeCut-Poster-01-首页-2160x3840.jpg` |
| 02 | 一条时间线，装下整部片。 | 编辑器 · 三轨时间线 | `PerlumeCut-Poster-02-编辑器-2160x3840.jpg` |
| 03 | 每一段，都看得清。 | 片段检查器 | `PerlumeCut-Poster-03-检查器-2160x3840.jpg` |
| 04 | 轮盘一转，调出电影色。 | 调色 · 色轮与曲线 | `PerlumeCut-Poster-04-调色-2160x3840.jpg` |
| 05 | 让字幕，替画面开口。 | 文字与字幕 | `PerlumeCut-Poster-05-字幕-2160x3840.jpg` |
| 06 | 只留下，想留的那块。 | 遮罩形状 | `PerlumeCut-Poster-06-遮罩-2160x3840.jpg` |
| 07 | 换个滤镜，换种情绪。 | 滤镜库 | `PerlumeCut-Poster-07-滤镜-2160x3840.jpg` |
| 08 | 抠掉背景，留下主体。 | 抠像 · Chroma Key | `PerlumeCut-Poster-08-抠像-2160x3840.jpg` |
| 09 | 两段之间，也有呼吸。 | 转场库 | `PerlumeCut-Poster-09-转场-2160x3840.jpg` |
| 10 | 让静止的，也动起来。 | 动画预设 | `PerlumeCut-Poster-10-动画-2160x3840.jpg` |
| 11 | 参数调好，一次成片。 | 导出设置 | `PerlumeCut-Poster-11-导出-2160x3840.jpg` |
| 12 | 六十帧，一帧都不丢。 | 60 fps 导出 | `PerlumeCut-Poster-12-60帧-2160x3840.jpg` |
| 13 | 把习惯，调成你的。 | 设置 · 通用 | `PerlumeCut-Poster-13-通用设置-2160x3840.jpg` |
| 14 | 深色浅色，你说了算。 | 设置 · 外观 | `PerlumeCut-Poster-14-外观-2160x3840.jpg` |
| 15 | 每一版，都算数。 | 设置 · 版本 | `PerlumeCut-Poster-15-版本-2160x3840.jpg` |

### 风格海报 5 张

| 编号 | 标题 | 风格 | JPG 文件 |
| --- | --- | --- | --- |
| A1 | 把每一帧，剪成电影。 | Aurora · 紫蓝极光 | `PerlumeCut-Aurora-01-编辑器-2160x3840.jpg` |
| A2 | 把片子，剪出味道。 | Graffiti · 米色纸感 + 荧光绿 | `PerlumeCut-Graffiti-01-编辑器-2160x3840.jpg` |
| A3 | 打开就能剪，剪完就能发。 | Graffiti B · 荧光绿大字 | `PerlumeCut-Graffiti-B-01-编辑器-2160x3840.jpg` |
| A4 | 把片子，剪成作品。 | Paper · 米白纸感 | `PerlumeCut-Paper-01-编辑器-2160x3840.jpg` |
| A5 | 夏天很短，值得剪得慢一点。 | Summer · 海风与盐 | `PerlumeCut-Summer-01-编辑器-2160x3840.jpg` |

## 清单 · 横幅

| 文件 | 内容 | 尺寸 | 用途 |
| --- | --- | --- | --- |
| `PerlumeCut-Banner-01-KeyVisual-2400x1000.png` / `.jpg` | 左侧「把剪辑台，装进平板」，右侧三张海报叠放 | 2400×1000 | README 顶部、官网 OG、社媒头图 |

README 内使用的是 2400×1000 的 `docs/screenshots/hero-banner.webp`；网页 OG 是 `site/assets/img/og.jpg`（1200×630）。

## 新增素材

1. 图片放 `images/ui/`、`images/posters/`、`images/banners/`、`images/photos/`，视频放 `videos/`。
2. 按上面的命名规范改名，序号接在同类末尾。
3. 在本 README 对应清单末尾补一行：文件、内容、时间、大小。

多版并存（改版前后、不同尺寸）时全部保留，不覆盖旧文件，靠序号和尺寸区分。

## 对外发布前

- **脱敏**：界面截图会露出本机工程路径（如 `/data/storage/el2/base/haps/entry/files/...`），对外投放前裁掉或打码。
- **尺寸**：商店与 README 用压缩版，别直接把 3–4 MB 的 PNG 塞进网页；站点统一走 `site/assets/posters/*.webp`。
- **透明通道**：PNG 母版保留原样，导出 JPG/WEBP 时再转 sRGB、去 alpha。

## 与其它目录的分工

| 目录 | 用途 |
| --- | --- |
| `assets/promo/` | 原始素材母版与发布版，本文件所在处 |
| `site/` | GitHub Pages 宣传站；`site/assets/posters/` 是 1080×1920 WebP，`site/assets/img/` 放 Logo、OG 与界面导图 |
| `docs/screenshots/` | README 与文档直接引用的压缩成片（约 40–100 KB） |
| `dist/agc-perlumecut/` | AGC 上架交付物、海报与竖版图（`dist/` 不进版本库） |

仓库只跟踪海报的 JPG 发布版（约 14 MB）与 `site/` 压缩版；2160×3840 的 PNG 母版和 2979×2016 的 UI 母版留在本地，已由 `.gitignore` 排除，避免把 130 MB 原始素材推进 Git。
