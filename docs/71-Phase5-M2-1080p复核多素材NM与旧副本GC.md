# 第七十五轮：1080p 复核、多素材 N/M 进度与旧副本 GC（r82）

日期：2026-12-01
上一轮：`70-Phase5-M2-延迟打开与异步导入.md`（r81）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据落盘。本轮接 docs/70 §五的 ⑤–⑦：1080p 样本复核、多素材 N/M 与失败回退、`picked` 旧副本 GC。

## 一、结论先说

1. **1080p 样本本轮没有复现崩溃。** 同一个量级的 `105,907,551 B / 60 s / 1920×1080 / 30 fps` 工程，干净数据首开走完 `manifest assets=1 copied=1 ms=142 wall=153`、`late_open_calls 0→1 / done 1 / fails=0`，界面 `r82hd`、`00:01:00:00`、`1920×1080 30fps`、Media 1，`onAbilityDied` 没出现，进程活到脚本结束。r81 的 105 MB/1080p 崩溃因此**不是 1080p 通路的必现故障**，与 r79 的 5 份 cppcrash（`concat-frame-0` 栈顶 `libmaleoon_v200.so`）、r80 22:23 的偶发 SIGSEGV 更像同一族 Mali 驱动问题；一次不炸不能反证，归因仍要“应用内落 crash 现场”。
2. **多素材 N/M 进度通过。** 4 个 720p 片段（10 / 8 / 12 / 6 s，共 10,275,024 B）一次导入：`assets=4 copied=4 bytes=10275024 ms=29 wall=41`，4 条 `import progress 1/4 → 4/4`，`pct 25.0/50.0/75.0/100.0`；工程界面 Media 4 / Clips 4 / Duration 36 s / 1280×720 30fps，四条片段首尾相接排在 T1。
3. **`picked` 旧副本 GC 落地（只清“旧命名 + 没被工程列表引用”的目录）。** 冷启动 800 ms 后扫描 `files/picked`，把 r78/r79 时期的 `<name>-<13 位时间戳>` 目录与 `files/app.concat.editor/recents.json` 比对：引用中的保留，新方案固定目录（无时间戳后缀）永不参与删除。真机：`picked gc scanned=1 removed=0 kept=1 failed=0 freed=0 ms=1`，当前工程目录与其 4 个素材完好。
4. **拷贝耗时与进度粒度。** 10 MB / 4 文件只用 29 ms（约 350 MB/s，taskpool 8 MB 分块 + `sendData`），所以进度浮层在真机上仍是一闪而过；这轮验证的是“每个文件都报到”，不是“肉眼看得见”。脚本另加了 `pct=100.0` 与 4 个 `fileIndex` 的断言。
5. 官方资产 260 文件零 diff；本轮只动 ArkTS（`UiProbe.ets`）与 versionCode，官方前端零改写；SO 沿用 r81 `858815BF…` / 234,360,736 B。

## 二、实现

### 2.1 旧副本 GC（⑦）

```
冷启动 → aboutToAppear → setTimeout 800ms
  → 读 files/app.concat.editor/recents.json 的 "path"
  → 遍历 files/picked/*
      文件名匹配 /-\d{10,}$/ 且路径不在 recents  → removeTree（逐文件 unlink + rmdir）
      其余（当前固定目录 / recents 引用）              → kept
  → hilog: picked gc scanned=… removed=… kept=… failed=… freed=… ms=…
```

- 为什么用 `recents.json`：它就是官方“最近工程”列表，冷启动自动恢复的工程必然在里面；引用它的副本不能被删，否则一打开就满屏重链。
- 为什么只认 `-<≥10 位数字>`：r79 的目录名是 `<name>-<毫秒时间戳>`；r80 起固定 `picked/<name>`，没有后缀，天然不进删除分支。宁可留旧副本，也不误删当前素材。
- `recents.json` 读不到（还没打开过任何工程）时**直接 return**，不做任何删除。
- 删除是递归的 `removeTree`：先按 `listFileSync` 逐项 `unlinkSync`，再 `rmdirSync`；单个目录失败只记 `picked gc keep <name>`，不拖垮整轮。
- 日志只进 hilog，不加 UI：官方前端零改写的约束下，迁移结果以日志为准，产品侧“清理副本”入口留待有设置页扩展点时再接。

### 2.2 改哪些文件

| 文件 | 改动 |
|---|---|
| `projects/entry/src/main/ets/pages/UiProbe.ets` | 新增 `pickedGcDone`、`gcPickedCopies()`、`removeTree()`；`aboutToAppear` 里 800 ms 后触发一次 |
| `projects/AppScope/app.json5` | `versionCode 1000096` |
| `port/tools/keyboard82.ps1` | 新建：`-Mode hd\|multi`，把对应 `concat.json` 推成外部目录清单，再从干净数据走 Ctrl+O；断言 `assets/copied/bytes`、`late_open_*`、进度行数与 `fileIndex` 覆盖、`pct=100.0`；进程中途死掉则拉 faultlog 并打印崩溃标记 |

没有 Rust 改动，所以这轮只重打 HAP（53 s），SO 保持 r81。

## 三、真机结果（r82，版本 1000096，SO 沿用 r81）

外部样本目录 `Documents/r78proj` 新增 `r82hd.mp4`（105,907,551 B / 60 s / 1920×1080）与 `a10/b8/c12/d6` 四个 720p 片段；每个模式先 `bm clean -n … -d` 从欢迎页开始。

| # | 动作 | 观测 | 判定 |
|---|---|---|---|
| 1 | 干净启动（hd） | 欢迎页 `No projects yet`，`menu_calls=0 / pick_folder_calls=0 / late_open_calls=0` | 基线 |
| 2 | Ctrl+O → `r78proj`（清单指 `r82hd.mp4`） | `menu 0→1 / last_menu=open / pick_folder 0→1`、`pick_cancel_calls+1` | 绑定与放行正常 |
| 3 | 1080p 导入 + 延迟打开 | `assets=1 copied=1 bytes=105907551 ms=142 wall=153`、13 条进度（8.3→100.0）、`late_open_done=1 / fails=0` | **未复现崩溃** |
| 4 | 界面核对 | `r82hd`、`00:01:00:00`、`1920×1080 30fps`、Media 1 / Clips 1 / 4 轨，预览彩色测试图 | 一致 |
| 5 | 干净启动（multi） | 欢迎页，探针全零 | 基线 |
| 6 | Ctrl+O → `r78proj`（清单指 4 个 720p） | `menu 0→1 / pick_folder 0→1 / pick_cancel_calls+1` | 同上 |
| 7 | 多素材导入 | `assets=4 copied=4 bytes=10275024 ms=29 wall=41`；进度 `1/4→4/4`、`pct 25→100`；`late_open_done=1` | **N/M 通过** |
| 8 | 界面核对 | `r82multi`、`00:00:36:00`、`1280×720`、Media 4 / Clips 4，四段依次排布 | 一致 |
| 9 | 冷启动 GC | `picked gc scanned=1 removed=0 kept=1 failed=0 freed=0 ms=1`；`picked/r78proj` 与 4 个素材仍在 | 不误删当前工程 |

`pick_wait_ms=14845` 是脚本从 Ctrl+O 到点“选择”之间的对话框停留（截图 + 定位节点都在里面），不是事件循环被阻塞：对话框期间截图与探针读数都正常，`late_open` 在拷贝完成后才发生。

## 四、证据

- `port/testdata/r82/`
  - `r82-hd-00-welcome.png`、`r82-hd-01-picker-sheet.png`、`r82-hd-01-picker-documents.png`、`r82-hd-02-importing-a.png`、`r82-hd-03-project-opened.png`（1080p 打开，1920×1080 / 1:00）
  - `r82-hd-progress.txt`（13 条进度）、`r82-hd-summary.txt`、`steps-hd.txt`
  - `r82-multi-00-welcome.png` … `r82-multi-03-project-opened.png`（4 媒体 / 4 片段 / 36 s）
  - `r82-multi-progress.txt`（`1/4→4/4`）、`r82-multi-summary.txt`、`steps-multi.txt`
  - `r82-hd.log`、`r82-multi.log`（PowerShell transcript）
  - `picked-gc.txt`（冷启动 GC 的 hilog 原文：`scanned=1 removed=0 kept=1 failed=0 freed=0 ms=2`）
- 标准回归：`ui-regress.ps1 -Suite keyboard82` → `port/testdata/ui-regress/20261201-010447/`（`assets: official 260 files, zero diff / verdict: PASS`）
- 构建：HAP `2269AB92…` / 422,290,684 B / `versionCode=1000096`；SO 沿用 r81 `858815BF…` / 234,360,736 B。

## 五、边界与下一轮

- **1080p 崩溃仍未定因，样本测试不能自证清白。** 这轮只跑了 1 次 1080p 首开；r81 的 `onAbilityDied`、r79 的 5 份 `libmaleoon_v200.so` cppcrash、r80 的 22:23 SIGSEGV 说明它是低概率事件。真正的定位手段是**应用内 crash 兜底**：`onWindowStageDestroy`/`errorManager` 里把 `hilog` 尾 200 行与 `/proc/self/maps` 摘要写进 `files/crash/<ts>.txt`，下次启动上报，别再依赖 shell 读 faultlog（`/data/log/faultlog/faultlogger` 仍只有 `hdc file recv` 整目录能拿）。
- **GC 的删除分支在真机上没有走通。** 当前设备里不存在 r78/r79 的 `picked/<name>-<ts>` 目录（`bm clean -d` 每次都清沙箱），SELinux 也不允许 `hdc` 在 `picked` 里造目录（`mkdir … Permission denied`），所以只验证了 `kept=1 removed=0` 的安全路径与日志字段；`removeTree` 的删除路径需要一台“从 r79 升级上来、带旧副本”的设备，或用应用内测试入口造夹具后再跑一次。
- **多素材只验了“全成功”的一条路。** 失败回退（taskpool 抛错 → UI 线程逐文件 `copyFileSync`、`result.failed` 非空 → `素材导入 N/M` toast）还没有素材缺失的用例；下一轮可把清单里一个 `path` 指向不存在的文件，验证 `copied=3/4` 与工程内重链提示。
- **10 MB 级素材的进度仍然一闪而过。** 约 350 MB/s；若要产品可感知，得给浮层加最小展示时长/节流，而不是降速。
- **`picked` 目录没有配额。** GC 之后旧副本问题收口，但“同名导入覆盖、不同名工程各自一份素材”仍会涨；下一轮可加总量上限与最久未用淘汰（同样只动不被 recents 引用的目录）。

下一轮建议：⑧ 应用内 crash 兜底（1080p / Mali 归因）；⑨ 缺素材的失败回退用例；⑩ 旧副本删除分支的夹具验证与配额。
