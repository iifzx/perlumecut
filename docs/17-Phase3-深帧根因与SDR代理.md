# Phase 3 第十一轮：全尺寸深帧丢绿的根因与绕行、SDR 代理评估、1440p 界面

> 2026-11-24 · 承接 `docs/16` §七 第 1、2、3、6 项（第 4 项仍等平台，第 5 项仍需人耳）
> 设备 WEB-W00 / Kirin 9020 / Maleoon 920 / HarmonyOS 7.0.0.111 / API 26
> 构建 `versionCode 1000015`（v16），`libconcat_harmony.so` 33.09MiB，HAP 122.5MiB（未新增样片）

这一轮四件事：把全尺寸 1080p 深帧丢绿通道的根因钉死并给出绕行修复、评估 SDR 1080p 要不要走半尺寸代理、把"起播 1s 内"的 A/V 峰单独标出来、修 1440p 表面把控制行裁出屏幕。上一轮那个"1:1 packed 快路"的假设是错的，真正的原因是 **swscale 把 10 位 YUV 非缩放转 RGBA64 时把色度算错了**——证据是同一帧只换转换通道，颜色就从"整帧偏蓝"回到与 720p 逐像素一致。

**一句话结论：全尺寸深帧丢绿不是上传/着色器，也不是尺寸，而是 swscale 把 `YUV420P10LE` 非缩放（1:1）转成 `RGBA64LE` 时算错了色度；同一帧让转换走缩放通道（裁两行再缩回）后，六色带 CPU 采样与 1280x720 参照完全一致（红 `65535,2551,0`、绿 `0,57655,0`、黄 `65535,60206,0`、蓝 `0,35001,65535`、品红 `65535,7628,65535`、青 `0,62732,65535`），而且这条绕行几乎不花钱：全尺 19.4ms/帧、600/600 全上屏、29.9fps（小代理 19.8ms、半代理 8.5ms）；默认的"小代理"仍 600/600、30.0fps、A/V 峰 290.0ms 全落在起播 1s 内；SDR 1080p 实测全尺 7.9ms/帧、30.1fps、0 丢，缩到 540 只省 1.8ms 却明显变软，不采用；1440p 表面改用 `Scroll` 兜住并把控制区自动滚回视野。**

## 一、结论总表

| # | 任务 | 状态 | 关键数据 | 证据 |
|---|---|---|---|---|
| 1 | 全尺寸深帧丢绿根因 | ✅ 结案 | 解码器 `YUV420P10LE 1920x1080 stride 3840`；1:1 转换算错色度，改走缩放通道即恢复 | §二、`deep-fmt-1080.txt` |
| 2 | 全尺寸深帧修复（绕行） | ✅ 生效 | `crop 1078 → scale 1080 neighbor`，六色带与 720p 逐值一致；19.4ms/帧、600/600、29.9fps | `r11-probe-crop.txt`、`r11-trace-full-final.txt` |
| 3 | 默认小代理回归 | ✅ | 600/600、30.0fps、解 19.8ms（层 18.1）、0 丢 | `r11-trace-small-final.txt` |
| 4 | SDR 1080p 半尺寸代理评估 | ✅ 不采用 | 全尺 7.9ms/30.1fps；720→8.8ms；540→6.1ms，画质明显变软 | `r11-sdr-*.jpeg` |
| 5 | 起播 1s 内 A/V 峰 | ✅ 新增字段 | `A/V 23.3ms（峰 290.0 / 起播 290.0）`，稳态 3.3–36.7ms | §四 |
| 6 | 1440p 表面控件被裁 | ✅ 修复 | 整页进 `Scroll`，切 1440p 后自动滚到控制区，四行按钮+滑块+状态面全在屏内 | `r11-1440p.jpeg` |
| 7 | 10-bit 进主线 | ⏸ 等平台 | 仍无 P010 / RGBA1010102 输出 | docs/13 §七 第 3 项 |
| 8 | 主观听感 | ⏸ 需人耳 | 交叉/切点听感本轮不评 | docs/15 §七 第 2 项 |

## 二、全尺寸深帧丢绿：根因是 swscale 的 10 位非缩放转换

### 2.1 先把范围收到 CPU 侧

探针（`preview.rs::probe_deep_frame` + `gpu.rs::debug_deep_upload`）在同一帧上同时取三组值：CPU 侧 `rgba64` 原始 u16、GPU staging 回读、work 纹理（f16）。同一帧 1920x1080 的结果是：

```
probe deep 1920x1080 cpu (159,324)=[65535,0,17117,65535] …
probe deep 1920x1080 gpu st(159,324)=[65535, 0, 17117, 65535] …
```

`st` 与 `cpu` 逐值相同，说明上传布局、`fs_upload_pq` 的 `textureLoad`、`fs_resolve` 都没有参与这件事；而同一支片子缩到 1280x720 的深帧六色带全对（红 `65535,2551,0`、绿 `0,57655,0`…）。更进一步，解码器实际给的格式由 `convert()` 里新写的 `deep-fmt-{w}x{h}.txt` 拿到：

```
decoder YUV420P10LE 1920x1080 stride 3840 -> filtered RGBA64LE 1920x1080 stride 15360
```

平面 10 位、stride 恰好等于宽度（无行填充），排除了"半平面被当平面读"和行 padding 两条猜测。

### 2.2 决定性实验：只换转换通道，颜色就回来了

把 1:1 深帧的滤镜链从"直接 `scale=W:H`"改成"先裁两行再缩回"：

```
crop=1920:1078:0:0,scale=1920:1080:flags=neighbor:in_color_matrix=bt2020nc:in_range=tv,format=rgba64le
```

源高 1078≠1080、色度 539≠540，转换必然走缩放那一路。结果同一帧的 CPU 采样变成：

| 色带 | 修复前 1920x1080 | 修复后 1920x1080 | 1280x720 参照 |
|---|---|---|---|
| 红 | `65535,0,17117` | `65535,2551,0` | `65535,2551,0` |
| 绿 | `0,0,16457` | `0,57655,0` | `0,57655,0` |
| 黄 | `65535,35646,14999` | `65535,60206,0` | `65535,60206,0` |
| 蓝 | `0,0,65535` | `0,35001,65535` | `0,34962,65535` |
| 品红 | `65535,7628,65535` | `65535,7628,65535` | `65535,7628,65535` |
| 青 | `0,0,65535` | `0,62732,65535` | `0,62732,65535` |

蓝带差 39/65535（0.06%）来自裁掉两行的最近邻缩放，其余逐值相同。整帧转 PNG 后红/绿/橙/蓝/品红/青各就各位，左上角水印由红变回白（`deep-fix3-hb.png`）。

### 2.3 结论与边界

- **范围**：发生在 `YUV420P10LE/10bit` 输入、**非缩放**（src == dst）转 `RGBA64LE` 的这一条 swscale 路径上；表现为整帧偏蓝、G 通道归零（青→蓝、黄→红、绿→近黑蓝），也就是色度分量被错读。
- **不是尺寸**：720p 之所以"对"，是因为 720p 那边本来就是 1920x1080→1280x720 的缩小，走的是缩放路径；8bit 的 1920x1080 **1:1** 转换（`format=rgba`）颜色正常（`r11-C-8bit1080-5s.jpeg`），所以不是"1080p 太大"，而是"10 位 + 非缩放"这一个组合。
- **未取证的部分**：具体是 swscale 哪一行（色度中点偏移 `128<<11`、还是 aarch64 的 NEON 专用例程）算错，需要重建 FFmpeg 8.1 后打日志/单测才能定。本轮判断"定位到转换路径级"已够收口，应用层绕行不需要等 FFmpeg。

### 2.4 修复与代价

`decode.rs::video_filter_sized` 里，深帧且 src==dst 时改用 `crop={w}:{h-2}:0:0,scale={w}:{h}:flags=neighbor{convert}`（裁掉的高度取偶数，保证 4:2:0 的色度也是偶数）。转换因此交给通用缩放器，但代价很小：

| 路径 | 解码 ms/帧 | 帧数 | 上屏 | 丢 | 输出帧率 |
|---|---|---|---|---|---|
| 全尺 1920x1080（绕行） | 19.4（层 18.1） | 600 | 600 | 0 | 29.9 |
| 小代理 1280x720→1080p（默认） | 19.8（层 18.1） | 600 | 600 | 0 | 30.0 |
| 半代理 960x540→1080p | 8.5 | 600 | 600 | 0 | 30.1 |
| 1440p 表面 + 全尺 | 26.2（层 24.2） | 600 | 584 | 16 | 30.4 |

绕行比 docs/16 的全尺基线（16.6–18.2ms）只贵 1–3ms：多出来的是一次"1080 行 → 1080 行"的最近邻缩放，而 YUV→RGB 的转换本来就要跑一遍。所以全尺仍是 600/600、29.9fps，A/B 档可以随手开着。1440p 表面才是真贵的地方：GPU 得把 1920x1080 放大到 2560x1440，合成 3.0ms 叠上 26.2ms 解码，掉 16 帧。

> 中途有一次测到 27.2ms、掉 6 帧，是调试代码自己造成的：`deep-fmt-*.txt` 当时每帧都写一遍（见 §六.6）。改成"每个尺寸只写一次"后回到 19.4ms。

## 三、SDR 1080p 要不要走半尺寸代理：不要

8bit 1080p 一帧 8.3MB，理论上和深帧同源（上传+合成）。实测（合成器路径、1080p 表面、30fps 时间线，10s 导出片 300 帧）：

| 解码目标 | 1080p 表面 解 ms/帧 | 1080p 表面 帧数 | 1440p 表面 解 ms/帧 | 1440p 表面 帧数 |
|---|---|---|---|---|
| 全尺 1920x1080 | 7.9 | 300/300、30.1fps | 8.5 | 300/300 |
| 小代理 1280x720 | 8.8 | 300/300、29.9fps | 9.1 | 300/300 |
| 半代理 960x540 | 6.1 | 300/300、30.2fps | — | — |

结论：**SDR 1080p 没有解码压力**（7.9ms 对 33.3ms 预算），缩到 720 反而因为多一次缩小而更贵（+0.9ms），缩到 540 只省 1.8ms 但画面明显变软（`r11-sdr-half-540.jpeg` 对比 `r11-sdr-full-default.jpeg`）。因此默认不动：8bit 源保持全尺寸，只有显式选"半代理"档才作用于 8bit；1440p 表面也无需代理。

## 四、起播 1s 内的 A/V 峰单独标注

`docs/16` 里 A/V 峰 323ms 是设备 preroll 的一次性开销，混在整段峰值里看不出是"起播"还是"持续漂移"。这一轮加了 `audioDriftStartupMaxMs`：

- `preview.rs`：`play_started: Instant` 在开播与每次 seek 时重置；漂移统计里当 `play_started.elapsed() < 1s` 时同时记入起播峰，并在 Play/seek 时清零。
- 状态面：`A/V 23.3ms（峰 290.0 / 起播 290.0）`；收尾 trace 也带上 `A/V peak … (startup …)`。

实测（HDR+20s，默认小代理）：`峰 290.0 / 起播 290.0`，而稳态漂移只有 3.3–36.7ms；全尺那次 `峰 256.7 / 起播 256.7`、1440p 表面 `峰 270.0 / 起播 270.0`。也就是说，**整段峰值全部由起播 1s 贡献**，稳态没有毛刺——这正是我们想让状态面说清楚的事。设备 preroll 本身没有改（改音频时钟基准等于改 A/V 语义），这一轮只做"看得见"。

## 五、1440p 界面：`Scroll` + 自动滚到控制区

根因：整页是固定 `Column`，视频区 1280x720vp 加四行按钮、滑块、五行状态面，总高超过 960vp 屏高，控制行落在屏外。

改法（`Player.ets`）：

1. 根节点换成 `Scroll(this.scroller)`，内层 `Column` 去掉 `height('100%')`，内容多高就多高；
2. `toggleSurface()` 在切到 1440p（`surfaceIndex === 3`）后延时 `scrollEdge(Edge.Bottom)`，把控制区滚进视野；
3. 视频区尺寸（= 表面像素尺寸）保持不变，表面语义不变，需要看画面时向上滚即可。

证据 `r11-1440p.jpeg`：视频下沿留在屏幕上方，四行按钮、滑块、"解 27.4 合 2.9 屏 1.1 ms/帧"状态面全部可见，不再需要"先在 1080p 设好代理再切表面"。

## 六、踩坑

1. **`flags=point` 不是 swscale 的算法名**：上一轮为了"绕开 1:1 快路"写了 `scale=1920:1081:flags=point`，滤镜图直接报 `Unable to parse "sws_flags" option value "point"`，解码整条失败。当时只看到"输出逐像素没变"，误判成"绕行无效"，实际是**图没建起来**。swscale 只认 `fast_bilinear/bilinear/bicubic/neighbor/area/…`。
2. **`deep-format.txt` 落盘失败是同一个原因**：`convert()` 在 `add()` 之前写日志，但图根本没 build 成功，转换压根没发生；换成"图跑通后再写 `deep-fmt-{w}x{h}.txt`"才拿到 `YUV420P10LE`。日志位置要贴着"成功路径"放，别放在失败也能走到的地方。
3. **直传（direct）不能挂代理**：把"小代/半代"对称地套到 8bit 后，导出片（直传）立刻报 `decoded frame 960x540 does not match surface 1920x1080`。直传是解码帧直接 blit 到 surface，必须与表面同尺寸；代理只在合成器路径成立，代码里用 `composited = !scale_to_surface` 卡住。
4. **代理对称化会把 SDR 默认拖成 720p**：8bit 默认走 720p 既更慢（+0.9ms）又变软，所以 8bit 只认显式的"半代理"档，小代/代理仍只服务深帧。
5. **起播峰必须跟着 seek/play 清零**：否则第一次起播的 300ms 会一直挂在"起播"名下，`峰/起播` 就分不开了。
6. **诊断代码也会骗人**：`deep-fmt-*.txt` 一开始在 `convert()` 里每帧写一遍，16MB 帧的全尺路径因此多花约 8ms（19.4→27.2ms）、掉 6 帧，差点被当成"绕行太贵"。改成"每个尺寸只写一次"后回到 19.4ms。探针（整帧落盘）同理，只跑一次。

## 七、变更文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-media/src/decode.rs` | 深帧 1:1 改 `crop(h-2)+scale(neighbor)` 绕行；`video_filter_sized` 按源尺寸判断 1:1；`deep-fmt-{w}x{h}.txt` / `deep-spec.txt` 调试落盘 |
| `port/engine/crates/concat-harmony/src/preview.rs` | 代理四态（新增 `PROXY_HALF=960x540`）；代理只走合成器路径、8bit 仅认"半代"；`audio_drift_startup_max_ms` + `play_started`；收尾 trace 带 `A/V peak … (startup …)`；探针 `probe_deep_frame` 保留 |
| `port/engine/crates/concat-render/src/gpu.rs` | 深帧 staging 加 `COPY_SRC` + `debug_deep_upload`/`texel_bytes`（只给探针用） |
| `projects/entry/src/main/ets/pages/Player.ets` | 根节点 `Scroll` + 1440p 自动滚到控制区；代理四态按钮；状态面加"起播"峰 |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `audioDriftStartupMaxMs` |
| `projects/AppScope/app.json5` / `pages/Index.ets` | versionCode 1000015、基准页 v16 |
| `port/testdata/deep_to_png.py` | 16 位 RGBA 帧转 PNG + 六色带采样（复算用） |
| `docs/17-Phase3-深帧根因与SDR代理.md` | 本轮报告 |

## 八、下一轮清单

1. **10 位转换的两条长线**：绕行只贵 1–3ms，不必急着拿掉；真正贵的是 1440p 表面（26.2ms 解码 + 3.0ms 合成 → 584/600）。可选：重建 FFmpeg 8.1 修掉非缩放 10 位转换（顺带去掉绕行），或把 `YUV420P10LE → RGB` 的矩阵搬到 GPU（上传三平面 + 着色器做 BT.2020 矩阵），把 CPU 的 swscale 整段省掉。后者对 4K/10-bit 主线更有价值。
2. **半代理的适用面**：SDR 已证明不需要；等 4K 源或 4K 表面到了再复测（1080p 半代 6.1ms 的余量是留给那种场景的）。
3. **10-bit 进主线**：仍等平台给 P010 / RGBA1010102；到了之后"小代理 + 10-bit 输出"一起验。
4. **主观听感**：交叉 3s、切点、欠载 0 的听感仍需人耳。
5. **1440p 的观看体验**：现在切 1440p 会把控制区滚进视野、视频只露下沿；考虑加"回到视频"按钮或按可用高度等比缩视频区（不动表面尺寸）。
6. **4K 源回归**：`bench-4k-h264.mp4` 已有 4K 样片，下一轮把 4K 源 + 1080p 表面 + 全尺/代理三档跑一遍。

## 九、复现命令

```bash
# 引擎
export PATH="$HOME/.cargo/bin:$PWD/tmp-tools/dlltool-bin:$PATH"
cd port/engine
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos

# HAP（必须 --no-daemon，java 在 PATH 首位）
cp target/aarch64-unknown-linux-ohos/release/libconcat_harmony.so ../../projects/entry/libs/arm64/
cd ../../projects
DEVECO_SDK_HOME="D:/Program Files/DevEco Studio/sdk" JAVA_HOME="D:\Program Files\DevEco Studio\jbr" \
  node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap --no-daemon

# 真机
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
hdc shell aa force-stop com.concutharmony.editor
hdc shell aa start -a EntryAbility -b com.concutharmony.editor

# 全尺深帧颜色 + 探针（会写 deep-{w}x{h}.rgba64 / deep-probe.txt / deep-spec.txt / deep-fmt-*.txt）
cd port/tools
./drive.ps1 click "HDR+20s" 6
./drive.ps1 click "深帧小代" 5     # 2→3 半代；再点两次到"深帧全尺"
./drive.ps1 click "深帧半代" 5
./drive.ps1 click "深帧全尺" 7
hdc file recv /data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/deep-probe.txt \
  port/testdata/r11-probe.txt

# 复算六色带 / 转 PNG
python port/testdata/deep_to_png.py port/testdata/deep-fix3-1920x1080.rgba64 1920 1080 deep-fix3-hb.png
```

## 十、证据清单（`port/testdata/`）

- 根因与修复：`deep-fmt-1080.txt`（`YUV420P10LE 1920x1080 stride 3840 -> RGBA64LE 15360`）、`deep-spec.txt`（`crop=1920:1078…flags=neighbor`）、`r11-probe-crop.txt`（960x540 / 1280x720 / 1920x1080 三档 CPU+staging+work 同帧值）、`deep-fix3-1920x1080.rgba64`、`deep-fix3-hb.png`、`deep-fix2-1920x1080.rgba64`（1081→1080 版本）、`r11-probe-neighbor.txt`
- 修复前的错误帧：`deep-1920x1080.rgba64`、`deep-1920x1080-hb.png`、`deep-fix1-*`（逐像素对比用）
- 轨迹：`r11-trace-full-final.txt`（600/600、19.4ms、A/V 256.7/起播 256.7）、`r11-trace-small-final.txt`（600/600、19.8ms、290.0/290.0）、`r11-trace-half-final.txt`（8.5ms）、`r11-trace-1440p-full.txt`（584/600、丢 16、26.2ms）
- 截图：`r11-full-color2.jpeg`（全尺深帧颜色）、`r11-fix-neighbor.jpeg`（1081 版）、`r11-1440p.jpeg`（Scroll 后的 1440p）、`r11-sdr-full-default.jpeg`（SDR 全尺默认）、`r11-sdr-half-540.jpeg`（SDR 半代变软）、`r11-smoke-mix.jpeg`（混分辨率回归）
- 脚本：`deep_to_png.py`（16 位 RGBA→PNG + 色带采样）



