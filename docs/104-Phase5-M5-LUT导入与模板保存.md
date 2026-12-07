# Phase 5 · M5 · LUT 导入与模板保存（r115）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000107**（未改代码、无编译）
> 结论：两条媒体库"写盘"链路闭环——**`.cube` 导入**（系统选择器 → 沙箱副本 → `effects/` 包 →
> 货架卡 → 点选应用 / 拖入成层 → 工程往返 → 重启仍在）；**模板保存**（toast →
> `templates/<名>/template.json` + `poster.jpg` + `assets/` → 重启仍在）。
> r114 遗留的 1、2 两条关闭。

## 一、LUT 导入闭环

夹具：`tmp-tools/r115lut/make_cubes.py` 生成三个 17³ 表（红变化最快，132 KB 上下），
推到 `/storage/media/100/local/files/Docs/Documents`：

| 文件 | 内容 | 用途 |
| --- | --- | --- |
| `r115-identity.cube` | `out = in` | 链路对照（未导入） |
| `r115-warm.cube` | `r×1.18+0.04 / g×0.92 / b×0.72` | 暖调（未导入） |
| `r115-invert.cube` | `1-in` 每通道 | **本轮导入**，画面一眼可辨 |

| 步 | 动作 | 结果 | 证据 |
| --- | --- | --- | --- |
| 1 | Adjustments → LUTs → `Import a LUT (.cube)` `(446,214)` | 系统「选择文件」sheet | `r115-03-picker` |
| 2 | 我的平板 → 个人（双击）→ 文档（双击） | 列表见三个 `.cube`（类型显示「其他」） | `r115-04-nav` |
| 3 | 勾行左端 checkbox `(550,555)` → 已选 1/100 → 「打开」`(2248,1609)` | 回到编辑器，toast「Imported 1 LUT(s); find them under Adjustments › LUTs」 | `r115-05-imported`、`c-lut-toast` |
| 4 | 货架 | 卡片 `r115-invert`，缩略图是反相人像（包自带 shader 画的） | `c-lut-shelf` |

落盘包（`files/app.concat.editor/effects/user.r115-invert`）：

```
effect.toml   230 B   format=2 / id=user.r115-invert / kind=filter / category=Imported / [lut] file=look.cube / space=display
effect.wgsl   196 B   fn effect(uv){ look(...) }
look.cube 132,728 B   原表（17³，BOM 无）
```

## 二、LUT 的两种用法

| 用法 | 动作 | 落盘 | 证据 |
| --- | --- | --- | --- |
| 点选 → 应用到选中片段 | 选中 c4（`435,1730`）→ 点卡 `(331,485)` | 预览红/绿/蓝 → **青/品红/黄**（全反相）；检查器自动跳 Effects 页，`r115-invert` / Intensity 100%；`c4 effects=[user.r115-invert]` | `r115-06-applied`、`c-lut-preview`、`c-lut-inspector`、`r108-lut-saved.json` |
| 拖卡 → 时间线成层 | `swipe (331,485)→(900,1815) 400 ms` | 新增 `c8 kind="layer" start=17.9297 effects=[user.r115-invert]`，时间线紫卡「r115…」 | `r115-13-lutdrop`、`c-lut-layer`、`r108-lutdrop2-saved.json` |

工程往返：`Ctrl+S` 后回读，c4/c8 两条都在，c5（chroma）、c6（impact）、c7（adjust）原样。
**重启**（force-stop → 启动页 → 点最近工程 r95au）：`Clips 5 / Duration 00:00:20:27`，
播放头 0 处画面已反相，LUT 货架卡仍在（`r115-16-lutpersist`）。

**Intensity 可调**：Top 页签 Effects（`2694,121`）→ 拖 Intensity 滑杆（轨道 `2291..2792 @ y=386`）
右端把手向左 400 px → 值 **100→0**，预览同步回到原色（`r115-20-intensity`），落盘
`c4.videoEffects[user.r115-invert].params.intensity=0`。复值：把手在左端时再拖无效（命中区只有把手），
点值框 `(2728,388)` 会弹软键盘；改用键盘「123 → 1/0/0 → 点画布失焦」回到 **100**，
落盘 `intensity=100`（`r115-25-int100`、`r108-undo-saved.json`）。

## 三、模板保存

| 步 | 动作 | 结果 | 证据 |
| --- | --- | --- | --- |
| 1 | 标签条滚到 Templates `(600,114)`，再点一次 `(553,114)` | 左栏 `Templates / My templates`，按钮「Save this project as a template」+ 空态 | `r115-09-templates3` |
| 2 | 点按钮 `(469,214)` | toast「Saved template “r95au template”」 | `r115-10-templatesaved`、`c-template-toast` |

落盘（`files/app.concat.editor/templates/r95au template/`）：

| 文件 | 大小 | 内容 |
| --- | --- | --- |
| `template.json` | 61,590 B | 完整工程：`name="r95au template"`、4 clips（c4/c5 video `media=m4`，c6/c7 layer）、`slots=0` |
| `poster.jpg` | 3,810 B | 封面 |
| `assets/m4-d6a.mp4` | 99,674 B | 源素材随包（模板可脱离原工程用） |

重启后目录原样（`templates/r95au template`、`effects/user.r115-invert` 都在）。

**UI 事实**：保存成功后 Templates 页**仍显示空态**——`media-pane.slint` 该页只有
「Save」按钮与无条件 `Empty`（2853–2856 行），没有 gallery 组件；`start.slint` 也注明
这个前端没有模板店（66–67 行）。即**官方 0.2.12 前端只有"存"没有"列/用"**，不是移植缺口；
模板的消费入口留给 M6 桌面壳/上游补齐。

## 四、几何（1000107 · 2880×1920）

| 控件 | 物理坐标 |
| --- | --- |
| 左栏分类 | Adjustments `(24,194)`、LUTs `(47,283)`、Templates/My templates `(47,234)` |
| Import a LUT 按钮 | `(446,214)` |
| LUT 卡（17³ 卡位） | 中心 `(331,485)`，卡宽 ~290、高 ~250 |
| Save this project as a template | `(469,214)` |
| 系统 picker | 我的平板 `(600,356)`；个人行 `(1440,588)`；文档行 `(1440,1065)`；行 checkbox `left+38`；打开 `(2248,1609)` |

## 五、七条坑

1. **picker 记住上次目录**：本次落在「下载/测试」，不是 Documents。导航固定三步：
   我的平板 → 个人 → 文档；目录行**要双击**（单次 click 只选中/取消，进不去）。
2. **文件行勾选点左端 checkbox**（`bounds.left+38`）；点行中央可能直接当"打开"。
3. **拖 LUT 卡前必须切回 Adjustments→LUTs 页**：在 Templates 页对着空白 `(331,485)` 拖
   没有任何反应（第一次白拖，回读无新片段）。
4. `.cube` 在系统 picker 里显示为「其他」类型，`fileSuffixFilters=['.cube']` 没拦住——
   能选到，但筛选器对自定义后缀不生效（鸿蒙 picker 的上游行为，记下来）。
5. **截图 PNG 是 2880×1920 物理像素**，Read 里看到的是 1590 宽缩略图；裁剪证据必须按物理坐标
   算（按显示坐标裁只能得到画面边角）。
6. 模板保存**没有确认框**，自动命名「<工程名> template」；同名再存是覆盖（`folder_name` 同名）。
7. **点预览画布会落笔**：c4 的 `cutout.mode="custom"` 一直处于绘画态，点画布（`1440,599`）落了一个
   1 点 stroke（`strokes 1→2`），同时 **Smart brush 尝试下载 `slimsam-77 encoder.onnx`** 失败并弹
   toast（github / huggingface / hf-mirror 三个域名都 DNS 不可达，`r115-25-int100` 右下角）。`Ctrl+Z`
   一次即回到 `strokes=1 pts=216`（`r108-undo-saved.json`），Intensity 不受影响。
   ——这是 M5「模型下载」的第一条真实失败样本：端侧无外网时三条线路全挂、报错可读。

## 六、遗留

1. ~~LUT Intensity 滑杆未拖~~ 已验：100→0→100，落 `params.intensity`。
2. **多选导入未验**：一次选 3 个 `.cube` 的行为没测（单文件链路已通）。
3. **模板 slot 无入口**：`Command::SetMediaPlaceholder` 有命令与撤销文案，前端没有触发点，
   模板只能整包保存（`slots=0`）；空态文案「Mark media as slots」暂时无路可走。
4. 132 效果包逐类抽帧、25 音效逐条拖：M5 后续轮。
5. 导出抽帧未做：预览已实时反相，导出链路 M2 已封口，LUT 走同一效果管线。
6. **Smart brush / 模型下载未深挖**：本轮只撞到失败 toast（三域名 DNS 不可达），下载器/续传/校验
   归 M5「模型下载/管理页」轮。

## 七、证据与脚本

`port/testdata/r115/`：`r115-00-start` … `r115-25-int100`（全屏截图，含 picker 导航、Intensity 键盘）、
`c-lut-shelf` / `c-lut-toast` / `c-lut-preview` / `c-lut-inspector` / `c-template-button` /
`c-template-toast` / `c-lut-layer` / `c-lut-hint`（8 张裁剪）、
`dev-r78proj-before.json`、`r108-lut-saved.json`、`r108-lutdrop2-saved.json`、`r108-final-saved.json`、
`r108-undo-saved.json`、`r115-template.json`、`r115-template-poster.jpg`。
夹具脚本 `tmp-tools/r115lut/make_cubes.py`；驱动沿用 `port/tools/drive112.ps1` +
`hdc uitest uiInput click/doubleClick`（系统 picker 导航）。
