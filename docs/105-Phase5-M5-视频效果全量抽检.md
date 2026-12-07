# Phase 5 · M5 · 视频效果全量抽检（r116）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改产品代码、未编译）
> 结论：官方 28 条**视频效果 28/28 通过**——加载 → 挂到片段 → 落盘 → 工程往返 → 进导出管线，
> 无一条报错、无 CPU 回退、无崩溃；导出成片 116.000 s，逐段中点抽帧与基线做逐像素差，
> 得到第一张"效果可见度"量化表（`effects-table.md` / `r116fx-contact.png`）。
> 其中 Color Wheels / Contrast / Curves / Exposure / Saturation **默认参数恒等**、
> White Balance 近恒等，是**官方设计**（默认 0 / 6500 K，货架卡用 `[card].params` 展示）；
> 用卡片参数复验（r116fx2）六条全部可见，Bloom Pulse 只对高光生效（阈值设计）。
> 同时把 r115 遗留第 5 条"导出抽帧"做掉：Browse → 发布副本 → `hdc file recv` → ffmpeg 抽帧链路闭环。

## 一、夹具

模板取 r115 工程 r95au 的回读 `port/testdata/r116/r108-fx3-saved.json`（5 段），`tmp-tools/r116fx/make_project.py`
生成 `r116fx/concat.json`：

| 项 | 值 |
| --- | --- |
| 段数 | 29（第 1 段 baseline 无效果，后 28 段各挂一条效果） |
| 每段 | 4.0 s，`sourceStart=0`，`speed=1`，同一条 `d6a.mp4`（`path="d6a.mp4"` 相对名） |
| 轨道 | 全在 `T1`，顺序排 0…112 s |
| 总长 | 116.0 s，1280×720 / 30 fps |
| 效果字段 | `videoEffects:[{enabled:true,id:"concat.<id>",params:{}}]`（默认参数） |

顺序按类别：Shake 4 → Color 6 → Basic 1 → Blur 3 → Stylize 4 → Distort 3 → Cutout 3 →
Light 1 → Retro 1 → Film 2。离线校验：

```
cargo run -q -p concat-project --example probe_keys -- tmp-tools/r116fx/r116fx/concat.json
clip c1 keys=0 [] … clip c29 keys=0 []      # 29 段全解析，无未知 id
```

## 二、方法

1. 夹具推到 `Documents/r116fx`，应用内 File → Open project…（系统 picker 双击进入）打开。
2. 标题栏 Export → 1280×720 / 30 fps → Browse 选 `Documents` → 保存 → 弹「替换」→ 替换 →
   arm → 再导出 → 发布副本到 `/storage/media/100/local/files/Docs/r116fx.mp4`。
3. `hdc file recv` 拉回 `port/testdata/r116/r116fx.mp4`。
4. ffmpeg 在每段中点（2, 6, …, 114 s）抽 1 帧 → `frames/00-baseline.png` … `28-halation.png`。
5. `measure.py`：以 baseline 为参照，**每 4 px 采样**，算 RGB 三通道绝对差的均值/最大值。

> 采样的理由：全画面求和会被大面积纯色带稀释；4 px 采样既保留方块/色边这类高频细节（最大差），
> 又不会被单帧噪声主导（均值）。同一方法贯穿两轮，数值可横向比。

## 三、28 条结果（默认参数）

| 段 | 效果 | 类别 | 均值 | 最大 | 判读 |
| --- | --- | --- | ---: | ---: | --- |
| 01 | Shake | Shake | 2.50 | 165.7 | 位移，边缘最大 |
| 02 | Impact | Shake | 4.99 | 173.0 | 冲击位移 |
| 03 | Beat Shake | Shake | 4.46 | 173.0 | 节拍位移 |
| 04 | Prism Shake | Shake | 2.85 | 172.7 | 带色散位移 |
| 05 | Color Wheels | Color | **0.00** | 0.0 | **默认恒等**（见 §四） |
| 06 | Contrast | Color | **0.00** | 0.0 | 默认恒等 |
| 07 | Curves | Color | **0.00** | 0.0 | 默认恒等 |
| 08 | Exposure | Color | **0.00** | 0.0 | 默认恒等 |
| 09 | Saturation | Color | **0.00** | 0.0 | 默认恒等 |
| 10 | White Balance | Color | 0.01 | 2.0 | 默认 6500 K ≈ 恒等 |
| 11 | Sharpen | Basic | 0.19 | 25.0 | 色带无细节，只有边缘 |
| 12 | Gaussian Blur | Blur | 2.67 | 84.0 | 边界糊 |
| 13 | Motion Blur | Blur | 0.25 | 2.7 | 平滑色带平移量小 |
| 14 | Zoom Blur | Blur | 6.99 | 149.7 | 径向拉伸 |
| 15 | Film Grain | Stylize | 2.88 | 65.7 | 颗粒 |
| 16 | Glow | Stylize | 7.92 | 33.0 | 高光外溢 |
| 17 | Posterize | Stylize | 6.76 | 21.7 | 色阶断层 |
| 18 | Vignette | Stylize | 2.04 | 62.3 | 四角压暗 |
| 19 | Chromatic Aberration | Distort | 0.14 | 5.0 | 默认 4 px，只在边缘 |
| 20 | Fisheye | Distort | 11.41 | 172.7 | 桶形形变 |
| 21 | Pixelate | Distort | 0.41 | 8.7 | 16 px 方块肉眼可见，色带差小 |
| 22 | Chroma Key | Cutout | 17.71 | 139.3 | 绿被抠掉 |
| 23 | Luma Key | Cutout | 4.70 | 20.0 | 暗部被抠 |
| 24 | Remove Black | Cutout | 1.70 | 5.0 | 只动近黑 |
| 25 | Bloom Pulse | Light | 0.03 | 1.7 | 阈值型（见 §五） |
| 26 | Halftone | Retro | 46.35 | 194.0 | 整幅网点，差异最大 |
| 27 | Corona | Film | 0.58 | 20.3 | 只在高光 |
| 28 | Halation | Film | 0.98 | 33.3 | 默认强度低 |

**通过标准**不是"差异大"，而是四件事全做到：效果 id 被解析、片段能预览、`Ctrl+S`/File→Save 后
JSON 里 `videoEffects` 原样、导出成片里该段画面随效果变化。28 条全部满足；其中 5 条颜色效果
默认恒等、White Balance 近恒等，画面"看不出变化"但字段与管线都在（§四给出参数化后的可见证据）。

## 四、默认恒等 = 官方设计

读包目录 `concat-upstream/src/crates/concat-effects/packages/concat.<id>/effect.toml`
（注意目录名带 `concat.` 前缀）：

| 包 | 默认 | `[card].params` |
| --- | --- | --- |
| `concat.color-wheels` | 0 | `lift.x=0, lift.y=-0.6, gain.x=0.35, gain.y=0.45` |
| `concat.contrast` | `amount=0` | `amount=40` |
| `concat.curves` | 直线 | `luma.1=(0.25,0.18), luma.2=(0.75,0.84)` 的 S 曲线 |
| `concat.exposure` | `stops=0` | `stops=1` |
| `concat.saturation` | `amount=0` | `amount=50` |
| `concat.white-balance` | `temperature=6500` | `temperature=4500` |

Bloom Pulse 没有 `[card]`，默认 `amount=50, speed=2`（不是恒等，只是阈值型，见 §五）。

即：**效果包本身默认不动画面，货架卡用卡片参数"演示"效果**。用户点卡加进工程时若沿用默认
params，画面就不会变——这是上游产品语义，不是移植缺口。

复验夹具 `r116fx2`（8 段 × 4 s = 32 s，baseline + 上述 6 条带卡片参数 + bloom）：

| 段 | 效果 | 均值 | 最大 |
| --- | --- | ---: | ---: |
| 01 | Color Wheels | 4.30 | 17.0 |
| 02 | Contrast | 5.01 | 17.3 |
| 03 | Curves | 11.59 | 31.3 |
| 04 | Exposure | 10.62 | 27.7 |
| 05 | Saturation | 16.44 | 43.7 |
| 06 | White Balance | 10.71 | 40.3 |
| 07 | Bloom Pulse | 0.05 | 16.3 |

导出 `r116fx2.mp4`：6,526,977 B / **32.000 s** / 960 帧 / 1.63 Mbps。六条颜色效果全部可见
（拼图 `r116fx2-contact.png`），证明"默认恒等"只是参数问题，渲染管线没有丢效果。

## 五、Bloom Pulse 的阈值

`amount=100, speed=3`（默认 50/2，本轮拉满）下均值仍只有 0.05（最大 16.3）。读 `effect.wgsl`：

- 先按亮度取 `smoothstep(0.55, 1.0)` 的膝点，再取 2.4 次方做权重；
- `pulse = 0.6 + 0.4 * sin(frame.time * speed)`，本身随时间呼吸。

纯色条里只有**绿色带**刚过 0.55 膝点、白色小字有微弱光晕，所以整幅均值极低；把同一段
28.05/28.1/28.15/28.2/28.3 s 五帧互比，最大差 0.01→8.3，说明"呼吸"在动，不是渲染失败。
要肉眼验证应换高光素材（灯、窗、白字）或把 amount 再拉高，归入后续素材轮。

## 六、导出抽帧链路（r115 遗留 5 关闭）

| 步 | 动作 | 结果 |
| --- | --- | --- |
| 1 | 标题栏 Export → 1280×720 / 30 fps / H.264 / 5 Mbps | 面板出现，按钮「Export · ~75 MB」 |
| 2 | Browse → 我的平板/个人/文档 → 保存 | 第一次生成 0 KB 文件后回 cancel（坑 2） |
| 3 | 再 Browse → 保存 → 弹「文件已存在，要替换它?」→ 替换 | `export target armed -> file://docs/storage/Users/currentUser/r116fx.mp4` |
| 4 | 再点 Export | 发布副本 `/storage/media/100/local/files/Docs/r116fx.mp4`，toast「Exported · 75 MB」（预估值，见坑 8） |
| 5 | `hdc file recv` | 31,816,769 B 拉回 PC |
| 6 | `ffprobe` | h264 1280×720 30 fps **3480 帧** + aac，`duration=116.000000`，2,194,259 bps |
| 7 | ffmpeg 抽 29 帧 + `measure.py` | `frames/`、`effects-table.md`、`r116fx-contact.png` |

沙箱路径 `/data/storage/el2/base/haps/entry/files/Movies/r116fx.mp4` **不能**直接 `hdc file recv`
（permission denied），必须走"发布副本"到 `/storage/media/100/local/files/Docs/`。

## 七、触屏交互：三条事实

### 7.1 单击卡片 = audition，不改工程

Effects 页单击任一卡：预览浮层 + 顶部 toast「Preview · double-click the card to add it」，
工程不变（标题仍是 `… saved`，File→Save 回读无新 layer）。证据 `r116-04-shakeclick.png` /
`c-dclick-toast.png`。

### 7.2 双击加效果在触屏上不可用（Slint 1.18.1 机制）

试了三种输入：`uitest uiInput doubleClick`、两次 `click` 间隔 90 ms、单条 shell 里连发两次 `click`。
三次都只重复 audition，没有 layer。

读 `i-slint-core-1.18.1` 源码：

- `input.rs:2247`：触控合成的 `MouseEvent::Pressed` 固定 `click_count: 0`；
- `window.rs:851`：事件进 `process_mouse_input` 前先 `click_state.check_repeat`；
- `window.rs:1087-1089`：**若 `top_item_including_delayed()` 变了**，`click_state.reset()`
  （`input.rs:1345`：count=0、timestamp=None），再用当前事件 `restart`（count=0）；
- 于是第二击最多算到 count=1，`TouchArea` 的 `double-clicked`（需 count==2）永远不触发。

audition 会弹预览浮层/toast，正好改变 top item，所以"第一次点击 → 状态被重置 → 第二次点击
从 0 开始"。这是平台层行为，官方 UI 的 `double-clicked => applied()`（`media-pane.slint:929`）
在触屏上没有入口；桌面端的 hover 加号在触屏上也不存在。

### 7.3 拖卡落点：看轨道满不满，不看手指

| 试验 | 拖到 | 日志/回读 | 结论 |
| --- | --- | --- | --- |
| r95au，Shake 卡 → `(500,1835)`（片段轨，已铺满） | ~3.92 s | `Add effect layer concat.shake at 3.92 s`；回读 `start=20.9297`（轨尾） | 被 `nearest_free_start` 挪到轨尾 |
| r116fx2，Impact 卡 → 片段轨 ~6 s | ~6 s | 回读 `c9 kind=layer trackId=T1 start=32.0` | 同上，层还落在 T1（画面同轨），等于无效层 |
| r116fx2，Shake 卡 → **空白 T2** `(920,1600)` | ~15.1 s | 回读 `c10 kind=layer trackId=T2 start=15.4804` | **按手指时间落点** |
| 拖 c10 芯片 `(970,1693)→(1400,1693)`（1693 是芯片下沿） | +11.85 s | 回读 `c10 start=27.2095` | 芯片可拖，落点按手指 |

机制在 `concat-project/src/commands/clips.rs:227`：`AddLayerClip` 里
`let start = timeline.nearest_free_start(&track_id, start, duration, &[])`；
`placement.rs:64` 在目标轨上找最近的空档，轨道铺满时最近空档就是轨尾。
拖卡日志里的 "at 3.92 s" 只是 drop 时刻，不是最终落点。

**触屏可用的完整链路**：把卡拖到**空白效果轨**（画面上方的 T2/T3/T4）→ 层按手指时间创建 →
再拖层芯片微调。双击/加号缺失时这是唯一路径；拖到**铺满的素材轨**上会得到轨尾的层（其下没有素材，
等于无效），看起来像没生效。

## 八、坑

1. **picker 行要双击进入**，单点只选中；点「选择」后 7–36 s 才回传（`pick_wait_ms`），期间界面像卡住。
2. **导出保存第一次必失败**：生成 0 KB 文件后回 cancel；再 Browse 保存才弹「替换」，替换后才 arm。
3. **「Export again」小按钮无反应**，必须 X 关面板、从标题栏重开 Export，点大按钮才会弹替换框。
4. **`Ctrl+O`/`Ctrl+S` 本轮某个时点后完全不到应用**（`chord_calls` 停在 6，uinput 日志显示按键到达），
   全程改用 File 菜单：`(54,31)` → `Open project… (148,143)` / `Save (147,241)`。
5. **沙箱 Movies 不能 recv**：`hdc file recv` 报 permission denied，`hdc shell cp` 同样 denied，
   `run-as` 不存在；只认发布副本 `Docs/<name>.mp4`。
6. **别用缩略图目测 y**：Read 里是 1590 宽缩略图，芯片又贴着行底，本轮按目测 y 换算两次都点在
   芯片上方（落到轨道空白，点按只 seek 并取消选中），一度误判"层芯片不可点"；改用 `PIL` 扫色块拿
   真实 bbox 后一次命中（Shake 924–1024 × 1642–1692，Impact 1524–1624 × 1722–1890）。
7. `hdc shell mkdir` 在 `Documents` 下 SELinux 拒绝；但 `hdc file send <本地目录> <目标>` 可创建目录。
8. **完成提示报的是预估值**：116 s × 5 Mbps ≈ 75 MB，toast 写「Exported · 75 MB」，
   实际成片 31,816,769 B / 2.19 Mbps（纯色带 VBR 没打满）。数字来自 `outcome.bytes` 还是估算，
   下一轮读导出代码确认；用户看到的"大小"不等于磁盘文件大小。

## 九、几何（1000107 · 2880×1920）

| 控件 | 物理坐标 |
| --- | --- |
| Effects 页分类 | Shake `(52,284)`、Color `(54,328)`、Basic `(54,371)`、Blur `(54,417)`、Stylize `(60,462)`、Distort `(65,509)`、Cutout `(63,556)`、Light `(54,601)`、Retro `(54,647)`、Film `(56,692)` |
| 卡片网格 | 两列中心 x≈336 / 585；首行缩略图 y≈379–572，label y≈590；行距 ≈313 px |
| 时间线标尺 | 0 s 在 x≈373，比例 **36.3 px/s**（r116fx2 实测 670→8.18 s、1215→23.18 s、1760→38.18 s） |
| 轨道行 | T1（素材）芯片 y≈1722–1890；T2 芯片 y≈1642–1692；行高约 110 px |
| 层芯片 | Shake 924–1024 × 1642–1692；Impact 1524–1624 × 1722–1890（选中后有 2 px 高亮边） |

## 十、遗留

1. **触屏双击加效果的修法未拍板**。两条路线：
   (a) 平台层 patch `i-slint-core`：触控合成 Pressed 带 `click_count`，或 top-item 变化时不清零
   （需 vendor/patch，重编译约 17 min）；
   (b) 官方 UI 注册化改动：`media-pane.slint` 卡片 `clicked` 里把"对已 audition 卡片的第二次点击"
   当 `applied()`（改动小，但偏离官方交互语义，需登记）。
2. **132 效果包剩余**：本轮 28 条视频效果，余下的（含 25 条音效）逐条拖/落盘。
3. **音效 25 条**逐条拖、落盘、导出听感。
4. **AI**：字幕/whisper、TTS、旁白、人声分离、模型下载管理页（r115 已撞到三域名 DNS 不可达）。
5. **Bloom/Corona/Halation 需要高光素材**才能肉眼判定，归素材轮；本轮只给数值。
6. **「Export again」无反应**是官方 UI 缺陷，不修，记录。
7. **`Ctrl+O`/`Ctrl+S` 失效的时点**未定位（疑似 picker 返回后焦点未回到窗口），后续用 `chord_calls` 计数复现。

## 十一、证据与脚本

`port/testdata/r116/`：

- 成片：`r116fx.mp4`（31,816,769 B / 116.000 s）、`r116fx2.mp4`（6,526,977 B / 32.000 s）；
- 抽帧：`frames/00-baseline.png` … `28-halation.png`（29 张）、
  `frames2/00-baseline.png` … `07-bloompulse.png` + `bloom-28.05/1/15/2/3.png`（13 张，共 42 张）；
- 量化：`effects-table.md`（28 行）、`r116fx-contact.png`（29 格拼图）、
  `r116fx2-contact.png`（参数化 8 格）、`contact-weak.png`（弱差异 12 格）；
- 交互：`r116-04-shakeclick`（audition toast）、`c-dclick-toast`（toast 裁剪）、`r116-10-shakedrag`（层落轨尾）、
  `r116-49-emptylane`（空白轨落点）、`r116-56-shakesel`（芯片选中）、`r116-57-shakemoved`（芯片拖后）；
- 导出面板：`r116-20-exportui` … `r116-32-done2`、`r116-27-replace`（替换框）；
- 回读：`r108-fx4-saved.json`（r116fx，29 段）、`r108-drag2-saved.json`（r116fx2，9 段）、
  `r108-x-saved.json`（r116fx2 最终，10 段，c10 `T2 @ 27.2095`）。

脚本：`tmp-tools/r116fx/make_project.py`、`make_project2.py`、`measure.py`、`measure2.py`；
驱动 `port/tools/drive112.ps1`（本轮新增 `dclick`/`dtap`/`dtap2`/`ctrl-o`，`Dump` 的 glob 改为
`picked/*/concat.json` 取最新）。
