# 第七十一轮：M1/M2 交界——平台选择器桥打通与真实导出落盘（r78）

日期：2026-11-30
上一轮：`66-Phase5-M1-窗口级快捷键归属与干净工程复跑.md`（r77）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据全部落盘。本轮做 r77 §八 的四件事：U2.1 平台钩子（Ctrl+O）、导出真落盘、干净工程模板化（结论：沙箱写不进去）、矩阵脚本收尾。

## 一、结论先说

1. **Ctrl+O 现在真的开系统选择器了。** `platform_ohos::pick_folder` 装上 ArkTS `DocumentViewPicker` 后，真机 Ctrl+O 弹出系统"选择路径"sheet（快速访问：文档/下载/图片/音频/视频/华为分享），选中目录回传 `file://docs/storage/Users/currentUser/Documents/r78proj`；`pick_wait_ms=11553`、`pick_folder_calls 0→1`、`chord_calls` 不动、`menu_calls 1→2 / last_menu=open`。键盘链路早已完整，缺的平台钩子这轮补上了。
2. **目录复制仍然被 OHOS 的 fileIo 挡住，这一条是 API 边界，不是接线问题。** 官方工程只认普通文件系统路径，选择器给的是授权 URI；`fs.copyDir` 明确要求沙箱路径：
   `[copydir.cpp:71->ParseAndCheckJsOperand] Invalid src, errCode = 2` → `Invalid argument. CopyDir failed.`
   退回逐文件时 `fs.listFile` 同样不认 URI：`No such file or directory`。所以本轮"选完目录"回给 Rust 的是空串（按取消计），`pick_cancel_calls 0→1`、时间线不变。**Ctrl+O 从"没有选择器"推进到"选择器可用、外部目录落不进沙箱"，下一轮要么走清单文件选单个 `concat.json`，要么等系统给目录授权 VFS。**
3. **导出真落盘，链路闭环。** 标题栏导出 → 官方导出对话框 → 导出，文件写到 `/data/storage/el2/base/haps/entry/files/Movies/r66chc.mp4`，**317,403 B**；`export_calls 0→1`、`export_done 0→1`、`export_fails=0`。拉回主机校验：`ftyp isom / moov / mdat`，`mvhd` timescale 1000、duration 3000（**3.000 s**），视频轨 `avc1`。真机文件已取回 `port/testdata/r78/r66chc.mp4`。
4. **干净工程暂时只能从官方 UI 新建。** 试过用 `hdc file send` 把模板（r66chc 落盘结果）推进沙箱 `Desktop/Concat/<Name>`，被 SELinux 挡死：
   `[Fail][E005005] Error create directory: permission denied`（建目录）、
   `Error opening file: permission denied`（写文件）；`hdc shell mkdir` 同样 `Permission denied`。
   所以本轮不提供 `make-clean-project.ps1`——模板只保留在 `tmp-tools/r78proj/r66ext`，
   新建仍走应用内"新建项目"（默认名、位置 `/data/storage/el2/base/haps/entry/files/Desktop/Concat`）。
5. **回归入口固定。** `ui-regress.ps1 -Suite keyboard78` 实跑 **PASS**（`port/testdata/ui-regress/20261130-210324`）；官方资产 260 文件 `diff=0`。

## 二、平台选择器桥怎么接的

### 2.1 三层调用

```
Ctrl+O
  → app.slint 窗口级 KeyBinding（r77 已证）
  → app-menu-selected("open") → start.rs open()
  → platform::pick_folder()            ← 官方同步钩子，跑在 Slint 事件循环
  → platform_ohos::FOLDER_PICKER       ← 本轮新增，装的是 concat-ohos 的闭包
  → concat-ohos/picker.rs              ← ThreadsafeFunction 投递到 ArkTS
  → ArkTS DocumentViewPicker（系统 sheet）
  → 选中目录 → concatOhos.uiPickerResult(path)
  → mpsc 回信 → pick_folder 解阻塞 → after_dialog(Some(path))
```

官方 `pick_folder` 是同步返回 `Option<PathBuf>` 的；选择器是另一个线程上的系统 sheet，
所以桥的做法是"投递 + 阻塞等回信"：Slint 线程阻塞不影响 ArkUI 主线程画 sheet，
用户选完由 NAPI 回调把结果送回 channel。最长等 600 s，超时只影响这一次打开。

### 2.2 改哪些文件

| 文件 | 改动 |
|---|---|
| `crates/concat/src/platform_ohos.rs` | 新增 `FolderPicker` 类型、`FOLDER_PICKER` 槽、`install_folder_picker()`；`pick_folder` 改成"有钩子用钩子、量耗时、写 `note_pick_result`" |
| `crates/concat/src/lib.rs` | `#[cfg(concat_ohos)] pub use platform::{FolderPicker, install_folder_picker}` |
| `crates/concat-ohos/src/picker.rs` | 新文件：TSFN 注册、blocking 等待、`result(path)` 回信 |
| `crates/concat-ohos/src/lib.rs` | `mod picker`；导出 `uiAttachPicker` / `uiPickerResult`；两条启动路径都装钩子 |
| `crates/concat/src/probe.rs` | 新增 `pick_result_calls / pick_cancel_calls / pick_wait_ms / last_pick_path / export_calls / export_done / export_fails / last_export_path` |
| `crates/concat/src/panes/export.rs` | `begin()` 里 `note_export_start`，`Finished(Ok/Err)` 里 `note_export_end` |
| `projects/entry/src/main/ets/pages/UiProbe.ets` | 注册 picker 回调、`DocumentViewPicker` 选择、复制尝试、探针心跳 |
| `projects/entry/src/main/cpp/types/libconcat_ohos/Index.d.ts` | `PickerRequestCallback`、`uiAttachPicker`、`uiPickerResult` |

官方资产（`ui/ locales/ cards/ text-presets/`）一个字节没动。

### 2.3 探针心跳：为什么加

r78 第二次跑矩阵时脚本报 `probe unavailable`：探针行原来只在变化时写 hilog，
长跑时被系统日志挤出缓冲区，脚本再读就什么都没有。改成"变化时写 + 每 10 个 tick
（约 10 s）补一条心跳"，`hilog -x` 里任何时刻都能拿到最新值。

## 三、真机结果（r78，版本 1000088）

设备：HarmonyOS PC，`uitest screenCap` 2880×1920 物理 / 1586×1057 逻辑。

| # | 动作 | 探针 | 界面/文件 | 判定 |
|---|---|---|---|---|
| 1 | 冷启动 → 最近工程 | `clip_count=1` `last_action=zoom-in` | 编辑器、1 片段 3 s | 基线 |
| 2 | 标题栏导出 → 导出对话框 → 导出 | `export_calls 0→1` `export_done 0→1` | 对话框完整 | 直达 |
| 3 | 落盘核对 | `last_export_path=…/files/Movies/r66chc.mp4` | **317,403 B**，3.000 s，`avc1` | 直达 |
| 4 | Ctrl+O | `chord 2→2` `menu 1→2` `last_menu=open` `picker 0→1` | 系统"选择路径"sheet | 直达 |
| 5 | 文档 → r78proj → 选择 | `pick_wait_ms=11553` `pick_cancel_calls 0→1` | 回欢迎页/编辑器原状态 | 选择器通、复制被 API 挡 |
| 6 | 选择器日志 | `picker chose file://docs/storage/Users/currentUser/Documents/r78proj` | — | URI 真实到达 |

运行计数：`input_errors=0`、`present_fails=0`、`gl_surface_error=none`；进程存活（pid 27122 / 27998），无 crash 标记。

## 四、外部目录为什么落不进沙箱（原文）

外部工程是用 `hdc file send` 推到 `/storage/media/100/local/files/Docs/Documents/r78proj`（`concat.json` + `concat.opened.json`，各 3626 B），模拟"用户自己的工程目录"。选择器选它，ArkTS 依次尝试：

1. `fs.copyDirSync(uri, dest, 0)` →
   - native：`[copydir.cpp:71->ParseAndCheckJsOperand] Invalid src, errCode = 2`
   - ArkTS：`Invalid argument. CopyDir failed. Possible causes: 1. SrcPath or DestPath is invalid…`
2. `fs.listFileSync(uri, { recursion: true })` → `No such file or directory`
3. 逐文件 `fs.openSync(uri/rel)` 也就无从开始（拿不到清单）

结论：`@ohos.file.fs` 的目录类接口（`copyDir`/`listFile`）只收沙箱路径；picker 的
`file://docs/...` 只能配合 `open`/`stat`/`copyFile` 这类**单文件**接口用。要在沙箱外
打开一个工程目录，得先能列出目录内容，这一步在当前 API 上没有入口。

## 五、导出落盘

- 导出对话框默认目标：`/data/storage/el2/base/haps/entry/files/Movies`（沙箱内，官方默认，未改）。
- 产物：`r66chc.mp4`，317,403 B；顶层 box `ftyp(32) / moov(1075) / free(8) / mdat(316288)`；
  `mvhd` timescale 1000 / duration 3000；`avc1` 存在。
- 探针只在真正开始渲染时 +1：`exporter.begin()` 成功之后；同名文件存在时官方先弹
  "替换文件？"，此时 `export_calls` 不动（r78 第一次跑就卡在这，脚本改成先删旧产物）。
- 媒体库入库/相册可见仍属 M2（`publish_export` 在 OHOS 还是 false）。

## 六、构建、脚本与证据

- SO：`libconcat_ohos.so` **234,050,472 B**，SHA256 前 8 位 **5533DC98**。
- HAP：`entry-default-signed.hap` **422,036,437 B**，SHA256 前 8 位 **A6E9BF4A**，`versionCode 1000088`。
- 官方资产：`ui 82 + locales 26 + cards 107 + text-presets 45 = 260` 文件，`diff=0`。
- 新脚本 `port/tools/keyboard78.ps1`：冷启动 → 打开最近工程 → 导出落盘 → Ctrl+O → 选择器 → 选目录；
  含前台判定（`aa dump -a` 的 `state #FOREGROUND`）、崩溃重试、路径换算（`/data/storage/el2/base` → `/data/app/el2/100/base/<bundle>`）。
- `ui-regress.ps1 -Suite keyboard78` 实跑 PASS：`port/testdata/ui-regress/20261130-210324`。
- 证据目录 `port/testdata/r78/`：
  - `r78-00-base.png`（编辑器基线）
  - `r78-04-export-dialog.png`（官方导出对话框）
  - `r78-05-export-done.png`（导出完成）
  - `r78-06-picker-sheet.png`（系统"选择路径"）
  - `r78-07-picker-documents.png`（进入文档、r78proj 行）
  - `r78-08-picker-returned.png`（回到编辑器）
  - `r78-keyboard-summary.txt` / `r78-keyboard.log` / `steps.txt`
  - `r66chc.mp4`（导出产物回传）

### 6.1 本轮踩的坑（都写进脚本了）

1. **PS 5.1 + 无 BOM 的 UTF-8 中文脚本会解析失败**：报 `意外的标记"}"`，位置指向无关行。
   新脚本一律写 UTF-8 **带 BOM**。
2. **应用会留在后台而 pid 还在**：`pidof` 有值不等于窗口在前台，点击全落到桌面。
   以 `aa dump -a` 的 `state #FOREGROUND` 为准。
3. **反复 force-stop + 立即 start 偶发进程 20 秒后被收走**；另有两次点开最近工程直接
   `SIGSEGV(SEGV_MAPERR)@0xffffffff00000ff8`（FaultLogger 记了 cppcrash，脚本侧只看到 pid 消失）。
   脚本改成"崩了就重拉再点，最多三次"，矩阵本身能稳定跑完；这条崩溃单独立项查。
4. **导出按钮变灰**：同名文件存在时官方弹"替换文件？"，`export_calls` 不动。脚本先删 `Movies/*.mp4`。
5. **探针行会被日志挤出**：见 §2.3 心跳。

## 七、边界与没做的事

1. Ctrl+O 只到"选择器可选、URI 回传"，**外部目录没有落进沙箱**，所以"打开外部工程"仍未闭环。
2. 选择器复制失败时回空串，界面没有提示（官方 `after_dialog` 对 `None` 静默）。用户会看到"选了没反应"。
3. 导出只验到沙箱 `Movies` 落盘；相册/媒体库、系统分享、自定义目标目录都未接。
4. SIGSEGV 是间歇的（本轮 4 次运行里 2 次），没有稳定复现步骤；FaultLogger 文件在 `/data/log/faultlog` 无 shell 读权限，根因待查。
5. 干净工程的模板推送被 SELinux 挡住（见 §一.4），新建仍靠官方 UI；带媒体的模板也还没做。
6. 复制外部目录的替代路线（选 `concat.json` 单文件、清单驱动拷素材、`fileShare` 持久授权）都未实现。

## 八、下一轮（r79）建议

1. **打开外部工程换入口**：选择器改 `selectMode=FILE`，让用户选工程里的 `concat.json`（或整个 `.concat` 清单），用 `open` 读单文件（URI 支持），复制到沙箱后再让官方 `open_project_at` 打开；缺素材时走官方 relink。
2. **清单驱动拷素材**：读 `concat.json` 里各 clip 的 `path`，把相对路径的素材用 `openSync(uri/rel)` 逐个复制（单文件接口认 URI）。
3. **崩溃定位**：抓 `/data/log/faultlog/faultlogger` 里的 cppcrash 栈（需要 `hdc file recv` 或临时放宽权限），确认是不是重开工程时的 double-free。
4. **导出目标可选**：`export.exportTo` 的"浏览"接 `DocumentViewPicker.save()`（保存语义认 URI），把成品写到用户选的目录。
5. **选择器失败提示**：复制失败时用官方 toast 说清"这个目录带不进来"，别静默。
