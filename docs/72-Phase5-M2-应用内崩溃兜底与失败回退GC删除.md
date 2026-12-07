# 第七十六轮：应用内崩溃兜底、缺素材回退与 GC 删除分支（r83）

日期：2026-12-01
上一轮：`71-Phase5-M2-1080p复核多素材NM与旧副本GC.md`（r82）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据落盘。本轮接 docs/71 §五的 ⑧–⑩：应用内 crash 兜底（r81 `onAbilityDied` / r79 Mali cppcrash 的归因手段）、缺素材的失败回退、`picked` 旧副本 GC 的删除分支与配额。

## 一、结论先说

1. **应用内崩溃现场落盘可用。** `concat-ohos` 新增 `crash.rs`：SIGSEGV / SIGABRT / SIGBUS / SIGILL / SIGFPE 处理器把 `<epoch>-sig<N>.txt` 写进 `files/crash`，内容含 signal/pid、`/proc/self/maps`（真机 4,824 行、完整报告 **589,393 B**）、`/proc/self/status` 与最近 200 行应用日志；写完把信号复位为默认再返回，真实故障重放时仍由系统接管（cppcrash/faultlogger 不丢）。
2. **下次启动能上报。** 冷启动写 `session.lock`、正常退出删；真机受控 SIGSEGV 后进程退出，二次启动 `crash scan reports=2 pruned=0 unclean=true previous_pid=58680 latest=1796063208-sig11.txt size=589393 maps_lines=4824`，摘要直接进 hilog，完整文件留在沙箱可 `hdc file recv`（本轮已确认沙箱读权限）。
3. **缺素材回退通过。** 清单 4 个素材、其中 `missing.mp4` 不存在：`manifest assets=4 copied=3 bytes=10228452 ms=23 wall=35`、失败行 `manifest copy failed: missing.mp4`、4 条进度、`late_open_done=1`，工程照常打开。
4. **GC 删除分支首次走通。** HUD 夹具按钮造 `picked/r83fx-<13 位时间戳>`（1 个 14 B 文件）后立刻跑 GC：`picked gc scanned=2 removed=1 kept=1 failed=0 freed=14 ms=1`，`picked` 只剩 `r78proj`；`removeTree` 的递归删除路径不再只是纸面。
5. **崩溃目录自带配额。** `scan()` 只保留最近 8 份报告，超出按 mtime 删最旧（本轮 `pruned=0`）。
6. 官方资产 260 文件零 diff（`cards/text-presets` 均 diff=0）；本轮只动 Rust 平台层、ArkTS 探针与 versionCode，官方前端零改写。

## 二、实现

### 2.1 崩溃兜底（⑧）

```
aboutToAppear → concatOhos.uiCrashBoot(<filesDir>/crash)
  ├─ install：mkdir crash、装 5 个信号处理器（SA_RESETHAND）
  ├─ scan：session.lock 存在 → 改名 <ts>-unclean.txt、记 previous_pid
  │         按 mtime 取最新报告：head/maps 行数/日志尾 → hilog
  │         报告超过 8 份删最旧
  └─ begin_session：写 session.lock(pid,time)
信号处理器（只 open/write/close，日志用 try_lock）：
  signal/pid → /proc/self/maps → /proc/self/status → log: 最近 200 行 → end
  libc::signal(sig, SIG_DFL) 后返回 → 重放故障指令 / 二次 raise 由系统默认动作终止
ui_close → end_session（删 session.lock）
```

- panic hook（GL/CPU 两条入口都装）：`<ts>-panic.txt`（panic 信息 + maps + status + 日志尾）；`concat::run()` 用 `catch_unwind` 兜住，panic 不再静默丢线程。
- `LOG_TAIL` 环形缓冲 16 → **512** 行，`for_each_log_line` 取最近 200 行；探针读数不变。
- 受控自测：HUD 新增“崩溃测试”按钮 → `uiTestCrash('segv')`，线程内 `raise` 两次（第一次写现场并复位、200 ms 后第二次走默认动作）。

### 2.2 缺素材回退（⑨）

不改代码：`copyUri` 单文件失败记 `failed`，`importAndOpen` 汇总 `manifest copy failed` 并 toast“素材导入 3/4”。本轮只补清单与断言：`concat-missing.json` 把 `m4` 的 `path` 改成 `missing.mp4`，工程名 `r83missing`。

### 2.3 GC 删除分支夹具（⑩）

- HUD 新增“GC 夹具”按钮：`mkdir picked/r83fx-<Date.now()>` + 写 `fixture.bin`，清 `pickedGcDone` 后立刻再跑 GC。目录名天然匹配旧命名 `-<≥10 位数字>`，又不在 `recents.json`，正好落进删除分支。
- 删除仍是 `removeTree`（逐项 `unlink` 后 `rmdir`），单个目录失败只记 `picked gc keep <name>`。

### 2.4 改哪些文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-ohos/src/crash.rs` | 新建：信号处理器、panic 报告、会话标记、启动扫描、8 份配额、受控崩溃自测 |
| `port/engine/crates/concat-ohos/src/lib.rs` | `mod crash`；日志缓冲 512 + `for_each_log_line`；GL/CPU 双入口 panic hook + `catch_unwind`；`ui_crash_boot` / `ui_test_crash`；`ui_close` 结束会话 |
| `port/engine/crates/concat-ohos/Cargo.toml` | 显式依赖 `libc = "0.2"` |
| `projects/entry/src/main/ets/pages/UiProbe.ets` | `initCrashGuard` / `crashReport` 心跳重播；HUD “GC 夹具”“崩溃测试”按钮；`makeGcFixture` |
| `projects/entry/src/main/cpp/types/libconcat_ohos/Index.d.ts` | `uiCrashBoot` / `uiTestCrash` 声明 |
| `port/tools/keyboard83.ps1` | 新建：`-Mode all\|missing\|gc\|crash`，三场景各自 clean 起步；crash 场景拉沙箱 crash 目录、断言 signal=11/maps/日志尾/二次启动摘要 |
| `projects/AppScope/app.json5` | `versionCode 1000097` |

## 三、真机结果（r83，版本 1000097）

| # | 动作 | 观测 | 判定 |
|---|---|---|---|
| 1 | 干净启动 | `crash guard handlers=segv,abrt,bus,ill,fpe`、`scan reports=0 unclean=false` | 基线干净 |
| 2 | HUD“崩溃测试” | 线程 raise SIGSEGV；`files/crash/1796063208-sig11.txt` **589,393 B**、maps 4,824 行、进程退出 | **现场落盘** |
| 3 | 二次启动 | `reports=2 unclean=true previous_pid=58680 latest=…-sig11.txt maps_lines=4824`；tail 见 `Maleoon 920 / Concat uses` 与 `start done in 720 ms` | **下次启动上报** |
| 4 | 缺素材导入 | `assets=4 copied=3 bytes=10228452 ms=23 wall=35`、`failed: missing.mp4`、4 条进度、`late_open_done=1` | **3/4 回退** |
| 5 | GC 夹具 | `fixture created r83fx-1796063315832` → `scanned=2 removed=1 kept=1 failed=0 freed=14 ms=1`；`picked` 只剩 `r78proj` | **删除分支通过** |

## 四、证据

- `port/testdata/r83/`
  - `r83-crash-00-welcome.png` / `r83-crash-01-restarted.png`、`r83-crash-summary.txt`、`r83-crash.log`
  - `r83-crash-crash/`（从沙箱拉回的 `1796063208-sig11.txt`，589,393 B）
  - `r83-missing-01-project-opened.png`、`r83-missing-summary.txt`、`r83-missing-progress.txt`
  - `r83-gc-01-project-opened.png` / `r83-gc-02-after-gc.png`、`r83-gc-summary.txt`、`r83-gc-gc.txt`
  - `steps-missing.txt` / `steps-gc.txt`、`r83-keyboard-summary.txt`
- 官方资产：`official-assets.ps1` → `fork_files=260 diff_entries=0`（cards 107、text-presets 45 均零 diff）
- 构建：SO `CBE36BB3…` / 234,420,560 B；HAP `0F3569D4…` / 422,344,801 B / `versionCode=1000097`。

## 五、边界与下一轮

- **受控崩溃测试是 `raise` 不是真实访存故障。** 处理器写现场与复位路径已验；真实 SIGSEGV 的“故障指令重放”没有单独构造（r79/r81 的真实崩溃仍是用例）。二次 `raise` 走默认动作终止进程，与真实故障的终止路径一致。
- **`unclean` 区分不了“崩溃”和“强杀/force-stop”。** `session.lock` 只能说明上次没走 `uiClose`；测试脚本每次 `aa force-stop` 也会留下它。报告里同时给 `latest=` 与 `unclean=`，有 `-sig`/`-panic` 报告时以报告为准。
- **报告体积偏大。** maps 全文 4,824 行 / 589 KB，够定位 Mali 栈但上传成本高；M9 前可压成“模块名+基址+大小”摘要，完整 maps 仅在设置页手动导出。
- **缺素材只验了“工程能开”。** 官方重链对话框的交互（选择替换文件后恢复）未点；`copied=3` 与 toast 已证。下一轮可补一次重链往返。
- **GC 配额只做了 crash 报告 8 份。** `picked` 的总量上限/最久未用淘汰仍未做（删除夹具与删除路径已通，具备实现条件）。
- **HUD 多两个调试按钮。** 仍是诊断层，产品入口留待设置页；不影响官方前端。

下一轮建议：⑪ 报告摘要化（maps 模块表）+ `picked` 总量配额；⑫ 官方重链往返；⑬ 真实 1080p Mali 崩溃样本复跑（有新报告可直接看栈）。
