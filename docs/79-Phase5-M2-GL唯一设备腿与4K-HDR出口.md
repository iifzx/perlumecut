# Phase 5 · M2：GL 唯一设备腿、4K/HDR 出口与 NV12 全范围（r89）

> 2026-12-01 · WEB-W00（45P0225805000443，2880×1920，Maleoon 920 / Mali-G920）
> 包：`com.concutharmony.editor` versionCode **1000102** · HAP `BF73F925…` · SO `ACC4DEA9…`
> 构建：`cargo build --profile quick -p concat-ohos` 2m19s（改动后重编）· `hvigorw assembleHap` 19.7s
> 上一轮：docs/78（r88 的 GL 腿 37 启动 + 8 导入 + 3 导出 0 崩溃）

## 一、结论

| # | 事项 | 结果 | 证据 |
|---|---|---|---|
| 1 | OHOS 的 Vulkan 候选 | **彻底拿掉**：只剩 OpenGL ES，GL 打不开直接走 CPU | `gpu.rs` `chain`；99 次成功启动全部 `Maleoon 920 (Gl)` |
| 2 | 4K SDR 工程（3840×2160） | 导入 → 预览 → **4K 导出** 通过 | 49,780,159 B / 10.000s / 3840×2160 / avc1 / 7.4s |
| 3 | 4K HDR10（HEVC 10bit） | 导入 → 预览 → 4K 导出通过，深帧不绿不黑 | 49,617,781 B / 10.000s / 3840×2160 / 18.3s |
| 4 | 4K 源 → 1080p 画布 | **M2 出口口径跑通**：导出 1080p，画面满幅 | 9,913,257 B / 10.000s / 1920×1080 / 3.8s |
| 5 | 1080p HDR10 + 音频 | 导出带 **AAC 48k 双声道** | 20,525,153 B / 20.000s / 1920×1080 / 10.9s |
| 6 | **12 段 4K 工程**（120s / 1080p 画布） | 导入 → GL 预览 → **1080p 导出** 通过 | 120,004,190 B / 120.000s / 1920×1080 / 47.6s |
| 7 | 与 ArkUI 壳 4K 导出对照 | 同一工程 40 Mbps：300 帧 **PSNR 103.5 dB**（min 82.0），11/300 帧 MD5 不同 | `r50/v67-4k-40m.mp4` 与 `r89/4k3` |
| 8 | official-UI 导出的 NV12 范围 | **补回 docs/21 的 Full 口径**：`ffprobe` 由 `tv` 变 `pc`，色卡 `19,255,8 → 7,255,0` | §三.5；单帧 PSNR 27.29 → 33.94 dB |
| 9 | 4K 导入长稳 | 8/8 通过（清数据 + 35MB 导入 + GL 预览） | `testdata/r89/soak4k` |
| 10 | 冷启动长稳 | 40 轮 **39 通过 / 1 掉** + 60 轮 **60/60** = 99/100（唯一一次 2s、卡片 68、无 cppcrash） | `testdata/r89/startup40`、`startup60` |
| 11 | 关 GPU 的 CPU 回归 | 预览/导出仍走 CPU，导出 1,098,754 B / 6.000s | `testdata/r89/compat` |
| 12 | 官方静态资源 | 260 文件 `diff=0` | `official-assets.ps1` |

## 二、改动

### 2.1 `gpu.rs`：OHOS 不再有 Vulkan 第二次机会

r88 的顺序是「先 GL，打不开再 `Backends::all()`」，`all()` 里仍有 Vulkan。r89 把 OHOS
的候选链只留 `GL`：

```rust
let chain: &[wgpu::Backends] = if cfg!(target_env = "ohos") {
    &[wgpu::Backends::GL]
} else {
    &[own, wgpu::Backends::all()]
};
chain.iter().flat_map(|&backends| {
    choices.iter().map(move |&software| Rung { backends, software })
}).collect()
```

GL 适配器打不开时，`choices` 里没有第二个后端可换，`WgpuCompositor::new()` 返回 `None`，
预览/导出按既有逻辑落到 CPU（r87 的 compat 已验过 CPU 预览与导出）。桌面端不变。

### 2.2 `concat-export`：OHOS 的 NV12 8 位出口补回 Full

official-UI 的导出走 `concat-export`，不是 Phase 3 的 `render_video_slice`，于是丢了
docs/21 的修正：平台硬编的 NV12 输入口按全范围读，样本和标签都得是 Full，否则
`0,254,0` 会落成 `19,255,8`。r89 的 4K 色卡第一次走官方 UI 就复现了这个「修前」值，
`ffprobe` 还读 `tv`。

```rust
#[cfg(all(target_os = "linux", target_env = "ohos"))]
if !request.hdr && options.oh_input == concat_media::encode::OhInput::Nv12 {
    options.color_range = concat_media::ColorRange::Full;
}
```

HDR（10 位）不走 NV12 8 位入口，保持原样。修后 `ffprobe` 读 `pc`，色卡回读与 docs/21
的「修后」表一致（绿 `7,255,0`）。

### 2.3 版本与工具

- `AppScope/app.json5` versionCode `1000101 → 1000102`（r90 起可凭版本号区分）。
- 新增 `port/tools/keyboard89.ps1`（`4k` / `4k1080` / `hdr4k` / `hdr1080` / `soak4k`）、
  `port/tools/startup89.ps1`（启动探针 + 崩溃现场抓取）、
  `tmp-tools/r82proj/make-r89-manifests.ps1`（4K / 4K1080 / HDR4K / HDR1080 四份；12 段
  清单由 `concat-4k1080` 复制 12 段生成 `concat-12x4k.json`）。
- 4K/HDR 素材推到 `Documents/r78proj/`：`bench-4k-h264.mp4`（33.8MB）、
  `bench-4k-hdr10.mp4`（19.2MB）、`hdr10-audio-20s.mp4`（30.1MB）。

## 三、真机

### 3.1 4K SDR

| 步 | 数 |
|---|---|
| 导入 `bench-4k-h264.mp4` | 35,424,487 B，assets=1 copied=1，ms=52 / wall=63 |
| 预览 | `previews draw on Maleoon 920 (Other, Gl)`，进程未换 |
| 导出 | `/Movies/concat-4k.mp4` **49,780,159 B**，7.4s，39.8 Mbps |
| 容器 | 3840×2160，10.000s，avc1 High@5.1，`pc/bt709` |

导出对话框默认分辨率跟画布（3840×2160）、码率 40 Mbps；实际落点 39.8 Mbps。300 帧
7.4s ≈ 24.7 ms/帧（4K 解码 + 硬编并行），比 docs/46 的 21s/120s 快一个量级——那轮是
软解 + 旧管线，这一轮是官方 UI 的预取与硬解。

### 3.2 4K HDR10（HEVC 10bit）

| 步 | 数 |
|---|---|
| 导入 `bench-4k-hdr10.mp4` | 20,113,416 B，ms=49 / wall=59 |
| 预览 | `Maleoon 920 (Other, Gl)`，深帧没有绿屏/黑帧；缩略图与预览都有画面 |
| 导出 | `/Movies/concat-hdr4k.mp4` **49,617,781 B**，18.3s，3840×2160，avc1 |
| 画质 | 与源码流（按 8bit 解）单帧 PSNR 22.4 dB；和 SDR 版素材本身差 23.6 dB，**两条源不是同一调色**，不能拿 SDR 版当基准 |

18.3s vs SDR 7.4s：4K HEVC 10bit 解码是主要成本（docs/19 的 4K HEVC 硬解 38.8ms/帧 vs
AVC 33.1ms/帧在这条出口上被放大）。HDR→SDR 的 tone mapping 这轮没有判定：导出对话框
「10-bit colour」默认关，输出是 8bit AVC；HDR 母版是否该在 SDR 出口做 tone mapping，
留到有官方桌面对照样本时再定。证据截图：`port/testdata/r89/hdr4k2/r89-hdr4k-01-preview.png`。

### 3.3 4K 源 → 1080p 画布

| 步 | 数 |
|---|---|
| 导入 | 35,424,487 B，ms=49 / wall=57 |
| 预览 | GL，1920×1080 画布，4K 源 1.0（fit 画布），代理生效 |
| 导出 | `/Movies/concat-4k1080.mp4` **9,913,257 B**，3.8s，1920×1080，10.000s |

**一处口径修正**：官方工程的 `scale` 是「相对画布的倍数」，1.0 = fit 画布。第一版清单
按 0.5 写，导出是「半幅画面四周黑边」（9,855,654 B），预览截图即可看出 4K 源只占了
画布中间一半；改成 1.0 后画面满幅（9,913,257 B），抽帧确认六条色柱铺满 1920×1080。12 段
工程同样改回 1.0 重跑。

### 3.4 1080p HDR10 + 音频

`hdr10-audio-20s.mp4`（1080p HEVC 10bit，带 AAC）：导入 31,551,602 B（ms=65 / wall=73），
预览 GL，导出 **20,525,153 B / 20.000s / 1920×1080**，10.9s；`ffprobe` 两条流：
`h264 1920×1080 pc` + `aac 48000Hz 2ch`。

### 3.5 NV12 全范围：修前 / 修后

同一份 4K SDR 工程、同一台机器，只差 §2.2 那一行：

| 项 | 修前 `4k1` | 修后 `4k2` |
|---|---|---|
| `ffprobe color_range` | `tv` | `pc` |
| 绿条回读 | `0,254,0 → 19,255,8` | `0,254,0 → **7,255,0**` |
| 红条回读 | `253,0,0 → 231,0,0` | `253,0,0 → **246,0,0**` |
| 青条回读 | `0,255,255 → 21,255,252` | `0,255,255 → 12,255,255` |
| 首帧 PSNR（RGB） | 27.29 dB | **33.94 dB** |
| 第 100/200/299 帧 PSNR | — | 34.82 / 34.52 / 34.64 dB |
| 文件 | 49,657,055 B | 49,780,159 B |

绿条 `19,255,8 → 7,255,0` 与 docs/21 §一的「修前 / 修后」逐位对上；黑场抬升与白场压缩
同时消失。PSNR 仍不到 45 dB，是 4:2:0 色度抽样在纯色条上的固有损失，不是范围问题。

### 3.6 12 段 4K 工程（M2 验收）

`concat-12x4k.json`：1920×1080 / 30fps 画布，12 段 `bench-4k-h264.mp4`（每段 10s，
`scale=1.0` fit 画布），总长 120s；媒体只有 1 个，Clips 12。

| 步 | 数 |
|---|---|
| 导入 | 35,424,487 B，assets=1 copied=1，ms=39 / wall=45 |
| 预览 | GL；界面 Media 1 / Clips 12 / `00:02:00:00` / 1920×1080 |
| 导出 | `/Movies/concat-12x4k.mp4` **120,004,190 B**，**120.000s**，1920×1080，47.6s（8.0 Mbps） |
| 抽帧 | 60s 处六条色柱满幅，无黑边 |

第一次用 `scale=0.5` 跑出的版本（120,009,845 B / 50.5s）画面是半幅黑边，已按 §3.3 的
口径改成 1.0 重跑；这一条就是 M2 验收里的「12 段 4K 工程导入 → 预览 → 导出 1080p」。
预览帧率没有在官方 UI 里量（没有 HUD）；引擎侧 4K 代理的 20.4ms/帧（48.9fps）见 docs/18，
GL 预览进程活过整段导入与 8s 等待。

### 3.7 与 ArkUI 壳的 4K 导出对照

M2 的另一条验收是「与现 ArkUI 壳结果 PSNR ≥ 45dB（或字节一致）」。Phase 4 的
`testdata/r50/v67-4k-40m.mp4` 正是同一份 4K 素材、同画布、40 Mbps 的旧壳导出：

| 项 | 旧壳 `v67-4k-40m` | r89 `4k3` |
|---|---|---|
| 文件 | 49,715,825 B | 49,715,816 B（差 9 B，容器元数据） |
| 码率 | 39.77 Mbps | 39.77 Mbps |
| 300 帧解码 PSNR | — | **avg 103.5 dB / min 82.0 dB**（y、u、v 多数帧 `inf`） |
| 逐帧 MD5 | — | 300 帧中 **11 帧不同**，其余逐位相同 |

同一台机器两次官方 UI 导出（`4k2` 49,780,159 B / `4k3` 49,715,816 B）互相 PSNR 50.4 dB，
文件差 64,343 B：硬编码率控制本身不保证字节可复现，但画面差异在 50 dB 以上。**M2 的
45 dB 门槛已满足**，且与旧壳的差距只有容器 9 B。

## 四、稳定性

### 4.1 4K 导入长稳

`keyboard89.ps1 -Mode soak4k -Runs 8`：每轮 `bm clean -d` → 推 `concat-4k.json` →
冷启动 → Ctrl+O 打开 → 等 `late_open_done` → 6s 后核对「进程还在 + 预览 GL + 未落 CPU」。

```
01 PASS … 08 PASS   pass=8 fail=0
```

### 4.2 冷启动 40 轮

每轮清数据、冷启动、15s 后核对：进程还在、卡片画在 `(Gl)`、`gpu-open.lock` 已清。

```
pass=39 fail=0 crash=1
22 CRASH 3s died_at=2s cards=68 backend=Gl lock=False report=
```

第 22 轮死在 2s，卡片目录只写了 68 个（其余 39 轮都是 108），**没有 cppcrash 报告**，
`gpu-open.lock` 也已清掉——不是开设备那一下的 Vulkan SIGSEGV。Vulkan 拿掉后 40 轮只剩
这一次，和 r88 的 37/37 不在一个量级，但也不是 0。已加崩溃现场抓取（hilog、应用自己的
`files/crash`、faultlogger、`aa dump`）跑 60 轮复测，结果见 §4.3。

### 4.3 冷启动 60 轮（带现场抓取）

```
pass=60 fail=0 crash=0
01 … 60 PASS 19s cards=108 backend=Gl lock=False
```

加上 §4.2 的 40 轮，**合计 99/100**：唯一的掉线仍是第 22 轮那一次，60 轮带抓取的复测没有
再复现，也就没有 hilog / crash 现场可读。按项目要求不再继续堆长测——1% 的偶发留给上架后
按线上崩溃收敛，当前先推进功能。M2 文档上的「100 次干净启动」记作 **99/100 未达标**，
不计入已过项。

### 4.4 关 GPU 的 CPU 回归

`keyboard87.ps1 -Mode compat`：设置页关 GPU → 启动日志 `the setting to draw on the GPU is
off` → 预览 `draw on the CPU from here` → 导出 `r87cpu.mp4` 1,098,754 B / 6.000s / 1280×720
（97.8 fps，`drawn on the CPU`）→ 设置页开回 GPU → 启动 `no CPU rung`。CPU 腿没有被
「GL 唯一」影响。

### 4.5 官方资源

`ui 82 / locales 26 / cards 107 / text-presets 45`，`TOTAL fork_files=260 diff_entries=0`。

## 五、构建与产物

| 产物 | 大小 | SHA256 |
|---|---|---|
| `libconcat_ohos.so` | 234,455,808 B | `ACC4DEA9F5E6DBEEA00BEDFF2D81367850B4E3F87ED7BF4C6E94F8F31A76BA2C` |
| `entry-default-signed.hap` | 422,412,578 B | `BF73F925E1EC6ECC7E8767EA297F49F1CAB0215CE59AE9E62E113774EF24EFE9` |

## 六、遗留

1. **启动 1/100 的偶发掉线**：40 轮里第 22 轮 2s 死（cards=68、backend=Gl、无 cppcrash），
   60 轮复测未复现。按项目要求先不追，上架后按线上崩溃收敛；M2 的「100 次干净启动」
   记作 99/100 未达标。
2. **4K HDR 的 SDR 出口**：tone mapping 没判定；「10-bit colour」打开后的 HEVC Main10 出口
   也没测。
3. **官方 UI 预览帧率**：官方没有 HUD，12 段 4K 工程只验了「预览存活 + GL + 代理」；
   引擎侧 4K 代理 48.9fps（docs/18），但官方 UI 播放 30fps 的实际采样还欠一次。
4. **两个 GL 设备**（卡片 + 预览）仍各开各的；r90 再合并。
5. **GL 打不开 → CPU** 这条路径没有人为制造 GL 失败来验；目前只由 compat（设置关 GPU）
   覆盖了「按设置走 CPU」。
