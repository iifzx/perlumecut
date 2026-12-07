# 第三十一轮：2 小时仍全快（反而更快），VDEC 档位在系统侧没有可读入口

> 日期：2026-11-26 · 承接 `docs/34` §五.1–2
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000039`（v39），本轮无应用代码改动
> 完整账本：`port/testdata/r33/results.txt`、`sha256.txt`、`runtime-log.txt`

## 一、结论

- **运行时长假设推到 2 小时仍不成立，2 小时反而最快**。设备 23:09 重启后，在开机 77 / 88 / 100 / 120 分钟各跑一趟入口 52（4K 自动直出、120 帧），解码 **2163 / 2172 / 2246 / 1725ms**，v39 diag 均为 `fast state`。加上 r32 的 48/61/63 分钟，**七个点全部落在快态**，没有一个点靠近慢态区间（`解 > 3600ms`）。up120 的 1725ms 是全部样本里最快的一趟，比 1 小时的 2163ms 快约 20%。
- **VENC 尾部波动落进两个稳定变体（B/C）**：up77 与 up88 的 MP4 都是 `f27c7d0f…`、framemd5 都是 `126f3ff9…`（与 r32 的 up48/up63 同为变体 A）；up100 与 up120 的 MP4 都是 `f6749060…`、framemd5 都是 `dcb6550c…`（变体 B）。变体 B 从 100 分钟出现后一直延续到 120 分钟，说明编码结果**不是每趟随机**，而是会落进某个持续的内部状态；up61 的 49 帧差异是第三种变体（C，首帧 71、49.99dB）。回归必须看帧级。
- **连跑五趟也不退化**：1h33–1h36 连续跑五段，`解 2120–2249ms`、`总 4116–4310ms`，与单趟同档。说明短时连续使用不是触发条件。
- **VDEC 档位在 shell 侧没有任何可读入口**。这轮把 `HdfDeviceServiceManager` 打通到 `-query`：能看到 `codec_component_manager_service` / `codec_image_service` 两个服务，但两个都返回 `The service does not register dump function`；codec_host 进程在 hilog 里一行日志都没有，`/proc/1353/task`、`/proc/devmgr/*`、`/sys/class/devfreq` 全部 `Permission denied`；`SocPerfService`、`XpowerManager`、`XperfService`、`HiDumperCpuService` 都 dump 为空。**"从 HDI 侧读频率/会话数"这条路正式封口**，不要再来回试。
- **更正 `docs/34` §4.1 的参数写法**：读温度必须写 `hidumper -s ThermalService -a -t`；写成 `-a "-t"` 会被 hidumper 当成自己的选项，只返回服务头。上轮文档写的 `-a "-t"` 是错的，本轮已复现并改正。88 分钟温度是电池 27.0°C / 外壳 28.0°C / system_h 27.5°C，2h05 仍为 27.0 / 28.0 / 27.0°C。
- **回归工具上线**：`port/tools/regress.ps1` 把"MP4 哈希 → framemd5 → PSNR"串成一条判定，退出码 0/1/2，已用 up61 vs up63 的已知异常样本验证（49 帧差异、首帧 71、平均 49.99dB → WARN）。
- **2 小时自动采样已到点，3/4 小时已排队**：`sample-runtime.ps1` 在开机 120 分钟自动完成 up120（01:09:50，`解 1725ms`、fast、变体 B），结果已追加到 `r33/runtime-log.txt`；up180/up240 继续由同一调度进程在 02:09 / 03:09 执行。

## 二、2 小时时间线

七趟参数完全相同：入口 52、4K H.264 源、120 帧、自动选外部 NV12 直出、CBR 40Mbps、drain=4。`解` 为解码段，`合/编/传` 为结构列。

| 样本 | 开机时长 | 总 | 解 | 合 | 编 | 传 | diag（前 16 帧中位数） |
|---|---:|---:|---:|---:|---:|---:|---|
| up48（r32） | 约 48min | 4093 | 2088 | 873 | 412 | 490 | 13.9ms/帧 · 1.7ms/MP · fast |
| up61（r32） | 约 61min | 3842 | 2045 | 810 | 316 | 485 | 14.1ms/帧 · 1.7ms/MP · fast |
| up63（r32 对照） | 约 63min | 4228 | 2159 | 916 | 394 | 538 | 14.4ms/帧 · 1.7ms/MP · fast |
| up77（本轮） | 约 77min | 4249 | 2163 | 958 | 403 | 551 | 14.4ms/帧 · 1.7ms/MP · fast |
| up88（本轮） | 约 88min | 4254 | 2172 | 878 | 423 | 516 | 13.9ms/帧 · 1.7ms/MP · fast |
| up100（本轮） | 约 100min | 4252 | 2246 | 892 | 358 | 520 | 15.9ms/帧 · 1.9ms/MP · fast |
| up120（本轮·2h） | 120min | 3439 | **1725** | 933 | 184 | 378 | 21.5ms/帧 · 2.6ms/MP · fast |

单位 ms。结构列方面，除 up120 的 `编 184 / 传 378` 明显更低外，其余样本继续在 810–958 / 316–423 / 485–551 的常态区间；up120 的 933/184/378 三项一起下探，与它 1725ms 的解码同属"整趟偏快"，和 `docs/33` §三"结构列与解码无强耦合"的判断并不冲突。

### 2.1 1h33–1h36 连跑五趟

| 趟 | 总 | 解 | 合 | 编 | 传 | 槽查询 |
|---|---:|---:|---:|---:|---:|---:|
| burst1 | 4271 | 2177 | 924 | 417 | 539 | 26+1 |
| burst2 | 4189 | 2172 | 852 | 427 | 498 | 12+1 |
| burst3 | 4310 | 2249 | 912 | 377 | 554 | 5+1 |
| burst4 | 4116 | 2120 | 854 | 407 | 495 | 16+1 |
| burst5 | 4122 | 2147 | 877 | 341 | 517 | 9+1 |

五趟全快，解码 2120–2249ms。与 `docs/33` 重启后 11 趟的 2041–2297ms 同区间。**"连续跑多少趟"依然不是触发条件。**

## 三、帧级一致性

| 样本 | MP4 SHA256 | framemd5 SHA256 | 变体 |
|---|---|---|---|
| up48 / up63 / up77 / up88 | `f27c7d0f…` | `126f3ff9…` | A |
| up61 | `bb2f36bf…` | `69faaf14…` | C |
| up100 / up120 | `f6749060…` | `dcb6550c…` | B |

up77、up88 与 up48 的 MP4、framemd5 都逐字节相同。用 `regress.ps1` 复核：

```
up48-4k.mp4 vs up77-4k.mp4
file: IDENTICAL (MP4 SHA256 equal)
verdict: PASS · 逐字节相同
```

up100 与 up120 的 MP4、framemd5 **也互相逐字节相同**（变体 B），但与变体 A 存在尾部差异：

```
up48-4k.mp4 vs up100-4k.mp4
frames: 52 differ · first=68 last=119
psnr: PSNR y:48.290348 u:57.251580 v:56.646835 average:49.764511 min:43.388487 max:inf
verdict: WARN · 轻微编码波动（平均 PSNR >= 45dB，疑似码控/时间相关）
```

两例尾部差异的形态一致：都是从第 68–71 帧开始、一直到末尾，平均 PSNR 都在 49.8–50.0dB，`min` 都是 43.388487。**这不是随机坏帧，而是编码器落进了另一个确定性的码控变体。**七趟里：A 变体 4 趟（48/63/77/88min）、B 变体 2 趟（100/120min）、C 变体 1 趟（61min）。B 从 100 分钟出现后延续到 120 分钟，说明变体一旦切换会持续，不能用"每趟随机"解释。

逐帧解码间隔（diag 的 `frame N: decoded`，119 个间隔）：

| 样本 | min | p50 | mean | max |
|---|---:|---:|---:|---:|
| up48 | 17.2 | 29.9 | 30.3 | 48.8 |
| up61 | — | 28.7 | 29.0 | 45.1 |
| up63 | 18.2 | 31.6 | 31.8 | 48.6 |
| up77 | 17.3 | 32.3 | 32.1 | 47.5 |
| up88 | 21.6 | 31.2 | 31.6 | 46.1 |
| up100 | 20.7 | 31.9 | 32.4 | 67.2 |
| up120 | 17.5 | **24.3** | **25.8** | 53.9 |

up120 的 p50/mean 明显下探到 24.3/25.8ms，是全部样本里最快的分布。全程解码均值 14.4–18.7ms/帧（1.73–2.26ms/百万像素），与慢态的 34–39ms/帧（4.1–4.7）差一倍以上，仍牢牢在快态。

## 四、系统侧：三条新入口，全部封口

### 4.1 ThermalService 的参数写法（更正 docs/34）

正确：

```bash
hdc shell 'hidumper -s ThermalService -a -t'
```

错误（只返回服务头，没有温度）：

```bash
hdc shell 'hidumper -s ThermalService -a "-t"'
```

原因：`hidumper` 自己先解析参数，`-a "-t"` 的引号被 shell 剥掉后，`-t` 变成 hidumper 的选项；只有让 `-t` 作为 `-a` 的下一个 argv 才传给 SA。上轮文档写成带引号的形式，本轮实测为空，特此更正。

88 分钟温度（`thermal-zones-up88.txt`）：

```
Battery      27.000°C
charger      27.238°C
rfboard      25.909°C
shell_back   28.000°C
shell_frame  28.000°C
shell_front  28.000°C
system_h     27.523°C
```

与 61 分钟几乎一致，温度不是解释项。`-l/-a/-p/-s/-i/-d` 仍然只返回服务头；`-st` 返回 `User version is not supported.`，热档位明细在用户版本上不可读。

### 4.2 HdfDeviceServiceManager：能看到 codec 服务，但不可 dump

无参调用会打印用法：

```
-query :query all services and devices information
-host hostName parameter1 ... :dump for host
-service serviceName parameter1 ... :dump for device service
```

`-query` 可用，列出 3 个用户态 host、60 个服务，其中：

```
codec_image_service             :0x1  :0x16000301
codec_component_manager_service :0x1  :0x16000101
```

但对这两个服务执行 dump，都返回：

```
The service does not register dump function
```

调用时必须把整段内层命令作为一个参数传进去：

```bash
hdc shell 'hidumper -s HdfDeviceServiceManager -a "-service codec_component_manager_service"'
```

写成 `-a -service ...` 会被 hidumper 按 `-s` 前缀误解析（`option pid missed`）。这是本轮踩到的语法坑。

**结论**：HDI/OMX 组件管理服务确实存在，但没有注册 dump，读不到会话数、实例表或频率档位。

### 4.3 codec_host：日志与 proc 都不可读

- `codec_host` pid 1353、ppid 1、开机 23:09:06 启动；`VmRSS 3440 kB`、`Threads 3`；`hidumper --cpuusage 1353` 为 **0.00%**（硬解不占 CPU，符合预期）。
- `/proc/1353/stat` 可读；`/proc/1353/task`、`/proc/1353/fd`、`/proc/1353/io` 全部 `Permission denied`。
- `hilog -r` 后跑完整趟 4K，`hilog -x` 共 7933 行，**没有任何一行包含 codec / vdec / OMX**。release 版本下 codec_host 不往 hilog 打日志。
- `/proc/devmgr/backend_types`、`/proc/devmgr/devhosts` 也是 `Permission denied`。

### 4.4 AVCodecService 与其它性能服务

`AVCodecService` 仍只列系统壁纸解码器：

```
Instance_0  CallerProcessName = com.ohos.sceneboard
            CodecName = OMX.hisi.video.decoder.hevc
            Width/Height = 3120×3120 · FrameRate 120 · PixelFormat NV21
            eos:0, etb:568, fbd:568
```

没有 `com.concutharmony.editor` 的实例。本应用走 OH_AVCodec，会话不注册到这个 SA，不能用它判断应用会话泄漏。

`SocPerfService`、`XpowerManager`、`XperfService`、`HiDumperCpuService` 默认 dump 全为空；`XpowerManager -a --dumpDb` 也没有输出；`/sys/class/devfreq`、`/sys/class/thermal`、`/sys/kernel` 全部 `Permission denied`。**VDEC 的独立频率/档位在这台用户版本设备上没有命令行入口。**

## 五、回归工具：`port/tools/regress.ps1`

`docs/34` §五.3 要求回归不能只看 MP4 SHA256。本轮把判定链固化成脚本：

```powershell
.\regress.ps1 -Ref ..\testdata\r32\up48-4k.mp4 -New ..\testdata\r33\up77-4k.mp4
```

判定顺序：

1. MP4 SHA256 相同 → `PASS · 逐字节相同`，退出码 0。
2. 不同 → 跑 framemd5 逐帧比对；帧全同 → `PASS · 像素逐帧相同，仅容器差异`，退出码 1。
3. 有帧差异 → 跑 PSNR；平均 ≥45dB → `WARN · 轻微编码波动`，退出码 1；35–45dB → `FAIL · 可见差异`；<35dB → `FAIL · 画面回归`，退出码 2。

已用三组样本验证：

```
up63-4k.mp4 vs up61-4k.mp4
frames: 49 differ · first=71 last=119
psnr: PSNR y:48.509484 u:57.595149 v:56.999817 average:49.991804 min:43.388487 max:inf
verdict: WARN · 轻微编码波动（平均 PSNR >= 45dB，疑似码控/时间相关）

up48-4k.mp4 vs up100-4k.mp4
frames: 52 differ · first=68 last=119
psnr: PSNR y:48.290348 u:57.251580 v:56.646835 average:49.764511 min:43.388487 max:inf
verdict: WARN · 轻微编码波动（平均 PSNR >= 45dB，疑似码控/时间相关）
```

与 `docs/34` §3 的结论逐项对上。两例异常的 `min` 完全相同（43.388487）、差异都从尾部开始，说明是同一个码控机制的重复波动，而不是随机坏帧。

**对回归的意义**：七趟样本里只有四趟是 A 变体，另外三趟分别落在 B/C 变体。只看 MP4 SHA256 会把 B/C 变体误报成"回归"；走 framemd5/PSNR 才能判成 `WARN`。以后每轮抽检至少保留一趟完整 MP4 + framemd5，并记录变体归属。

### 5.1 framemd5 的编码坑

framemd5 的哈希只有在**字节完全一致**时才可比。PowerShell 的 `Out-File -Encoding utf8` 会写 BOM + CRLF，同一份码流算出的哈希会从 `126f3ff9…` 变成 `1a5be574…`。脚本内部改为 `[IO.File]::WriteAllText(..., UTF8Encoding(false))` + `` `n `` 拼接，才与上一轮 `r32/*.framemd5` 的 LF、无 BOM 格式对齐。以后重新生成 framemd5 必须走脚本或同样的写法。

## 六、自动采样器与 2–4 小时站

### 6.1 `port/tools/sample-runtime.ps1`

行为：

1. 用 `uptime -s` 取开机时刻（`/proc/uptime` 在本机读出来是空，不能用），等到目标开机分钟数；
2. `power-shell wakeup` + 上滑解锁；若应用不在前台，`aa start` 拉起；
3. 先连续上滑回到列表顶部，再每次 500px 小步向下，逐个视口找 `52 · 自动出口：4K（应选直出）`，找到即停；
4. 点击、等待结束，拉 `rate-rate-4k-auto.txt`、`rate-4k-auto.diag.txt`、`rate-4k-auto.mp4`；
5. 算 MP4/framemd5 哈希、抄 `decode state` 行，追加 `r33/runtime-log.txt`。

踩到的两个坑：

- **不能按编号中位数判方向**：入口列表到 71 之后会绕回 32，可见编号 32–44 时 52 其实在上方，按中位数会越滑越远；固定向下滑 10 次也会直接翻过 52。可靠做法是"先回顶、再小步向下"。
- 入口列表滚到 52 时，结果文本会落在视口上方，`drive.ps1` 的 `(no result text)` 是正常现象；**结果要从 `rate-rate-4k-auto.txt` 拉，不能只靠 UI 文本**。
- `ThermalService -a -t` 的输出**不能接管道**（`| tail -18` 会让整段温度数据消失，只剩服务头）；自动采样器里必须直接落 `$sys`，本轮 up120 的 `up120-system.txt` 就因为接了 `tail` 缺温度，2h05 的温度是事后补抓的。

### 6.2 已排队的 2/3/4 小时站

启动时间 00:38，独立 pwsh 进程 pid 25588（`r33/scheduler-pid.txt`）。计划与状态：

| 标签 | 开机时长 | 计划时刻 | 状态 | 产物 |
|---|---:|---|---|---|
| up120 | 120min | 01:09 | **已完成 01:09:50** | `r33/up120-4k.*`、summary、system |
| up180 | 180min | 02:09 | 已排队 | `r33/up180-4k.*` |
| up240 | 240min | 03:09 | 已排队 | `r33/up240-4k.*` |

调度日志 `r33/runtime-scheduler.log`，每站一行：

```
up120 | up=7205s | 总 3439ms | 解 1725 ... | decode state: 21.5ms/frame (2.6ms per megapixel) ... fast state | mp4=f6749060… | framemd5=dcb6550c…
up180 | up=10800s | …
```

2 小时站已在 01:09:05 触发、01:09:50 完成并落账；3/4 小时站继续排队，下一轮直接读 `runtime-log.txt` 与 `runtime-scheduler.log`。

## 七、下一步

1. **先读 3–4 小时账本**（up120 已完成：1725ms、fast、变体 B）。若出现 `SLOW state` 或 `解 > 3600ms`，立即在同一时点补抓 `ThermalService -a -t`、`hidumper --cpuusage`、`AVCodecService`，并按 `docs/33` 的方法记录逐帧间隔；若 4 小时仍全快，就把"运行时长触发"从主假设降级为"仅在极长运行/特定系统状态下可能出现"，不再用整机等待去追。
2. **同时把"变体切换"记成独立观察**。up100→up120 的 B 变体持续了两站；3/4 小时若仍是 B，说明 VENC 变体与解码状态一样会"锁存"。后续回归要同时记录"解码快慢"和"编码变体"，两者可能互不相关。
2. **生产提示的决策点放在 4 小时结果之后**。4 小时内不出现慢态，说明普通用户的一次导出会话几乎碰不到，"检测 + 提示重启"就是噪音；只有在 2–4 小时能稳定复现时才值得做。
3. **回归一律走 `regress.ps1`**。MP4 哈希只做强锚点，出现差异先看 framemd5/PSNR，避免再把 VENC 尾部波动误判成画面回归。
4. **系统侧不再重复探路**。本轮已经把 `HdfDeviceServiceManager -query`、`codec_component_manager_service`、`codec_host`/proc、`SocPerf`/`Xpower`/`Xperf`、sysfs 全部试过；结论是用户版本没有 VDEC 频率入口。若以后要读档位，只能换 eng 版本、或从内核 trace/厂商工具入手，不再在用户版本上耗时间。
5. Y/UV 单次 compute dispatch（`docs/30` §11.3，预期 1%–2%）仍排在解码问题之后。

## 八、证据清单

| 证据 | 位置 |
|---|---|
| up77 样本（77min） | `r33/up77-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5` |
| up88 样本（88min） | `r33/up88-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5`、`up88-system.txt` |
| up100 样本（100min，VENC 变体 B） | `r33/up100-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5` |
| up120 样本（120min，2h 站，变体 B） | `r33/up120-4k.txt`、`.diag.txt`、`.mp4`、`.framemd5`、`up120-summary.txt`、`up120-system.txt` |
| 五趟连跑（1h33–1h36） | `r33/burstA{1..5}.txt`、`burst5-4k.diag.txt` |
| 帧级比对 | `r33/up77-vs-up48.txt`、`up100-vs-up48.txt`、`up120-vs-up48.txt`、`up61-vs-up63-recheck.txt` |
| 温度（88min / 2h05） | `r33/thermal-zones-up88.txt`、`thermal-zones-up125.txt`、`thermal-service-help.txt` |
| HDF/HDI 探路 | `r33/hdf-query.txt`、`hdf-codec-probe.txt`、`hdf-devmgr.txt` |
| codec_host 进程面 | `r33/proc-codec-host-stat.txt`、`cpuusage-codec-host.txt` |
| AVCodecService | `r33/avcodec-service-up88.txt` |
| 其它服务 | `r33/socperf.txt`、`xpower.txt`、`xperf.txt`、`sa-list.txt` |
| hilog | `r33/hilog-run-up77.txt`（7933 行，无 codec 关键字） |
| 自动采样 | `r33/runtime-log.txt`、`runtime-scheduler.log`、`scheduler-pid.txt` |
| 总账与哈希 | `r33/results.txt`、`sha256.txt` |
