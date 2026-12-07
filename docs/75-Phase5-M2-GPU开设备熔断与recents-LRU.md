# 第七十九轮：GPU 开设备熔断与 picked recents-LRU（r86）

日期：2026-12-01
上一轮：`74-Phase5-M2-官方文件夹重链跑通与崩溃模块表压缩.md`（r85）
验收条件：官方 Slint 前端与 `ui/`、`locales/` 资产零改写；真机证据落盘；每轮文档 + memory。

## 一、结论先说

1. **⑯ 换了一条能守住的路：开设备前落标记，下次启动发现标记还在就整轮走 CPU。** r85 建议的 `catch_unwind` 接不住这次崩溃——栈顶是 `libmaleoon_v200.so` 里的 SIGSEGV，不是 Rust panic，`catch_unwind` 只处理 `unwind`。进程内用 `sigsetjmp/siglongjmp` 从驱动内部跳出来也不安全：Mali 可能还握着内部锁、堆状态也可能已经坏了，跳回去继续用 Vulkan 只会把一次可诊断的崩溃换成更难查的损坏。现在改成进程边界上的熔断：`on_rung` 在 `request_device` 前写 `files/gpu-open.lock`，合成器完整建好才删；下次启动若发现它还在，说明上一轮死在开设备/建管线阶段，本轮直接禁用设备入口，预览与导出改走 CPU，先把应用活下来。
2. **熔断在真机上可注入、可验证，并且做成了持久兼容模式。** HUD“GPU 熔断”写入 `gpu-open.lock` → `aa force-stop` → 重启：锁被消费，生成 `gpu-open-died-1796121735099.txt`（`decision=CPU / persist=yes`），同时写 `gpu-disabled.flag`；HUD 日志环里出现 CPU rung 日志；随后打开 4 素材工程 `assets=4 copied=4`，CPU 预览正常出画，进程存活。再 `force-stop`/重启一次（不清数据、无锁），应用仍存活且 `gpu-disabled.flag` 还在；HUD“重试 GPU”按钮删掉 flag 后，下一次启动才重新尝试设备。也就是说，一次驱动崩溃只换一次兼容启动，不会变成“每次启动都撞同一面墙”的循环。
3. **⑰ picked 配额改按 recents 的 `openedAt` 做 LRU。** 未在 `recents.json` 的目录先淘汰；在 recents 里的旧工程副本按 `openedAt` 升序淘汰；只保护 `openedAt` 最大的一条（当前/最近工程），不再“引用即永不淘汰”。HUD“LRU 夹具”造 4 个 1 MiB 目录，mtime 与 openedAt 故意相反（a 的 mtime 最新但 openedAt 最旧、d 反之）：GC 结果 `evicted=2 evicted_lru=2 protected=r86lrud`，实际删 `r86lrua`/`r86lrub`，留下 `r86lruc`/`r86lrud`，证明排序口径是 recents LRU 而不是 mtime。
4. **官方资产 260 文件零 diff 复验通过；1080p soak 20 次 16 PASS / 4 CRASH / 0 FAIL，稳定性门槛未过。** 4 次都死在导入打开工程这一段的 GPU 开设备窗口（第 06/08/12/17 轮，33 s 左右），说明 Mali 驱动的随机 SIGSEGV 仍在，熔断只能兜底、不能消除。本轮 versionCode `1000101`，SO `E94F0D2E…` / 234,446,544 B，HAP `34487B2E…` / 422,397,569 B。

## 二、实现细节

### 2.1 为什么不是 `catch_unwind`

r85 的崩溃栈：

```
#00/#01  /vendor/lib64/passthrough/libmaleoon_v200.so
#02  <wgpu_hal::vulkan::Device as wgpu_hal::Device>::create_bind_group_layout
#03  <wgpu_core::device::resource::Device>::new
#04  Adapter::create_device_and_queue_from_hal
#05  Adapter::create_device_and_queue
#07  Global::adapter_request_device
#08  wgpu::api::adapter::Adapter::request_device
#09  concat_render::gpu::WgpuCompositor::on_rung
#10  concat_render::ladder::Ladder::climb
```

`request_device` 是同步调用，`create_bind_group_layout` 直接进驱动；信号在调用线程上抛出，默认动作是整进程退出。`catch_unwind` 看不到它，`RequestDeviceError` 也拿不到它。把设备创建“重试一次”在同一个进程里没有安全的落点，所以本轮不假装能原地重试，而是保证**下一次启动不再撞同一面墙**。

### 2.2 开设备标记的生命周期

`concat-render/src/gpu.rs`：

```
note_device_open_started(backends, software)   // 写 $HOME/gpu-open.lock（pid/time/backends）
adapter.request_device(...)                    // 成功或普通失败
WgpuCompositor::drawing_in(...)                // 建管线
clear_device_open_note()                       // 合成器完整建好才删
```

- 普通 `request_device` 失败也会删标记，不会把一次干净的 fallback 误判成崩溃。
- 标记覆盖“开设备 + 建首个管线”整段；这一段里进程死掉，下次启动就知道问题在 GPU 打开阶段。
- `concat-ohos/src/lib.rs` 的 `check_device_open_marker()` 在 `open_logging` 之后、官方引擎启动之前执行：先读持久标记 `gpu-disabled.flag`（存在就直接禁用本轮设备入口）；再读锁，写 `gpu-open-died-<毫秒>.txt`（原文 + `decision=CPU` + `persist=yes`）→ 写 `gpu-disabled.flag`（`since/source/reason`）→ 删锁 → `concat_render::gpu::disable_device_open()`。证据文件不依赖 200 行日志环，启动 warn 被后续 wgpu 日志挤掉也能复查。
- 持久标记让“崩一次”不会变成“每次启动都崩”：后续启动在没有任何锁的情况下也直接走 CPU，直到用户点 HUD“重试 GPU”（删 `gpu-disabled.flag` 与残留 `gpu-open.lock`）或清应用数据。清数据后 `gpu-disabled.flag` 一起消失，是干净的重新尝试。
- `rungs_for` 在禁用时返回空表，`on_rung` 直接 `None`；`Ladder` 落到 `CpuCompositor`，日志 `gpu: previews draw on the CPU from here, since no adapter opens a device that lasts; effects are left out of them`。
- 正常 GPU 路径不受影响：每次开设备仍写/删标记；soak 20 次后 `files/gpu-open.lock` 不应残留（本轮 16 次成功首开都清掉了）。

代价写清楚：兼容模式没有 GPU 预览，导出也没有 GPU 合成器（`best_compositor()` 会返回 no renderer）。这是“先活下来”的取舍，不是常态；HUD 的“重试”是给现场排查用的，正式设置页的开关仍未做。

### 2.3 recents LRU

`UiProbe.ets` 的 `gcPickedCopies()`：

1. `JSON.parse(recents.json)` 读 `path` / `openedAt`；`keep` 仍是全部引用路径，`opened` 记录每个目录的打开时间。
2. `newestPath` = `openedAt` 最大的一条；没有任何 `openedAt` 时退回列表第一行（recents 是最近在前）。
3. 候选目录 = 除 `newestPath` 外的所有 `picked/*`，每条带 `openedAt`（不在 recents 记 `-1`）。
4. 排序：`-1`（未引用）先淘汰；其余按 `openedAt` 升序；同时间按 `mtime`、再按名字稳定排序。
5. 旧命名分支（`-<≥10 位数字>` 且不在 recents）保持原样，先于配额分支执行。
6. 汇总行追加 `recent=<引用数> protected=<最新目录名> evicted_lru=<按 LRU 淘汰数>`；单条淘汰日志 `rule=lru|quota opened=<ms>`。

### 2.4 夹具与 HUD

- HUD 新增“GPU 熔断”：写 `<files>/gpu-open.lock`（内容带 `fixture pid=0 …`）。
- HUD 新增“重试 GPU”：删 `<files>/gpu-disabled.flag` 与 `gpu-open.lock`，不清工程与 recents；下一次启动重新尝试设备。
- HUD 新增“LRU 夹具”：4 个 1 MiB 目录 `r86lrua…d`；`fs.utimes` 设 mtime `a>b>c>d`；伪造 recents 的 `openedAt` 为 `a<b<c<d`（d 最新受保护）；`quota = total − 2 MiB`；跑完在 `finally` 里恢复 `recents.json` 原文（原本不存在则删掉）。
- `keyboard86.ps1` 三个模式：`breaker` / `lru` / `soak -Runs N`。

## 三、真机验证

设备 2880×1920，包 `com.concutharmony.editor`，versionCode `1000101`。

| 项 | 证据 |
| --- | --- |
| 熔断夹具写入锁 | `port/testdata/r86/r86-breaker-00-lock-written.png` |
| 锁被消费 + 证据文件 | `r86-breaker-01-safe-start.png`、`gpu-open-died-1796121735099.txt` |
| 持久兼容标记 | `r86-persist-summary.txt`（第二次启动 `pid=33894` 存活、flag 仍在；HUD“重试 GPU”点击后 flag 删除） |
| CPU 预览出画 | `r86-breaker-02-cpu-preview.png`（4 素材、36 s、1280×720，HUD 同时显示 CPU 日志） |
| LRU 夹具 | `r86-lru-00-welcome.png`、`r86-lru-01-evicted.png` |
| 两场景 summary | `r86-breaker-summary.txt`、`r86-lru-summary.txt` |
| 1080p soak | `port/testdata/r86/soak/`（`r86-soak-summary.txt`、`r86-soak.log`、`r86-soak-01.png`、4 张 crash 截图） |
| 官方资产 | `port/testdata/r86/official-assets.txt`（`TOTAL fork_files=260 diff_entries=0`） |

熔断关键日志：

```
lock: -rw-rw---- 1 20020243 20020243 64 2026-12-01 18:42 .../files/gpu-open.lock
evidence text: fixture pid=0 time=1796121725708 backends=VULKAN software=false
decision=CPU
persist=yes
reason=the last launch died while opening a device
flag: since=1796121735099 source=.../gpu-open-died-1796121735099.txt
manifest assets=4 copied=4 bytes=10275024 ms=21 wall=28 dest=.../picked/r78proj
cpu: gpu: previews draw on the CPU from here (see probe log_tail)
```

持久标记复核：第二次 `aa force-stop` → `aa start`（不清数据、无锁）后 `pid=33894` 存活 12 s，`gpu-disabled.flag` 仍在；HUD“重试 GPU”按钮 bounds `[1511,264][1662,320]`，点击后 `ls` 报 `No such file`，下一次启动才重新尝试 GPU。启动 warn 在 HUD 打开前已被 200 行 RingLog 挤掉，结论以证据文件与持久标记为准，不靠日志环。

LRU 关键日志：

```
picked lru fixture dirs=4 total=4194304 quota=2097152 mtime=a>b>c>d openedAt=a<b<c<d
picked gc scanned=4 removed=2 kept=2 failed=0 freed=2097152 legacy=0 quota=2097152 total_before=4194304 evicted=2 total_after=2097152 ms=2 recent=4 protected=r86lrud evicted_lru=2
picked gc evicted r86lrua ... rule=lru opened=1796120526100
picked gc evicted r86lrub ... rule=lru opened=1796120536100
picked: r86lruc / r86lrud
recents-restored: yes
```

### 3.1 1080p soak 20 次

每轮 `bm clean -d` → 推 `concat-hd.json` → Ctrl+O → 选 `r78proj` → 复制 `r82hd.mp4`（105,907,551 B）→ 校验 manifest。清数据意味着上一轮崩溃留下的 `gpu-open.lock` 被一起删掉，所以这张表量的是**裸首开成功率**，不是熔断后的恢复成功率。

| 轮 | 结果 | 耗时 | 备注 |
| --- | --- | --- | --- |
| 01 | PASS | 32 s | |
| 02 | PASS | 32 s | |
| 03 | PASS | 36 s | |
| 04 | PASS | 32 s | |
| 05 | PASS | 36 s | |
| 06 | CRASH | 33 s | the app died during import |
| 07 | PASS | 34 s | |
| 08 | CRASH | 33 s | the app died during import |
| 09 | PASS | 34 s | |
| 10 | PASS | 32 s | |
| 11 | PASS | 32 s | |
| 12 | CRASH | 33 s | the app died during import |
| 13 | PASS | 34 s | |
| 14 | PASS | 30 s | |
| 15 | PASS | 30 s | |
| 16 | PASS | 32 s | |
| 17 | CRASH | 33 s | the app died during import |
| 18 | PASS | 34 s | |
| 19 | PASS | 32 s | |
| 20 | PASS | 36 s | |

汇总：**PASS 16 / FAIL 0 / CRASH 4**，成功轮 30–36 s，崩溃轮都在 33 s。4 次都发生在“选完目录、开始导入并打开工程”这一段的 GPU 开设备窗口，和 r85 的 `create_bind_group_layout` 栈同一位置；但系统 `faultlogger` 目录 `Permission denied`，只能拿到应用内最后一份报告 `r86-soak-17-sig11.txt`（921 行，`signal=11 pid=29899`，`maps-summary modules=887`，映射含 `libmaleoon_v200.so` 与 `libconcat_ohos.so`，没有 fault address/调用栈——这份报告只有 signal 与 maps，status/日志尾也没落上）。因此“4 次都是 Mali 同一栈”只能标为**高度怀疑**，不能当已证实。

构建：

- `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos` 增量 14.03 s（只改 `lib.rs` 的持久标记与 HUD）。
- `hvigorw assembleHap --no-daemon` 全清 22.850 s。
- SO `E94F0D2E82B6294FFBEB0801F27CD740FECBD9F10AB638F756108ECF96014CE5` / 234,446,544 B。
- HAP `34487B2E958CDDD59DE15A3403BA030379DE182D77537048C61D63283F9F16A0` / 422,397,569 B / versionCode 1000101。

## 四、操作经验（真机坐标 2880×1920）

- HUD **15 秒自动收起**；Rust 的 `log::warn!` 只进 `RingLog`，hilog 里没有。要读这些日志，只能从无障碍树取 `statsText`（含 `log_tail=`），且读之前先唤出 HUD；`log_tail` 里空格被替换成 `_`、换行成 `_|_`，断言要兼容两种写法。
- 文件夹选择器“文档”快捷入口 **单击只勾选，双击才进入**；physical 坐标 `584,579` 是 2880×1920 下第一项图标的中心。进入后 `r78proj` 用无障碍树 bounds 单击选中，再点“选择”。
- `ClickButtonAny @('选择','Select')` 必须**先精确匹配**：`FindNode` 的 `StartsWith` 会先命中标题“选择路径”，点了没反应。r86 的 `FindNodeExact` 修掉了这个坑。
- `uitest uiInput` 用 physical 像素；截图缩到 1592×1086 显示，换算约 ×1.81。

## 五、遗留与下一轮建议

1. **M2 功能链路收口，但稳定性门槛未过。** 20 次 1080p 首开 4 次 SIGSEGV（20%），与 r85 的 1/10 同量级；熔断只把“连环崩”压成“最多崩一次、之后兼容模式”，并不消除首崩。建议 M2 验收把“功能/资产/数据安全”判过、把“稳定性”单列挂起，直到下一轮找到驱动规避或默认 CPU 的产品决策。
2. **持久兼容模式是手动恢复的。** `gpu-disabled.flag` 只能靠 HUD“重试 GPU”或清数据删除；正式设置页还没有“启用 GPU 合成 / 兼容模式”开关。安全启动轮导出没有 GPU 合成器（`best_compositor()` 返回 no renderer），要么补 CPU 导出回退，要么在 UI 上提示并给一键重试。
3. **熔断只覆盖开设备/建管线窗口**：其他时段的 Mali 崩溃仍会整进程退出（但有 crash.rs 报告）。下一轮可把 r85 16:51/17:37 与 r86 06/08/12/17 合并成一条 Mali 兼容性跟踪，评估换 Vulkan 驱动、限制设备特性、启动时预热设备、或把设备创建挪到解码前的单线程窗口是否值得。
4. **`gpu-open.lock` 的误判边界被持久标记放大了**：用户在开设备途中主动强杀，也会写 `gpu-disabled.flag`，以后每次启动都走 CPU，直到手动重试。可接受但要在证据里区分 `unclean=force-stop?`，或在设置页给“上次是异常退出还是驱动崩溃”的说明。
5. **设置页 full maps 开关**仍未做，目前只有 HUD“全 maps 开/关”。
6. 官方资产 260 文件零 diff 已复验；下一轮若继续改 `concat-upstream`，保持同一脚本。`r86-soak-01-crash.png` 是 18:24 上一轮中断 soak 的遗留截图，已改名 `r86-soak-prev-01-crash.png`，不属于本轮 20 次。
