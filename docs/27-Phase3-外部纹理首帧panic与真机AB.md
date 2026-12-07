# 第二十三轮：外部纹理首帧 panic 的根因与真机 A/B

> 日期：2026-11-25 · 承接 `docs/26` §四
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000028`（v28，仅诊断）/ `1000029`（v29，修复）

## 一、结论

- v27 的 45/46 号首帧 `SIGABRT` 不是生命周期、native guard 或编码器的问题，而是 **`WgpuCompositor::render_into` 两个错误域弹出顺序写反**：先推 OutOfMemory、后推 Validation，弹的时候却先弹 OutOfMemory。wgpu 30 按 scope 序号校验后进先出，`index 0 != len-1` 直接 `panic!("Mismatched pop_error_scope call: error scopes must be popped in reverse order.")`；panic 穿过 napi-ohos async work 的 `extern "C"` 边界，触发 `panic_cannot_unwind`，进程 abort。
- 修复只有一行顺序：**先弹 Validation，再弹 OutOfMemory**。v29 上 46（1080p 120 帧）与 45（4K 120 帧）都通过，`120/120` 帧推入编码器，输出可完整解码 120 帧 / 4.00s，无 panic。
- 同机 A/B 的结论要直说：**外部纹理现在不赚钱**。它省掉读回拷贝（4K 1170ms、1080p 304ms），但每帧同步 `poll(Wait)` 付 822/556ms，编码器 RGBA 入口比 NV12 多 937/432ms，再加上外部输入槽查询与包装，扣掉解码热噪声后仍比读回路径慢 1.3–1.6s。下一步必须把等待流水化，并让 GPU 直接出 YUV，才谈得上收益。
- 旧路径未回归：33/34 的输出 **SHA256 完全相同**，31 正常出片。

## 二、取证：hilog 被门控，panic 只能落文件

这台设备把 `OH_LOG_Print` 与 log crate 全部门控（`docs/06` §M3），v27 的崩溃日志里没有一行 Rust panic 文本。本轮新增常驻诊断通道：

- `concat-harmony/src/diag.rs`：`std::panic::set_hook` 把线程、`Location`（源码文件:行:列）、payload 与 `Backtrace` 追加到报告文件；`mark()` 写阶段轨迹；每次写完 `sync_data()`，保证 abort 前落盘。
- 报告路径 = 输出文件同目录的 `<output stem>.diag.txt`，由 `hdc file recv` 直接取回。导出每帧都有轨迹（begin/query/properties/import/wrap/submit/poll/push），以后导出问题不再依赖 hilog。
- 轨迹每行 `sync_data()` 落盘，本轮账本把这部分 I/O 也算进去了；外部路径多约 600 次小 fsync（量级几十毫秒，只会让外部路径的数字偏保守）。确认稳定后可以把同步改成只在 panic 时做。
- v28（`1000028`）只加诊断、不改渲染逻辑；46 号复现出与 v27 相同的首帧崩溃，报告原文：

```text
[  714.39ms] frame 0: imported via external-memory image ... memory Some(...) req=0 first_refusal=Some(-11)
[  714.51ms] frame 0: wrapped as wgpu texture

PANIC at   716.28ms thread=unnamed pid=32481
  location: ...\wgpu-30.0.2\src\backend\wgpu_core.rs:1882:13
  message: Mismatched pop_error_scope call: error scopes must be popped in reverse order.
```

与此前对 v27 `.so` 的符号化结果互证：崩溃栈顶是 `panic_cannot_unwind → panic_nounwind → panic_handler → std::process::abort`，调用方是 `napi_ohos::async_work::execute::<concat_harmony::RenderRateTask>`——panic 确实发生在导出任务内、而不是 napi 回调本身。

## 三、根因与修复

`concat-render/src/gpu.rs` 的 `render_into`（v27 新增，31/33/34 走的是 `submit_plan`，所以旧入口不炸）：

```rust
let memory = self.device.push_error_scope(OutOfMemory);   // 序号 0
let validation = self.device.push_error_scope(Validation); // 序号 1
...
let submission = self.queue.submit([encoder.finish()]);
let exhausted = pollster::block_on(memory.pop());     // ← 先弹 0：wgpu 断言失败
let refused = pollster::block_on(validation.pop());
```

修复（v29）：

```rust
// 错误域必须后进先出：先弹 Validation（后推的），再弹 OutOfMemory。
let refused = pollster::block_on(validation.pop());
let exhausted = pollster::block_on(memory.pop());
```

`submit_plan` 与 `render` 的 pop 顺序本来就是对的，只有 `render_into` 写反；wgpu 30 的 `pop_error_scope` 用 `index == scopes.len()-1` 检查顺序，反序必然 panic。panic 从 `extern "C"` 的 async work 回调里逃出，Rust 不能再 unwind，于是二次 panic 并 abort——这解释了为什么现场看起来像“生命周期炸了”，实际只是一个错误域顺序。

## 四、真机验证（v29）

| 入口 | 路径 | 总 | 解码 | 合成（提/等/询/拷/传/域） | 编码 | 码率 / 大小 | 帧数 |
|---|---|---|---|---|---|---|---|
| 46 1080p | `gpu-rgba-external` | 6243ms | 2727 | 1561（1005/556/0/0/724/0） | 740ms | 24.91Mbps / 11.9MB | 120/120 |
| 45 4K | `gpu-rgba-external` | 8086ms | 3420 | 1829（1007/822/0/0/664/0） | 1534ms | 38.98Mbps / 18.6MB | 120/120 |

- 两档的 `diag.txt` 各有 120 条 `: pushed`，0 条 `PANIC`；`render_video_slice` 的 `external` 分支在收尾强制 `encoder.written() == frames`，两档都过。
- 输出用 FFmpeg 全解码核对：45 为 3840×2160 / 30fps / 120 帧 / 4.00s；46 为 1920×1080 / 30fps / 120 帧 / 4.00s。

## 五、同机 A/B 账本（v29，热机同轮）

| 入口 | 路径 | 总 | 解码 | 提交 | 等 GPU | 查询 | 拷贝 | 上传 | 编码 |
|---|---|---|---|---|---|---|---|---|---|
| 31 4K | `gpu-nv12-direct` | 5510 | 2491 | 759 | 9 | 8 | 1170 | 573 | 597 |
| 45 4K | `gpu-rgba-external` | 8086 | 3420 | 1007 | 822 | 0 | 0 | 664 | 1534 |
| 33 1080p | `gpu-nv12-direct` | 6525 | 4319 | 575 | 8 | 7 | 304 | 526 | 308 |
| 34 1080p | `gpu-nv12` | 6674 | 4362 | 581 | 250 | 7 | 244 | 532 | 463 |
| 46 1080p | `gpu-rgba-external` | 6243 | 2727 | 1005 | 556 | 0 | 0 | 724 | 740 |

把热噪声（解码）从总时间里扣掉，4K：读回 3019ms vs 外部 4666ms（+1.65s）；1080p：读回 2206ms vs 外部 3516ms（+1.31s）。省下的拷贝是 1170/304ms，付出的却是等待 822/556ms + RGBA 编码 937/432ms + 外部输入槽查询 248/430ms，**当前配置下外部纹理严格更慢**。46 的总时间比 33 好看，只是因为当轮解码快了 1.6s，不能当成收益。

码流对照：

- 33 与 34 的 mp4 SHA256 完全相同（`e5b4d617…`），旧路径逐字节可比，回归没有发生。
- 45 与 31 不同（RGBA 直喂 vs NV12 直写，入口不同，属预期）；46 与 33 不同，同理。

## 六、下一步

1. **把 poll 流水化（第一优先，成本最低）**：`render_into` 返回 submission 后不立刻等，保留一帧在飞；下一帧解码/提交后再 `poll(Wait)` 并 push 上一帧。按本轮账本，4K 可回收约 800ms、1080p 约 550ms，且不改变码流。
2. **让 GPU 直接出 YUV 到外部缓冲**：把合成目标做成 R8（Y）+ R8G8（UV）两个外部纹理，共用同一块 NV12 输入缓冲；这样编码器不再做 RGBA→NV12（回收 937/432ms），外部纹理才可能整体转正。工程量大于第 1 项，先做 1 再评估。
3. **`begin_external_rgba` 的槽查询开销**：外部路径“提”比读回多 248/430ms，下一轮拆一下 `query_input` 的等待与 native buffer 获取。
4. **1080p 解码波动**（2727 vs 4319/4362ms）按 `docs/24` §八.2 单独证明，本轮不归因。
5. 10-bit、人眼对比仍按 `docs/24` 顺延。

## 七、改动文件

| 文件 | 改动 |
|---|---|
| `concat-render/src/gpu.rs` | `render_into` 两个错误域改为后进先出（先 Validation 后 OutOfMemory）+ 注释 |
| `concat-harmony/src/diag.rs` | 新增：panic hook + 阶段轨迹写 `<output>.diag.txt` |
| `concat-harmony/src/lib.rs` | `mod diag`；`ensure_logger` 安装 hook；`render_video_slice` 设报告并记录关键阶段；`ExternalRenderer::render` 加 `frame_index` 与逐帧轨迹 |
| `projects/AppScope/app.json5` | `versionCode 1000028` → `1000029` |

无 ArkTS 行为改动；45/46 的入口与参数保持 v27 原样。

## 八、复现命令

```powershell
# 引擎
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

# HAP（全清，hvigor 增量不可信）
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

# 基准页 → 滚到 45/46 → 46 先、45 后；再跑 31/33/34
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..5 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 300; Start-Sleep -Milliseconds 400 }
.\drive.ps1 click "46 · 4K源缩1080p" 60
.\drive.ps1 click "45 · 4K源" 90
.\drive.ps1 click "31 · 4K源" 70

# 证据
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/rate-4k-external-cbr40.diag.txt" r22-4k-external.diag.txt
& $hdc file recv "$base/rate-1080-external.diag.txt" r22-1080-external.diag.txt
# 帧数核对（本机用 imageio_ffmpeg 的 ffmpeg）
$ff = python -c "import imageio_ffmpeg;print(imageio_ffmpeg.get_ffmpeg_exe())"
& $ff -hide_banner -i r22-4k-external.mp4 -map 0:v -f null - 2>&1 | Select-String "frame="
```

## 九、证据清单

| 证据 | 位置 |
|---|---|
| 修复前首帧 panic 原文（v28 复现） | `port/testdata/r22/panic-first-frame.txt` |
| 4K / 1080p 外部纹理逐帧轨迹（各 120 条 pushed，无 panic） | `port/testdata/r22/rate-4k-external.diag.txt`、`rate-1080-external.diag.txt` |
| 五个入口的运行摘要 | `port/testdata/r22/rate-rate-4k-external-cbr40.txt`、`rate-rate-4k-direct-cbr40.txt`、`rate-rate-1080-external.txt`、`rate-rate-1080-direct.txt`、`rate-rate-1080-old.txt` |
| 构建日志 | `port/testdata/r22/build.txt` |
| HAP / `.so` / 五个 mp4 的 SHA256 | `port/testdata/r22/sha256.txt` |
