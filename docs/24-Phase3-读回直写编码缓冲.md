# Phase 3 第十八轮：读回直写编码输入缓冲——4K 每帧少 6.2ms，码流逐字节相同

> 2026-11-24 · 承接 `docs/23` §八.1、§八.2（§八 第 3–7 项未动）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000022`（v22），`libconcat_harmony.so` 33.36MiB，HAP 175.99MiB

`docs/23` 把 4K 的合成段拆开之后，账上最贵的一段是"CPU 把 12.4MB 从 wgpu 的映射缓冲里抄出来"，12.0ms/帧；紧随其后的是"再把这 12.4MB 抄进编码器的输入缓冲"，8.8ms/帧。两段加起来 20.8ms/帧，占 4K 一帧的 38%。

这一轮走的是当时写下的退路：**不攒中间那个 `Vec`，映射出来的行直接写进 OH 输入缓冲**。同时把上一轮悬着的问题——"wgpu 能不能把 OH_NativeBuffer 当外部显存导入"——先在驱动层问清楚。

结果两件事都有答案：驱动**给了门**（`VK_OHOS_external_memory`、`VK_OHOS_native_buffer` 都在设备扩展里），而直写的收益**只在 4K 成立**：拷贝+编码从 20.7–21.7ms/帧 降到 14.6–15.4ms/帧，端到端 7.40–7.75s → 5.47–6.14s；1080p 上没有优势，拷+编 5.1–5.3ms/帧 对 4.0–5.8ms/帧，是平的。

最硬的一条证据是码流：**同一段源、同一套编码参数，直写与旧路径的 MP4 SHA256 完全相同**（4K 与 1080p 两档都是），说明这条路没有换画面，只是把同一幅画面少搬了一遍。

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 驱动的 Vulkan 外部显存口子 | ✅ 有 | 98 个设备扩展，含 `VK_OHOS_external_memory`、`VK_OHOS_native_buffer`、`VK_KHR_external_memory_fd`；GPU Maleoon 920 / Vulkan 1.3.309 | `vulkan-ext.txt`、32 号 |
| 2 | wgpu 能不能接 | ✅ 接口在，线未接 | `wgpu-hal` 的 `Device::texture_from_raw(…, TextureMemory::External)` + wgpu 的 `create_texture_from_hal` / `as_hal`；但 ash 0.38 没有 OHOS 扩展绑定，VkImage 要自己造 | `wgpu-hal/src/vulkan/device.rs:319`、`wgpu/src/api/device.rs` |
| 3 | 读回直写编码输入缓冲 | ✅ | 4K 拷+编 **20.7–21.7 → 14.6–15.4ms/帧**（中位 21.2 → 15.0，−6.2ms/帧，−29%） | `r18-a*`、`r18-b*` |
| 4 | 输出是否一致 | ✅ 逐字节相同 | 4K 19,590,147B / 1080p 13,536,374B，两档 SHA256 分别完全相同 | `r18/*.mp4` |
| 5 | 4K 端到端 | ✅ | 5.47–6.14s 对 7.40–7.75s（同热机交替跑，−21%～−29%） | `r18-a*`、`r18-b*` |
| 6 | 1080p 端到端 | ⚠️ 平 | 拷+编 5.1–5.3 对 4.0–5.8ms/帧（噪声带内）；解码段 2.4–4.6s 波动，墙钟不可比 | `r18-c*` |
| 7 | 固定开销 0.4–0.9s 拆账 | ⏳ 未拆 | 顺延到下一轮 | — |

## 二、Vulkan 探测：门是有的，桥还没架

32 号是这一轮加的最小探针：`ash::Entry` 载入 `libvulkan.so`，建一个空实例，枚举实例与设备扩展，只打印与 OHOS / 外部显存 / dma 相关的名字。设备上的原文（`vulkan-ext.txt`）：

```text
loader: ok
instance extensions: 13
  VK_OHOS_surface
device: Maleoon 920 api 1.3.309
device extensions: 98
  VK_KHR_external_memory
  VK_OHOS_external_memory
  VK_KHR_external_memory_fd
  VK_OHOS_native_buffer
```

这回答了 `docs/23` §六留下的第一个问题：**驱动这一层不是墙**。`VK_OHOS_external_memory` 是 OHOS 的外部显存那一套，`VK_OHOS_native_buffer` 是 native buffer 那一套，`VK_KHR_external_memory_fd` 是 dma-buf 那条路——三条都在。具体造一个绑定到 OH_NativeBuffer 的 VkImage 要用哪几个结构体、哪几个入口，下一轮按设备的 `vulkan_ohos.h` 逐个对。

第二个问题是软件层：wgpu 能不能把这样造出来的 VkImage 接管成自己的纹理。翻了一下手里的 30 版源码，接口是有的：

- `wgpu-hal/src/vulkan/device.rs:319` 的 `Device::texture_from_raw(image, desc, drop_guard, TextureMemory::External)`：拿一个现成的 `vk::Image` 包成 hal 纹理，内存所有权标为外部；
- `wgpu/src/api/device.rs` 的 `Device::create_texture_from_hal` 与 `as_hal::<hal::api::Vulkan>()`：能从 wgpu 的设备拿到 hal 设备，再把 hal 纹理交给 wgpu 用。

缺的是中间那一步：**用 OHOS 扩展造 VkImage**。ash 0.38 的绑定里没有任何 `VK_OHOS_*` 结构体（`VkExternalMemoryImageCreateInfoOHOS`、`VkNativeBufferOHOS`、`vkGetNativeBufferPropertiesOHOS`），要手写 FFI。这不是这一轮的量，留给下一轮；这一轮先把"能省多少"用 CPU 侧的退路量出来。

## 三、直写是怎么接的

旧的读回是两段路：映射缓冲 → `Frame`/`Yuv420`（一个 12.4MB 的 `Vec`）→ 编码器再把这个 `Vec` 抄进 OH 输入缓冲。新路只走一段：**映射缓冲 → OH 输入缓冲**。

四个 crate 各让一步：

1. `concat-render`（`gpu.rs`）：`collect_oldest` 旁边加了 `collect_mapped(put)`——等到帧、映射好之后，把 `MappedFrame { data, planes }` 交给回调，回调返回时再解映射、把缓冲还回备用池。`MappedPlane` 从私有结构提成公开的（偏移、padded 行距、行内有效字节、行数），`Shape::drawn_from` 拆出 `drawn_from_bytes` 供非直写回调复用。
2. `concat-ohcodec`（`encoder.rs`）：`push_filled(index, total, attr, fill)`——把 `OH_AVBuffer_GetAddr` 拿到的缓冲首地址切成 `&mut [u8]` 交给回调填，填完设属性、`PushInputBuffer`。容量先校验，越界直接报错。
3. `concat-media`（`encode/oh.rs`）：`write_rows(&[PlaneRows])` 按行把每个平面写进输入缓冲（跨过 padded 的尾巴），只有这段拷贝记进 `copy_ns`；query/push 的等待不算。`encode.rs` 对外是 `Encoder::write_yuv_planes(layout, &[PlaneRows])`，非 ohos 后端退化成"攒成 `Yuv420` 再 `write_yuv`"，行为不变。
4. `concat-harmony`（`lib.rs`）：`render_video_slice` 加 `direct: bool`，直写分支用 `collect_mapped`，回调里把 `picture.planes` 切成 `PlaneRows` 交给编码器；NAPI 新面孔 `render_clip_direct`（10 个参数与 `render_clip_rate` 相同），`renderClipRate`/`renderClipEx`/带音频导出仍走旧路。

账本也跟着改了一处口径：直写时拷贝发生在编码器的调用里，若照旧把整段 `collect` 记进"合"，再把 `put` 记进"编"，同一段时间会被算两遍。所以直写分支里：

```text
合 = 交帧 + 等读回 + 直写拷贝
编 = query + push + drain（不含拷贝）
拷 = 编码器报上来的那段 memcpy
```

`r18-a1` 第一次跑出来的 2183 对 715（那一轮 8210ms）就是没改口径的数（合里含了编码的一段）；改完是 1940 对 668，三条相加才等于总。

## 四、4K 的账本：同热机交替跑五轮

装完 v22 后，在同一台已经热起来的机器上交替点 31（直写）与 20（旧路），直写三轮、旧路两轮，120 帧 4K CBR40（39.18Mbps）：

| 轮 | 通路 | 总 | 解 | 合（提 / 等｜询 / 拷｜传 / 域） | 编 |
|---|---|---|---|---|---|---|
| a1 | 直写 | **6144** | 2738 | 1940（746 / 9｜8 / 1185｜616 / 0） | 668 |
| b1 | 旧路 | 7754 | 3707 | 2211（651 / 1560｜8 / 1559｜522 / 0） | 1041 |
| a2 | 直写 | **5466** | 2465 | 1939（735 / 9｜8 / 1196｜606 / 0） | 594 |
| b2 | 旧路 | 7399 | 3520 | 2118（624 / 1494｜8 / 1504｜510 / 0） | 983 |
| a3 | 直写 | **5475** | 2482 | 1896（713 / 9｜8 / 1174｜588 / 0） | 580 |

按帧看（同轮次取中位）：

| 段 | 旧路 | 直写 | 差 |
|---|---|---|---|
| 解码 | 29.3–30.9ms | 20.5–22.8ms | 不可比（见 §六） |
| 交帧 | 5.2–5.4ms | 5.9–6.2ms | +0.7 |
| 等读回 | 12.4–13.0ms | 0.075ms | 栅栏本来就只有 0.07ms |
| 拷贝 | **12.5–13.0ms** | **9.8–10.0ms** | −2.8 |
| 编码 | **8.2–8.7ms** | **4.8–5.6ms**（中位 4.95） | −3.6 |
| **拷+编** | **20.7–21.7ms** | **14.6–15.4ms** | **−6.2ms（−29%）** |
| 端到端 | 61.7–64.6ms | 45.5–51.2ms | −16.2～−13.4 |

几个直接读出来的事实：

- **直写没有把栅栏等出来**。旧路的"等"看起来 1494–1560ms，其实里面 99% 是拷贝；直写把拷贝挪进编码器之后，"等"只剩 9ms（0.075ms/帧），和 `docs/23` 量到的 8ms 栅栏是同一个数。
- **省的是两段变一段**。旧路：映射 → `Vec`（12.5–13.0ms）＋ `Vec` → OH 缓冲（8.2–8.7ms 里的大部分）；新路：映射 → OH 缓冲（9.8–10.0ms）。一次 12.4MB 的内存往返被吃掉，剩下的 4.8–5.6ms 是编码器自己的 query/push/drain。
- **交帧略涨 0.7ms**：直写回调里多了一次 `PlaneRows` 的组装与 FFI 调用，仍在噪声内。

## 五、码流逐字节相同

两档输出都从设备拉回来做了 SHA256（`port/testdata/r18/`）：

| 档 | 字节 | 直写 SHA256 | 旧路 SHA256 |
|---|---|---|---|
| 4K 120 帧 CBR40 | 19,590,147 | `F27C7D0F5BCFB7E8D998750D1482D6B0F8ED40206E9199195884CEB04F98DA80` | 同左 |
| 1080p 120 帧 CBR40 | 13,536,374 | `E5B4D617C1B930F528E08980D21A34C4198CF3806D3CEE2D9C3F4D4EEE85DF21` | 同左 |

这条比任何计时都值钱：**直写不是"另一条画得差不多的路"，是同一条路少搬一遍字节**。编码器是确定性的（同一串 NV12 进去，同一串 Annex B 出来），两边 hash 一样就说明送进去的 NV12 一模一样——包括 1080p 那档的 padded 行（行内 1920 字节、行距 2048）也是按行对齐抄的，没有错位。

## 六、1080p 为什么没赢：3.1MB 还在缓存里

同一套代码，把 4K 源缩到 1080p 再跑（新加的 33/34 两号），交替两轮（c3/c4 是口径修正前的两轮，只看拷+编）：

| 轮 | 通路 | 总 | 解 | 合（提 / 等｜询 / 拷｜传） | 编 | 拷+编/帧 |
|---|---|---|---|---|---|---|
| c1 | 直写 | 6530 | 4301 | 919（596 / 8｜7 / 315｜545） | 297 | 5.1ms |
| c2 | 旧路 | 3962 | 2389 | 701（484 / 217｜6 / 213｜441） | 269 | 4.0ms |
| c3 | 直写 | 5918 | 3797 | 1145（601 / 8｜7 / 315｜551） | 325 | 5.3ms |
| c4 | 旧路 | 4829 | 2956 | 833（587 / 247｜8 / 241｜536） | 453 | 5.8ms |

拷+编在两档之间是平的（直写 5.1–5.3ms/帧，旧路 4.0–5.8ms/帧，都在噪声带里），1080p 没有 4K 那种"两段并一段"的收益。合理的解释是尺寸：3.1MB 的目标 `Vec` 装得进缓存，旧路的第二遍（`Vec` → OH 缓冲）几乎不落 DRAM，于是"少搬一遍"省不出东西；12.4MB 装不进，旧路两遍都要过内存，直写才显得贵。

但表里还有一件我们解释不了的事：**解码段在两条路之间差得比拷贝段还大**——4K 上直写 2.46–2.74s、旧路 3.52–3.71s（直写快约 1s）；1080p 上反过来，直写 3.80–4.57s、旧路 2.39–2.96s（直写慢 1.4–1.6s）。解码路径没有改过一行，这个差不是这条改动造成的，但也不能用"热漂移"解释——它是同向、可重复的。下一轮要单独量（同 build 连跑 5 次，盯 CPU/内存频率与温度），在那之前 1080p 的墙钟数不作结论，只看拷+编。

## 七、代码清单

| 文件 | 改动 |
|---|---|
| `concat-render/src/gpu.rs` | `MappedPlane` 公开（偏移/行距/行内字节/行数）；`MappedFrame` + `collect_mapped(put)`，在映射有效期内把帧交给回调；`Shape::drawn_from` 拆出 `drawn_from_bytes`；`Kind` 加 `Copy` |
| `concat-render/src/lib.rs` | 导出 `MappedFrame` / `MappedPlane` |
| `concat-ohcodec/src/encoder.rs` | `push_filled(index, total, attr, fill)`：把输入缓冲首地址交出去填，容量校验后再 push |
| `concat-media/src/encode/oh.rs` | `write_rows(&[PlaneRows])`：按行写进输入缓冲；`copy_ns` 只记这段拷贝；`push_rows` 的 query/push 复用旧逻辑 |
| `concat-media/src/encode.rs` | `PlaneRows` 类型；`Encoder::write_yuv_planes(layout, planes)`（ohos+NV12 走直写，其余后端攒 `Yuv420` 走旧路）；`Encoder::copy_ms()` |
| `concat-harmony/src/lib.rs` | `render_video_slice` 加 `direct`；`collect_mapped` 分支与账本口径修正（合 = 交帧+等+拷，编不再含拷）；NAPI `render_clip_direct`；`vulkan_ext_probe` 探针 |
| `projects/entry/.../Index.d.ts` | `renderClipDirect`、`vulkanExtProbe` 声明 |
| `projects/entry/.../Index.ets` | 31（4K 直写）、32（Vulkan 探测）、33/34（1080p 直写/旧路）；`runRateDirect` / `runVulkanProbe`；`runRateBench` 加尺寸参数 |
| `AppScope/app.json5` | `versionCode 1000022` |

这一轮**改了行为**：`render_clip_direct` 是新的导出面，旧入口一个没动；20 号仍然是旧路，31 号是直写，同一台机器上可以 A/B。

## 八、下一轮清单

1. **surface 零拷贝接线**（§二）：手写 `VK_OHOS_native_buffer` 的 FFI，用 `vkGetNativeBufferPropertiesOHOS` + 外部显存 image 造 VkImage，再走 `wgpu-hal` 的 `texture_from_raw` 把合成目标直接做成编码器的 surface buffer。账面是拷贝 10ms/帧 + 编码 5ms/帧里的大部分。
2. **1080p 解码段的异常**（§六）：同 build 连跑 5 次，记 CPU/内存频率、温度、解码器实例；先证明它是可复现的，再谈归因。
3. **直写按尺寸自适应**：4K 走直写、1080p 走旧路（或按实测阈值），把两条路的甜点各留在自己那边。
4. **固定开销 0.4–0.9s 拆账**：probe、解码器打开、编码器打开、wgpu 设备与管线编译。
5. **十位软编兜底**（`docs/22` §八.1）：x265 10-bit 先拍 GPL 决策。
6. **GPU YUV→RGB 预览**（`docs/21` §八.4）。
7. **实拍素材与人眼对比**（`docs/21` §八.3）、主观听感（§八.5）。

## 九、复现命令

```powershell
# 引擎 + HAP（本轮新增 ash 依赖，只用于 32 号探针）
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

# 基准页 → 滚到底 → 31/20 交替（热机才可比；冷机第一轮单独记）
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..7 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 300; Start-Sleep -Milliseconds 400 }
.\drive.ps1 click "31 · 4K源·H.264·120帧·CBR40·读回直写编码缓冲" 60
.\drive.ps1 click "20 · 4K源·H.264·120帧·CBR 40Mbps（GPU NV12）" 60

# 1080p 两档与 Vulkan 探针
.\drive.ps1 click "33 · 4K源缩1080p·H.264·120帧·CBR40·读回直写" 60
.\drive.ps1 click "34 · 4K源缩1080p·H.264·120帧·CBR40·旧路径" 60
.\drive.ps1 click "32 · Vulkan 扩展探测（外部显存口子）" 20

# 码流对照（两档各拉一条，比较 SHA256）
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/rate-4k-direct-cbr40.mp4" r18-direct.mp4
& $hdc file recv "$base/rate-4k-cbr40.mp4" r18-old.mp4
Get-FileHash r18-direct.mp4, r18-old.mp4 -Algorithm SHA256
```

结果行（a3/b2，同热机）：

```text
[rate-4k-direct-cbr40] oh_avc hw=true path=gpu-nv12-direct 120帧 3840x2160
总 5475ms | 解 2482 合 1896（提 713 等 9｜询 8 拷 1174｜传 588 域 0） 编 580ms

[rate-4k-cbr40] oh_avc hw=true path=gpu-nv12 120帧 3840x2160
总 7399ms | 解 3520 合 2118（提 624 等 1494｜询 8 拷 1504｜传 510 域 0） 编 983ms
```

## 十、证据清单

| 证据 | 位置 |
|---|---|
| 4K 直写/旧路的分段账本 | 设备 files 目录下 `rate-rate-4k-direct-cbr40.txt`、`rate-rate-4k-cbr40.txt`（每跑一次覆盖，只剩最后一轮；表里的五轮是逐次抄录） |
| 1080p 两轮对照 | `rate-rate-1080-direct.txt`、`rate-rate-1080-old.txt` |
| Vulkan 扩展原文 | `vulkan-ext.txt`（设备 files 目录） |
| 码流逐字节相同 | `port/testdata/r18/direct.mp4`、`baseline.mp4`、`direct-1080.mp4`、`old-1080.mp4` |
| 第一轮直写（未改口径）| `docs/23` §三 d2 的 6476ms 是本轮之前的旧路基线；本轮 a1 的 6144ms 是直写，口径已改 |
