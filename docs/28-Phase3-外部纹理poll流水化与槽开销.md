# 第二十四轮：外部纹理 poll 流水化与槽开销拆分

> 日期：2026-11-25 · 承接 `docs/27` §六.1、§六.3
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000030`（v30）

## 一、结论

- **`poll(Wait)` 挪到下一帧开头，"等 GPU"这一项基本归零**：4K 从 822ms 降到 27–31ms，1080p 从 556ms 降到 26–32ms；逐帧最大值 0.4ms（4K）/1.4ms（1080p），即 120 帧里没有一帧真的等过设备。同轮对照组（47/48，提交即等）复现了旧数字 819/830ms 与 540/541ms，说明省下的就是这一项，不是热噪声。
- **流水化还顺带消掉了 push 的编码器背压**：4K 的 push 从 1146ms（diag 口径，旧行为）降到 552ms；同轮对照组 1286/1348ms 对新行为 1190–1235ms。原因很直接——推槽发生在下一帧解码之后，编码器早已把上一个缓冲吃掉，`push_native_buffer` 不再阻塞。
- **外部纹理从"严格更慢"变成"打平"**：只看合成+编码（解码不参与），4K 外部 1526–2317ms 对读回 2173/2174ms；1080p 外部 1273–1484ms 对读回 1232ms。`docs/27` 的 +1.3–1.6s 不复存在，冷态那一趟 4K（1526ms）甚至比读回快 30%。
- **但读回是"热的稳态"，外部是"摆的"**：两趟 4K 读回的 comp+enc 是 2174/2173ms，几乎不随热态动；外部在 1526–2317ms 之间摆 50%，因为它的成本压在编码器时钟上（RGBA→NV12 与 33MB/帧的上传）。**要让外部纹理真赚钱，仍然必须走 `docs/27` §六.2 的 GPU 直出 YUV**，本轮把这件事的前提（等待已归零）做完了。
- **槽查询不是那 248/430ms**（`docs/27` §六.3 的猜测被本轮实测否定）：`begin_external_rgba` 全部 120 帧的 `query_input` 等待合计 5–9ms，取 native buffer 1–2ms。"提"比读回多出来的部分主要是上传变宽（RGBA 33MB/帧 vs NV12 12MB/帧）与 `render_into` 每帧约 2ms 的固定开销（视图创建、目标校验、两次错误域），后者留给下一轮拆。
- **码流一个字节没变**：4K 外部五趟（三趟流水化 + 两趟立即等）SHA256 全等；1080p 流水化与立即等同为 `a92bea17…`；31/33 与 `docs/27` 的 `f27c7d0f…`/`e5b4d617…` 逐字节相同。流水化只改时序，不改像素与 PTS。

## 二、流水化怎么做的

`ExternalRenderer` 现在留一帧在飞（`PendingExternal`：槽号、native 指针、容量、`SubmissionIndex`），每帧的次序变成：

```text
frame N:  解码 → [settle: 等 N-1 的 submission，push 槽 N-1] → begin 槽 N → import/wrap → render_into → 记下 pending = N
frame N+1: 解码 → [settle: 等 N 的 submission，push 槽 N] → ...
收尾:     flush(): 等最后一帧、push
```

两个关键点：

1. **先结账、再占槽**。旧次序是"占槽 → 提交 → 当场等 → 推"，下一次 `query_input` 往往撞上编码器还没消化的输入缓冲，于是 `query_input(WAIT_US=2ms)` 空转几轮——这正是旧路径"提"偏高的来源之一。新次序把 push 放在占槽之前，槽几乎总是立刻到手（实测 5–9ms/120 帧）。
2. **`poll(Wait)` 只此一处**。等待落在下一帧的开头，前后各有一次解码（4K 约 17–45ms/帧、1080p 约 22–40ms），GPU 画上一帧的时间整个被盖住；因此逐帧最大等待只有 0.4ms，5s 超时一次都没碰到。

失败语义随流水化收紧了一处：**`settle`（poll/push）失败 = 那一帧已经丢在飞里**，文件必然少一帧且顺序有洞，所以直接报错终止，不再"重建合成器退回读回"。提交前的失败（`begin`/`properties`/`import`/`wrap`/`render_into`）仍退回读回——此时已推过的帧是连续的 0..N-1，读回补 N..119，文件仍然完整。这条边界写在 `ExternalRenderer::settle` 的注释里。

对照组留了口子：`render_clip_external` 新增 `pipeline: bool`。45/46 传 true；47/48 传 false（提交即等，v29 的老行为），用来同轮对照。

## 三、真机账本（v30，热机同轮，各 120 帧）

同轮样本按"45 → 47 → 45 → 47 → 31 → 45 → 31 → 45"与"46 → 48 → 46 → 48 → 33 → 46"交替跑，下表按通路归并。列名沿用 docs/23–27：合=合成、提=合成里的交帧、等=等 GPU、传=上传、编=编码（含 EOS 收尾）。

### 3.1 4K（3840×2160）

| 入口 | 路径 | 总 | 解码 | 合 | 提 | 等 | 槽 | 传 | 编 |
|---|---|---|---|---|---|---|---|---|---|
| 45 流水化-1 | `gpu-rgba-external-pipelined` | 4500 | 2139 | 789 | 762 | 27 | 5+1 | 490 | 737 |
| 45 流水化-2 | 同上 | 9097 | 5018 | 1071 | 1040 | 31 | 6+1 | 705 | 1190 |
| 45 流水化-3 | 同上 | 8918 | 4865 | 1047 | 1017 | 30 | 6+1 | 681 | 1225 |
| 45 流水化-4 | 同上 | 9046 | 4926 | 1082 | 1053 | 29 | 6+1 | 724 | 1235 |
| 47 立即等-1 | `gpu-rgba-external` | 10887 | 5627 | 1785 | 966 | 819 | 8+2 | 630 | 1348 |
| 47 立即等-2 | 同上 | 10482 | 5388 | 1778 | 948 | 830 | 8+2 | 620 | 1286 |
| 31 读回-1 | `gpu-nv12-direct` | 7200 | 4059 | 1581 | 654 | 8 | 0+0 | 482 | 593 |
| 31 读回-2 | 同上 | 7434 | 4201 | 1566 | 621 | 8 | 0+0 | 510 | 607 |

### 3.2 1080p（1920×1080）

| 入口 | 路径 | 总 | 解码 | 合 | 提 | 等 | 槽 | 传 | 编 |
|---|---|---|---|---|---|---|---|---|---|
| 46 流水化-1 | `gpu-rgba-external-pipelined` | 5546 | 2689 | 965 | 932 | 32 | 6+1 | 680 | 519 |
| 46 流水化-2 | 同上 | 5083 | 2704 | 926 | 895 | 31 | 5+1 | 649 | 468 |
| 46 流水化-3 | 同上 | 6591 | 3970 | 848 | 822 | 26 | 5+1 | 578 | 425 |
| 48 立即等-1 | `gpu-rgba-external` | 8632 | 4893 | 1422 | 881 | 541 | 8+2 | 611 | 540 |
| 48 立即等-2 | 同上 | 6114 | 2958 | 1540 | 1000 | 540 | 9+2 | 721 | 517 |
| 33 读回-1 | `gpu-nv12-direct` | 6645 | 4406 | 916 | 597 | 8 | 0+0 | 545 | 316 |

（`槽` 一列是“等槽 query_input + 取 native buffer”，只有外部路径有。）

### 3.3 扣掉解码看合成+编码

| 通路 | comp+enc（4K） | comp+enc（1080p） |
|---|---|---|
| 外部 流水化 | 1526 / 2261 / 2272 / 2317 | 1273 / 1394 / 1484 |
| 外部 立即等 | 3133 / 3064 | 1962 / 2057 |
| 读回（31/33） | 2174 / 2173 | 1232 |

- 4K：流水化把外部从 3.1s 压到 2.26–2.32s（冷态 1.53s），读回稳定在 2.17s。
- 1080p：从 2.0s 压到 1.27–1.48s，读回 1.23s。
- 方差都在解码与编码器时钟上，`总` 列的绝对值不可直接比；`等`/`槽`/`push` 三项是结构性的，可以逐项比。

### 3.4 逐帧轨迹（`<output>.diag.txt` 解析）

| 轨迹 | 帧数 | 等 GPU 合计 | 单帧最大 | push 合计 |
|---|---|---|---|---|
| 4K 流水化-1 | 120 | 27.0ms | 0.4ms | 552.3ms |
| 4K 立即等-1 | 120 | 818.6ms | 9.7ms | 1146.0ms |
| 1080p 流水化-1 | 120 | 33.9ms | 1.4ms | 405.0ms |
| 1080p 立即等-1 | 120 | 541.2ms | 6.2ms | 432.5ms |

`settled on arrival` 出现 119 次 + 收尾 `flush` 一次 = 120 次 push 每趟；`PANIC` 0 次。轨迹每行 `sync_data()` 的 I/O 也计在里面，而报告的"编"还多一段 `encoder.finish()` 的 EOS 收尾（4K 约 185ms、1080p 约 114ms），所以 diag 的 push 合计（552）比报告的"编"（737）小，两套口径不能直接对减。

## 四、槽开销拆分：否掉 `docs/27` §六.3 的猜测

`docs/27` 把外部路径"提"比读回多的 248/430ms 记在了"外部输入槽查询"上。本轮在 `concat-ohcodec` 里把 `begin_external_rgba` 拆成两段：

- `slot_query_ns`：`query_input(2ms)` 的循环，含被 TryAgain 打发的轮次；
- `slot_native_ns`：`input_native_buffer` + `input_capacity`。

实测（120 帧合计）：4K 5–6ms + 1ms，1080p 5–6ms + 1ms。**槽查询不是差额来源**。差额实际在：

1. **上传变宽**：外部喂 33MB/帧（4K）RGBA，读回喂 12MB/帧 NV12；4K 热态 705/724 vs 482/510（+195–214ms），1080p 578/680 vs 545（+33–135ms）。
2. **`render_into` 每帧固定开销**：1080p 的"提"比读回多 225–335ms，扣掉上传（33–135）与槽（6），还剩约 200ms，即 1.7ms/帧——外部纹理视图每帧新建、目标校验、两次错误域 `pop` 都在这一段里。这一项下一轮单独拆。

## 五、码流与回归

| 输出 | SHA256（前 16） | 与 `docs/27` 同路径 |
|---|---|---|
| 4K 外部 流水化 ×3 / 立即等 ×2 | `904dffc83487ffae` | 相同（`904dffc8…`） |
| 1080p 外部 流水化 ×3 | `a92bea1703f820c4` | 相同（`a92bea17…`） |
| 1080p 外部 立即等 ×1 | `a92bea1703f820c4` | 与流水化同为一份 |
| 4K 读回（31）×2 | `f27c7d0f5bcfb7e8` | 相同（`f27c7d0f…`） |
| 1080p 读回（33） | `e5b4d617c1b930f5` | 相同（`e5b4d617…`） |

- 4K 外部三趟流水化 + 两趟立即等的 mp4 **逐字节相同**：流水化不改码流，只改"什么时候等"。
- 1080p 流水化与立即等同样逐字节相同。
- 31/33 与上一轮同路径同哈希：读回通路没有回归。
- FFmpeg 全解码核对：4K 3840×2160 / 30fps / 120 帧 / 4.00s；1080p 1920×1080 / 30fps / 120 帧 / 4.00s；外部与读回两路一致。

## 六、下一步

1. **GPU 直出 YUV 到外部缓冲（第一优先，收益最大）**：合成目标改成 R8（Y）+ R8G8（UV）两块外部纹理，共用同一个 NV12 输入缓冲（两个 plane 的 offset 由 `OH_NativeBuffer` 的布局决定）。这一步能同时砍掉 RGBA 上传（4K 490–724ms）与编码器的 RGBA→NV12（737–1235ms）。按本轮账本，4K 外部 comp+enc 有望落到 700–1100ms，比读回的 2173ms 快一倍以上；1080p 同理。
2. **拆 `render_into` 的每帧固定开销**（约 1.7–2ms/帧）：纹理视图缓存（按槽号缓存 `TextureView` 而不是每帧新建）、目标校验前置到建场时、错误域只在头几帧开。
3. **热态方差要单独量**：外部路径的 submit/encode 随 SoC 状态摆 50%，读回几乎不动（2174/2173）。按 `docs/24` §八.2 的办法，固定一段连续导出、记录频率档位或至少记录前后两趟同入口的比值；在此之前，跨轮的绝对值不要再互相比。
4. 1080p 解码波动（2689–3970ms 同轮内）、10-bit、人眼对比仍按 `docs/24` 顺延。

## 七、改动文件

| 文件 | 改动 |
|---|---|
| `concat-render/src/gpu.rs` | 未改（`render_into` 沿用 v29 的后进先出错误域） |
| `concat-media/src/encode/oh.rs` | `begin_external_rgba` 拆 `slot_query_ns`/`slot_native_ns` 两段累计；`slot_ns()` |
| `concat-media/src/encode.rs` | `Encoder::external_slot_ns()` |
| `concat-harmony/src/lib.rs` | `PendingExternal` + `ExternalRenderer::{settle, flush}`；`render` 改为流水化次序（`pipeline` 为假时保持旧次序）；`render_video_slice` 新增 `external_pipeline`，收尾 `flush`；`RenderStats` 新增 `composite_slot_ms`/`composite_slot_native_ms`；`render_clip_external` 新增 `pipeline` 形参；`path` 增加 `gpu-rgba-external-pipelined` |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `RenderStats` 两个新字段；`renderClipExternal` 十个形参 |
| `projects/entry/src/main/ets/pages/Index.ets` | `runRateDirect(..., pipeline)`；45/46 传 true、47/48 传 false；报告行加 `槽 X+Y` |
| `projects/AppScope/app.json5` | `versionCode 1000029` → `1000030` |

## 八、复现命令

```powershell
# 引擎（1m40s）
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

# HAP（全清，hvigor 增量不可信；1m28s）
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

# 基准页 → 滚到 45/46/47/48；按 45→47→45→47→31→45→31→45、46→48→46→48→33→46 交替
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..5 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 300; Start-Sleep -Milliseconds 400 }
.\drive.ps1 click "45 · 4K源·H" 15
.\drive.ps1 click "47 · 对照" 15
.\drive.ps1 click "31 · 4K源" 15
.\drive.ps1 click "46 · 4K源缩1080p" 15
.\drive.ps1 click "48 · 对照" 15
.\drive.ps1 click "33 · 4K源缩1080p" 15

# 证据
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/rate-rate-4k-external-cbr40.txt" r23/rate-4k-external-pipe-1.txt
& $hdc file recv "$base/rate-4k-external-cbr40.diag.txt" r23/rate-4k-external-pipe-1.diag.txt
& $hdc file recv "$base/rate-4k-external-nowait.diag.txt" r23/rate-4k-external-nowait-1.diag.txt
# 帧数与哈希（本机 ffmpeg 取 imageio_ffmpeg）
$ff = python -c "import imageio_ffmpeg;print(imageio_ffmpeg.get_ffmpeg_exe())"
& $ff -hide_banner -i r23/rate-4k-external-pipe-1.mp4 -map 0:v -f null - 2>&1 | Select-String "frame="
Get-FileHash r23/*.mp4 -Algorithm SHA256 | Select-Object Hash, Path
```

## 九、证据清单

| 证据 | 位置 |
|---|---|
| 4K 流水化四趟 / 立即等两趟的运行摘要 | `port/testdata/r23/rate-4k-external-pipe-1..4.txt`、`rate-4k-external-nowait-1..2.txt` |
| 1080p 流水化三趟 / 立即等两趟 | `port/testdata/r23/rate-1080-external-pipe-1..3.txt`、`rate-1080-external-nowait-1..2.txt` |
| 4K/1080p 读回基准 | `port/testdata/r23/rate-4k-direct-1..2.txt`、`rate-1080-direct-1.txt` |
| 逐帧轨迹（120 次 push、0 次 PANIC、119 次 settled） | 同目录 `*.diag.txt` |
| 码流（4K 外部 ×5、1080p 外部 ×4、31 ×1、33 ×1） | 同目录 `*.mp4` |
| HAP / `.so` / 各 mp4 的 SHA256 | `port/testdata/r23/sha256.txt` |
| 设备版本核对 | `bm dump -n com.concutharmony.editor` → `versionCode 1000030` |
