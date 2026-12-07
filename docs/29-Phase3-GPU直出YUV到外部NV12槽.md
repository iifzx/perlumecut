# 第二十五轮：GPU 直出 YUV 到编码器的 NV12 输入缓冲

> 日期：2026-11-25 · 承接 `docs/28` §六.1、§六.2
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000031`（v31）

## 一、结论

- **外部纹理第一次与读回同码流**：4K 四趟（三趟流水化 + 一趟"提交即等"）、1080p 三趟的 mp4 SHA256 全是 `f27c7d0f…` / `e5b4d617…`，与同轮 31/33 逐字节相同，也与 `docs/27`、`docs/28` 相同。此前的 RGBA 外部纹理（`904dffc8…` / `a92bea17…`）做不到这一点——它在编码器里还要过一道 RGBA→NV12，像素被重新量化。直出 YUV 把这道口子彻底拿掉了。
- **4K 上合成+编码严格赢读回**：直出 1611–1753ms（三趟均值 1685）对读回 2202–2530（均值 2366），**少 29%**；对 RGBA 外部 2059，少 18%。把 `push`（把槽交回编码器，见 §四）也计入，直出 2080–2215 对读回 2202–2530：**打平到少 13%**（对读回较低的那趟 2202 是 +1%～-5%，对较高的那趟 2530 少 12–13%）。真正的净赚要等 `push` 的固定成本拆掉之后。
- **1080p 上仍不如读回**：直出 1226–1354（均值 1290）对读回 1214–1220（均值 1217），打平；计入 `push` 290ms 后 1516–1644，反而慢 25%。原因是 1080p 的读回拷贝只有 304ms，而直出要付一整趟 GPU pass 加 290ms push（其中约 1.9ms/帧与字节数无关）。**1080p 的出口策略应当是读回，直出只在 4K 及以上启用。**
- **`docs/28` §六.1 的 700–1100ms 估计偏高约一倍**：省下的确实是 4K 的 961–1184ms 拷贝与 1068→653ms 的编码器转换，但三笔新账把它吃掉大半——(a) 合成前仍要把解码出的 33MB RGBA 上传成纹理（`传` 576–728ms，与读回同源）；(b) 一趟 1.5 倍像素的 R8 pass（4K 每帧 5.7–7.0ms 的渲染跨度）；(c) `push_native_buffer` 462–504ms，仍在墙钟里。
- **`push` 是 RGBA 外部路径的隐藏成本**：4K 862ms、1080p 392ms，既不在"合"里也不在"编"里（它发生在下一帧开头、`settle` 里），但对墙钟是实打实的。直出把它降到 462–504 / 290ms，这是"编码器不再做 RGBA→NV12"的直接证据（`编` 同时从 1068 降到 653、从 507 降到 372–407）。
- **`docs/28` §六.2 的 1.7–2ms/帧固定开销没有出现**：纹理按槽号缓存，120 帧里只导入 4 次（每槽一次），后续直接复用；`域` 0ms、`询` 0ms。4K 的渲染跨度 5.7–7.0ms/帧，比 RGBA 外部的 6.2ms 还低（写的字节数从 33MB 降到 12.4MB）。
- **等 GPU 仍归零**：4K 27.5–30.9ms/120 帧，单帧最大 0.5–3.4ms；立即等对照 841.8ms（最大 10.4），复现 `docs/28` 的旧数字。

## 二、怎么做的

### 2.1 一块 R8 图装下整个 NV12

编码器的 NV12 输入槽就是一块 `OH_NativeBuffer`：Y 平面 `stride × height` 字节，chroma 平面紧随其后（本机 `OH_NativeBuffer_GetConfig` 报 `3840×2160`、format `24`（`YCBCR_420_SP`）、stride `3840`、容量 `12,443,648` = 画面 `12,441,600` + 2048 字节尾部余量）。

于是导入的**不是两块纹理，而是一块**：`R8Unorm`，宽 = 行跨距（3840，1080p 为 1920），高 = 画面的 1.5 倍（3240 / 1620）。Y 行的第 `y` 行就是画面的第 `y` 行；chroma 的第 `cy` 行落在图的第 `height + cy` 行，每两个 texel 是一个 chroma 样本的 Cb/Cr 字节。落盘后与读回逐字节相同，反证了"chroma 起点 = stride × height"这个布局假设是对的。

导入仍走 `docs/24` 的 `VK_OHOS_external_memory`（`first_refusal=Some(-11)` 照旧，native-buffer 直连仍然不行），`usage=COLOR_TARGET`，随后用 `wrap_wgpu_input` 包成 wgpu 纹理；`wrap_wgpu_input` 多了一个 `format` 形参（RGBA 通路传 `Rgba8Unorm`，NV12 传 `R8Unorm`）。

### 2.2 一趟 pass 写两个平面

`gpu.rs` 的 `YUV_SHADER` 新增 `fs_nv12`：

```wgsl
@fragment
fn fs_nv12(@builtin(position) at: vec4<f32>) -> @location(0) vec4<f32> {
    let pos = vec2<i32>(at.xy);
    let size = vec2<i32>(textureDimensions(picture));
    if (pos.y < size.y) {                     // Y 区
        if (pos.x >= size.x) { return vec4<f32>(0.0, 0.0, 0.0, 1.0); }
        return vec4<f32>(luma_of(encoded_at(pos)), 0.0, 0.0, 1.0);
    }
    let cx = min(pos.x / 2, size.x / 2 - 1);  // UV 区：偶列 Cb、奇列 Cr
    let c = chroma_at(vec2<f32>(f32(cx), f32(pos.y - size.y)));
    if ((pos.x & 1) == 0) { return vec4<f32>(c.x, 0.0, 0.0, 1.0); }
    return vec4<f32>(c.y, 0.0, 0.0, 1.0);
}
```

`luma_of`/`chroma_at` 与读回路径的 `fs_luma`/`fs_chroma` 是同一份函数，`full_range`/`tone_mapped` 也走同一个 `yuv_pipeline` 缓存键——这是"与读回同码流"的原因，不是巧合。超出画面宽的列写 0，由编码器的 stride 覆盖、不会被读。

`WgpuCompositor::render_into_nv12(plan, into, full_range)`：校验 `!delivering_hdr()`、不透明、偶数宽高、`R8Unorm`、`高 == 画面 ×1.5`、`宽 ≥ 画面宽` 且为偶数；其余流程与 `render_into` 一致（prepare → 画 canvas → fs_nv12 拷进导入纹理 → submit → 后进先出弹错误域 → `retire`）。

### 2.3 槽的账

`concat-ohcodec` 的 `begin_external_rgba` 泛化成 `begin_external(format, wanted, what)`，新增 `begin_external_nv12`/`push_external_nv12`（`concat-media::Encoder` 同名转发）。差别只有一处：**NV12 推的是画面字节数 `w*h*3/2`，不是槽容量**（容量比画面多 2048 字节，按容量推会把尾部余量也当成画面）。RGBA 仍按容量推，行为不变。

`ExternalRenderer` 增加 `format: Rgba | Nv12` 与 `CachedExternal { texture, native, stride, bytes }`：按槽号缓存，槽换了 native buffer 就重新导入；`settle` 按格式选 `push_external_rgba`/`push_external_nv12`。流水化、失败语义（settle 失败终止、提交前失败退回读回）全部沿用 `docs/28`。

新入口 `render_clip_external_nv12`，`path` 记 `gpu-nv12-external-pipelined`（`pipeline=false` 时 `gpu-nv12-external`），退回读回时记 `gpu-nv12-external-fallback`。

## 三、真机账本（v31，热机同轮，各 120 帧）

同轮按 `49 → 49 → 51 → 31 → 45 → 31 → 49` 与 `50 → 46 → 50 → 33 → 50 → 33` 交替跑。列名沿用 docs/23–28：合=合成、提=合成里的交帧、等=等 GPU、槽=等槽+取 native buffer、传=上传、编=编码（含 EOS），`push` 单列（它不在合/编里，见 §四）。

### 3.1 4K（3840×2160）

| 入口 | 路径 | 总 | 解码 | 合 | 提 | 等 | 槽 | 传 | 编 | push |
|---|---|---|---|---|---|---|---|---|---|---|
| 49 直出-1 | `gpu-nv12-external-pipelined` | 8134 | 4473 | 997 | 967 | 30 | 6+1 | 584 | 695 | 504 |
| 49 直出-2 | 同上 | 6740 | 3795 | 952 | 921 | 32 | 5+1 | 576 | 659 | 469 |
| 49 直出-3 | 同上 | 7852 | 4506 | 1100 | 1072 | 28 | 5+1 | 728 | 653 | 463 |
| 51 直出-立即等 | `gpu-nv12-external` | 9548 | 5262 | 1818 | 976 | 842 | 8+2 | 618 | 668 | 500 |
| 45 RGBA 外部 | `gpu-rgba-external-pipelined` | 5611 | 2580 | 991 | 957 | 34 | 6+1 | 646 | 1068 | 862 |
| 31 读回-1 | `gpu-nv12-direct` | 5537 | 2510 | 1932 | 740 | 9 | 0+0 | 575 | 598 | — |
| 31 读回-2 | 同上 | 7701 | 4441 | 1606 | 637 | 8 | 0+0 | 523 | 596 | — |

（31 的 `合` 里含 `拷` 1184 / 961ms——读回路径的 CPU 行拷贝，直出没有这一项。）

### 3.2 1080p（1920×1080）

| 入口 | 路径 | 总 | 解码 | 合 | 提 | 等 | 槽 | 传 | 编 | push |
|---|---|---|---|---|---|---|---|---|---|---|
| 50 直出-1 | `gpu-nv12-external-pipelined` | 4817 | 2636 | 914 | 883 | 32 | 5+1 | 604 | 377 | ≈290 |
| 50 直出-2 | 同上 | 6918 | 4336 | 854 | 827 | 27 | 5+1 | 570 | 372 | 290 |
| 50 直出-3 | 同上 | 7232 | 4462 | 947 | 918 | 28 | 5+1 | 638 | 407 | ≈290 |
| 46 RGBA 外部 | `gpu-rgba-external-pipelined` | 7426 | 4434 | 955 | 926 | 29 | 6+1 | 663 | 507 | 392 |
| 33 读回-1 | `gpu-nv12-direct` | 6635 | 4385 | 900 | 588 | 8 | 0+0 | 536 | 320 | — |
| 33 读回-2 | 同上 | 6634 | 4358 | 898 | 586 | 8 | 0+0 | 537 | 316 | — |

（33 的 `合` 里含 `拷` 304/304ms。50-1/50-3 的 diag 被后续趟覆盖，push 取同入口 50-2 的 290ms 标 ≈。）

### 3.3 扣掉解码：合成+编码，以及把 push 计入

| 通路 | comp+enc（4K） | 含 push（4K） | comp+enc（1080p） | 含 push（1080p） |
|---|---|---|---|---|
| 直出 YUV（49/50/51） | 1611 / 1692 / 1753 | 2080 / 2196 / 2215 | 1226 / 1291 / 1354 | 1516 / 1581 / 1644 |
| 直出 立即等（51） | 2486 | 2986 | — | — |
| RGBA 外部（45/46） | 2059 | 2921 | 1462 | 1854 |
| 读回（31/33） | 2202 / 2530 | 2202 / 2530 | 1214 / 1220 | 1214 / 1220 |

- 4K：直出比读回少 449–919ms（comp+enc），比 RGBA 外部少 306–448ms。
- 1080p：直出与读回在 comp+enc 上打平（+6%），但 push 一计入就慢 25%。
- `总` 列的绝对值不可跨趟比：同轮解码从 2510 摆到 5262ms（4K）、2636 到 4462ms（1080p）。

### 3.4 逐帧轨迹（`<output>.diag.txt`）

| 轨迹 | 帧数 | 等 GPU 合计 | 单帧最大 | push 合计 | settled | 导入次数 |
|---|---|---|---|---|---|---|
| 4K 直出-1 | 120 | 30.7ms | 0.5ms | 504.2ms | 119 | 4 |
| 4K 直出-2 | 120 | 30.9ms | 3.4ms | 469.2ms | 119 | 4 |
| 4K 直出-3 | 120 | 27.5ms | 0.5ms | 462.5ms | 119 | 4 |
| 4K 直出-立即等 | 120 | 841.8ms | 10.4ms | 500.3ms | 0 | 4 |
| 4K RGBA 外部 | 120 | 35.0ms | 3.2ms | 862.3ms | 119 | 4 |
| 1080p 直出 | 120 | 27.6ms | 0.3ms | 290.4ms | 119 | 4 |
| 1080p RGBA 外部 | 120 | 30.0ms | 0.4ms | 391.6ms | 119 | 4 |

每帧 `render_into` 的跨度（begin → submit，跳过前 10 帧）：4K 直出 5.7/7.0ms、4K RGBA 外部 6.2ms、1080p 直出 5.2ms、1080p RGBA 外部 6.0ms。`域` 与 `询` 在两套通路里都是 0ms。

## 四、为什么 4K 赚、1080p 不赚

三条成本线，按字节与按帧分开看：

| 环节 | 4K | 1080p | 性质 |
|---|---|---|---|
| 读回：CPU 行拷贝（拷） | 961–1184ms | 304ms | 按字节，~80–95ms/MB |
| RGBA 外部：push | 862ms | 392ms | 编码器要过 RGBA→NV12，按字节 |
| 直出：push | 462–504ms | 290ms | 约 1.9ms/帧固定 + ~0.16ms/MB（由两点解出，估算） |
| 直出：多出的一趟 R8 pass | 约 2ms/帧 | 约 1ms/帧 | 按像素，12.4MB / 3.1MB 写入 |

- 4K 一帧 NV12 是 12.4MB：读回的拷贝 8–10ms/帧，直出的 push 3.9–4.2ms/帧，省下的 4–6ms/帧 ×120 就是 500–700ms；再减掉多出的一趟 pass（约 240ms）与编码器转换的减少（415ms，已在"编"里），净赚 450–919ms。
- 1080p 一帧只有 3.1MB：拷贝 2.5ms/帧，push 2.4ms/帧（其中约 1.9 是固定成本），省下的不足 0.1ms/帧，却要多付一趟 pass，于是净亏 300–420ms。
- 结论不是"直出没用"，而是**它的收益与画面的字节数成正比、与固定开销无关**。出口选择应按分辨率：≥4K 走直出，≤1080p 走读回。

`docs/28` 估计 700–1100ms 时，只扣了"拷贝 + 编码器转换"，没有把上传、pass 与 push 三笔新账列进去；本轮把它们逐项量出来了。

## 五、码流与回归

| 输出 | SHA256（前 16） | 与同轮读回 |
|---|---|---|
| 4K 直出 ×3 + 立即等 ×1 | `f27c7d0f5bcfb7e8` | 同（31-1/31-2 亦为 `f27c7d0f…`） |
| 1080p 直出 ×3 | `e5b4d617c1b930f5` | 同（33-1/33-2 亦为 `e5b4d617…`） |
| 4K RGBA 外部 | `904dffc83487ffae` | 不同（与 `docs/27/28` 的 RGBA 外部同哈希） |
| 1080p RGBA 外部 | `a92bea1703f820c4` | 不同（同上） |

- 直出与读回**逐字节相同**：像素、PTS、SPS/VUI（全范围标记）都没变；RGBA 外部仍差一截，因为编码器要重采样一次。
- FFmpeg 全解码：4K 3840×2160 / 30fps / 120 帧 / 4.00s；1080p 1920×1080 / 30fps / 120 帧 / 4.00s，直出与读回一致；`PANIC` 0 次。
- 45/46（RGBA 外部）与 31/33（读回）本轮哈希与 `docs/27/28` 相同：旧通路没有回归。

## 六、下一步

1. **1080p 的出口策略落地**：`render_video_slice` 里按输出尺寸选通路（≥4K 直出、≤1080p 读回），而不是让调用方猜。这是本轮账本直接给出的策略，不需要新硬件能力。
2. **拆 push 的 1.7ms/帧固定成本**：4K 462ms、1080p 290ms 里有一块与字节数无关。先量 `push_native_buffer` 前后的时间戳（现在只记了总时长），确认是编解码器的唤醒还是它内部的拷贝；若是后者，试 `size = 容量` 与 `size = 画面` 的差别。
3. **pass 从 1.5 倍像素降到 1.25 倍**：把一块 R8 图拆成 Y（R8，W×H）+ UV（R8G8，W/2×H/2）两块导入纹理，共用同一个导入分配、按 `stride*height` 偏移绑定。省的是 4K 每帧约 0.5ms、合计 60ms，收益不大，但能让"两个 plane"的写法与编码器布局一一对应。
4. **热态方差仍要单独量**：本轮解码跨度 2510–5262ms（4K）已经把"总"列打散；跨轮只比结构性项（等/槽/push/编）。按 `docs/24` §八.2 固定连续导出、记前后两趟同入口比值。
5. 10-bit、人眼对比、1080p 解码波动按 `docs/24` 顺延。

## 七、改动文件

| 文件 | 改动 |
|---|---|
| `concat-render/src/gpu.rs` | `YUV_SHADER` 新增 `fs_nv12`（一趟写 Y+UV）；新增 `WgpuCompositor::render_into_nv12(plan, into, full_range)` |
| `concat-ohcodec/src/encoder.rs` | `OwnedNativeBuffer::config()`（`OH_NativeBuffer_GetConfig`：宽高/格式/stride） |
| `concat-media/src/encode/oh.rs` | `begin_external_rgba` 泛化为 `begin_external(format, wanted, what)`；新增 `begin_external_nv12`/`push_external_nv12`（推画面字节数） |
| `concat-media/src/encode.rs` | `Encoder::{external_nv12_available, begin_external_nv12, push_external_nv12}` |
| `concat-harmony/src/lib.rs` | `wrap_wgpu_input` 增 `format` 形参；`ExternalFormat::{Rgba,Nv12}` + `CachedExternal{texture,native,stride,bytes}`（按槽缓存、换缓冲重导入）；`render` 按格式选 begin/push/render；`render_video_slice` 新增 `external_nv12`（全范围标记与收尾校验并入）；`RenderRateTask` 新增字段；新 napi `render_clip_external_nv12`；`path` 增加 `gpu-nv12-external[-pipelined|-fallback]` |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `renderClipExternalNv12`（十个形参） |
| `projects/entry/src/main/ets/pages/Index.ets` | `runRateDirect(..., nv12)`；新增 49/50（直出 4K/1080p）与 51（直出·提交即等对照） |
| `projects/AppScope/app.json5` | `versionCode 1000030` → `1000031` |

## 八、复现命令

```powershell
# 引擎（2m09s）
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

# HAP（全清，hvigor 增量不可信；1m48s）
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

# 基准页 → 滚到 49/50/51；按 49→49→51→31→45→31→49、50→46→50→33→50→33 交替
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..5 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 300; Start-Sleep -Milliseconds 400 }
.\drive.ps1 click "49 · 4K源" 25
.\drive.ps1 click "51 · 对照" 25
.\drive.ps1 click "50 · 4K源缩1080p" 20

# 证据（每趟都要在下一趟覆盖前取回，diag/mp4 同名）
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/rate-rate-4k-external-nv12.txt" r24/rate-4k-nv12-1.txt
& $hdc file recv "$base/rate-4k-external-nv12.diag.txt" r24/rate-4k-nv12-1.diag.txt
& $hdc file recv "$base/rate-4k-external-nv12.mp4" r24/rate-4k-nv12-1.mp4

# 帧数与哈希
$ff = python -c "import imageio_ffmpeg;print(imageio_ffmpeg.get_ffmpeg_exe())"
& $ff -hide_banner -i r24/rate-4k-nv12-1.mp4 -map 0:v -f null - 2>&1 | Select-String "frame="
Get-FileHash r24/*.mp4 -Algorithm SHA256 | Select-Object Hash, Path
```

## 九、证据清单

| 证据 | 位置 |
|---|---|
| 4K 直出三趟 / 立即等一趟的运行摘要 | `port/testdata/r24/rate-4k-nv12-1..3.txt`、`rate-4k-nv12-nowait-1.txt` |
| 1080p 直出三趟 | `port/testdata/r24/rate-1080-nv12-1..3.txt` |
| 同轮 RGBA 外部与读回基准 | `rate-4k-rgba-1.txt`、`rate-1080-rgba-1.txt`、`rate-4k-direct-1..2.txt`、`rate-1080-direct-1..2.txt` |
| 逐帧轨迹（120 次 push、4 次导入、0 次 PANIC、119 次 settled） | 同目录 `*.diag.txt` |
| 码流（4K ×6、1080p ×6） | 同目录 `*.mp4` |
| HAP / `.so` / 各 mp4 的 SHA256 | `port/testdata/r24/sha256.txt` |
| 构建日志 | `port/testdata/r24-build.txt`、`r24-hap.txt` |
| 设备版本核对 | `bm dump -n com.concutharmony.editor` → `versionCode 1000031` |
