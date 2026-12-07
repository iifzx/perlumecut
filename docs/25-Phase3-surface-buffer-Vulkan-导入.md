# 第十九轮：surface buffer 的门被推开（VK_OHOS_native_buffer）

`docs/24` §二说"门在，线没接"：设备有 `VK_OHOS_external_memory` 与
`VK_OHOS_native_buffer`，`wgpu-hal` 有 `texture_from_raw(…, External)`，
但 `ash` 不带 OHOS 的 Vulkan 结构体。这一轮把线接上了一段：**编码器发下来
的 surface buffer，被造成 `VkImage`，GPU 直接清屏写进去，编码器拿去出流，
解出来的颜色和写进去的一模一样**。同时也撞到一堵平台的墙：第八次
`RequestBuffer` 崩在 `libsurface` 的 `ProducerSurface::AddCacheLocked`。

## 一、结论

| # | 问题 | 结果 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 驱动认不认编码器的 surface buffer | ✅ 认 | `vkCreateImage` 走 `VkNativeBufferOHOS` 一次成功，没进 external-memory 兜底 | `r19/vulkan-surface-7f.txt` |
| 2 | GPU 写得进去吗 | ✅ 写进去 | 清屏色 `[0.10,0.45,0.75]` → CPU 读 `[26,115,191,255]`，三点一致 | 同上 |
| 3 | 编码器吃不吃 | ✅ 吃，解出来同色 | 7 帧 HEVC Main 1920×1080 / yuv420p，解码均值 `23,116,191 … 177,113,117` | `r19/vulkan-surface-7f.h265`、`decoded-rgb-7f.bin` |
| 4 | 一帧多少开销 | ⚠️ 1.02–1.98ms（1080p） | 含每帧建拆 render pass / framebuffer / cmd pool / fence；纯清屏远小于此 | 同上 |
| 5 | 能连续跑多长 | ❌ 整幅写：第 8 次 `RequestBuffer` 崩 | 三次实验，分别在第 6 / 8 / 8 次请求；崩在 `libsurface` | `crash-request8-hilog.txt` |
| 6 | 只导入、不清屏呢 | ✅ 不崩，干净报错 | 同一下标返回 `OH_AVCodec error 40601000`，进程活着，EOS 10 包 / 4611B | `vulkan-surface-control-12f.txt` |
| 7 | 镜像内存账 | ⚠️ 需求是 buffer 的 2 倍 | `allocationSize` 8,294,400，`vkGetImageMemoryRequirements` 16,588,800 | 同上 |

## 二、两条导入路线，手写 FFI

设备的 `vulkan_ohos.h` / `vulkan_core.h` 把这几个结构体和枚举值写死了，
`ash` 没有，就在 `concat-harmony/src/vulkan_surface.rs` 里照抄：

```c
VkNativeBufferOHOS            { sType=1000453001, pNext, OHBufferHandle* handle }
VkNativeBufferPropertiesOHOS  { sType=1000452001, pNext, DeviceSize allocationSize, u32 memoryTypeBits }
VkImportNativeBufferInfoOHOS  { sType=1000452003, pNext, OH_NativeBuffer* buffer }
VK_EXTERNAL_MEMORY_HANDLE_TYPE_OH_NATIVE_BUFFER_BIT_OHOS = 0x8000
```

两条路线：

1. **native-buffer**：`VkImageCreateInfo.pNext = &VkNativeBufferOHOS{handle}`。
   镜像就是 buffer 本身，不需要 `vkAllocateMemory`。`OHBufferHandle *` 由
   `OH_NativeWindow_GetBufferHandleFromNative` 给出，所以 `SurfaceFrame`
   新增了 `handle_ptr()`，不能再拿一份结构体副本去糊弄驱动。
2. **external-memory**：`VkExternalMemoryImageCreateInfo{handleTypes=0x8000}`
   + `VkImportNativeBufferInfoOHOS{buffer=OH_NativeBuffer*}` 绑
   `VkDeviceMemory`。这条没走到——第一条就成功了，代码留在兜底位。

`vkGetNativeBufferPropertiesOHOS` 通过 `vkGetDeviceProcAddr` 取，不链接：

| 项 | 实测 |
|---|---|
| 设备 / 扩展 | Maleoon 920 · Vulkan 1.3.309 · 98 个设备扩展，两条 OHOS 扩展都在 |
| buffer | fd=65 · 1920×1080 · stride 7680 · size 8,294,400 · format 12(RGBA8888) · usage 0x4009 |
| properties | allocationSize=8,294,400 · memoryTypeBits=0x2 |
| image | `R8G8B8A8_UNORM` · OPTIMAL · COLOR_ATTACHMENT\|TRANSFER\|SAMPLED · 建一次 0.13ms（4 块合计） |
| 内存需求 | req size=16,588,800（**2×buffer**）· typeBits=0x3 |

2 倍这条要盯着：buffer 只有 8.3MB，驱动报的镜像需求是 16.6MB，像是把
buffer 当成带压缩/元数据的布局在算。像素读回是对的，但下一节的崩溃
很可能和这笔账有关。

## 三、七帧，颜色对得上

每帧一个清屏色，GPU 写完栅栏等到，CPU 抽三点，再 flush 给编码器：

| 帧 | 清屏色 (RGBA f32) | CPU 抽样（三点） | 解码均值 RGB |
|---|---|---|---|
| 0 | 0.10, 0.45, 0.75 | 26,115,191,255 | 23,116,191 |
| 1 | 0.20, 0.45, 0.70 | 51,115,178,255 | 49,114,174 |
| 2 | 0.30, 0.45, 0.65 | 76,115,166,255 | 75,112,164 |
| 3 | 0.40, 0.45, 0.60 | 102,115,153,255 | 104,115,155 |
| 4 | 0.50, 0.45, 0.55 | 128,115,140,255 | 129,114,139 |
| 5 | 0.60, 0.45, 0.50 | 153,115,128,255 | 155,111,128 |
| 6 | 0.70, 0.45, 0.45 | 179,115,115,255 | 177,113,117 |

码流：9 个包 / 4088 字节 / `eos true` / hevc Main / 1920×1080 / yuv420p /
7 帧。解码均值和写入色的偏差在 YUV420 的舍入范围内（最大 3/255），三点
抽样完全相同说明不是画面局部出错。

这一格是整轮的重点：**从 wgpu 的视角，编码器的 buffer 已经是一块可以
直接画的 VkImage 了**，中间没有映射、没有拷贝、没有 CPU 碰像素。

## 四、第八次 RequestBuffer 的墙

三次实验，崩点随形态移动：

| 实验 | 每帧取输出 | VkImage 生命周期 | 结果 |
|---|---|---|---|
| a | 是（2ms 轮询） | 每帧建、flush 前拆 | 第 6 次 request 崩 |
| b | 否 | 每帧建、flush 前拆 | 第 8 次 request 崩 |
| c | 否 | 按 fd 缓存，整条流跑完才拆 | 7 帧全部通过，第 8 次 request 崩 |

栈（b/c 同型，抄自 22:24 的 hilog）：

```
#00 libsurface.z.so  OHOS::ProducerSurface::AddCacheLocked(...)
#01 libsurface.z.so  OHOS::ProducerSurface::RequestBufferLocked(...)
#02 libsurface.z.so  OHOS::ProducerSurface::RequestBuffer(...)
#03 libsurface.z.so  OH_NativeWindow_NativeWindowRequestBuffer(...)
#04 libconcat_harmony.so
#05 libconcat_harmony.so
#06 libc.so start
```

`SIGSEGV(SEGV_MAPERR)@0x006bcf18fbe98029`，`0x6b` 是未初始化内存的残值，
和 `docs/22` §四 里 10-bit surface 的崩法是同一个函数、同一个形状。

能读出来的事实：

- 队列在 4 块 buffer 上轮转（导入 4 块、复用 3 次）；第 8 次请求要回到
  第 4 块时崩。
- 崩点不在 Vulkan 调用里，而在平台 producer 的缓存记账里；Vulkan 侧
  建镜像、清屏、栅栏全部返回成功。
- 把 `vkDestroyImage` 提前到 flush 前、或干脆不拆，都只把崩点往后推，
  没有消失。

判断：Vulkan 导入过的 buffer 回到 surface 缓存时，账对不上。最可疑的是
那 2 倍内存需求——驱动很可能按"压缩 + 元数据"的布局接管了 buffer，
surface 回收时按普通布局对账，缓存链就断了。这是平台/驱动的边界，不是
应用层能改的；下一轮先用对照实验把它钉死。

### 对照：只导入、不清屏（36 号）

把"写"这一步拿掉，导入、flush 照旧，跑到 12 帧。第八次请求**不崩**，
而是干净地返回 `OH_AVCodec error (40601000)`，进程活着，EOS 正常收包。

| 实验 | 整幅 GPU 写 | 第 8 次请求 |
|---|---|---|
| 35 号（写七帧） | 是 | SIGSEGV，`libsurface` `AddCacheLocked` |
| 36 号（只导入） | 否 | `OH_AVCodec error 40601000`，不崩 |

范围收窄了一半：**导入本身是安全的，坏的是"整幅写"之后 buffer 的账**。
结合 2 倍内存需求，下一轮最该试的是"只写一小块"（64×64）——如果小块
写也不崩，那就是驱动按压缩布局整幅落盘时的越界；如果小块写也崩，问题
在写动作留下的布局状态，不在写入范围。

## 五、这条路能省什么（4K 账）

`docs/24` 的 4K 分段（读回直写之后）：拷贝 9.8–10.0ms/帧、编码
4.8–5.6ms/帧、交帧 5.9–6.2ms。surface 路径把"读回 + 拷贝"整段删掉：

- GPU 直接渲染进编码器缓冲，CPU 不映射、不拷贝；
- RGB→YUV 交给编码器内部做（surface 收 RGBA8888，出 yuv420p 已验证）；
- 1080p 清屏 1.02–1.98ms/帧（含建拆 render pass / pool / fence）。按面积
  线性推 4K 约 4–8ms，仍低于拷贝的 10ms，且省掉 readback 的 map/unmap
  与 `collect` 的等待。

但这条账现在只能算到"理论"，因为墙在那里：一条流跑不过 7 帧。

## 六、代码改动

| 文件 | 改动 |
|---|---|
| `concat-ohcodec/src/encoder.rs` | `SurfaceFrame::handle_ptr()`（把平台的 `OHBufferHandle*` 原样交出去）；`SurfaceFrame::native_buffer()`（只引用不映射，`address()` 改为复用它） |
| `concat-harmony/src/vulkan_surface.rs` | 新增：手写 `VkNativeBufferOHOS`/`VkNativeBufferPropertiesOHOS`/`VkImportNativeBufferInfoOHOS`；`Probe::new`（实例/设备/两条 OHOS 扩展/取 `vkGetNativeBufferPropertiesOHOS`）；`properties`/`import`（两条路线）/`clear`（一次 render pass + fence）/`drop_image` |
| `concat-harmony/src/lib.rs` | 新增 `vulkan_surface_probe(dir, write)`：HEVC 1920×1080 RGBA surface；`write=true` 七帧 GPU 清屏 → flush → EOS → 落 `.h265`；`write=false` 只导入做对照（12 帧）。按 fd 缓存镜像；整段推完才收包（真实导出管线的形态） |
| `projects/entry/.../Index.d.ts` | `vulkanSurfaceProbe(dir, write)` 声明 |
| `projects/entry/.../Index.ets` | 35 号（写七帧）、36 号（只导入对照）按钮与 `runVulkanSurfaceProbe` |
| `projects/AppScope/app.json5` | `versionCode 1000023` |

## 七、环境与证据

- 设备 45P0225805000443，Maleoon 920，Vulkan 1.3.309。
- `port/testdata/r19/vulkan-surface-7f.txt`：七帧报告（properties、导入、
  每帧耗时、抽样、包数）。
- `port/testdata/r19/vulkan-surface-7f.h265`：7 帧码流。
- `port/testdata/r19/decoded-rgb-7f.bin`：`ffmpeg -vf scale=1:1` 解出的
  每帧均值（21 字节 = 7×3）。
- `port/testdata/r19/crash-request8-hilog.txt`：崩溃栈（hilog 缓冲已滚掉，
  文件是从 22:24 的现场抄下来的那一段）。
- `port/testdata/r19/vulkan-surface-control-12f.txt`：只导入、不清屏的
  对照报告（第八次请求返回 40601000）。

## 八、下一轮

1. **拆墙（第一优先）**：对照 (a) 已做——只导入到第 8 次只报 40601000。
   接着做 (b) 只写 64×64 一块（判断是不是整幅落盘的越界）；(c) 写后
   `vkDeviceWaitIdle` 再 flush；(d) 只走 external-memory 路线（不开
   native_buffer）；(e) **最有希望的一条：改走 `OH_AVBuffer_GetNativeBuffer`
   的输入 buffer 模式**，那里没有 `libsurface` 的 producer 缓存，绕开
   这堵墙。
2. **wgpu 接线**：墙若可绕，下一步才是 `wgpu-hal::Device::texture_from_raw`
   + `wgpu::Device::create_texture_from_hal`，给 `WgpuCompositor` 加
   `render_into(external_texture)`（`draw_into` 里 `encode` + `resolve`
   已有，去掉最后的 `copy_texture_to_buffer` 即可）。
3. 固定开销 0.4–0.9s 拆账（docs/24 顺延）。
4. 1080p 解码段 2.4–4.6s 的异常。
5. 直写按尺寸自适应（4K 走直写、1080p 走旧路）。
6. 10-bit surface 的软件编码决策（GPL 依赖）。
7. 真实素材的人眼对比。

## 九、第二十轮后续：输入 buffer 绕开 surface 队列（2026-11-25）

> 设备 45P0225805000443 · Maleoon 920 · Vulkan 1.3.309 · HarmonyOS API 26
> 构建 `versionCode 1000025`（v25），`libconcat_harmony.so` 约 34MiB，HAP 约 177MiB
> 证据目录 `port/testdata/r20/`

§八第 1 项的 (b)–(e) 已做完，并补了一个原生引用生命周期对照。最重要的结果不是
“surface 的墙被修好了”，而是**这条墙可以被绕开**：编码器的同步输入 buffer 经
`OH_AVBuffer_GetNativeBuffer` 取出 native buffer 后，Vulkan external-memory 导入、
GPU 清屏、`PushInputBuffer` 出流，三次都稳定完成 12/12 帧。

### 9.1 对照总表

| 探针 | 形态 | 次数 | 结果 |
|---|---|---:|---|
| 36 | surface · native-buffer · 只导入 | 1 | 8/12 帧；第 8 次请求 `40601000`；EOS 正常 |
| 37 | surface · native-buffer · 只写左上 64×64 | 1 | 8/12 帧；同一正常错误；未崩溃 |
| 38 | surface · external-memory · 整幅写 | 1 | 8/12 帧；同一正常错误；未崩溃 |
| 39 | surface · external-memory · 只写 64×64 | 1 | 8/12 帧；同一正常错误；未崩溃 |
| 40 | surface · native-buffer · 整幅写后 `DeviceWaitIdle` | 3 | **2 次进程退出**，1 次正常返回 `40601000` |
| 42 | surface · native-buffer · 整幅写 · 导入期间额外持有引用 | 2 | 2 次都正常返回 `40601000` |
| 43 | surface · native-buffer · 整幅写 · 不抽样、不额外持有引用 | 2 | 2 次都正常返回 `40601000` |
| 41 | **输入 buffer · external-memory · 整幅写** | **3** | **3 次都 12/12 帧；14 包 / 7528B；EOS 正常** |

surface 组“8/12”不是编码器只接受八帧，而是探针故意不在流中间取输出：四块输入
surface buffer 全被编码器占用，第八次 `RequestBuffer` 正常报告无空闲 buffer。
`crash-42-43-stream.txt` 保留了平台自己的账：

```text
Bufferqueue: all buffer are using, Acquired: 4
NativeWindowRequestBuffer: RequestBuffer ret:40601000
```

40 号两次进程消失的报告都停在 `request 7: begin` 之后，`pidof` 为空；这一轮没有
抓到可读崩溃栈，因此**不能把这两次退出直接等同于 docs/25 §四的
`AddCacheLocked` 崩溃**。能确认的只是：`DeviceWaitIdle` 没有稳定消除问题。

### 9.2 41 号：输入 buffer 通路成立

每帧的形状是：

1. `QueryInputBuffer` 拿到同步输入下标；
2. `OH_AVBuffer_GetNativeBuffer` 取出底层 `OH_NativeBuffer`，用 guard 持有 NDK
   要求的引用；
3. `vkGetNativeBufferPropertiesOHOS` + external-memory `VkImage` 导入；
4. GPU render pass 清屏，fence 等待完成；
5. 设置 `OH_AVCodecBufferAttr`，`PushInputBuffer` 交回编码器；
6. 非阻塞取走已就绪的输出，让下一轮 `QueryInputBuffer` 能复用输入 buffer。

实测每块输入 buffer 都是 1920×1080、stride 7680、RGBA8888、capacity 8,294,400。
`allocationSize=8,294,400`、`memoryTypeBits=0x2`；external-memory 镜像的
`memoryRequirements.size=0`、`typeBits=0x3`。**size 0 是这条专用导入路线的实测值，
不是漏填**：绑定由 `VkImportNativeBufferInfoOHOS` 描述，驱动没有另报一块镜像大小。

三轮都只导入四块、轮转复用，结果：

| 轮 | 完成 | 导入 | clear + fence 平均 | 输出 |
|---|---:|---:|---:|---|
| a | 12/12 | 4 | 1.90ms/帧 | 14 包 / 7528B / EOS |
| b | 12/12 | 4 | 1.69ms/帧 | 14 包 / 7528B / EOS |
| c | 12/12 | 4 | 1.48ms/帧 | 14 包 / 7528B / EOS |

三轮码流逐字节相同：

```text
7528 bytes
SHA256 8caeebbe6c3d66ca9df3f3a2c0b3cbdd657336c1d757559593e4eb9b1ab815fa
```

FFmpeg 解出的前 12 个显示帧均值按写入色递增，例如
`[26,116,192] → [128,114,142] → [255,116,52]`，与 UNORM/YUV420 的舍入和钳位
一致。测试色阶写到后三帧时已超过 1.0，因此 RGB 钳到 255；下一轮应换成不钳位的
色阶。FFmpeg 另解出第 13 帧，均值重复第 9 帧——**12 次 push 与 13 个显示帧之间
的计数差异尚未解释**，接线真实合成器前必须用 PTS/帧类型核对，不能只数包。

这里的 1.48–1.90ms 只含“建 render pass/framebuffer/cmd pool/fence + 清屏 + 等
GPU”，不含 query/push、编码和输出拷贝；它证明通路与稳定性，还不是端到端收益。

### 9.3 surface 对照收窄了什么

- **局部写本身不触发退出**：37/39 都只写 64×64，正常走到 `40601000`。37 号解码
  首帧左上区域均值 `[24,113,190]`，区域外全黑，证明 render area 确实只有 64×64。
- **两种导入都能写**：38 号 external-memory 整幅写正常出流。37/39 两条局部写
  码流 SHA256 相同，说明换导入路线没有换像素。
- **2 倍内存需求不是充分根因**：native-buffer 路线仍报 16,588,800（2×），
  external-memory 路线报 0；两者都正常结束。该差异值得保留为驱动布局线索，但
  不能据此认定 surface 缓存崩溃由它造成。
- **提前释放引用不是可观察根因**：42/43 精确只差 guard，各两次结果一致。引用
  guard 仍应保留——这是 NDK 的所有权契约，不是可省则省的优化。
- **整幅写 + surface 回收仍不可靠**：40 号三次有两次进程退出。样本还小，但生产
  通路不能押在“偶尔正常”上。

### 9.4 路线决策

**下一阶段走 41 号的同步输入 buffer + Vulkan external-memory，不再优先接
surface。** 它绕开 `ProducerSurface` 缓存，同时保留 GPU 直接写编码器内存、CPU 不
碰像素的性质。真实长片需要边合成边回收输出（41 号已按这个形态跑），不能照搬
surface 探针“整段推完再收包”的节奏。

本轮**没有**把 wgpu 接上，也没有 4K 端到端数据；docs/24 §五的 4K 账面仍是理论。

### 9.5 代码改动

| 文件 | 改动 |
|---|---|
| `concat-ohcodec/src/ffi.rs` | 声明 `OH_AVBuffer_GetNativeBuffer` |
| `concat-ohcodec/src/encoder.rs` | `OwnedNativeBuffer` guard；`input_native_buffer` / `retain_native_buffer`；`push_native_buffer` |
| `concat-harmony/src/vulkan_surface.rs` | `import(..., force_external)`；`clear_region`；`wait_idle`；external-memory memory type 取 native/image 交集 |
| `concat-harmony/src/lib.rs` | 35–43 号对照；41 号独立输入-buffer 通路；逐请求落盘；每种探针独立报告/码流文件名 |
| `projects/entry/.../Index.d.ts` | `vulkanSurfaceProbe(dir, write, probeId)` |
| `projects/entry/.../Index.ets` | 37–43 号按钮与独立结果文件 |
| `projects/AppScope/app.json5` | `versionCode 1000025` |

### 9.6 证据清单

| 证据 | 文件 |
|---|---|
| 输入 buffer 三次稳定运行 | `r20/vulkan-surface-41.txt`、`41-b.txt`、`41-c.txt` |
| 输入 buffer 码流与哈希 | `r20/vulkan-surface-41.h265`、`41-final.h265` |
| 输入 buffer 解码均值 | `r20/decoded-rgb-41.bin`（39B = 13×RGB） |
| native 局部写 | `r20/vulkan-surface-37.txt`、`37.h265` |
| external-memory 整幅/局部写 | `r20/vulkan-surface-38.txt`、`39.txt`、对应 `.h265` |
| DeviceWaitIdle 两次退出一次正常 | `r20/vulkan-surface-40.txt`、`40-repeat.txt`、`40-third.txt` |
| 引用生命周期对照 | `r20/vulkan-surface-42.txt`、`42-b.txt`、`43-a.txt`、`43-b.txt` |
| surface 四块 buffer 的平台账 | `r20/crash-42-43-stream.txt` |

### 9.7 下一轮

1. **wgpu 接输入 buffer**：`texture_from_raw(..., External)` + `create_texture_from_hal`，
   给 `WgpuCompositor` 加 `render_into(external_texture)`；native-buffer guard 覆盖
   从导入到编码器归还的整个生命周期。
2. **先核对帧账**：解释 41 号 12 次 push / 13 个显示帧，记录 PTS、帧类型与 EOS；
   验色阶改成不钳位。
3. **真实合成器 A/B**：同一素材分别走 41 号输入-buffer 零拷贝与现有读回直写，量
   1080p/4K 的 query/push、编码、输出回收和端到端时间。
4. surface 崩溃降为平台问题备查：若要继续定位，用设备端正则过滤 `hilog` 持续
   抓栈，避免普通日志缓冲被 UI 输出滚掉。
5. docs/24 顺延项不变：固定开销 0.4–0.9s、1080p 解码段异常、直写尺寸自适应、
   10-bit surface 软件编码决策、真实素材人眼对比。

## 十、第二十一轮：wgpu 直接渲染进编码输入 buffer（2026-11-25）

> 设备 45P0225805000443 · Maleoon 920 · Vulkan 1.3.309
> 构建 `versionCode 1000026`（v26），`libconcat_harmony.so` 约 34MiB，HAP 约 177MiB
> 证据目录 `port/testdata/r20/`

§九第 1 项已落地：**wgpu 的合成结果现在可以直接写进 OH_AVCodec 的同步输入
buffer**，CPU 不做输出读回，也不再经过 surface 队列。44 号探针用一个真实的
`FramePlan` 图层走完“上传 → 合成 → resolve → 外部纹理 → PushInputBuffer”，三轮
都稳定完成 12/12 帧，码流逐字节相同。

### 10.1 接线方式

关键约束是**设备必须同一个**：之前 41 号探针的独立 `VkDevice` 不能给 wgpu 用。
这一轮做了四件事：

1. `wgpu-hal` 的 Vulkan adapter 在驱动支持时额外启用
   `VK_OHOS_external_memory` 与 `VK_OHOS_native_buffer`。
2. `vulkan_surface::Probe::from_wgpu` 借用 wgpu 的 `ash::Device` 与
   `VkPhysicalDevice`，只解析 `vkGetNativeBufferPropertiesOHOS`，不新建、不销毁
   wgpu 的设备。
3. `Imported` 的 `VkImage`/`VkDeviceMemory` 通过
   `wgpu-hal::Device::texture_from_raw(..., TextureMemory::External)` 包装；drop
   回调负责销毁镜像、释放显存，并释放一直持有到最后的 `OH_NativeBuffer` 引用。
4. `WgpuCompositor::render_into(plan, texture)` 复用现有 `prepare`、`encode`、
   `resolve`，直接提交到外部 `Rgba8Unorm` 纹理，删掉最后的
   `copy_texture_to_buffer`。

因此纹理存活期间 native buffer 一定存活；wgpu 最后一次使用结束后，回调才销毁
镜像并释放引用。外部纹理在 wgpu 侧只声明 `RENDER_ATTACHMENT`，与真实图像的
 Vulkan usage 超集相容。

### 10.2 三轮真机结果

| 轮 | compositor 建立 | render + submit | GPU 等待 | 完成 | 输出 |
|---|---:|---:|---:|---:|---|
| a（冷机） | 327.28ms | 6.48ms/帧 | 2.66ms/帧 | 12/12 | 14 包 / 7528B / EOS |
| b | 36.74ms | 5.51ms/帧 | 2.69ms/帧 | 12/12 | 14 包 / 7528B / EOS |
| c | 33.66ms | 5.51ms/帧 | 2.95ms/帧 | 12/12 | 14 包 / 7528B / EOS |

三轮只导入四块输入 buffer，之后按 1→2→3→4 轮转复用；总耗时分别 639.74ms、
251.38ms、248.70ms。三轮码流都是：

```text
7528 bytes
SHA256 530914f98870e9c48bc8479ccc98cccca235d8a3f7421fe28b7b332f222127ea
```

`render+submit` 包含真实图层的 CPU 上传、`prepare`、命令录制与提交；`GPU 等待`
只含 `Device::poll(Wait)`。它们不含 query/push、硬件编码和输出回收，也不是 4K
数据。冷机首帧明显更贵，后续稳定在 5.51ms/帧。

### 10.3 颜色与帧账

解码前三组代表性均值：

| 帧 | wgpu 写入 RGBA | 解码 RGB |
|---|---|---|
| 0 | `[13,116,210,255]` | `[12,117,214]` |
| 9 | `[128,128,153,255]` | `[130,129,156]` |
| 11 | `[153,130,140,255]` | `[154,129,140]` |

偏差在 YUV420 舍入范围内，说明 wgpu 确实写进了编码器最终消费的那块内存。

**§九悬着的 12 次 push / 13 个显示帧已经解释清楚。** 44 号记录的输出 PTS 是：

```text
0, 33333, 66666, …, 366663   ← 12 个正常画面
0                             ← EOS 包又带了一帧，flags=3（SYNC_FRAME|EOS）
```

EOS 包大小为 573B，`duplicate-pts=1`。直接写 Annex B 时没有时间戳，FFmpeg 把它
显示成第 13 帧，均值重复第 9 帧；正式 MP4 封装路径
`concat-media/src/encode/oh.rs::take_packets` 会丢弃 `pts <= last_out_pts` 的包，
所以**提交给编码器的是 12 帧，不是 13 帧**。这也解释了旧 41 号探针的重复尾帧。

### 10.4 旧路径回归

启用 OHOS 扩展后重新跑了 31 号原有 4K GPU NV12 直写：

```text
oh_avc hw=true path=gpu-nv12-direct 120帧 3840x2160
总 8030ms | 解 4508 合 1743（提 743 等 9｜询 8 拷 991｜传 545 域 0） 编 640ms
```

旧通路与编码参数都没变，120 帧正常出盘；拷+编 `(991+640)/120 = 13.59ms/帧`。
这次解码段 4508ms 明显比 docs/24 热机数据慢，端到端墙钟不作 A/B 结论，但它没有
影响 wgpu 外部纹理探针或旧路径的正确性。

### 10.5 代码清单

| 文件 | 改动 |
|---|---|
| `concat-upstream/src/patches/wgpu-hal/src/vulkan/adapter.rs` | 支持时启用两条 OHOS 设备扩展 |
| `concat-upstream/src/patches/wgpu-hal/src/vulkan/mod.rs` | 暴露 `InstanceShared::raw()` 供解析设备入口 |
| `concat-render/src/gpu.rs` | `device()`；`render_into()` 直接绘制外部 RGBA 纹理 |
| `concat-ohcodec/src/encoder.rs` | `input_capacity()`；native-buffer guard 可跨 wgpu drop 回调安全移动 |
| `concat-harmony/src/vulkan_surface.rs` | `Probe::from_wgpu()` 借用 wgpu 的 Vulkan 设备 |
| `concat-harmony/src/lib.rs` | `wrap_wgpu_input()`；44 号 `wgpuInputProbe`；输出 PTS/重复帧账本 |
| `concat-harmony/Cargo.toml` | OHOS 目标增加 `wgpu-hal`、`wgpu-types` |
| `projects/entry/.../Index.d.ts` / `Index.ets` | `wgpuInputProbe` 与 44 号按钮 |
| `projects/AppScope/app.json5` | `versionCode 1000026` |

### 10.6 证据清单

| 证据 | 文件 |
|---|---|
| 三轮 wgpu 外部纹理报告 | `r20/wgpu-input.txt`、`wgpu-input-b.txt`、`wgpu-input-c.txt` |
| 三轮相同码流 | `r20/wgpu-input.h265`、`wgpu-input-b.h265`、`wgpu-input-c.h265` |
| 解码均值 | `r20/wgpu-input-rgb.bin`（39B = 13×RGB） |
| 真机页面 | `r20/wgpu44.jpeg` |
| 旧 4K 直写回归 | `r20/regression-4k-direct.txt` |

### 10.7 下一轮

1. **接真实导出**：给 `concat-media` 的 OH 编码器加外部纹理输入口，在
   `render_video_slice` 中用 `render_into` 替换 RGBA 读回；保持边合成边回收输出，
   不让四块输入 buffer 耗尽。
2. **真实素材 A/B**：同一 1080p/4K 片段比较外部纹理与现有 GPU NV12 读回直写，
   记录上传、合成、GPU 等待、query/push、编码与端到端时间。
3. **重叠流水**：探针目前每帧 `poll(Wait)` 后再 push；生产路径应让下一帧合成与
   当前帧编码重叠，并限制在飞的外部纹理数量。
4. **EOS 回归测试**：把“EOS 包重复 PTS 被封装层丢弃”固定成测试，避免以后又把
   解码显示帧数误当成输入帧数。
5. 保留旧读回路径作为不支持 OHOS 扩展、纹理导入失败或设备丢失时的退路。
6. docs/24 的固定开销、1080p 解码异常、10-bit 与实拍人眼对比继续顺延。
