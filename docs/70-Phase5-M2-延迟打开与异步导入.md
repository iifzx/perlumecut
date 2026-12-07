# 第七十四轮：延迟打开、taskpool 分块拷贝与导出/媒体 Import（r81）

日期：2026-12-01
上一轮：`69-Phase5-M2-带素材工程导入.md`（r80）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据落盘。本轮接 docs/69 §五的 ①–③：把同步 `pick_folder` 改成"选择器立即回空、拷贝完成后延迟打开"，拷贝挪进 taskpool 并上报字节进度；同时接通媒体面板 Import 与导出 Browse 的"保存到"文件 URI。

## 一、结论先说

1. **Ctrl+O 不再卡事件循环。** 选中目录后 ArkTS 先 `uiPickerResult('')` 放行官方同步等待（真机 `pick_wait_ms=0`、`pick_cancel_calls` +1），随后在 taskpool 里读清单、拷素材、改写路径、写沙箱清单，最后 `uiOpenProjectAt(dest)` 由 Rust 在 UI 事件循环里调 `studio.open_project_at`。100 MB 级 720p 工程不再冻住界面，进度浮层能正常刷新。
2. **102 MB / 60 s / 720p 工程真机闭环通过。** 干净数据首开：`manifest assets=1 copied=1 bytes=102564352 ms=113 wall=120`，13 条 `import progress`（8 MB 一块，`pct 8.2 → 100.0`）；`late_open_calls 0→1 / late_open_done 1 / late_open_fails=0`；工程界面 `r81big`、`00:01:00:00`、`1280×720 30fps`、Media 1。
3. **拷贝速度约 900 MB/s，进度浮层一闪而过。** taskpool 分块读写在 100 MB 素材上只用 113–170 ms（`wall=120–177`），13 条日志足以证明字节级进度；要肉眼看清进度需要更大文件或人为限速，本轮不为了演示拖慢真实拷贝。
4. **媒体面板 Import 接通。** 官方 Media 面板 Import → 系统文件选择器（多选，最多 100）→ 拷到 `files/imported/<ts>/<唯一名>` → `files_result(id, paths)` 回信；真机选 `r80clip.mp4`：`files picked=1 copied=1 bytes=1732412 ms=2`，Media 计数 1→2。
5. **导出 Browse 改为系统"保存到"文件 URI。** 文件夹 URI 只读（`openSync(folderUri/name, CREATE)` 报 ENOENT），所以 Browse 不再返回目录，而是 `DocumentViewPicker.save({newFileNames:[<工程名>.mp4]})`；成片写完由 `onExportFinished` 分块 `copyFileToUri` 到该 URI，再 `uiPublishResult(true, name)` 回信。真机：`export target armed -> file://docs/storage/Users/currentUser/r81big.mp4`，发布 `ok=true`，落盘 `/storage/media/100/local/files/Docs/r81big.mp4`，**37,502,625 B**；`ffprobe`：`h264 / 1280×720 / 30/1 / duration=60.000000`；`export_calls 0→1 / export_done 0→1 / export_fails=0`。
6. **r81 标准回归 PASS。** `ui-regress.ps1 -Suite keyboard81` → `port/testdata/ui-regress/20261201-001300`：`assets: official 260 files, zero diff / verdict: PASS`；运行期 `runtime-clean pid=1344 no-crash-markers`。
7. 官方资产 260 文件仍 `diff=0`；本轮只动 ArkTS、Rust 平台层与探针，官方前端零改写。

## 二、实现

### 2.1 延迟打开（①）

```
Ctrl+O → app.slint KeyBinding → open()
  → platform_ohos::pick_folder（同步等回信）
  → picker.rs TSFN → ArkTS showFolderPicker
       ├─ DocumentViewPicker(FOLDER) 选目录
       ├─ uiPickerResult('')            ← 立即放行 Rust 的同步等待
       └─ importAndOpen(dirUri)          ← 异步，不阻塞 UI
             ├─ 读 <dir>/concat.json（读不到再弹第二段选 concat.json）
             ├─ taskpool.copyProjectAssets：按 8 MB 分块拷素材，sendData 上报
             ├─ 改写清单 "path" 为 <sandbox>/picked/<name>/<rel>
             ├─ 写 <sandbox>/picked/<name>/concat.json
             └─ uiOpenProjectAt(dest)
  → Rust open_project_later(dest)：host::on_ui 内 studio.open_project_at
```

- `concat::open_project_later(path)` 只在 `concat_ohos` 下编译；成功/失败分别记 `late_open_done/late_open_fails`，失败时走官方 `notify`。
- NAPI `ui_open_project_at(path)` 把路径交给 Rust；`picker.rs` 的 `pick_folder` 仍是同步槽，但 ArkTS 先回空串，所以官方 `open()` 立即返回，不再阻塞 Slint 事件循环。
- 固定副本目录仍是 `files/picked/<name>`；同名重开覆盖清单与素材，不删旧文件。

### 2.2 taskpool 分块拷贝与进度（①）

- 新增 `common/CopyIo.ets`：`copyFileWithProgress(job, src, dst, fileIndex, fileCount)` 按 8 MB 分块 `readSync/writeSync`，每块 `taskpool.Task.sendData({kind:'progress', fileIndex, fileCount, bytes, totalBytes, fraction})`；完成后返回 `{bytes, failed}`。
- 新增 `common/CopyTask.ets`：两个 `@Concurrent` 函数 `copyProjectAssets(job)` / `copyPickedFiles(job)`。ArkTS 的 `@Concurrent` 不能调用同模块普通函数，所以拷贝逻辑拆到 `CopyIo.ets` 再由 `CopyTask.ets` import。
- `UiProbe.ets` 建 `taskpool.Task`，`onReceiveData` 更新 `@State importBusy/importPercent/importLabel`，顶部浮层显示"正在打开工程…"与百分比；`onComplete` 后打开工程。
- 失败回退：taskpool 抛错时在 UI 线程逐文件 `copyFileSync` 兜底，并保留原有 toast。
- 日志：`uiProbe: import progress i/n bytes=… copied=… failed=… pct=…`。本轮 1 个素材是 `1/1`，多素材时会显示文件序号。

### 2.3 媒体面板 Import（③）

- `platform_ohos` 新增 `FilesPicker` 槽 + `install_files_picker()` + 真 `pick_files_async`；`host::pick_files_then` 的 cfg 加入 `concat_ohos`，官方媒体 Import 不再走同步 `None` 桩。
- `picker.rs` 新增 `attach_files` / `pick_files(id,title,suffixes,done)` / `files_result(id,paths)`，维护请求 id 与 pending 回调；NAPI `ui_attach_files_picker` / `ui_files_result`。
- ArkTS `showFilesPicker`：`DocumentViewPicker` 多选 `maxSelectNumber=100`，选完逐个读到 `files/imported/<ts>/<唯一名>`，再按 requestId 回信。空选择回 `[]`，不误报成功。
- 真机 Media 计数 1→2，缩略图出现 `r80clip.mp4`，说明文件真进了官方媒体库，不只是 UI 回执。

### 2.4 导出 Browse 的"保存到"文件 URI（②）

- `platform_ohos` 新增 `ExportPublisher` 槽 + `install_export_publisher()` / `set_export_target()` / 真 `publish_export`；只有 armed 时才把请求投给 ArkTS。
- `picker.rs` 新增 `attach_export` / `publish_export(path,done)` / `publish_result(ok,msg)`；NAPI `ui_attach_export_publisher` / `ui_set_export_target` / `ui_publish_result`。
- ArkTS 用 `isExportDestination(start)`（start 去尾斜杠后以 `/files/Movies` 结尾）区分"导出 Browse"与"打开工程"：
  - 导出：先 `uiPickerResult('')` 放行，再 `DocumentViewPicker.save({newFileNames:[projectLabel+'.mp4']})`，把返回的文件 URI arm 给 Rust；
  - 打开工程：仍走 2.1 的目录导入。
- 成片先写沙箱 `files/Movies/<name>.mp4`；`onExportFinished` 用 `copyFileToUri` 8 MB 分块写进用户选的 URI，成功后 `uiPublishResult(true, name)`。
- `projectLabel` 在导入时从清单 `name` 解析（r81 为 `r81big`），保存对话框默认文件名就是 `<name>.mp4`。

### 2.5 改哪些文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat/src/lib.rs` | 新增 `open_project_later`、`set_ohos_export_target`；re-export `ExportPublisher` |
| `port/engine/crates/concat/src/platform_ohos.rs` | 新增 `FilesPicker` / `ExportPublisher` 槽与安装函数；真 `pick_files_async` / `publish_export` |
| `port/engine/crates/concat/src/host.rs` | `pick_files_then` 的 cfg 加 `concat_ohos` |
| `port/engine/crates/concat/src/probe.rs` | 新增 `late_open_*`、`files_*` 探针并进 `uiStats` |
| `port/engine/crates/concat-ohos/src/picker.rs` | files/export TSFN、pending 回调、`publish_result`；显式 `std::result::Result` 避免 napi 别名冲突 |
| `port/engine/crates/concat-ohos/src/lib.rs` | 安装 files/export 钩子；新增 `ui_open_project_at` / `ui_attach_files_picker` / `ui_files_result` / `ui_attach_export_publisher` / `ui_set_export_target` / `ui_publish_result` |
| `projects/entry/src/main/ets/pages/UiProbe.ets` | 延迟打开 `importAndOpen`、taskpool 进度浮层、媒体 Import、导出 save-as/publish；新增 `exportTargetUri/exportTargetLabel/projectLabel` |
| `projects/entry/src/main/ets/common/CopyIo.ets` | 新建：8 MB 分块拷贝、`sendProgress`、`CopyJob/CopyProgress/CopyResult` |
| `projects/entry/src/main/ets/common/CopyTask.ets` | 新建：`@Concurrent copyProjectAssets/copyPickedFiles` |
| `projects/entry/src/main/cpp/types/libconcat_ohos/Index.d.ts` | 新 NAPI 声明与回调类型 |
| `projects/AppScope/app.json5` | `versionCode 1000095` |

## 三、真机结果（r81，版本 1000095）

测试前 `bm clean -n com.concutharmony.editor -d`，从"Welcome to Concat / No projects yet"开始；外部样本 `Documents/r78proj`：`concat.json` 2.6 KB + `r81clip.mp4` **102,564,352 B**（60 s / 1280×720 / 30 fps / H.264，无音轨）。

| # | 动作 | 观测 | 判定 |
|---|---|---|---|
| 1 | 干净启动 | 欢迎页，`menu_calls=0 / pick_folder_calls=0 / late_open_calls=0` | 基线 |
| 2 | 欢迎页 Ctrl+O | `menu 0→1 / last_menu=open / pick_folder 0→1` | 绑定可达 |
| 3 | 选 `r78proj` | 选择器立即回空：`pick_cancel_calls +1`、`pick_wait_ms=0` | **事件循环不再等目录** |
| 4 | 102 MB 拷贝 | `manifest assets=1 copied=1 bytes=102564352 ms=113 wall=120`；13 条进度 `8.2→100.0` | **taskpool 分块生效** |
| 5 | 延迟打开 | `late_open_calls 0→1 / late_open_done 1 / late_open_fails=0`；路径 `…/picked/r78proj` | **打开成功** |
| 6 | 界面核对 | `r81big`、`00:01:00:00`、`1280×720 30fps`、Media 1 / Clips 1；预览测试图案 | 一致 |
| 7 | 媒体 Import | `files_pick_calls 0→1 / files_result_calls 0→1 / last_files_count=1`；`files picked=1 copied=1 bytes=1732412 ms=2`；Media 1→2 | **③ 接通** |
| 8 | 导出 Browse | 弹"选择路径/保存到"，默认文件名 `r81big.mp4`；`export target armed -> file://docs/storage/Users/currentUser/r81big.mp4` | **保存 URI 回传** |
| 9 | 导出 60 s | `export_calls 0→1 / export_done 0→1 / export_fails=0`；发布 `ok=true`；37,502,625 B；ffprobe 60.000 s / 1280×720 / h264 / 30 fps | **成片落到用户选的位置** |
| 10 | 运行期检查 | `runtime-clean pid=1344 no-crash-markers`；进程存活到脚本结束 | 无崩溃标记 |

`pick_folder_calls` 最终为 2：第 1 次是 Ctrl+O，第 2 次是导出 Browse 复用同一平台槽；`isExportDestination` 把它路由到 save-as，没有再触发工程导入（`late_open_calls` 仍为 1）。

## 四、证据

- 成功轮标准回归：`port/testdata/ui-regress/20261201-001300/`
  - `r81-00-welcome.png`（干净欢迎页）
  - `r81-01-picker-sheet.png` / `r81-01-picker-documents.png`（Ctrl+O 的目录选择）
  - `r81-02-importing-a.png` / `r81-02-importing-b.png`（"正在打开工程…"进度浮层与导入 toast）
  - `r81-03-project-opened.png`（`r81big` / 1:00 / 1280×720 / Media 1）
  - `r81-04-media-picker.png` / `r81-05-media-imported.png`（媒体 Import，Media 2）
  - `r81-06-export-dialog.png` / `r81-07-export-save.png`（导出页与"保存到"）
  - `r81-08-export-armed.png` / `r81-09-export-published.png`（目标 armed 与发布完成）
  - `r81-export.mp4`（37,502,625 B，60.000 s / 1280×720 / 30 fps）
  - `r81-keyboard-summary.txt` / `steps.txt` / `r81-keyboard.log` / `ui-regress.txt`
- `port/testdata/r81/r81-smallopen.png`（5 s / 720p 小工程延迟打开成功，用于隔离崩溃）
- 构建：SO `858815BF…` / 234,360,736 B；HAP `71ABE552…` / 422,286,701 B；`versionCode=1000095`；官方资产 260 文件零 diff。

## 五、边界与下一轮

- **105 MB / 60 s / 1080p 样本在延迟打开处崩过一次，根因未定。** 现象：`open project queued` 后约 0.4 s 应用 `onAbilityDied`，hilog 无 panic/Mali 栈，`/data/log/faultlog/faultlogger` 对 shell 无读权限。已做两次隔离：5 s / 720p 小工程打开成功；同 60 s 换成 720p / 102 MB 后完整通过。因此**不是单纯字节数**，更像 1080p 解码/预览路径或既有 Mali 驱动问题；本轮剩余工作改用 720p 100 MB 样本完成 ①–③ 验收，1080p 崩溃留作独立问题，下一轮优先拿 faultlog（需提权/应用内落盘）再定位。
- **导出落盘依赖"保存到"文件 URI，但导出页仍显示沙箱路径。** 文件夹 URI 授权只读，`openSync(folderUri/name, CREATE)` 报 ENOENT；所以 Browse 只能弹 save-as。用户选的目录/文件名会被尊重，默认落在"我的平板/个人"根目录（`file://docs/storage/Users/currentUser/<name>.mp4` → `/storage/media/100/local/files/Docs/<name>.mp4`）。但 Export 页的 Destination 仍显示 `/data/storage/el2/base/haps/entry/files/Movies/<name>.mp4`，"Show in folder"也会打开沙箱目录；真正的外部副本是发布器另外拷过去的。要完全符合产品预期，下一轮需把 Destination 改成用户 URI（或在发布成功后刷新文案）。
- **taskpool 进度在 100 MB 上仍偏快。** 约 900 MB/s，浮层只闪一下；13 条日志能证明分块与百分比。若产品需要可感知进度，应加节流/最小展示时长，而不是降低拷贝速度。
- **导出体积随分辨率变化。** 720p / 60 s 成片 37.5 MB（约 5 Mbps），1080p 同类样本此前约 61 MB；不是画质回退，是输出分辨率不同。
- **④ `picked` 旧副本 GC 未做。** 固定目录 `picked/<name>` 已避免新增 `-<ts>` 堆积，但 r78/r79 遗留的旧时间戳目录仍在。不能静默删：冷启动自动恢复的工程可能正引用旧目录，删错会抽走素材。应作为独立迁移步骤：先读当前工程清单里的绝对路径，只清不被引用的 `picked/*-<ts>`，并在设置页给"清理旧副本"入口/日志。
- **多素材 N/M 进度只验证了 1/1。** 代码按 `fileIndex/fileCount` 上报，界面显示总百分比；多文件顺序与失败回退还需要一个 3–5 个素材的工程复测。
- **清数据后 App 语言回到英文。** `bm clean` 把设置一起清掉，截图是英文 UI；不是产品问题。

下一轮建议：⑤ 1080p 崩溃归因（faultlog/应用内 crash 落盘，先复现 60 s/1080p）；⑥ 多素材 N/M 进度与失败回退复测；⑦ `picked` 旧副本迁移/GC。
