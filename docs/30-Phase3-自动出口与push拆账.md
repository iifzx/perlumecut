# 第二十六轮：自动出口与 push 拆账

> 日期：2026-11-25 · 承接 `docs/29` §六.1、§六.2
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000032`（v32）

## 一、结论

- **自动出口落地**：`render_video_slice` 自己按每帧 NV12 的字节数选路，≥6MiB 走 GPU 直出（外部 NV12）、以下走读回直写。4K 实测 `path=gpu-nv12-external-pipelined-auto`、1080p 实测 `path=gpu-nv12-direct-auto`，两条都是已经验证过的通路，调用方只需给尺寸。
- **自动选的码流与显式通路逐字节相同**：4K 自动 / 49 显式 / 31 读回全是 `f27c7d0f…`，1080p 自动 / 50 显式全是 `e5b4d617…`；FFmpeg 全解码各 120 帧 / 4.00s，PANIC 0 次。自动路由没有引入任何像素或时间戳差异。
- **4K 的净收益仍然很小**：自动出口 comp+enc 1755ms 对读回 2254ms（**少 499ms**），但 push 469ms 一计入就是 2224 对 2254——只快 30ms（1.3%）。显式 49 这趟是 1725 + 456 = 2181，快 73ms（3.2%）。`总` 列被解码方差打散（4712 对 4462ms），不能拿来比。**docs/29 "直出赚在读回拷贝、又被 push 吃掉" 的账，在最终构建上继续成立。**
- **1080p 的自动出口是净赚**：comp+enc 1215 对 50 的 1259（少 44ms），还省掉 50 的 275ms push；总 6358 对 6757（**少 399ms，-5.9%**）。这就是 docs/29 §六.1 想要的策略。
- **push 的 1.8–1.9ms/帧固定成本拆开了**：**0.83ms 在 `OH_VideoEncoder_PushInputBuffer` 那一下，1.0ms 在输出包读取（`drain`）**；四段手续（取缓冲+容量、写 attr、校验 native buffer）合计只有 0.007–0.023ms/帧，基本为零。docs/29 §六.2 的 1.9ms 数量级估对了，位置估错了——不在"取槽"，在"交回 + 读包"。
- **drain 另有 0.159ms/MB 的字节项**：1080p 1.49ms/帧、4K 2.97ms/帧，拟合出 `drain = 1.0ms + 0.159ms/MB`；加上 0.83ms 的 push 调用，正好是 1.83ms 固定 + 0.159ms/MB。
- **`size = 画面` 与 `size = 槽容量` 没有差别**：交换顺序的两趟探针显示，**第二趟总比第一趟慢 0.6–0.9ms/帧**，与推的是画面还是容量无关；四趟码流逐字节相同（187901B，SHA256 `74c7b762…`）。容量口径多出的 2048 字节尾部余量不该被当成画面，保持现状。
- **独立探针里等槽才是大头**：4K NV12 推 120 帧，`query_input` 等空闲槽 15.9–18.4ms/帧（编码器背压），push 本身 2.95–3.89ms/帧。真实管线里这段等待被解码盖住（4K 解码 35–39ms/帧），所以不进入 push 的墙钟账。
- **54/55 改成了 `AsyncTask`**：同步跑 240 帧曾触发一次 appfreeze 弹窗（"没有响应，是否关闭"），点"继续等待"可恢复；改成异步后两轮都没再弹。

## 二、怎么做的

### 2.1 自动出口：一条按字节的分界线

`render_video_slice` 新增 `auto_route` 形参。开着的场合，函数在 probe 之后按目标尺寸算一帧 NV12 的字节数：

```
bytes = width × height × 3 / 2
bytes ≥ 6MiB  →  external_nv12 = true（直出）
bytes < 6MiB  →  planar + direct（读回直写）
```

分界取 6MiB（4.19M 像素，约 2048×2048）：docs/29 的账本给的是 4K（12.4MB）直出 comp+enc 少 29%、1080p（3.1MB）计入 push 反而慢 25%；读回按字节 ~0.8ms/MB，直出是 ~1.8ms/帧固定 + ~0.16ms/MB，两条线在 4–6MB 之间交叉。保守取上沿，**1440p 的 5.3MB 与 2.7K 的 5.9MiB 仍走读回，2880×1620（6.67MiB）以上才直出**。

选完写一条 diag，并在 `path` 末尾加 `-auto`（`gpu-nv12-external-pipelined-auto` / `gpu-nv12-direct-auto`），账本里一眼能看出这一趟是自动选的还是显式指定的。显式开关（49/50/51 与 31）完全保留，A/B 不受影响。

新入口 `render_clip_auto`（十个形参，与 nv12 入口同形），只多一个 `auto_route: true`；ArkTS 侧 `runRateDirect` 增加同名开关，新增 52（4K）与 53（1080p）两个按钮。

### 2.2 push 的四段与 drain

`concat-ohcodec` 的 `VideoEncoder` 增加四个纳秒计数器，`push_native_buffer` 里每段各记一笔：

| 段 | 覆盖的调用 |
|---|---|
| 取缓冲 | `OH_VideoEncoder_GetInputBuffer` + `OH_AVBuffer_GetCapacity` |
| 写 attr | `OH_AVBuffer_SetBufferAttr` |
| 校验 native | `OH_AVBuffer_GetNativeBuffer` + `OH_NativeBuffer_Unreference` + 指针比对 |
| 交回 | `OH_VideoEncoder_PushInputBuffer` |

`concat-media` 的 `oh::Encoder` 再把 `push_native_buffer` 整体（`push_call_ns`）与随后的 `drain(false)`（`push_drain_ns`）分开记。`render_video_slice` 在 `finish` 之后把五段写进 diag：

```
push breakdown: get 2.33ms attr 0.10ms native 0.40ms queue 97.19ms · call 100.12ms · drain 356.15ms over 120 pushes
```

不新增 napi 字段：这些数只进逐帧报告，不进 `RenderStats`——summary 里已经有 `push` 的总量，拆分是给报告用的。

### 2.3 独立探针：没有 GPU、没有解码的 push

`nv12_push_probe(dir, frames, by_capacity)`：4K H.264 / NV12 / CBR 40Mbps，`configure → start →` 循环 `query_input → input_native_buffer → input_capacity → push_native_buffer → drain`，写 `push-nv12-{picture,capacity}.txt` 与同名 `.h264`。它把 push 从合成、解码、GPU 里剥出来，只看"交回编码器"这一件事。

- `by_capacity=false` 推 `w*h*3/2`（画面字节），`true` 推槽容量（多 2048 字节尾部余量）。
- 54 是画面→容量，55 是容量→画面：两趟对照把"口径"与"趟次/热态"分开。
- 入口改成 `AsyncTask`，`render_clip_auto` 那种 Promise 形态；240 帧不再占住 ArkTS 主线程。

## 三、真机账本（v32，热机同轮，各 120 帧）

列名沿用 docs/23–29：合=合成、提=合成里的交帧、等=等 GPU、拷=读回 CPU 行拷贝、传=上传、编=编码（含 EOS），`push` 单列（它不在合/编里）。

### 3.1 4K（3840×2160）

| 入口 | 路径 | 总 | 解码 | 合 | 提 | 等 | 拷 | 传 | 编 | push |
|---|---|---|---|---|---|---|---|---|---|---|
| 49 显式直出 | `gpu-nv12-external-pipelined` | 7992 | 4541 | 1052 | 1023 | 29 | — | 658 | 673 | 456 |
| 52 自动直出 | `gpu-nv12-external-pipelined-auto` | 8290 | 4712 | 1045 | 1016 | 29 | — | 640 | 710 | 469 |
| 31 读回直写 | `gpu-nv12-direct` | 7804 | 4462 | 1648 | 670 | 8 | 969 | 511 | 606 | — |

### 3.2 1080p（1920×1080）

| 入口 | 路径 | 总 | 解码 | 合 | 提 | 等 | 拷 | 传 | 编 | push |
|---|---|---|---|---|---|---|---|---|---|---|
| 50 显式直出 | `gpu-nv12-external-pipelined` | 6757 | 4167 | 862 | 835 | 26 | — | 554 | 397 | 275 |
| 53 自动读回 | `gpu-nv12-direct-auto` | 6358 | 4151 | 904 | 594 | 8 | 302 | 511 | 311 | — |

### 3.3 扣掉解码：合成+编码，以及把 push 计入

| 通路 | comp+enc（4K） | 含 push（4K） | comp+enc（1080p） | 含 push（1080p） |
|---|---|---|---|---|
| 自动（52/53） | 1755 | 2224 | 1215 | 1215 |
| 显式直出（49/50） | 1725 | 2181 | 1259 | 1534 |
| 读回（31） | 2254 | 2254 | — | — |

- 4K：直出比读回少 499–529ms（comp+enc），计入 push 后只少 30–73ms（1.3–3.2%）。
- 1080p：自动读回比显式直出少 44ms（comp+enc），再省 275ms push，**总少 399ms**。
- `总` 列的绝对值不可跨趟比：本轮 4K 解码从 4462 摆到 4712ms，1080p 4151–4167ms。

### 3.4 push 的五段（diag，120 次 push）

| 入口 | 取缓冲 | 写 attr | 校验 native | 交回 | push 调用 | drain | push 合计 | 每帧 |
|---|---|---|---|---|---|---|---|---|
| 49 4K | 2.33 | 0.10 | 0.40 | 97.19 | 100.12 | 356.15 | 456.27 | 3.80 |
| 52 4K 自动 | 2.24 | 0.10 | 0.38 | 97.54 | 100.37 | 368.65 | 469.02 | 3.91 |
| 50 1080p | 2.15 | 0.09 | 0.37 | 93.64 | 96.36 | 178.68 | 275.04 | 2.29 |

（单位 ms，整趟 120 帧累计；"交回"即 `PushInputBuffer`，"push 调用"= 四段之和。）

每帧摊开：取缓冲 0.018–0.019、写 attr 0.001、校验 native 0.003、交回 0.81–0.84、drain 1.49（1080p）/ 2.97–3.07（4K）。**四段手续加起来 0.007–0.023ms/帧，1.9ms 的固定成本几乎全在 `PushInputBuffer` 与 drain。**

### 3.5 独立探针（4K NV12，120 帧，两轮交换顺序）

| 轮次 | 顺序 | 口径 | query/帧 | push 调用/帧 | drain/帧 | 合计/帧 |
|---|---|---|---|---|---|---|
| 1 | 第一趟 | 画面字节 | 15.86 | 1.00 | 2.28 | 3.28 |
| 1 | 第二趟 | 槽容量 | 17.51 | 1.02 | 2.87 | 3.89 |
| 2 | 第一趟 | 槽容量 | 18.43 | 0.94 | 2.01 | 2.95 |
| 2 | 第二趟 | 画面字节 | 18.35 | 1.03 | 2.78 | 3.81 |

- 四段/帧在四趟里都是 0.003 + 0.002 + 0.002 + 0.93–1.02ms，与真实管线一致。
- **第二趟永远比第一趟慢 0.61ms（轮 1）与 0.86ms（轮 2）**，与口径无关；四趟的 `.h264` 逐字节相同（187901B、`74c7b762…`）。所以"容量比画面慢"是趟次/热态，不是字节数。保持推画面字节。
- `query_input` 等槽 15.9–18.4ms/帧是探针里最大的等待：没有解码在飞，编码器的背压直接暴露出来；真实管线里它落在解码的 35–39ms 里。

## 四、push 去哪了，以及它对出口策略的意义

把两档的 drain 与字节数拟合：

```
drain      = 1.00ms/帧 + 0.159ms/MB
push 调用  = 0.83ms/帧（与字节数无关）
固定合计   = 1.83ms/帧
```

- 1080p（3.11MB）：0.83 + 1.00 + 0.49 = 2.32ms/帧，与实测 2.29 对得上。
- 4K（12.44MB）：0.83 + 1.00 + 1.98 = 3.81ms/帧，与实测 3.80–3.91 对得上。

这解释了 docs/29 的 1.9ms/帧猜测：数量级对，但它是两笔钱——`PushInputBuffer` 的 0.83ms 与输出包读取的 1.0ms——而不是一笔"编码器唤醒费"。四段手续里没有任何一段值得优化（合起来 0.007–0.023ms/帧）。

**对策略的意义**：4K 直出省下的读回拷贝（969ms）里，456–469ms 又被 push 付回去，净赚只有 30–73ms。若要把直出变成真正划算，下一刀应砍 drain 的 1.0ms/帧固定成本（而不是取槽/attr），把 push 从 1.83 压到 1.0 以下，4K 的净收益才会回到 200ms 以上。

1080p 的结论相反：读回拷贝只有 302ms，直出却要付 275ms push 加多一趟 R8 pass，所以自动出口在这里选读回是对的——本轮总时间少了 399ms。

## 五、码流与回归

| 输出 | SHA256（前 16） | 与同轮 |
|---|---|---|
| 4K 自动（52） | `f27c7d0f5bcfb7e8` | 与 49、31 同 |
| 4K 显式（49） | `f27c7d0f5bcfb7e8` | 与 31 同 |
| 4K 读回（31） | `f27c7d0f5bcfb7e8` | — |
| 1080p 自动（53） | `e5b4d617c1b930f5` | 与 50 同 |
| 1080p 显式（50） | `e5b4d617c1b930f5` | — |

- 自动路由与显式路由**逐字节相同**：像素、PTS、SPS/VUI（全范围标记）都没变。
- FFmpeg 全解码：4K 3840×2160 / 30fps / 120 帧 / 4.00s；1080p 1920×1080 / 30fps / 120 帧 / 4.00s；`PANIC` 0 次。
- 本轮没有重跑 45/46（RGBA 外部）：push 的计数加在 `push_native_buffer` 内部，RGBA 与 NV12 共用同一条，语义不变；旧通路的哈希在 docs/29 已锁定。
- 自动出口只改 `render_video_slice` 的选择逻辑；默认 `render_clip`（纯视频切片）仍走原来的 `gpu-nv12` 读回，没有回归。顺手用 12 号（1080p HEVC 300 帧，`render_clip` 默认路径）做了一次冒烟：3386ms、9051KB、PANIC 0。

## 六、下一步

1. **砍 drain 的 1.0ms/帧**：✅ v33 已完成（见本文 §十）。外部 NV12 默认每 4 帧批量取尽可用输出，保留 `drain_every=1` 对照；真实管线 push 合计每轮减少 220–245ms，码流逐字节相同。
2. **4K 直出的净收益连续复核**：✅ v33 已完成（见本文 §十）。两轮交换顺序的批量直出结构耗时为 1547–1553ms，对同轮读回 2201–2289ms 稳定少 648–742ms（29%–32%）。
3. **pass 从 1.5 倍像素降到 1.25 倍**（docs/29 §六.3）：✅ v34 已实现（见本文 §十一）。Y(R8) 与 UV(Rg8) 两块 image 共用同一导入分配，UV 绑定 `stride*height`；4K/1080p 码流逐字节相同，但三轮结构耗时均值只快约 19ms，第二个 render pass 开销抵消了大部分理论收益。
4. **中间档补测**：1440p（5.3MB）与 2880×1620（6.67MiB）各跑一趟，验证 6MiB 分界；顺带把 2.7K（5.9MiB）压线的情况量清楚。
5. 10-bit、人眼对比、1080p 解码波动按 docs/24 顺延。

## 七、改动文件

| 文件 | 改动 |
|---|---|
| `concat-harmony/src/lib.rs` | `render_video_slice` 增 `auto_route` 与 6MiB 分界（`AUTO_DIRECT_BYTES`/`auto_exit_bytes`）；`path` 加 `-auto` 后缀；`RenderRateTask` 增 `auto_route`；新 napi `render_clip_auto`；新探针 `nv12_push_probe` 与异步入口 `nv12_push_bench`（`Nv12PushTask`）；`finish` 后把 push 五段写进 diag |
| `concat-ohcodec/src/encoder.rs` | `VideoEncoder` 增 `push_breakdown_ns: [u64;4]` 与 `push_count`；`push_native_buffer` 四段计时；`push_breakdown_ns()` |
| `concat-media/src/encode/oh.rs` | `Encoder` 增 `push_call_ns`/`push_drain_ns`；`push_external` 分开计 push 调用与 drain；`push_ns()`、`push_breakdown_ns()` |
| `concat-media/src/encode.rs` | `Encoder::push_breakdown_ns()` 转发（四段+次数+调用+drain） |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `renderClipAuto`、`nv12PushBench`（Promise<string>） |
| `projects/entry/src/main/ets/pages/Index.ets` | `runRateDirect(..., autoRoute)`；52/53 自动出口；54/55 push 拆账（异步、交换顺序）；标题 v32 |
| `projects/AppScope/app.json5` | `versionCode 1000031` → `1000032` |

## 八、复现命令

```powershell
# 引擎（1m33s）
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

# HAP（全清，hvigor 增量不可信；1m40s）
cd ..\..\projects
Remove-Item -Recurse -Force .\entry\build, .\.hvigor -ErrorAction SilentlyContinue
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'; $env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:PATH='D:\Program Files\DevEco Studio\jbr\bin;'+$env:PATH
node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" --mode module -p product=default assembleHap --no-daemon

# 安装与拉起
$hdc='D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 基准页 → 52（4K 自动）→ 53（1080p 自动）→ 49 → 50 → 31 → 54（画面→容量）→ 55（容量→画面）
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..5 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 300; Start-Sleep -Milliseconds 400 }
.\drive.ps1 click "52 · 自动出口：4K" 25
.\drive.ps1 click "53 · 自动出口：4K源缩1080p" 25
# 49/50/31 在 52/53 上方，先滚到可见再点
.\drive.ps1 click "49 · 4K源" 25
.\drive.ps1 click "50 · 4K源缩1080p" 25
.\drive.ps1 click "31 · 4K源" 25
.\drive.ps1 click "54 · 外部NV12 push" 30
.\drive.ps1 click "55 · 对照：push 拆账" 30

# 证据（每趟都要在下一趟覆盖前取回，diag/mp4 同名）
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/rate-4k-auto.diag.txt" r25/rate-4k-auto.diag.txt
& $hdc file recv "$base/rate-4k-auto.mp4" r25/rate-4k-auto.mp4
& $hdc file recv "$base/push-nv12-picture.txt" r25/push-run1-picture.txt

# 帧数与哈希
$ff = python -c "import imageio_ffmpeg;print(imageio_ffmpeg.get_ffmpeg_exe())"
& $ff -hide_banner -i r25/rate-4k-auto.mp4 -map 0:v -f null - 2>&1 | Select-String "frame="
Get-FileHash r25/*.mp4 -Algorithm SHA256 | Select-Object Hash, Path
```

## 九、证据清单

| 证据 | 位置 |
|---|---|
| 4K 自动 / 1080p 自动的运行摘要 | `port/testdata/r25/rate-4k-auto.txt`、`rate-1080-auto.txt` |
| 同轮显式直出与读回基准 | `rate-4k-nv12.txt`、`rate-1080-nv12.txt`、`rate-4k-direct.txt` |
| 逐帧轨迹（push 五段、自动路由标记） | 同目录 `*.diag.txt` |
| 4K / 1080p 码流（4K 3 个、1080p 2 个） | `rate-4k-auto.mp4`、`rate-4k-nv12.mp4`、`rate-4k-direct.mp4`、`rate-1080-auto.mp4`、`rate-1080-nv12.mp4` |
| push 探针两轮、两种顺序 | `push-run1-picture.txt`、`push-run1-capacity.txt`、`push-run2-capacity.txt`、`push-run2-picture.txt`（同名 `.h264` 四份逐字节相同） |
| HAP / `.so` / 各 mp4 / 探针码流的 SHA256 | `port/testdata/r25/sha256.txt` |
| 设备版本核对 | `bm dump -n com.concutharmony.editor` → `versionCode 1000032` |

---

## 十、v33 后续验证：批量 drain 与 4K 净收益

> 日期：2026-11-25 · 设备：45P0225805000443 · 构建：`versionCode 1000033`
> 完整账本与证据：`port/testdata/r26/results.txt`、`port/testdata/r26/sha256.txt`

### 10.1 实现

- `concat-media/src/encode/oh.rs`：外部输入新增 `external_drain_every`，默认 4；每 N 帧调用一次 `drain(false, true)`，单次取尽当前可用输出。`drain_every=1` 保留旧行为。
- 输入槽背压仍立即读包；`finish` 获取 EOS 输入槽若暂时无槽，会读包后重试，避免批量读取把尾帧卡住。
- 非外部 row-copy 路径仍每次只读一个输出事件，未改变旧行为。
- diag 新增 `every N frames`、`output queries`、`drain batches`，可直接核对定时查询是否减少。

### 10.2 独立探针（4K NV12，120 帧）

| 指标 | drain=1 | drain=4 |
|---|---:|---:|
| push call/帧 | 0.82ms | 1.08ms |
| drain/帧 | 2.30ms | 0.69ms |
| push 合计/帧 | 3.12ms | 1.78ms |
| drain batches | 120 | 30 |
| packets / bytes | 121 / 187901 | 121 / 187901 |

两种节奏的 H.264 SHA256 完全相同：`74c7b7626a2f595924ba5d8bca47f7b5b5527f1d5c6e7f3051d8a15d7f39138a`。

独立探针的总 output query 没有下降，因为 `query_input` 背压会反复触发读包；生产管线里定时 drain 的 query 与 batch 数明显下降（257→167、120→30）。探针 `eos=false` 是 sync 模式旧探针沿用 `notify_eos` 的既有现象；生产 `finish` 走 `notify_end`，四趟都正常完成。

### 10.3 真实 4K 自动直出（两轮交换顺序）

| 轮次 | 路径 | 合 | 编 | push call | push drain | push 合计 | 合+编+push |
|---|---|---:|---:|---:|---:|---:|---:|
| 1 | drain=1 | 980 | 699 | 101.09 | 366.81 | 467.90 | 2146.90 |
| 1 | drain=4 | 872 | 458 | 90.72 | 132.18 | 222.90 | 1552.90 |
| 2 | drain=4 | 912 | 425 | 86.14 | 123.68 | 209.82 | 1546.82 |
| 2 | drain=1 | 889 | 661 | 91.06 | 339.16 | 430.22 | 1980.22 |

单位 ms，120 帧。批量读取让 push 合计每轮减少 **220.40–245.00ms（约 51%–52%）**；交换顺序后收益稳定，不是趟次热态造成的。

同轮读回直写两趟分别为 `1672+617=2289ms` 与 `1590+611=2201ms`。批量直出的 `1546.82–1552.90ms` 对读回稳定少 **648.10–742.18ms（约 29%–32%）**，docs/30 §六.2 的净收益复核完成。

### 10.4 码流与回归

- 两轮 drain=1、两轮 drain=4、两轮读回的 4K MP4 SHA256 全部为 `f27c7d0f5bcfb7e8d998750d1482d6b0f8ed40206e9199195884ceb04f98da80`，与 v32 相同。
- FFmpeg 全解码 `rate-4k-auto-drain4.mp4`：120 帧 / 4.00s，退出码 0；PANIC 0。
- HAP 与设备版本核对：`versionCode 1000033`。

### 10.5 v33 改动文件

| 文件 | 改动 |
|---|---|
| `concat-media/src/encode/oh.rs` | 批量 drain 调度、单次取尽可用输出、EOS 输入槽重试、查询/批次计数与调度测试 |
| `concat-media/src/encode.rs` | 暴露 drain 间隔设置与统计；补齐旧测试漏掉的 `oh_input` 字段 |
| `concat-harmony/src/lib.rs` | `render_video_slice` / `RenderRateTask` 增 `external_drain_every`；直出与自动入口传入；diag 记录调度；独立探针支持 drain A/B |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `renderClipAuto`、`renderClipExternalNv12`、`nv12PushBench` 增 `drainEvery` |
| `projects/entry/src/main/ets/pages/Index.ets` | 54/55 改为 drain A/B 与交换顺序；新增 56/57 真实 4K A/B；标题 v33 |
| `projects/AppScope/app.json5` | `versionCode 1000032` → `1000033` |
| `port/testdata/r26/` | 两轮真实管线、两轮读回、独立探针、截图、FFmpeg 与 SHA256 证据 |

---

## 十一、v34 后续验证：NV12 Y/UV 双纹理 1.25 倍 pass

> 日期：2026-11-25 · 设备：45P0225805000443 · 构建：`versionCode 1000034`
> 完整账本与证据：`port/testdata/r27/results.txt`、`port/testdata/r27/sha256.txt`

### 11.1 实现

- `concat-harmony/src/vulkan_surface.rs`：新增 `import_nv12`，一次导入 native buffer 的完整内存，创建 Y(R8) 与 UV(Rg8) 两块 external-memory image；Y 绑定偏移 0，UV 绑定 `stride * height`。
- `concat-harmony/src/lib.rs`：`CachedExternal` 增 UV texture；两个 wgpu Texture 用 `Arc<SharedNv12Import>` 共享生命周期，最后一个纹理释放时才销毁 image、释放内存并 drop native buffer。
- `concat-render/src/gpu.rs`：`fs_nv12` 拆为 `fs_nv12_y` 与 `fs_nv12_uv`，总像素量从 `stride * height * 3 / 2` 降到 `stride * height * 5 / 4`。
- `path` 新增 `-planes125`，设备 diag 记录 Y/UV image、UV 偏移与 requirements。

### 11.2 驱动特例

首次真机运行在 `uv_requirements.alignment == 0` 处取模 panic。该设备对 external image 返回 `size=0, alignment=0`；代码按 `alignment.max(1)` 处理，并使用 `vkGetNativeBufferPropertiesOHOS` 的 12443648 字节分配。修复后 UV 偏移 8294400 绑定成功，4K 三趟与 1080p 一趟全部完成，成功趟次 PANIC 0。失败证据保留在 `r27/rate-4k-auto-drain4-fail.*`。

### 11.3 4K 性能（120 帧）

结构耗时 = 合 + 编 + push call + push drain。

| 版本/轮次 | 合 | 编 | push call | push drain | push 合计 | 结构耗时 |
|---|---:|---:|---:|---:|---:|---:|
| v33 drain4 / 1 | 872 | 458 | 90.72 | 132.18 | 222.90 | 1552.90 |
| v33 drain4 / 2 | 912 | 425 | 86.14 | 123.68 | 209.82 | 1546.82 |
| v34 planes125 / 1 | 898 | 419 | 95.94 | 126.38 | 222.32 | 1539.32 |
| v34 planes125 / 2 | 872 | 438 | 84.69 | 120.72 | 205.41 | 1515.41 |
| v34 planes125 / 3 | 886 | 441 | 86.81 | 124.92 | 211.73 | 1538.73 |

单位 ms。v33 均值 1549.86ms，v34 均值 1531.15ms，**快 18.71ms（约 1.2%）**，低于 docs/30 估计的约 60ms。像素量确实下降了，但第二个 render pass 的固定开销吃掉了大部分理论收益；当前保留双纹理实现，若继续优化应评估单次 compute dispatch 写两块 storage texture。

### 11.4 码流与回归

- 4K：v33 两趟与 v34 三趟 SHA256 全部为 `f27c7d0f5bcfb7e8d998750d1482d6b0f8ed40206e9199195884ceb04f98da80`。
- 1080p：v34 `e5b4d617c1b930f528e08980d21a34c4198cf3806d3cee2d9c3f4d4eee85df21`，与 v33 相同。
- FFmpeg 全解码：4K 120 帧 / 4.00s；1080p 120 帧 / 4.00s；退出码 0。
- HAP 与设备版本核对：`versionCode 1000034`。

### 11.5 v34 改动文件

| 文件 | 改动 |
|---|---|
| `concat-harmony/src/vulkan_surface.rs` | `ImportedNv12` 与 `import_nv12`：共享导入分配、Y/UV 双 image、精确 plane offset 与对齐检查 |
| `concat-harmony/src/lib.rs` | `SharedNv12Import` 共享 Drop；`CachedExternal` 增 UV texture；NV12 导入/渲染切换到双纹理；path 增 `-planes125` |
| `concat-render/src/gpu.rs` | `fs_nv12_y` / `fs_nv12_uv`、双 render pass、Rg8 pipeline 格式 |
| `projects/entry/src/main/ets/pages/Index.ets` | 标题 v34 |
| `projects/AppScope/app.json5` | `versionCode 1000033` → `1000034` |
| `port/testdata/r27/` | 4K 三趟、1080p 一趟、首次失败证据、FFmpeg 与 SHA256 |

---

## 十二、v35/v36 后续验证：中间档与 6MiB 分界

> 日期：2026-11-25 · 设备：45P0225805000443 · 构建：v35 测试入口（1000035）、v36 stride 修复（1000036）
> 完整账本与证据：`port/testdata/r28/results.txt`、`port/testdata/r28/sha256-v36.txt`

### 12.1 分界生效

| 档位 | 尺寸 | NV12/帧 | MiB | 自动选路 |
|---|---|---:|---:|---|
| 1440p | 2560×1440 | 5,529,600 | 5.273 | `gpu-nv12-direct-auto` |
| 2.7K | 2704×1520 | 6,165,120 | 5.880 | `gpu-nv12-direct-auto` |
| 2880 | 2880×1620 | 6,998,400 | 6.674 | `gpu-nv12-external-pipelined-auto` |

三档与 6MiB 分界完全一致，diag 都打印了实际字节数；120 帧全部完成，PANIC 0。

### 12.2 结构耗时（120 帧，合+编+push）

| 档位 | 自动 | 读回直写 | 外部 NV12 直出 |
|---|---:|---:|---:|
| 1440p | 1689 | 1436 | 1372.12 |
| 2.7K | 1523 | 1471 | 1356.39（v36） |
| 2880 | 1406.47 | 1522 | 1422.39 |

单位 ms。**2.7K 是分界上的真实漏点**：直出比读回少约 167ms（11%），比自动选中的读回少 167ms；6MiB 把它留在读回侧。1440p 直出也只慢/快在 64ms（4.5%）以内，接近趟次方差。建议下一轮把阈值从 6MiB 降到 **5.5MiB**：1440p 继续读回，2.7K 改为直出；2880 与 4K 的直出优势不变。

### 12.3 码流差异与 stride 修复

- 1440p 三份 SHA256 全部 `0cf7209e…`；2880 三份全部 `b79c3bd2…`，直出与读回逐字节相同。
- 2.7K 自动/读回为 `c7abb3ca…`，直出为 `26d07d11…`，两者不同。diag 显示该尺寸的编码槽 `stride=2752`（画面宽 2704，容量 6,275,072）。
- v36 把 `push_external_nv12` 的字节数从 `width*height*3/2` 改为 `stride*height*3/2`（6,274,560），覆盖整块带行填充的画面；但 2.7K 直出哈希未变化。说明截断不是唯一差异：`fs_nv12_uv` 对右侧 padding 列做 clamp 复制，与读回路径的填充语义仍不同。
- 2.7K 自动档当前选读回，生产路径不受该差异影响；该缺陷只在显式外部 NV12 直出的非整跨距宽度上出现。下一轮若要降阈值，应先把 UV padding 写成确定的 0（与 Y 平面一致）并复测哈希。

> **更正（v37 / docs/31）**：这一段的归因反了。2.7K 的斜切来自**读回直写**——它把 2704 的行紧凑写进 2752 跨距的槽，每行右移 48 字节；v36 的读回码流 `c7abb3ca…` 本身就是坏画面，直出的 `26d07d11…` 才是正确参考（读回对直出的 PSNR 仅 6.73dB）。v37 让读回按编码器 stride 写行后，两者逐字节相同，分界已降到 5.5MiB；见 `docs/31`。

### 12.4 改动与证据

| 文件 | 改动 |
|---|---|
| `projects/entry/src/main/ets/pages/Index.ets` | 58–60 三档自动出口；61–66 同尺寸读回/直出对照；标题 v36 |
| `projects/AppScope/app.json5` | `1000035` → `1000036` |
| `port/engine/crates/concat-harmony/src/lib.rs` | 外部 NV12 的 push 字节数改为 `stride*height*3/2` |
| `port/engine/crates/concat-media/src/encode/oh.rs` | `push_external_nv12` 注释同步 stride 语义 |
| `port/tools/drive.ps1` | 布局 JSON 固定 UTF-8 读取 |

证据在 `port/testdata/r28/`：九趟摘要/diag/mp4、v36 2.7K 复测、`results.txt`、`sha256-v36.txt`、`r28-hap.txt`、`r28-engine-build.txt`、`device-version.txt`、`r28.jpeg`。


