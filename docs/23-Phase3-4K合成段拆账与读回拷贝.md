# Phase 3 第十七轮：4K 合成段的账——15.8ms 不是等 GPU，是从映射内存抄 12.4MB

> 2026-11-24 · 承接 `docs/22` §八.3（§八 第 1、2、4–6 项未动）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000021`（v22），`libconcat_harmony.so` 33.33MiB，HAP 175.95MiB

`docs/21` 把 4K 端到端从 13675ms 打到 8541ms 之后，合成段还剩 **19.6ms/帧**，当时的说法是"里面还有一次 12.4MB 的读回"。这一轮不猜了，把合成段拆成七段计时：prepare、上传、错误域、交帧、等栅栏、读回拷贝、编码，再在真机上跑 4K CBR40。

结果和预期相反：**GPU 的栅栏等待 120 帧合计只有 8ms（0.07ms/帧）**；15.8ms/帧的"等读回"里 99% 是 CPU 在读 wgpu 映射出来的 12.4MB，速度约 **1GB/s**。合成器早就在后台画完了，账全记在 CPU 的拷贝上。把在飞窗口从 2 提到 3 也没有用——**根本没有 GPU 可等**。

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 合成段拆成七段计时 | ✅ | 合 2.15s = 提 0.70 + 等 1.43；等里栅栏 8ms、拷贝 1.43s | `r17-d1..d4.txt` |
| 2 | 上传本身 | ✅ | 0.53–0.59s（4.4–4.9ms/帧），占交帧的 78–85% | 同上 |
| 3 | 错误域解析是不是同步点 | ✅ 不是 | `scope` 恒 0ms（120 帧） | 同上 |
| 4 | 在飞窗口 2 → 3 | ❌ 无效 | 等读回 15.73 → 15.88ms/帧，总耗时不变 | `r17-b1..b3.txt` |
| 5 | 12.4MB 读回的真实成本 | ✅ | 11.9–13.1ms/帧，约 1.0GB/s；栅栏 0.07ms/帧 | `r17-d1..d4.txt` |
| 6 | 33MB RGBA 读回（旁证） | ✅ | 合 43.4ms/帧，是 NV12 那档的 2.0 倍 | 26 号 · `r17-old.txt` |
| 7 | 固定开销 | ⏳ 未拆 | 0.57–0.78s（冷机）/ 1.1–1.3s（热机） | 各档 `总 − 解 − 合 − 编` |

## 二、七段怎么拆

`WgpuCompositor` 里累加三个纳秒计数器（`prepare_ns` / `upload_ns` / `scope_ns`），`collect_oldest` 里再累加两个（`poll_ns` / `copy_ns`），`render_video_slice` 在外面记 `submit` 与 `collect` 的墙钟。七个数的关系：

```text
总 = 解码 + 交帧 + 等读回 + 编码 + 其余
交帧 = prepare（含上传）+ 录命令 + 提交
等读回 = 等栅栏（poll + map 回答）+ 读回拷贝（映射缓冲 → Frame/YUV）
```

| 字段 | 量的什么 | 4K CBR40 的落点（d2） |
|---|---|---|
| `decodeMs` | 硬解 + NV12→RGBA（swscale）逐帧取回 | 2697ms（22.5ms/帧） |
| `compositeSubmitMs` | `submit` 墙钟：备帧、上传、录命令、提交 | 704ms（5.9ms/帧） |
| `uploadMs` | 交帧里的 `write_texture` + upload pass 提交 | 578ms（4.8ms/帧） |
| `scopeMs` | 每帧 push/pop 错误域的解析 | **0ms** |
| `compositeWaitMs` | `collect` 墙钟：等读回 | 1444ms（12.0ms/帧） |
| `compositePollMs` | 等读回里的设备栅栏与 map 回答 | **8ms**（0.07ms/帧） |
| `compositeCopyMs` | 等读回里的映射缓冲拷贝 | 1445ms（12.0ms/帧） |
| `encodeMs` | 写编码器输入缓冲 + 收包 + flush | 1059ms（8.8ms/帧） |

`poll` 与 `copy` 有时会差几毫秒（`copy` 略大于 `wait` 的一段），是 `collect` 墙钟里还有 pop/记账的零头；量级不受影响。

## 三、装完机后连跑的四轮账本

装完 v22 后连跑四轮 4K CBR40（H.264，120 帧，39.18Mbps）：前两轮在冷机附近，后两轮开始升温。

| 轮 | 总 | 解 | 合（提 / 等） | 等里（询 / 拷） | 传 | 编 | 其余 |
|---|---|---|---|---|---|---|---|
| d1 | 6713 | 2765 | 2155（726 / 1429） | 8 / 1429 | 590 | 1061 | 732 |
| d2 | **6476** | 2697 | **2148（704 / 1444）** | **8 / 1445** | 578 | 1059 | 572 |
| d3 | 7782 | 3614 | 2217（650 / 1567） | 8 / 1567 | 525 | 1174 | 777 |
| d4 | 7542 | 3449 | 2236（674 / 1562） | 8 / 1567 | 552 | 1129 | 728 |

按帧看（d2，54.0ms/帧）：

- 解码 22.5ms
- 交帧 5.9ms，其中上传 4.8ms，剩下的录命令与提交约 1.1ms
- 等读回 12.0ms，其中栅栏 **0.07ms**，拷贝 **12.0ms**
- 编码 8.8ms
- 其余 4.8ms

**12.4MB / 12.0ms ≈ 1.03GB/s。** 这不是 GPU 慢，是 CPU 从 wgpu 映射出来的显存里抄一行、再拷进新分配的 `Vec` 的速度。

## 四、在飞窗口 2 → 3：没有 GPU 可等，加深队列什么也没发生

原来的假设是"两帧在飞时，收的是上一帧，GPU 只有上一轮解码那一段能跑；三帧时收上上帧，读回等待会被吃掉"。把 `while in_flight.len() >= 2` 改成 `>= 3`（`READBACKS` 的上限就是 3），同一台机器连跑三轮：

| 轮 | 窗口 | 总 | 解 | 合 | 提 | 等 | 传 | 编 |
|---|---|---|---|---|---|---|---|---|
| a3 | 2 | 9452 | 4584 | 2534 | 647 | 1888 | 530 | 1248 |
| b1 | 3 | 9909 | 4727 | 2581 | 675 | 1905 | 568 | 1295 |
| b2 | 3 | 9803 | 4794 | 2598 | 682 | 1917 | 536 | 1300 |
| b3 | 3 | 9782 | 4798 | 2590 | 681 | 1909 | 533 | 1292 |

b1 比 a3 热（解码 39.4 对 38.2ms/帧），等读回按帧算是 **15.88 对 15.73ms**——差异在噪声里。总耗时没有变好，反而多背一帧延迟与 12MB 常驻。

后来把 `wait` 拆开才明白：**栅栏等待 120 帧合计 8ms**。GPU 早就画完并把 `copy_texture_to_buffer` 落了地，`collect` 等的是 CPU 抄完 12.4MB。窗口再深，抄字节的还是同一颗 CPU，队列深度不是旋钮。这一档已回退到 2（`docs/23` 的代码里留了注释）。

## 五、33MB 的旁证：拷贝按字节收费

同一天用窗口回退 2 的那个 build（与 `r17-c1/c2` 同一套）跑了旧路径（26 号：RGBA 读回 + CPU swscale，33MB/帧）与 RGBA 直喂（27 号）。20 号的数取装完机后的 d 组，通路相同、热状态略有差别：

| 档 | 通路 | 总 | 解/帧 | 合/帧 | 编/帧 |
|---|---|---|---|---|---|
| 20 | GPU NV12 读回（12.4MB） | 7542–9859 | 28.7–39.2 | 17.9–21.6 | 8.8–10.7 |
| 26 | RGBA 读回（33MB）+ swscale | 16667 | 28.8 | **43.4** | **61.6** |
| 27 | RGBA 读回（33MB）+ 直喂 | 14721 | 42.7 | **48.8** | 22.0 |

26 的合成段是 20 的 2.0 倍，差的就是 33MB 对 12.4MB 的读回拷贝（以及 33MB 的 RGBA 目标）；编码段的 61.6ms/帧里则是 swscale 的白付。两张表放在一起，结论一致：**这一段的时间跟着"CPU 要搬多少字节"走，不跟"GPU 画多久"走**。

也顺带修正两处旧口径：

1. `docs/21` §一 的"合成 2354ms（19.6ms/帧）"应读作**合成段的墙钟**，不是 GPU 时间；GPU 的栅栏在这一轮只等了 8ms。
2. `docs/20` §九.3 的"33MB/帧上传是主项（56–65ms）"是旧 RGBA 路径的数；GPU 出 NV12 之后上传只要 4.8ms/帧，真正的固定成本移到了读回。

## 六、下一刀在哪：surface 零拷贝，账面上能省 20ms/帧

如果 8 位 surface 能把 GPU 画完的 RGBA 直接交给编码器（`docs/22` 已证明 8 位 surface 能出流），这一刀砍掉的是两段 CPU 拷贝：

- 读回拷贝 12.0ms/帧（映射缓冲 → `Vec`）
- 编码器推入 8.8ms/帧（`Vec` → OH 输入缓冲）里的大部分

按 d2 的 54.0ms/帧算，两段合计 20.8ms，占 **38%**；只砍掉读回也有 22%。这比"再压 GPU pass"值钱得多——GPU 本来就不是瓶颈。

要先回答的仍然是上一轮留下的同一个问题：**wgpu 能不能把 OH_NativeBuffer 当外部显存导入**（Vulkan 侧的 `VK_OHOS_external_memory` / `vkGetNativeBufferPropertiesOHOS`）。能，就把合成目标直接做成编码器的 surface buffer；不能，再退到"GPU 出 NV12 → 直接写 OH 输入缓冲"（省中间 `Vec` 与一次内存往返，预计 2–3ms/帧，不是 12ms）。

## 七、代码清单

| 文件 | 改动 |
|---|---|
| `concat-render/src/gpu.rs` | `WgpuCompositor` 加 `prepare_ns`/`upload_ns`/`scope_ns`/`poll_ns`/`copy_ns` 五个计数器；`upload()`、`submit_plan()`、`collect_oldest()` 三段埋点；`breakdown_ms()` 返回五段毫秒数 |
| `concat-harmony/src/lib.rs` | `RenderStats` 加 `composite_submit_ms`/`composite_wait_ms`/`composite_poll_ms`/`composite_copy_ms`/`upload_ms`/`scope_ms`；`render_video_slice` 把 `composite` 拆成 submit/collect 两段累加；`hlog` 的 render ok 行带七段 |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | 六个字段声明 |
| `projects/entry/src/main/ets/pages/Index.ets` | 20/21 与 25–27 的结果行显示 `提 / 等（询 / 拷）/ 传 / 域`；`runRateEx` 同步 |
| `AppScope/app.json5` | `versionCode 1000021` |

这一轮**没有改行为**：在飞窗口试到 3 又回退到 2，导出速度与 v21 同档（差别只在热漂移）。交付的是账本与一个被证伪的旋钮。

## 八、下一轮清单

1. **surface 零拷贝导出（八位）**：先探 Vulkan 侧能否 import OH native buffer（`VK_OHOS_external_memory`），能则接 wgpu 合成目标，不能则退"GPU NV12 直写 OH 输入缓冲"。账面 12–20ms/帧。
2. **读回拷贝的退路**：`drawn_from` 直接写进编码器输入缓冲，省掉中间 `Vec` 与一次内存往返；不依赖 surface，预计 2–3ms/帧。
3. **固定开销 0.57–1.3s 拆账**：probe、解码器打开、编码器打开、wgpu 设备与管线编译各占多少；热机比冷机多出的 0.6s 是什么。
4. **十位软编兜底**（`docs/22` §八.1）：x265 10-bit 交叉编译要先拍 GPL 决策。
5. **实拍 4K 素材的 720p/900p 对比**（`docs/21` §八.3）：需要真细节素材与人眼。
6. **GPU YUV→RGB 预览**（`docs/21` §八.4）：预览侧仍在 CPU swscale。
7. **主观听感**（`docs/21` §八.5）：机器替不了。

## 九、复现命令

```powershell
# 引擎 + HAP
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

cd ..\..\projects
$env:DEVECO_SDK_HOME='D:\Program Files\DevEco Studio\sdk'; $env:JAVA_HOME='D:\Program Files\DevEco Studio\jbr'
$env:PATH='D:\Program Files\DevEco Studio\jbr\bin;'+$env:PATH
node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" --mode module -p product=default assembleHap --no-daemon

$hdc='D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell aa force-stop com.concutharmony.editor
& $hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 基准页 → 滚到底 → 20 号（冷机跑，热机两组数会抬 20–50%）
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..4 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 400; Start-Sleep -Milliseconds 500 }
.\drive.ps1 click "20 · 4K源·H.264·120帧·CBR 40Mbps（GPU NV12）" 20
.\drive.ps1 shot r17-4k-breakdown
```

结果行现在长这样（d2）：

```text
总 6476ms | 解 2697 合 2148（提 704 等 1444｜询 8 拷 1445｜传 578 域 0） 编 1059ms
```

## 十、证据清单（`port/testdata/`）

| 文件 | 内容 |
|---|---|
| `r17-d1.txt` … `r17-d4.txt` | 装完机连跑四轮 4K CBR40，七段计时全文（d2 为最优 6476ms；前两轮冷、后两轮升温） |
| `r17-a1.txt` … `r17-a3.txt` | 在飞窗口 2（拆段第一版） |
| `r17-b1.txt` … `r17-b3.txt` | 在飞窗口 3 |
| `r17-c1.txt` / `r17-c2.txt` | 窗口回退 2 后的对照 |
| `r17-hevc.txt` | 4K HEVC CBR40（9394ms，合 2414 / 编 1218） |
| `r17-old.txt` | 26 号旧路径（16667ms，合 5210 / 编 7394） |
| `r17-rgba.txt` | 27 号 RGBA 直喂（14721ms，合 5851 / 编 2637） |
| `r17-base-rate-4k-cbr40.txt` / `r17-base2-…` | v21 基线两轮（6439 / 9463ms，热漂移的上下沿） |
| `r17-4k-breakdown.jpeg` | 屏幕结果（20 号，七段一行） |
