# 第七十二轮：Ctrl+O 两段式闭环——目录落不进就选清单（r79）

日期：2026-11-30
上一轮：`67-Phase5-M2-平台选择器桥与导出落盘.md`（r78）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据落盘。本轮接 r78 §八.1：目录复制被 fileIo 挡住后，用"选工程清单文件"这条路把 Ctrl+O 真正接通。

## 一、结论先说

1. **Ctrl+O 现在能打开外部工程了。** 选择器第一段照旧选目录；目录复制失败（r78 已定性的 API 边界）后自动退化到第二段"选择文件"，过滤 `concat.json`；用户点开清单，ArkTS 读文件、写进沙箱 `files/picked/<工程名>-<ts>/`，再按清单里出现的相对素材路径逐个拷，最后把沙箱目录交给官方 `pick_folder` 返回。
2. **真机闭环通过。** 外部工程 `Documents/r78proj`（`concat.json` 4 KB，1 个 3 s 文本片段）→ Ctrl+O → 选目录 → 选清单 → 编辑器打开：右侧"文件夹"显示 `/data/storage/el2/base/haps/entry/files/picked/r78proj-1796045410759`，时长 `00:00:03:00`、片段 1、轨道 4；探针 `pick_result_calls 0→1`、`pick_wait_ms=22775`、`clip_count=1`、`last_pick_path` 指向沙箱副本。
3. **两段式是平台逼出来的，不是设计偏好。** `@ohos.file.fs` 的目录接口（`copyDir`/`listFile`）只收沙箱路径，picker 的 `file://docs/...` 只配单文件 `open`/`stat`/`copyFile`（错误原文见 docs/67 §四）。所以"目录 → 沙箱"走不通，"清单 → 沙箱"走得通。
4. **导出与上一轮一致**：`Movies/r66chc.mp4` 317,403 B、`export_calls 0→1 / export_done 0→1 / export_fails=0`；矩阵脚本本轮把"已导出"sheet 关掉再测 Ctrl+O，状态更干净。
5. 官方资产 260 文件仍 `diff=0`；`ui-regress.ps1 -Suite keyboard78` PASS。

## 二、两段式的实现

### 2.1 流程

```
Ctrl+O → app.slint KeyBinding → open()
  → platform_ohos::pick_folder（同步）
  → concat-ohos/picker.rs TSFN → ArkTS
  → [第一段] DocumentViewPicker(FOLDER)
        ├─ copyDir(uri) 成功 → 返回沙箱目录（手机上可能成立，2in1 上不成立）
        └─ 失败 → [第二段] DocumentViewPicker(FILE, suffix=["concat.json"])
                     → 选中清单 uri
                     → readTextUri(uri)：openSync(uri) + statSync(fd) + readSync
                     → 写 <sandbox>/picked/<name>-<ts>/concat.json
                     → mediaPaths(text)：正则收集相对素材路径
                     → 每个素材 openSync(base/rel) + copyFileSync(fd, dst)
                     → 返回沙箱工程目录
  → after_dialog(Some(dir)) → open_project_at(dir)
```

### 2.2 关键实现点

- **读清单**：`fs.openSync(uri, READ_ONLY)` 认 picker URI；`statSync(fd).size` + `readSync(fd, buffer)` + `util.TextDecoder.decodeToString` 得到 UTF-8 文本。
- **找素材**：清单里的绝对路径在本机没有意义，只收相对路径。用正则扫所有以媒体/字体扩展名结尾的字符串：
  `"([^"\\]+\.(?:mp4|mov|m4v|mkv|webm|wav|mp3|m4a|aac|flac|ogg|png|jpe?g|webp|gif|tiff?|ttf|otf))"`，
  丢弃以 `/` 开头和含 `..` 的项，去重。
- **拷素材**：`openSync(base/rel)` 拿 fd → `copyFileSync(fd, dest/rel)`，父目录按段 `mkdirSync(..., true)`；单个素材失败只记 warn，不拖垮整个工程。
- **探针**：`pick_result_calls` 现在会 +1（r78 时只有 cancel），`last_pick_path` 是沙箱副本路径；`pick_wait_ms` 覆盖两段选择器加复制，本轮 22.8 s。

### 2.3 改哪些文件

| 文件 | 改动 |
|---|---|
| `projects/entry/src/main/ets/pages/UiProbe.ets` | `selectViaPicker(mode, suffixes)`；`showFolderPicker` 两段式；新增 `copyProjectFromManifest` / `readTextUri` / `writeText` / `mediaPaths` / `copyUri` |
| `projects/AppScope/app.json5` | `versionCode 1000089` |

Rust 侧本轮无改动（沿用 r78 的 `picker.rs` 与探针）。

## 三、真机结果（r79，版本 1000089）

| # | 动作 | 观测 | 判定 |
|---|---|---|---|
| 1 | 冷启动 → 最近工程 | `clip_count=1`、`chord_gate=dispatch` | 基线 |
| 2 | 导出 → 导出 → 关 sheet | `export_calls 0→1 / export_done 0→1`、317,403 B | 通过 |
| 3 | Ctrl+O | `chord 2→2 / menu 1→2 / last_menu=open / picker 0→1` | 窗口绑定 |
| 4 | 第一段选 `Documents/r78proj` | 日志 `picker chose file://docs/.../r78proj (mode=1)`；`copyDir` 仍失败 | 目录不可复制 |
| 5 | 第二段选 `concat.json` | 日志 `picker chose file://docs/.../r78proj/concat.json (mode=0)`、`manifest assets=0 copied=0` | 清单可读 |
| 6 | 打开 | `pick_result_calls 0→1`、`last_pick_path=…/picked/r78proj-1796045410759`、`clip_count=1` | **闭环** |
| 7 | 界面核对 | 文件夹 `…/files/picked/r78proj-1796045410759`，时长 3 s，片段 1，轨道 4 | 一致 |

运行计数：`input_errors=0`、`present_fails=0`、`gl_surface_error=none`；无 crash 标记（pid 42952）。

## 四、证据

- `port/testdata/r78/r78-06-picker-sheet.png`（第一段：选择路径）
- `port/testdata/r78/r78-07-picker-documents.png`（文档/r78proj）
- `port/testdata/r78/r78-08-manifest-picker.png`（第二段：选择文件，已过滤到 `concat.json`）
- `port/testdata/r78/r78-09-manifest-files.png`（勾选清单）
- `port/testdata/r78/r78-10-project-opened.png`（外部工程已打开：picked 沙箱副本、3 s、1 片段）
- `r78-keyboard-summary.txt`：`result=0→1 clip=1 path=…/picked/r78proj-1796045410759`
- 外部工程样本：`/storage/media/100/local/files/Docs/Documents/r78proj/`（由 `hdc file send` 推入，`concat.json` 4 KB）

## 五、SIGSEGV 归因：Mali 驱动，r77 那个包

`hdc file recv /data/log/faultlog/faultlogger` 可以把故障日志整目录拉回（shell 无读权限，但 hdc 守护进程可以）。今天 5 个 cppcrash 全在同一位置：

| 文件 | VersionCode | 线程 | `#00` |
|---|---|---|---|
| …20261130184605359 | 1000087 | `concat-frame-0` | `libmaleoon_v200.so +0x594e60` |
| …20261130203008043 | 1000087 | `concat-frame-0` | 同上 |
| …20261130204420175 | 1000087 | `concat-frame-0` | 同上 |
| …20261130204619229 | 1000087 | `concat-frame-0` | 同上 |
| …20261130205252413 | 1000087 | `concat-frame-0` | 同上 |

`Reason:Signal:SIGSEGV(SEGV_MAPERR)@0xffffffff00000ff8`，栈顶两帧都在厂商 GPU 驱动 `libmaleoon_v200.so`，下面是 `libconcat_ohos.so` 的渲染线程。**不是选择器/探针代码**：crash 时还没按 Ctrl+O（两次发生在点"最近工程"时，一次在跑矩阵中）。

而且 **1000088 / 1000089 两个包跑了 15+ 次没有再出现**（本轮所有矩阵运行 `runtime-clean`、无 crash 标记）。结论：这是 r77 那个 SO（`C6F2107F…`）的渲染路径问题，重编后不再复现；先记录，不当作已修复——后续把"打开工程 20 次"做成压力项。

日志留在 `port/testdata/r79/`（两份代表性 cppcrash）。

## 六、边界与没做的事

1. **带媒体的工程没验。** 样本是纯 JSON 工程，`manifest assets=0 copied=0`。素材拷贝代码在，但"清单里有相对素材路径"这条只用代码路径证明，没有真机证据。
2. 清单里的**绝对路径素材不拷**（设备间不可移植），打开后这些片段会缺素材，官方 relink 也仍走 `pick_folder`（同一 API 边界）。
3. 复制是**同步全量**：大工程会卡住 Slint 事件循环（选择器回信在 UI 线程上）。体积/耗时上限、进度提示都没做。
4. 两段式对用户是"选目录 → 又让选文件"，中间没有说明；复制失败也没有 toast。
5. 同名工程会生成新的 `-<ts>` 目录，不覆盖、不合并，多次打开会堆积副本。
6. 选择器会记住上次目录（第二段直接落在 `r78proj`），首次打开还有"安全访问文件"横幅把列表往下推——脚本必须处理这两点，否则点击全错位。

## 七、构建与回归

- HAP：`entry-default-signed.hap` **422,050,214 B**，SHA256 前 8 位 **FB589224**，`versionCode 1000089`；SO 沿用 r78（234,050,472 B / 5533DC98…）。
- `ui-regress.ps1 -Suite keyboard78` PASS：`port/testdata/ui-regress/20261130-213107`。
- 官方资产：`ui 82 + locales 26 + cards 107 + text-presets 45 = 260`，`diff=0`。
- 脚本 `keyboard78.ps1` 已改为两段式：第一段选目录 → 等第二段 → 关横幅 → 勾 `concat.json` → 打开；断言从"cancel +1"改成"result +1 + clip=1 + last_pick_path 在 `/files/picked/` 下"。

## 八、下一轮（r80）建议

1. **带素材工程验证**：造一个 `concat.json` + `assets/x.mp4`（相对路径）的样本，走同一条路，确认 `manifest assets=1 copied=1` 且能预览/导出。
2. **同步复制的代价**：把复制挪到 ArkTS 线程池（`taskpool`）或改成边选边拷，避免大工程卡 UI；加"正在导入 N 个素材"提示。
3. **失败提示**：两段都失败时用官方 toast 说明原因（目录不可复制 / 清单读不了），别静默。
4. **副本管理**：打开同名工程时复用或清理旧的 `picked/<name>-*`，避免堆积。
5. **导出目标**：`export.exportTo` 的"浏览"改 `DocumentViewPicker.save()`（保存语义认 URI），把成品写到用户选的目录。
