# 第二十七轮：读回路径的行跨距与 5.5MiB 分界

> 日期：2026-11-25 · 承接 `docs/30` §六.4、§十二
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000037`（v37）；引擎与 HAP 同轮
> 完整账本：`port/testdata/r29/results.txt`、`port/testdata/r29/sha256.txt`

## 一、结论

- **2.7K 的哈希差异查清了，方向与 docs/30 §12.3 的判断相反**：不是"直出在非整跨距宽度上的缺陷"，而是**读回直写的缺陷**。v36 的 2.7K 读回码流逐帧整幅斜切——编码器按自己槽的 2752 字节跨距读行，读回却按 2704 的画面宽紧凑铺行，于是每一行右移 48 字节。
- **证据是画面本身**：读回与直出解码帧的 PSNR 只有 **y 7.26 / u 6.03 / v 5.65（平均 6.73dB）**，两幅不是同一画面；r28 的 `rate-2k7-direct.mp4` 在 2.0s 处是满屏斜线，而直出帧与 4K 源缩放后的参考帧逐像素一致。v36 判"直出哈希不对"时，把坏的那条当成了基线。
- **修复落在编码器写入侧**：NV12 的三条写入路径（读回直写、GPU 平面读回、紧凑 Vec）统一按输入槽的真实 stride 写，填充列写 0；push 的字节数改为 `stride × height × 3 / 2`。修复后 **2.7K 读回两趟、直出、自动档与 v36 直出的五份码流逐字节相同**（`26d07d11…`），PANIC 0。
- **分界从 6MiB 降到 5.5MiB**：1440p（5.27MiB）继续读回，2.7K（5.88MiB）改走直出，2880（6.67MiB）与 4K 不变。2.7K 自动档现在报 `gpu-nv12-external-pipelined-auto-drain4-planes125`，结构耗时 1397.6ms，对读回 1671ms 少 **273ms（16%）**。
- **整跨距尺寸零回归**：1080p（1920）、1440p（2560）、4K（3840）的输入槽 stride 就等于画面宽，修复对它们不产生任何字节差异——4K 自动/读回仍是 `f27c7d0f…`，1080p 自动仍是 `e5b4d617…`，1440p 自动仍是 `0cf7209e…`，2880 自动仍是 `b79c3bd2…`。
- **非整跨距的读回要付一点新成本**：2.7K 的"拷"从 v36 的 487ms 涨到 593–621ms（+0.9~1.1ms/帧），因为目的地带 48 字节行填充，逐行跨距写并清填充列。自动档在 2.7K 改走直出后，这笔钱不再进入生产路径。
- **旧入口同样修好了**：新增 67 号（`renderClip` 默认入口、planar 非直写、2.7K）在 v36 会斜切，现在 120 帧全解码、画面正确，diag 记录 `pitch 2752 (48 bytes of row padding)`。

## 二、怎么做的

### 2.1 先量跨距，再写行

`concat-media::encode::oh::Encoder` 在第一次推 NV12 时问一次输入槽的 `OH_NativeBuffer_GetConfig().stride` 并缓存；返回 0 时退回画面宽（旧行为）。它同时校验 `stride ≥ width` 且为偶数（UV 成对），否则报错而不是写坏画面。

`push_rows` 的行拷贝从"按画面宽紧凑累加"改为"按跨距定位"：

```
dst[plane_at + row × pitch .. + row_bytes] ← 源行
若 row_bytes < pitch：dst[... + row_bytes .. + pitch] = 0
plane_at += pitch × rows
```

push 的 size 从 `width × height × 3 / 2` 改为 `pitch × height × 3 / 2`。填充列写 0 是与 GPU 直出的 Y 平面对齐；UV 的填充在直出里是边缘复制（`fs_nv12_uv` 的 clamp），两条路的码流仍逐字节相同——这一点反过来证明编码器不把填充列写进码流。

### 2.2 三条 NV12 写入路径收口

| 入口 | 原来的写法 | 现在 |
|---|---|---|
| 读回直写 `write_rows` | 紧凑累加 | 按 pitch 逐行，含填充 |
| GPU 平面读回 `write_planes` | `push_parts` 紧凑拼接 | 合成两条 `PlaneRows` 后走 `write_rows` |
| 紧凑 Vec `write` | `push_parts` | 拆成 luma/chroma 后走 `write_planes` |

RGBA 路径（`write_rgba` / `push_parts`）没有动。

### 2.3 分界 5.5MiB

`AUTO_DIRECT_BYTES` 从 `6 × 1024 × 1024` 改为 `5_767_168`（5.5MiB）。docs/30 §12.2 的中间档账本说明 6MiB 把 2.7K 误判到读回侧：2.7K 直出比读回少 167ms（11%），而 1440p 的直出优势在 64ms（4.5%，接近趟次方差）以内。降阈值后 1440p 仍读回，2.7K 起直出。

diag 在每趟结束时多打一行：

```
nv12 input pitch 2752 for 2704x1520 (slot 1, 48 bytes of row padding)
```

### 2.4 新增 67 号入口

`renderClip` 默认入口（planar、非直写）是 v36 另一条会在 2.7K 斜切的路径。Index.ets 新增 67 号把它固定到 2.7K / 120 帧，用来覆盖 `write_planes` 的改动；这条入口没有码率参数（VBR），只做画面与解码校验，不与 CBR 码流比哈希。

## 三、真机账本（v37，各 120 帧）

列名沿用 docs/30：合=合成、编=编码、push=交回+读包，`合+编+push` 为结构耗时。

### 3.1 自动选路（diag 原文）

| 档位 | 尺寸 | 字节/帧 | MiB | 选路 | 跨距 |
|---|---|---|---:|---|---|
| 1080p | 1920×1080 | 3,110,400 | 2.966 | `gpu-nv12-direct-auto` | 1920（0 填充） |
| 1440p | 2560×1440 | 5,529,600 | 5.273 | `gpu-nv12-direct-auto` | 2560（0 填充） |
| 2.7K | 2704×1520 | 6,165,120 | 5.880 | `gpu-nv12-external-pipelined-auto-drain4-planes125` | 2752（48 填充） |
| 2880 | 2880×1620 | 6,998,400 | 6.674 | `gpu-nv12-external-pipelined-auto-drain4-planes125` | — |
| 4K | 3840×2160 | 12,441,600 | 11.87 | `gpu-nv12-external-pipelined-auto-drain4-planes125` | — |

### 3.2 结构耗时

| 档位/入口 | 通路 | 总 | 解 | 合 | 编 | push | 合+编+push | 拷 |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 2.7K 63 run1 | 读回直写 | 5077 | 2563 | 1334 | 453 | — | 1787 | 621 |
| 2.7K 63 run2 | 读回直写 | 4678 | 2524 | 1246 | 425 | — | 1671 | 593 |
| 2.7K 64 | 外部直出 | 4479 | 2477 | 867 | 348 | 174.74 | 1389.74 | — |
| 2.7K 59 auto | 外部直出（自动） | 6297 | 3878 | 842 | 364 | 191.55 | 1397.55 | — |
| 1440p 58 auto | 读回直写（自动） | 4778 | 2606 | 1263 | 405 | — | 1668 | 575 |
| 2880 60 auto | 外部直出（自动） | 4553 | 2460 | 929 | 359 | 186.57 | 1474.57 | — |
| 4K 52 auto | 外部直出（自动） | 4368 | 2316 | 883 | 395 | 199.71 | 1477.71 | — |
| 4K 31 run1 | 读回直写 | 5522 | 2510 | 1925 | 578 | — | 2503 | 1188 |
| 4K 31 run2 | 读回直写 | 5377 | 2979 | 1211 | 338 | — | 1549 | 729 |
| 1080p 53 auto | 读回直写（自动） | 4062 | 2316 | 965 | 303 | — | 1268 | 335 |

单位 ms。`总` 列的绝对值仍被解码方差打散（2.7K 解 2477–3878ms），只看结构列。

- 2.7K：直出 1389.7 对读回 1671（run2），少 **281ms（17%）**；自动档 1397.6 对 1787（run1），少 389ms。
- 4K：直出 1477.7 对读回 **1549–2503（两趟）**，少 72–1025ms。v36 的读回是 2201–2289（docs/30 §10.3），与慢的那趟同量级；两趟读回的"拷"从 729 摆到 1188ms，热态/内存带宽的方差比通路差还大。直出至少在最快的一趟读回上也不慢。
- 1440p/1080p 仍读回，2880/4K 仍直出，分界与预期一致。

### 3.3 非整跨距的拷贝成本

2.7K 的"拷"为 593/621ms，对 v36 的 487ms 多 106–134ms。原因不是清 0 的 73KB，而是目的地按 2752 跨距写、源按 2816 跨距读，逐行拷贝从顺序流变成两段跨距流。跨距等于画面宽的尺寸（1080p/1440p/4K）没有这笔结构性开销，但拷贝本身受热态影响很大：4K 两趟 729/1188、2.7K 两趟 593/621、1080p 335、1440p 575。2.7K 自动档改走直出后，这笔成本不再影响生产路径。

### 3.4 push 五段（diag）

| 入口 | 取缓冲 | 写 attr | 校验 native | 交回 | push 调用 | drain | 合计 | 每帧 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 2.7K 59 auto | 2.19 | 0.08 | 0.39 | 87.42 | 90.18 | 101.37 | 191.55 | 1.60 |
| 2.7K 64 显式 | 2.23 | 0.09 | 0.41 | 79.24 | 82.08 | 92.66 | 174.74 | 1.46 |
| 2880 60 auto | 2.30 | 0.09 | 0.44 | 81.67 | 84.61 | 101.96 | 186.57 | 1.55 |
| 4K 52 auto | 2.19 | 0.08 | 0.39 | 79.95 | 82.73 | 116.98 | 199.71 | 1.66 |

批量 drain（每 4 帧）沿用 v33，四段手续仍是零钱，push 合计 1.5–1.7ms/帧。

## 四、根因：48 字节一行，整幅斜切

编码器的输入槽不是按画面宽分配的：2704 宽在 64 字节对齐下拿到 **2752** 的 stride（`2704 + 48`），容量 6,275,072。它读每一行时用 stride 定位，用 width 裁图。读回路径原来把 2704 字节的行紧挨着写（`dst[at..at+2704]`，`at += 2704`），于是第 n 行比编码器预期早 48n 字节，画面越往下越向右偏——r28 那张满屏斜线就是这么来的。

这也是为什么 v36 改 push 的字节数（`width*height*3/2` → `stride*height*3/2`）没有改变哈希：错的不是交回去的长度，是写进去的行距。修复必须发生在写行的那一步。

直出路径不受影响：它导入 native buffer 时就用 `config().stride` 建 Y 纹理（docs/30 §11），本来写的就是带填充的行。于是修复后的读回与直出逐字节相同。

## 五、码流与回归

| 输出 | SHA256（前 16） | 同轮对照 |
|---|---|---|
| 2.7K 读回 run1 | `26d07d11f04f12e0` | 与直出、自动、v36 直出全同 |
| 2.7K 读回 run2 | `26d07d11f04f12e0` | 同上 |
| 2.7K 直出 64 | `26d07d11f04f12e0` | — |
| 2.7K 自动 59 | `26d07d11f04f12e0` | — |
| 1440p 自动 58 | `0cf7209e272780b8` | 与 r28 相同 |
| 2880 自动 60 | `b79c3bd28c5fadb0` | 与 r28 相同 |
| 4K 自动 52 | `f27c7d0f5bcfb7e8` | 与 v33/v34/r28 相同 |
| 4K 读回 31 | `f27c7d0f5bcfb7e8` | 两趟同哈希，与 4K 自动相同 |
| 1080p 自动 53 | `e5b4d617c1b930f5` | 与 v34 相同 |
| 2.7K 旧入口 67 | `50b46f59e7ad01a9` | 默认 VBR 入口，仅画面校验 |

- 修复后 2.7K 的读回与直出**逐字节相同**：像素、PTS、SPS/VUI（全范围标记）一致。
- FFmpeg 全解码 r29 全部十一份 mp4：120 帧 / 4.00s，PANIC 0，err 0。
- 67 号（默认入口、planar 非直写）画面无斜切；该入口在 v36 同样会斜切，这次一并修好。
- 4K 自动/读回、1080p 自动、1440p 自动、2880 自动的码流与 v36 逐字节相同，证明整跨距路径零扰动。
- 设备版本核对：`bm dump -n com.concutharmony.editor` → `versionCode 1000037`。

## 六、下一步

> **承接（v38 / docs/32）**：第 1 项**关闭**——读回不可能变成顺序流：编码器槽按 64 字节对齐（`ceil(w/64)*64`），wgpu 读回按 256（`ceil(w/256)*256`），两者只在宽度落进 `(256k-64, 256k]` 时相等，属尺寸属性而非代码可改；实测 1920→1920/2048、1928→1984/2048、2000→2048/2048。第 3 项**已完成**：2000×1200 与 1928×1088 的读回与直出码流逐字节相同（`9f940c75…`、`97d02dab…`），画面无斜切。

1. **把非整跨距的读回拷贝再压回去**：让 GPU 的 NV12 读回目标直接按编码器 stride 建（或按 64 字节对齐），读回即可顺序写；当前 2.7K 多付 0.9–1.1ms/帧。若保持现状，2.7K 自动档已走直出，不影响生产。
2. **Y/UV 单次 compute dispatch**（docs/30 §11.3）：双纹理 1.25 倍 pass 只快 1.2%，第二个 pass 的固定开销是主项；一次 dispatch 写两块 storage texture 可再评估。
3. **其它非整跨距宽度抽查**：如 2000×1200（stride 2048）、1928×1088，确认修复与 `write_planes` 在更小的填充量下同样正确。
4. 10-bit、人眼对比、1080p 解码波动按 docs/24 顺延。

## 七、改动文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-media/src/encode/oh.rs` | `Encoder` 增 `nv12_pitch`/`nv12_pitch_slot` 与 `nv12_pitch(index)`；`push_rows` 按跨距写行并清填充；`write_planes`/`write(Vec NV12)` 统一走 `write_rows`；`nv12_pitch_seen()` |
| `port/engine/crates/concat-media/src/encode.rs` | 转发 `nv12_pitch_seen()` |
| `port/engine/crates/concat-harmony/src/lib.rs` | `AUTO_DIRECT_BYTES` 6MiB → 5.5MiB；diag 增 `nv12 input pitch`；注释同步 |
| `projects/entry/src/main/ets/pages/Index.ets` | 59 文案改"应选直出"；新增 67 号；标题 v37 |
| `projects/AppScope/app.json5` | `1000036` → `1000037` |
| `port/testdata/r29/` | 十一份码流、diag、摘要、对比帧、`results.txt`、`sha256.txt`、截图、版本与构建日志 |

## 八、复现命令

```powershell
# 引擎（增量 9s，全量 ~1m35s）
$env:PATH = "C:\Users\iifzx\.cargo\bin;D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;$env:PATH"
cd D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\release\libconcat_harmony.so ..\..\projects\entry\libs\arm64\ -Force

# HAP（全清；~1m20s）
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

# 基准页 → 63 → 59 → 58 → 60 → 52 → 53 → 31 → 64 → 63 → 67 → 31
cd ..\port\tools
.\drive.ps1 click "基准页" 4
1..6 | ForEach-Object { & $hdc shell uitest uiInput swipe 1400 1650 1400 400 300; Start-Sleep -Milliseconds 400 }
.\drive.ps1 click "63 · 对照：2.7K·读回直写" 30
.\drive.ps1 click "59 · 自动出口：2.7K" 30
.\drive.ps1 click "58 · 自动出口：1440p" 30
.\drive.ps1 click "60 · 自动出口：2880" 30
.\drive.ps1 click "52 · 自动出口：4K" 30
.\drive.ps1 click "53 · 自动出口" 30
.\drive.ps1 click "31 · 4K源" 30
.\drive.ps1 click "64 · 对照：2.7K·外部NV12直出" 30
.\drive.ps1 click "63 · 对照：2.7K·读回直写" 30
.\drive.ps1 click "67 · 2.7K" 30
.\drive.ps1 click "31 · 4K源" 30

# 证据（每趟在下一趟覆盖同名文件前取回；31 的第二趟另存 run2）
$base='/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
& $hdc file recv "$base/rate-2k7-direct.diag.txt" ..\testdata\r29\rate-2k7-direct-run2.diag.txt
& $hdc file recv "$base/rate-2k7-direct.mp4" ..\testdata\r29\rate-2k7-direct-run2.mp4
& $hdc file recv "$base/rate-rate-4k-direct-cbr40.txt" ..\testdata\r29\rate-rate-4k-direct-cbr40-run2.txt

# 帧数与哈希
$ff = python -c "import imageio_ffmpeg;print(imageio_ffmpeg.get_ffmpeg_exe())"
& $ff -hide_banner -i ..\testdata\r29\rate-2k7-direct.mp4 -map 0:v -f null - 2>&1 | Select-String "frame="
Get-FileHash ..\testdata\r29\*.mp4 -Algorithm SHA256 | Select-Object Hash, Path
```

## 九、证据清单

| 证据 | 位置 |
|---|---|
| 2.7K 读回（修复后，两趟）、直出、自动 | `port/testdata/r29/rate-2k7-{direct,direct-run2,external-nv12,auto}.*` |
| 1440p / 2880 / 4K / 1080p 自动档 | `rate-1440-auto.*`、`rate-2880-auto.*`、`rate-4k-auto.*`、`rate-1080-auto.*` |
| 4K 读回基准（两趟） | `rate-4k-direct-cbr40.*`、`rate-4k-direct-cbr40-run2.*` |
| 2.7K 旧入口（67） | `rate-2k7-planar.*` |
| 斜切对照帧（v36 读回 / v37 读回 / 直出 / 源 / 67） | `inspect-direct-v36-sheared.png`、`inspect-direct-fixed.png`、`inspect-external.png`、`inspect-source.png`、`inspect-planar.png` |
| 哈希、版本、构建与截图 | `sha256.txt`、`device-version.txt`、`r29-engine-build.txt`、`r29.jpeg` |
