# 第七十三轮：带素材工程导入——目录授权覆盖子树，清单路径改写（r80）

日期：2026-11-30
上一轮：`68-Phase5-M2-Ctrl+O两段式闭环.md`（r79）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据落盘。本轮接 r79 §八.1：把"带媒体工程"真正打开，验证清单里的相对素材路径能进沙箱、能预览、能导出。

## 一、结论先说

1. **目录授权覆盖整棵子树。** 第一段目录选择返回 `file://docs/.../r78proj` 后，直接 `openSync(<folderUri>/concat.json)` 可读；同样前缀的 `r80clip.mp4` 也能读、能拷。r78 的"目录不可复制"不是权限问题，是 `@ohos.file.fs` 的目录接口只收沙箱路径（`listFile`/`copyDir` 不认 picker URI）——单文件 `open`/`stat`/`copyFile` 认 URI，所以按 URI 前缀逐个读就够了。
2. **Ctrl+O 现在一段目录选择就能打开带素材工程，两段式保留为兜底。** 本轮最终流程：`FOLDER picker → 试读 <folderUri>/concat.json → 按清单 path 逐项拷素材 → 清单 path 改写成沙箱绝对路径 → 写 picked/<name>/concat.json → 官方 open_project_at`。只有目录读不到清单、或素材没拷全时，才退到第二段"选 concat.json"。
3. **相对路径必须改写。** 官方 `concat-project` 的 `media[].path` 按普通文件系统路径使用，不解析相对路径；把 `"path": "r80clip.mp4"` 原样写进沙箱副本，工程能开但素材会缺。现在把清单里所有 `"path"` 值的相对路径改写成 `<sandbox>/picked/<name>/<rel>` 再写盘。
4. **真机闭环通过（干净数据首开）。** `bm clean -d` 后从欢迎页 Ctrl+O → 选 `Documents/r78proj` → 打开 `r80media`：右侧 Details 显示 `Media 1 / Clips 1 / 00:00:05:00 / 1280×720 30fps`；预览显示测试图案；媒体库有 `r80clip.mp4`（0:05）；时间线 1 个视频片段。导入账本 `manifest assets=1 copied=1 bytes=1732412 ms=4`，`pick_result_calls 0→1`、`pick_wait_ms=14665`。
5. **导出证明素材真进了引擎。** 导出对话框 `1280×720 / 30 fps / H.264 / 0:05`；成片 `Movies/r80media.mp4` **3,130,797 B**，`ffprobe`：`h264 / 1280×720 / 30/1 / duration=5.000000`，`export_calls 0→1 / export_done 0→1 / export_fails=0`。
6. **同名工程复用固定目录。** 第二次 Ctrl+O 再导入同名工程：`assets=1 copied=1`、`last_pick_path` 仍是 `…/picked/r78proj`，无 `File exists`。途中修掉一个真实 bug：OHOS 的 `fs.mkdirSync(path, true)` 在目录已存在时仍抛 `File exists`（第一次同会话重开就撞上），现在先 `accessSync` 再建。
7. 官方资产 260 文件仍 `diff=0`；`ui-regress.ps1 -Suite keyboard80` PASS（`port/testdata/ui-regress/20261130-223017`）。

## 二、实现

### 2.1 流程

```
Ctrl+O → app.slint KeyBinding → open()
  → platform_ohos::pick_folder（同步等回信）
  → concat-ohos/picker.rs TSFN → ArkTS
  → [第一段] DocumentViewPicker(FOLDER)
        → 试读 <folderUri>/concat.json
             ├─ 读不到 → 第二段（见下）
             └─ 读到 → importProject(folderUri, manifestUri, requireAll=true)
                   → mediaPaths(text)：只收 "path" 字段里的相对素材
                   → 逐个 openSync(<base>/<rel>) + copyFileSync(fd, <dest>/<rel>)
                   → rewritePaths(text, dest, assets)：把 "path" 值改成绝对路径
                   → 写 <sandbox>/picked/<name>/concat.json
                   → 返回 dest 给官方 open_project_at
  → [第二段兜底] DocumentViewPicker(FILE, suffix=["concat.json"])
        → 选中清单 → importProject(父目录URI, 清单URI, requireAll=false)
```

### 2.2 关键实现点

- **目录 URI 读子树**：`openSync('file://docs/.../r78proj/concat.json')` 与 `openSync('file://docs/.../r78proj/r80clip.mp4')` 都成功；这是本轮把 r79 两段式降为兜底的依据。`fileIo` 的目录列表仍只认沙箱路径，所以不列目录，只按清单点名的文件读。
- **只认 `"path"` 字段**：清单里 `"name": "r80clip.mp4"` 也是媒体扩展名字符串，r79 的"扫全篇扩展名"会把它当文件去拷（`assets=2 copied=1` 的假账）。现在正则只匹配 `"path"\s*:\s*"([^"\\]+\.(?:mp4|mov|...|ttf|otf))"`，并丢掉绝对路径与 `..`。
- **路径改写**：对每个相对素材，把 `("path"\s*:\s*")<rel>(")` 替换为 `$1<dest>/<rel>$2`；只动 `path` 值，不动 `name`。改写后的清单是沙箱副本，外部原工程不变。
- **固定副本目录**：`<filesDir>/picked/<工程名>`（不再带时间戳）。同名重开一律复用：清单与素材按新内容覆盖，旧的多余文件留着无害；不做 `rmdir` 清空——冷启动自动恢复的工程可能正指着这个目录，删掉会把当前会话的素材抽走。连续两次导入都落在同一路径，沙箱不再新增 `-<ts>`。
- **mkdir 的真实行为**：`fs.mkdirSync(dest, true)` 在 OHOS 上对已存在目录抛 `Error: File exists`（不是 `mkdir -p` 的幂等语义）。改为 `if (!fs.accessSync(dest)) fs.mkdirSync(dest, true)`；这是 1000090 第一次同会话重开失败的根因。
- **提示**：选完目录先 `toast('正在导入工程…')`；成功 `工程已导入：N 个素材`；部分失败 `素材导入 M/N，缺少的会在编辑器里提示重链`；清单读不了一律 `工程导入失败…`。
- **素材拷不全的处理**：第一段 `requireAll=true`，有素材没读全就整体失败、自动落第二段；第二段 `requireAll=false`，能开就开，缺的走官方重链。

### 2.3 改哪些文件

| 文件 | 改动 |
|---|---|
| `projects/entry/src/main/ets/pages/UiProbe.ets` | `showFolderPicker` 改为"目录优先、清单兜底"；新增 `importProject` / `importFolder` / `projectName` / `rewritePaths` / `escapeRegExp` / `toast`；`mediaPaths` 收窄到 `"path"`；`copyUri` 返回字节数；固定 `picked/<name>`；`mkdir` 加 `accessSync` 守卫 |
| `projects/AppScope/app.json5` | `versionCode 1000093` |

Rust 侧本轮无改动（沿用 r78 的 `picker.rs` 与探针）。

## 三、真机结果（r80，版本 1000093）

测试前 `bm clean -n com.concutharmony.editor -d`，确保从"Welcome to Concat / No projects yet"开始；外部样本在 `Documents/r78proj`（`concat.json` 2.5 KB + `r80clip.mp4` 1.73 MB，5 s / 1280×720 / 30 fps / H.264，视频无音轨）。

| # | 动作 | 观测 | 判定 |
|---|---|---|---|
| 1 | 干净启动 | 欢迎页，`clip_count=0`、`menu_calls=0` | 基线 |
| 2 | 欢迎页 Ctrl+O | `menu_calls 0→1 / last_menu=open / pick_folder_calls 0→1` | 窗口绑定可达 |
| 3 | 选 `Documents/r78proj` | `picker chose …/r78proj (mode=1)`、`folder manifest readable: …/r78proj/concat.json` | 目录子树可读 |
| 4 | 导入 | `manifest assets=1 copied=1 bytes=1732412 ms=4`；`pick_result_calls 0→1`、`pick_wait_ms=14665`、`last_pick_path=…/picked/r78proj` | **一段式闭环** |
| 5 | 界面核对 | `r80media`、Media 1、Clips 1、00:00:05:00、1280×720 30fps；预览测试图案；媒体库 `r80clip.mp4` | 一致 |
| 6 | 导出 | 对话框 1280×720/30fps/0:05；`export_calls 0→1 / export_done 0→1 / export_fails=0`；3,130,797 B；ffprobe 5.000 s / 1280×720 / h264 | **素材真进管线** |
| 7 | 再 Ctrl+O 同名工程 | `manifest assets=1 copied=1 ms=3`、`last_pick_path` 不变、无 `manifest copy failed` | 固定目录复用 |

运行计数：`input_errors=0`、`present_fails=0`、`gl_surface_error=none`；最终回归无 crash 标记（pid 15408）。期间 22:23 有一次 1000093 的 Mali SIGSEGV（见 §五，faultlog 留档）。

> 探针说明：`clip_count` 只在选择变化时刷新（`probe::note_selection`），从欢迎页打开工程后可能仍显示 0；片段数以右侧 Details 截图和导出成片为准，不再拿它做硬断言。

## 四、证据

- `port/testdata/r80/r80-00-welcome.png`（干净数据后的欢迎页）
- `port/testdata/r80/r80-06-picker-sheet.png`（欢迎页 Ctrl+O 的"选择路径"）
- `port/testdata/r80/r80-07-picker-documents.png`（Documents 下的 r78proj）
- `port/testdata/r80/r80-10-project-opened.png`（打开后：Media 1 / Clips 1 / 5 s / 测试图案）
- `port/testdata/r80/r80-11-export-dialog.png`（导出对话框：1280×720 / 30 fps / 0:05）
- `port/testdata/r80/r80-12-export-done.png`（导出完成）
- `port/testdata/r80/r80-13-reimport-opened.png`（同名工程再导入后仍在同一 picked 目录）
- `port/testdata/r80/r80media.mp4`（导出成片，3,130,797 B）
- `port/testdata/r80/r80-keyboard-summary.txt`、`steps.txt`、`r80-hilog.txt`
- `port/testdata/r80/fallback-1000090/`（1000090 时第二段"选清单"的旧证据：`assets=1 copied=1`，证明单文件 URI 的同目录兄弟文件也可读）
- `port/testdata/r80/faultlogger-1000093/cppcrash-20261130222310-mali.log`（一次 1000093 的 Mali 驱动 SIGSEGV，见 §五）
- 标准回归：`port/testdata/ui-regress/20261130-223017/ui-regress.txt`（`suite: keyboard80 / assets: 260 files, zero diff / verdict: PASS`）

构建：SO `5533DC98…` / 234,050,472 B（沿用 r78）；HAP `6DF6BE7F…` / 422,048,009 B；`module.json` 读回 `versionCode=1000093`、`bundle=com.concutharmony.editor`。

## 五、边界与下一轮

- **同步复制仍会卡 Slint 事件循环。** 本轮素材 1.73 MB、拷贝 3–4 ms，感知不到；大工程（几百 MB/GB）会在 `pick_folder` 同步等待里冻住。仅把 ArkTS 拷贝挪去 taskpool 不够——Rust 侧 `pick_folder` 仍是同步等回信，必须做"延迟打开"：picker 立即回空、拷贝完成后由 ArkTS 调一个新入口 `open_project_at(path)`。这是 r81 的主项。
- **复制进度**目前只有开始/完成两条 toast，没有 N/M 进度；大工程需要"正在导入 3/12…"。
- **只拷清单点名的文件。** 工程目录里未被 `media[].path`/`fonts[].path` 引用的素材（代理、缓存、旧版本文件）不会进沙箱；官方重链仍可用。
- **绝对路径素材跳过。** 清单里的桌面绝对路径（`C:\...`）在设备上无意义，不拷；设备自己沙箱内的绝对路径可直接用。
- **旧副本不自动清理。** 固定目录只保证不再新增堆积；r78/r79 遗留的 `picked/<name>-<ts>` 不会被删（不能误删当前打开的旧路径）。本轮测试用 `bm clean -d` 清掉了；生产升级需要单独的迁移/GC 步骤。
- **媒体库"导入"按钮仍未接。** 目前素材只能随工程进来；M2 还差"媒体面板 Import → picker → 入库"。
- **导出 Browse 能弹选择器，但返回值不对。** 点击 Browse 弹系统"选择路径"（FOLDER）；选 `Documents/r78proj` 后 Destination 显示 `/data/storage/el2/base/haps/entry/files/picked/r78proj/r80media.mp4`——落到沙箱项目目录，而不是所选外部目录。路径映射/回传有问题，本轮成片仍走默认 `Movies`；r81 第二项。
- **Mali 驱动会间歇 SIGSEGV。** 1000093 在 22:23:10 出现一次 `SIGSEGV(SEGV_MAPERR)@0xffffffff00000ff8`，线程 `concat-frame-1`，栈顶 `libmaleoon_v200.so +0x594e60`（与 r79 归因的 r77 同址）；随后 22:30 的最终回归 clean。属既有驱动问题，不是导入逻辑；脚本已加"掉前台就重拉 + 点最近工程"的恢复，证据留 `faultlogger-1000093/`。
- 清数据后 App 语言回到英文（`bm clean` 把设置一起清了），截图是英文 UI；不是产品问题，复测时设回中文即可。

下一轮（r81）建议顺序：① 延迟打开 + taskpool 拷贝 + N/M 进度（用 100 MB 素材量卡顿）；② 导出 Browse 返回值/外部目录写入；③ 媒体面板 Import；④ `picked` 旧副本迁移/GC。

> r81 已完成 ①–③（延迟打开、taskpool 进度、媒体 Import、导出 save-as），见 70-Phase5-M2-延迟打开与异步导入.md；④ 旧副本 GC 与 1080p 崩溃仍待。
