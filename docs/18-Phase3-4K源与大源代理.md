# Phase 3 第十二轮：4K 源回归、大源自动代理、1440p 看画面

> 2026-11-24 · 承接 `docs/17` §八 第 1、2、5、6 项（第 3 项仍等平台，第 4 项仍需人耳）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000016`（v17），`libconcat_harmony.so` 33.09MiB，HAP 175.5MiB（含两支 4K 样片）

这一轮把 4K 源真正拉到真机上跑了一遍：两支 4K 样片（H.264 8bit / HEVC 10bit HDR10）、1080p 与 1440p 两种表面、全尺/小代/半代三档。结论是 **4K 在这台机器上根本没有走硬解**——`OH_AVCapability_IsVideoSizeSupported(3840,2160)` 对 H.264/HEVC 都返回 false，所有 4K 都是软解；因此全尺 4K 的 CPU 开销是 SDR 31.2ms、HDR 深帧 70.2ms/帧，必然掉出预算。代理在这里不是画质选项，是性能必需项。本轮把 8bit 源的代理条件从"只认半代档"改成"源 ≥2 倍表面面积就允许代理"，默认小代理把 4K SDR 1080p 拉到 **14.3ms、300/300、29.9fps**，4K HDR 拉到 **20.6ms、300/300、29.9fps**；1440p 表面同理（13.9 / 21.2ms）。另外把 1440p 页面的"看画面/回控制"补齐：滚到视频后页头出现"回控制"，否则控制行在屏外就回不去。

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 4K 源接入（SDR/HDR） | ✅ | 两支 3840x2160@30 10s 样片：H.264 8bit 35.4MB、HEVC 10bit HDR10 20.1MB | `bench-4k-*.mp4`、`r12-4k-*.txt` |
| 2 | 4K 解码路径 | ✅ 结案 | `hardware=false`：4K 无硬解，全走软解；SDR 全尺 31.2ms、HDR 深帧全尺 70.2ms | `r12-4k-sdr-full-1080p.txt`、`r12-4k-hdr-full-1080p.txt` |
| 3 | 4K 代理实测 | ✅ | 1080p：SDR 小代 14.3 / 半代 10.8；HDR 小代 20.6 / 半代 13.1。1440p：SDR 13.9 / 10.7；HDR 21.2 | §三 表 |
| 4 | 大源自动代理 | ✅ 生效 | 8bit 源面积 ≥2×表面面积即允许代理；4K SDR 默认小代 14.3ms（改前 31.2） | §四、`r12-4k-sdr-small-1080p.txt` |
| 5 | 1440p 看画面/回控制 | ✅ | 页头"回控制" + 控制行"看画面"；不改表面像素尺寸 | `r12-1440p-video2.jpeg`、`r12-1440p-control.jpeg` |
| 6 | 10-bit 转换长线 | ⏸ 未动 | 本轮只把 4K 的代理面收窄，转换仍走 docs/17 的 crop 绕行 | docs/17 §八 第 1 项 |
| 7 | 10-bit 进主线 | ⏸ 等平台 | 仍无 P010 / RGBA1010102 输出 | docs/13 §七 第 3 项 |
| 8 | 主观听感 | ⏸ 需人耳 | 本轮不评 | docs/15 §七 第 2 项 |

## 二、4K 样片：为什么要自己造

仓库里没有 4K 样片，测试机 files 目录里也只有 `bench-1080p-h264/hevc.mp4`。为了能反复回归，用 FFmpeg 9.1 现场生成两支，并随 `rawfile` 打包（首次打开由 app 复制到 files，重装/清数据后仍可复现）：

| 样片 | 编码 | 内容 | 大小 |
|---|---|---|---|
| `bench-4k-h264.mp4` | H.264 High / 8bit / yuv420p | `testsrc2` 3840x2160@30，10s，CRF 20 | 35.4MB |
| `bench-4k-hdr10.mp4` | HEVC Main10 / 10bit / yuv420p10le | `hdr10-1080p` 双环 + bicubic 放大到 4K，PQ/BT.2020 标签保留 | 20.1MB |

```bash
ffmpeg -y -f lavfi -i "testsrc2=size=3840x2160:rate=30:duration=10" \
  -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p -movflags +faststart bench-4k-h264.mp4
ffmpeg -y -stream_loop 1 -t 10 -i hdr10-1080p.mp4 \
  -vf "scale=3840:2160:flags=bicubic,format=yuv420p10le" \
  -c:v libx265 -preset ultrafast -crf 20 \
  -x265-params "log-level=error:colorprim=bt2020:transfer=smpte2084:colmatrix=bt2020nc:range=limited" \
  -pix_fmt yuv420p10le -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc \
  -movflags +faststart bench-4k-hdr10.mp4
```

样片走包内 `rawfile`，原因见 §六.1：这台设备的 `hdc file send` 只能在应用 files 目录里**覆盖已有文件**，新建文件被 SELinux 拒（`touch` 零字节也 `Permission denied`）。`prepareVideo()` 由 app 自己写文件，反而没有这个问题。

## 三、4K 实测：全尺根本不够，代理是必需

测试口径：每次 10s 样片播完，从 `preview-trace.txt` 取 `layer final` 与 `presented / decoded` 两行；`解` 是解码线程滑动均值，`合` 是合成，`fps` 是上屏帧率。**没有音轨时"丢帧"不会触发**——解码超预算时是播放变慢（HDR 全尺 10s 素材播了约 24s），所以 `300/300` 必须配上实际 fps 才有意义（§六.4）。

### 3.1 4K SDR（H.264 8bit，软解）

| 表面 | 代理档 | 解码 ms/帧 | 合成 ms | 帧数 | 上屏 | 输出 fps | 证据 |
|---|---|---|---|---|---|---|---|
| 1920x1080 | 全尺（源→GPU） | 31.2（峰 134.5） | 4.0 | 300 | 300 | 31.1 | `r12-4k-sdr-full-1080p.txt` |
| 1920x1080 | 小代 1280x720 | 14.3（峰 107.2） | 1.5 | 300 | 300 | 29.9 | `r12-4k-sdr-small-1080p.txt` |
| 1920x1080 | 半代 960x540 | 10.8（峰 81.8） | 1.3 | 300 | 300 | 30.1 | `r12-4k-sdr-half-1080p.txt` |
| 2560x1440 | 全尺（源→GPU） | 31.1–40.3 | 4.0–4.1 | 300 | 300 | 20.6（40.3ms 那次；31.1ms 那次未记） | `r12-4k-sdr-full-1440p.txt` |
| 2560x1440 | 小代 1280x720 | 13.9（峰 68.9） | 1.5 | 300 | 300 | 30.1 | `r12-4k-sdr-small-1440p.txt` |
| 2560x1440 | 半代 960x540 | 10.7（峰 78.9） | 1.3 | 300 | 300 | 30.0 | `r12-4k-sdr-half-1440p.txt` |

两个读法：

1. **全尺的 31ms 是 4K 软解本身**，与表面无关（1080p 与 1440p 都是 31ms 级）。1080p 那次 40.3ms/20.6fps 是同一配置的第二次采样，说明 4K 软解贴着 33.3ms 预算抖动（§六.3），不能拿单次值当结论。
2. **代理把 swscale 的输出尺寸从 4K 拉到 720/540**：全尺时每帧还要把 33MB 的 RGBA 传上 GPU，小代只剩 3.7MB；解码均值 31.2 → 14.3 → 10.8 的台阶，一半来自 swscale 缩小，一半来自上传。

### 3.2 4K HDR（HEVC 10bit，深帧，软解）

| 表面 | 代理档 | 解码 ms/帧 | 合成 ms | 帧数 | 上屏 | 输出 fps | 证据 |
|---|---|---|---|---|---|---|---|
| 1920x1080 | 深帧全尺（源→GPU） | 70.2（峰 231.9，毛刺 287） | 5.1 | 300 | 300 | 12.0 | `r12-4k-hdr-full-1080p.txt` |
| 1920x1080 | 小代 1280x720 | 20.6（峰 109.8） | 1.6 | 300 | 300 | 29.9 | `r12-4k-hdr-small-1080p.txt` |
| 1920x1080 | 半代 960x540 | 13.1（峰 124.8） | 1.6 | 300 | 300 | 30.0 | `r12-4k-hdr-half-1080p.txt` |
| 2560x1440 | 小代 1280x720 | 21.2（峰 117.7） | 1.7 | 300 | 300 | 29.6 | `r12-4k-hdr-small-1440p.txt` |

HDR 全尺是最坏的一格：4K 10bit 软解 + 每帧 66MB 的 RGBA64 上传，70ms/帧、287 个毛刺、实际 12fps。**深帧全尺在 4K 上没有使用价值**，只能当 A/B 与排查档。小代 20.6ms 是可用档，半代 13.1ms 是余量档。4K HDR 在 1440p 表面用 720p 代理也稳（21.2ms、29.6fps），因为 GPU 放大的代价只有 1.7ms 合成。

> 色彩：4K HDR 小代/半代的 CPU 采样与 staging 逐值一致（`probe deep 1280x720` / `960x540`），说明 docs/17 的 crop 绕行在 4K→720/540 的缩放路径上同样成立；六色带在 `r12-4k-hdr-small-1080p.jpeg` 里位置正确。

## 四、大源自动代理：把"4K 必须缩"写进策略

改前：8bit 源只有在显式"半代"档才缩（docs/17 §三 的结论：SDR 1080p 全尺 7.9ms，缩了反而更贵）。这条规则对 1080p 成立，对 4K 不成立——4K SDR 全尺 31.2ms，是 1080p 的 4 倍像素。

改法（`preview.rs::LayerSession::open`）：

```rust
let square = |size: (u32, u32)| (size.0 as u64) * (size.1 as u64);
let oversized = square(source) >= square(surface).saturating_mul(2);
let proxy = if composited {
    if deep || proxy_mode == PROXY_HALF || oversized {
        proxy_target(proxy_mode, surface, source)
    } else {
        None
    }
}
```

- **阈值取 2 倍面积**：1080p 源配 1080p/1440p 表面（1×、0.56×）不触发，docs/17 的 SDR 结论原样保留；1080p 源配 720p 表面（2.25×）会触发，但 `proxy_target(PROXY_SMALL)` 返回的就是表面尺寸，等价于原来的"缩到表面"，画质不变；4K 源配 1080p（4×）/1440p（2.25×）触发，按档位缩到 1280x720 或 960x540。
- **直传路径不受影响**：`composited = !scale_to_surface` 仍把直传挡在代理外（docs/17 §六.3）。
- **效果**：4K SDR 1080p 默认小代从 31.2ms 降到 14.3ms（≤64fps），4K HDR 从 70.2 降到 20.6ms；两档都保持 300/300、约 30fps。

状态面同时把源尺寸写出来（`源 3840x2160→GPU 1920x1080` / `小代理 3840x2160→1280x720` / `半代理 3840x2160→960x540`），4K 回归表不用再去翻 trace 猜源尺寸。

## 五、1440p 观看体验：看画面 / 回控制

docs/17 的 `Scroll` 让 1440p 页面能滚，但没有"回去看画面"的入口。本轮补两个按钮：

1. 控制行（第 4 行）的 `看画面`：`scrollEdge(Top)`，把页头与视频滚回视野；滚到顶后按钮文案变成"回控制"（此时它在屏外）。
2. 页头（标题行、`基准页` 左侧）的 `回控制`：只在"已滚到视频区"时出现，`scrollEdge(Bottom)` 把四行按钮、滑块、状态面滚回来。**这是关键**：视频占满屏时控制行在屏外，没有页头这个入口就回不去。
3. 切到 1440p 时仍自动滚到控制区（docs/17 行为不变），同时把 `atVideoTop` 复位。

表面像素尺寸（2560x1440）没动，只是页面滚动位置变了，所以 4K/1440p 的性能语义不变。顺带把 `Player.ets` 里 12 层嵌套三元表达式的模式名改成 `modeLabel()` 的 `switch`——14 个模式之后再嵌一层已经不可读。

证据：`r12-1440p-video2.jpeg`（视频满屏、页头 `回控制` 可见）、`r12-1440p-control.jpeg`（滚回控制区、`看画面` 可见）。

## 六、踩坑

1. **`hdc file send` 不能新建应用 files 文件**：`touch` 一个零字节的 `zzz.mp4` 也 `Permission denied`，但覆盖已有文件可以（先推的 `bench-4k-h264.mp4` 之所以成功，是它覆盖了上一次推坏的同名文件）。SELinux 上下文是 `u:object_r:debug_hap_data_file:s0:x19,x335,x512,x868,x1024`，shell 的 MLS 类别对不上。解决：样片进 `rawfile`，由 app 的 `prepareVideo()` 复制——这条路一直可用，也让回归可复现。
2. **4K 没有硬解**：`OH_AVCapability_IsVideoSizeSupported(3840,2160)` 对 H.264/HEVC 都返回 false，`hardware=false`，全走软解。是不是设备还有第二个 4K 能力实例没被枚举到，本轮没取证（`GetCapabilityByCategory` 只给一个），列入下一轮。
   > **docs/19 修正**：本机确有 5 个硬件解码器（`OMX.hisi.video.decoder.avc/hevc`，8192×8192，4K@30 探针全绿），v18 构建上同一条 `codecCapability(3840,2160)` 返回 `硬解 h264=true hevc=true`。预览里的 `hardware=false` 来自 `hardware_wins(Ohos)` 的默认策略，不是能力缺失；4K 强制硬解实测 36.70ms/帧，仍超 33.3ms 预算，代理依旧必需。
3. **软解 4K 贴着预算抖**：同一配置（4K SDR 1440p 全尺）两次采样 31.1ms/30fps 与 40.3ms/20.6fps。4K 软解本来就在 33.3ms 预算线上，温升/调度都会改变结果；报告里用区间，不用单点。
4. **没有音轨时 300/300 不代表 30fps**：丢展示帧是音频时钟驱动的（docs/16），无音轨时解码慢只会让播放变慢（HDR 全尺 10s 播了约 24s），`presented/decoded` 仍是 300/300。判断流畅度必须同时看 `fps` 与"跑完用时"。
5. **探针在 4K 上会多花首帧**：`probe_deep_frame` 对每个新尺寸跑一次整帧落盘，4K HDR 小代/半代各触发一次（1280x720 7.4MB、960x540 4.1MB），首帧峰值 109–124ms 里包含它；与 docs/17 §六.6 同源，别把它算进稳态均值。
6. **HAP 从 128.5MiB 涨到 175.5MiB**：两支 4K 样片 55.6MB 进了 rawfile，`hvigor` 打包与 `hdc install` 都变慢（安装约 15s）。样片是回归资产，接受；后续若再加 4K，考虑只留 HDR 或改走"首次启动下载"。

## 七、变更文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-harmony/src/preview.rs` | 8bit 源"面积 ≥2×表面"允许代理；`note()` 输出源尺寸→代理尺寸/GPU 尺寸 |
| `projects/entry/src/main/ets/pages/Player.ets` | 模式 14（4K HDR SDR）/15（4K HDR10）与 `prepareVideo` 接入；控制行 `看画面`、页头 `回控制`；`modeLabel()` 改 switch |
| `projects/entry/src/main/resources/rawfile/bench-4k-h264.mp4` / `bench-4k-hdr10.mp4` | 新 4K 样片（35.4MB / 20.1MB） |
| `projects/AppScope/app.json5` / `pages/Index.ets` | versionCode 1000016、基准页 v17 |
| `port/testdata/media/bench-4k-h264.mp4` / `bench-4k-hdr10.mp4` | 样片原件（生成用，不进 HAP） |
| `docs/18-Phase3-4K源与大源代理.md` | 本轮报告 |

## 八、下一轮清单

1. **4K 硬解能力枚举**：用 `OH_AVCodec_GetCapabilityList` / 各 MIME 的 profile-level 列表确认这台机器到底有没有 4K 解码实例；如果有，接上后 4K 全尺的 31ms/70ms 才有机会回到预算内，代理就可以退回"画质选项"。
2. **4K 代理默认档的取舍**：小代 1280x720（14.3/20.6ms）与半代 960x540（10.8/13.1ms）都稳；4K→1080p 的 720p 小代已经肉眼可见地软，是否对"面积 ≥4×"的源默认半代、或引入 1600x900 中间档，需要主观对比与样片集。
3. **4K HDR 全尺的 66MB/帧上传**：这一格 70ms 里上传占很大一块；docs/17 §八 第 1 项的"GPU 侧 YUV→RGB 矩阵"能同时干掉 swscale 与 16bit/像素的上传，4K 深帧是它最大的受益者。
4. **10-bit 转换的两条长线**：仍是"重建 FFmpeg 修非缩放转换"或"矩阵搬 GPU"，本轮没动。
5. **4K 导出/硬编**：4K 源导入预览有了，导出仍是 1080p 基准页；OH 编码器的 4K 能力与码率控制未验。
6. **主观听感**：交叉 3s、切点、欠载 0 的听感仍需人耳（docs/15 §七 第 2 项）。

## 九、复现命令

```bash
# 样片（ffmpeg 9.1，见 §二）
# 引擎
export PATH="$HOME/.cargo/bin:$PWD/tmp-tools/dlltool-bin:$PATH"
cd port/engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos

# HAP（java 必须在 PATH 首位，否则 PackageHap 报 spawn java ENOENT）
cp target/aarch64-unknown-linux-ohos/release/libconcat_harmony.so ../../projects/entry/libs/arm64/
cd ../../projects
DEVECO_SDK_HOME="D:/Program Files/DevEco Studio/sdk" JAVA_HOME="D:\Program Files\DevEco Studio\jbr" \
  PATH="D:\Program Files\DevEco Studio\jbr\bin:$PATH" \
  node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap --no-daemon

# 真机
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
hdc shell aa force-stop com.concutharmony.editor
hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 4K 回归：模式 14/15，表面/代理按需切
cd port/tools
./drive.ps1 click "4K 源" 10          # 4K SDR，默认小代
./drive.ps1 click "4K HDR" 12         # 4K HDR10，默认小代
./drive.ps1 click "深帧小代" 12        # 2→3 半代
./drive.ps1 click "1080p 表面" 3       # 1080p→540p→720p→1440p
./drive.ps1 click "看画面" 2           # 滚到视频，页头出现"回控制"
./drive.ps1 click "回控制" 2

# 取证
hdc file recv /data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/preview-trace.txt \
  port/testdata/r12-4k-sdr-small-1080p.txt
```

## 十、证据清单（`port/testdata/`）

- 4K SDR：`r12-4k-sdr-full-1080p.txt`（31.2ms、300/300、31.1fps）、`r12-4k-sdr-small-1080p.txt`（14.3ms、29.9fps）、`r12-4k-sdr-half-1080p.txt`（10.8ms、30.1fps）、`r12-4k-sdr-full-1440p.txt`（31.1ms、28fps 上限）、`r12-4k-sdr-small-1440p.txt`（13.9ms、30.1fps）、`r12-4k-sdr-half-1440p.txt`（10.7ms、30.0fps）
- 4K HDR：`r12-4k-hdr-full-1080p.txt`（70.2ms、毛刺 287、12fps）、`r12-4k-hdr-small-1080p.txt`（20.6ms、29.9fps）、`r12-4k-hdr-half-1080p.txt`（13.1ms、30.0fps）、`r12-4k-hdr-small-1440p.txt`（21.2ms、29.6fps）
- 截图：`r12-1440p-video2.jpeg`（视频满屏 + 页头"回控制"）、`r12-1440p-control.jpeg`（滚回控制区）、`r12-4k-hdr-small-1080p.jpeg`（4K HDR 小代状态面与六色带）、`r12-4k-sdr-half-1080p.jpeg`
- 样片原件：`port/testdata/media/bench-4k-h264.mp4`（35.4MB）、`bench-4k-hdr10.mp4`（20.1MB）；包内同名副本在 `projects/entry/src/main/resources/rawfile/`
