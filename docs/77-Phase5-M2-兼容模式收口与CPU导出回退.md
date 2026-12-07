# Phase 5 · M2：兼容模式收口与 CPU 导出回退（r87）

> 日期：2026-12-01 20:30–21:00 CST
> 设备：HarmonyOS `WEB-W00` / `45P0225805000443`，2880×1920，Mali-G920（Maleoon 920）
> 包：`com.concutharmony.editor`，versionCode **1000101**
> 结论：**功能闭环通过**——设置页关 GPU 后，预览与导出都能在 CPU 上走完；设置页开回 GPU 会清掉熔断标记，下一次启动重新尝试设备。M2 稳定性门槛仍单列（Mali 开设备偶发 SIGSEGV 未消除）。

## 一、目标

r86（docs/75）把“开设备即崩”的 Mali 驱动挡在进程边界：`gpu-open.lock` → `gpu-disabled.flag` → `disable_device_open()`，本轮及以后 CPU 预览。但留下三个缺口：

1. **导出没有 CPU 路径**：`render_picture` 在无设备时 `best_compositor()?` 直接失败（`NO_RENDERER`），用户能预览却导不出。
2. **持久兼容模式只能靠 HUD“重试 GPU”**：设置页“Draw on the GPU”开关没有接上熔断标记，关掉再开也不会恢复。
3. **熔断证据分不清崩溃与强杀**：`origin=` 一律写成 `crash`，无法判断是驱动崩溃还是用户强杀/断电。

r87 把这三条收口，并新增真机脚本 `port/tools/keyboard87.ps1`（`compat` / `breaker` 两场景）。

## 二、改动

### 2.1 导出回退到 CPU

`port/engine/crates/concat-export/src/lib.rs::render_picture`（约 1873–1931）：

- `Some(gpu)`（窗口借出的设备）保持原路：打印 adapter / backend，按 `gpu.max_side()` 校验尺寸。
- `None` 不再 `?`，改 `best_compositor().ok()`：
  - 打 `WARN export: no GPU device opens, so the picture is drawn on the CPU; frames with effects or HDR stop the export rather than leave them out`；
  - `spent.on_cpu = true`；
  - 以 `concat_core::frame::MAX_SIDE`（8192）校验尺寸，而不是 GPU 的 `max_side`；
  - `Drawer::Cpu(concat_render::CpuRung::default())`。
- CPU 的 `submit()` 返回 `false`，帧走 `Device::surviving` 的单次 `render`，不会双画；含特效/处理/HDR/深色素材时 `left_out` 让导出停止，不静默缺效果。
- 结束行会带 `drawn on the CPU`，与 GPU 的 `drawing on <adapter>` 区分。

### 2.2 设置页开关成为熔断的正式恢复入口

`port/engine/crates/concat/src/panes/settings.rs`：

- `gpu_switchable` 显式加入 `target_env = "ohos"`（OHOS 的 `target_os = "linux"` 本来已为真，这里是明确冗余）。
- `SettingsMsg::GpuChanged(on)` 在 `cfg(target_env = "ohos")` 且 `on == true` 时，从 `studio.host.dirs.config.parent()`（即 `<files>`）删除 `gpu-disabled.flag` 与 `gpu-open.lock`。关掉开关不写标记：`settings.json` 的 `drawInSoftware` 已经说了这一轮要 CPU。

`port/engine/crates/concat/src/lib.rs`：

- `pub fn draws_in_software_here() -> bool`：`AppDirs::locate()` + `Preferences::load().draws_in_software()`；供 OHOS shell 在启动时读设置。
- `pub fn note_start_died_opening_device()`：若 `software_gpu` 已为 true 则不动（用户自己的选择优先）；否则写 `software_after_crash = machine::build()`，让设置页显示为关。

`port/engine/crates/concat-ohos/src/lib.rs::check_device_open_marker`：

- 启动先按 `draws_in_software_here()` 调 `disable_device_open()` 并打 `the setting to draw on the GPU is off; this launch draws on the CPU`；
- 再读 `gpu-disabled.flag`（持久熔断）；
- 读到 `gpu-open.lock` 时调用 `note_start_died_opening_device()`，写证据与 flag，最后删锁、禁设备入口。

### 2.3 熔断归因：crash / unclean

`lock_origin(text, dir)` 解析锁内 `time=`，扫描 `files/crash/<ts>-*.txt`。真机验证时发现两处误判，均在本轮修掉：

1. **`crash::scan()` 自己写的 `<now>-unclean.txt` 被当成崩溃**：它在启动时把上次残留的 `session.lock` 改名，时间戳天然晚于 GPU 锁；但它记录的是“上次没正常退出”，不是崩溃栈。现在只认 `-sig` / `-panic` 报告。
2. **时间戳单位不一致**：信号处理器在栈上只调 `libc::time`，文件名是**秒**（`1796128511-sig11.txt`）；锁、panic hook、unclean 报告用**毫秒**。直接比较会把秒当毫秒，永远小于锁时间。现在把 10 位秒戳归一为毫秒，并取该秒的末尾（`stamp * 1000 + 999`），同一秒内发生的崩溃也不会漏判。

最终规则：

```text
有 -sigN / -panic 且时间戳晚于锁  → origin=crash
否则                              → origin=unclean（强杀/断电/系统重启）
```

## 三、真机验证

脚本：`port/tools/keyboard87.ps1`。坐标按 2880×1920 physical 标定；截图是 1590×1059 的逻辑视图。

### 3.1 compat：设置关 GPU → CPU 预览 → CPU 导出 → 设置开回 GPU

| 步骤 | 操作 | 结果 |
|---|---|---|
| 1 | `bm clean -d` 后启动，右上菜单（2835,27）进 Settings | 显示 General / Draw on the GPU 为 **on**，截图 `r87-01-settings-off.png`（点前） |
| 2 | 点开关（2364,618） | 弹出 “Restart Concat?”；不点“Restart now”，直接 force-stop |
| 3 | 重启 | 启动日志 `WARN gpu the setting to draw on the GPU is off; this launch draws on the CPU`；证明设置真的落盘并生效 |
| 4 | Ctrl+O 打开 `r78proj`（清单 `concat-cpu.json`） | `manifest assets=1 copied=1 bytes=46572`；`late_open_done=1` |
| 5 | 等首帧 | 日志 `gpu: previews draw on the CPU from here`；截图 `r87-02-cpu-preview.png` |
| 6 | 标题栏 Export（2840,27）→ Export（2233,1882） | 导出完成，截图 `r87-03-export-done.png`，落地 `Movies/r87cpu.mp4` |
| 7 | 校验文件 | **1,024,535 B / 6.000 s / avc1 / 1280×720**（`port/tools/mp4info.py`） |
| 8 | 读导出日志 | 见 §3.2，`drawn on the CPU`，180/180 帧 |
| 9 | 回编辑器，Ctrl+, 进 Settings，点开关回 on | 无 “Restart Concat?” 以外的阻塞；`gpu-disabled.flag` / `gpu-open.lock` 均不存在 |
| 10 | 重启，再开同一工程 | 日志**没有** `previews draw on the CPU from here`；进程 pid 在 8 s 内不变；截图 `r87-05-gpu-preview.png` |

`r87-04-settings-on.png` 是点击前的画面；点击后的 ON 状态另存为 `r87-04b-settings-on.png`（同一最终包上补拍）。

### 3.2 CPU 导出数字

```text
WARN  export  no GPU device opens, so the picture is drawn on the CPU; frames with effects or HDR stop the export rather than leave them out
INFO  export  done in 1.78 s · 180 frames at 101.1 fps, drawn on the CPU · 1280x720 at 30 fps,
      encoded with oh_avc (hardware), picture 180 of 180 frames at 106.2 fps:
      planning 2.8 ms, waiting for footage 28 ms, seeking footage 121 µs for 0 frames,
      drawing 1.61 s, waiting for the encoder 52 ms, encoding 1.33 s alongside,
      decoding alongside: h264 in software 364 ms for 180 frames · render 1.78 s
```

- 同一轮的另一跑为 2.13 s / 84.4 fps（`r87-compat.log` 中保留），说明 CPU 导出稳定在几十到一百 fps，6 s / 720p 工程 2 s 左右完成。
- 编码仍是 `oh_avc` 硬件编码；CPU 只承担合成，不改变出口编码器。

### 3.3 breaker：锁 → 强杀 = unclean；锁 → 崩溃 = crash；设置开回 = 清标记

| 步骤 | 操作 | 结果 |
|---|---|---|
| 1 | `bm clean -d`，HUD 点“GPU 熔断” | 写 `gpu-open.lock`（`fixture pid=0 time=…`），截图 `r87-breaker-00-lock.png` |
| 2 | `aa force-stop` 后启动 | 证据 `origin=unclean`；截图 `r87-breaker-01-unclean.png` |
| 3 | 打开 Settings | `Draw on the GPU` 显示为关；截图 `r87-breaker-02-settings-before.png` |
| 4 | 点开关回 on | 日志 `settings: removed …/gpu-disabled.flag`、`…/gpu-open.lock`；两个文件都不存在；截图 `r87-breaker-03-settings-on.png` |
| 5 | 重启 | 无 flag；打开单片段工程 `assets=1 copied=1`；pid 8 s 内不变；截图 `r87-breaker-04-gpu-preview.png` |
| 6 | 再 `bm clean -d`，HUD 点“GPU 熔断”，1 s 后点“崩溃测试”（SIGSEGV） | 进程退出；下次启动证据 `origin=crash` |

最终证据文本：

```text
fixture pid=0 time=1796129447411 backends=VULKAN software=false
decision=CPU
persist=yes
origin=unclean
reason=the last launch died while opening a device
```

```text
fixture pid=0 time=1796129550271 backends=VULKAN software=false
decision=CPU
persist=yes
origin=crash
reason=the last launch died while opening a device
```

两个 summary：`port/testdata/r87/r87-compat-summary.txt`、`r87-breaker-summary.txt`。

### 3.4 真实 Mali 崩溃样本

调试过程中（r87b/r87c 包）两次真实撞上 Mali 开设备崩溃，证明归因链路在真实样本上也成立，同时说明 r86 的 20% 失败率没有消失：

- 20:35:10，四素材工程 GPU 预览后 3 s：`FATAL [concat cards] crash: SIGSEGV … in libEGL_impl.so+0x594e60`；证据 `pid=24495 time=1796128510799 backends=Backends(VULKAN)`，`origin=crash`。已保存 `r87-real-crash-evidence.txt` 与 41,293 B 的 `r87-real-crash-sig11.txt`。
- 20:47:16，单片段 GPU 预览后 3 s 再次 `libEGL_impl.so` SIGSEGV；当时信号报告的秒戳与锁毫秒戳落在同一秒，旧归一法误判 `unclean`，促成 §2.3 的第 2 个修复。
- 最终 r87d 的 breaker 只出现受控 `崩溃测试` 的 SIGSEGV，没有 `concat cards` 真实崩溃；但 r87 不宣称稳定性已过。

## 四、结论

1. **M2 功能闭环补齐**：无 GPU 设备时预览与导出都走 CPU；6 s / 720p 工程 1.78 s 出片，尺寸/时长/codec 与工程一致，特效缺失会停导出而不是静默缺效果。
2. **正式恢复入口打通**：设置页开关是熔断的“回头路”，不再依赖 HUD；关→CPU 启动，开→清 `flag/lock`→下次启动重试 GPU。
3. **证据可归因**：`origin=unclean`（强杀/断电）与 `origin=crash`（信号/panic 报告）分开；`-unclean.txt` 与秒/毫秒单位两个误判已修。
4. **M2 稳定性仍单列**：Mali `libEGL_impl.so` 开设备 SIGSEGV 仍偶发（r86 4/20，本轮真实样本 2 次）。功能/资产/数据安全可判过，稳定性门槛按 docs/75 的建议继续挂起。

## 五、构建与产物

| 项 | 值 |
|---|---|
| SO | `projects/prebuilt/libconcat_ohos.so`，234,452,744 B，SHA256 `2685EC6E1DDA3428AD3A2F510EC07BA634B3087C8462578CE1958A5C6DDB4202` |
| HAP | `projects/entry/build/default/outputs/default/entry-default-signed.hap`，422,405,601 B，SHA256 `6FE8347A451D7AD851AA2A0A02AD32E1817E7053D47D56886C6441697740DD34`（前缀 `6FE8347A`） |
| 版本 | versionCode **1000101**（r87 未再升版本） |
| 构建 | `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`：19.89 s（r87b 首编）、后续增量 19 s 级；`hvigorw assembleHap`：18.532 s |
| 官方资产 | `official-assets.ps1`：ui 82/82、locales 26/26、cards 107/107、text-presets 45/45，**260 文件 diff=0** |
| 脚本 | `port/tools/keyboard87.ps1`（`compat` / `breaker`），summary/log/截图在 `port/testdata/r87/` |

## 六、遗留

- **Mali 开设备 SIGSEGV**：r87 未做驱动规避（Vulkan 切换、限制 features、预开设备、单线程建设备均未评估）；这是 M2 稳定性的唯一硬门槛。
- **特效素材的 CPU 导出**：本轮只验纯画面 6 s 工程；含特效/处理/HDR 时按设计“停止导出”，尚未做用户可见的提示文案与替代路径（如关闭特效再导出）。
- **设置页“全 maps”诊断开关**：仍未做。
- **导出提示浮层**：CPU 起步的 “slow way” 提示会吃掉标题栏第一击；测试脚本先点它的 × 再点 Export。产品侧可考虑把提示放到不挡标题栏的位置。
- **`settings.json` 可读性**：文件 0600，shell 不能 `cat`；本轮断言改走启动日志/UI 状态/标记文件，后续如需外部读取可加只读探针。
