# 第三十八轮：v49 尾变体频率定档、尾段节流实测空转、VBR 对照与 CQ 可用（v50）

> 日期：2026-11-26 · 承接 `docs/41` §六.1（攒到 20 趟再判断）与 §六.2（末段按消费速率喂帧）
> 设备：45P0225805000443 · 开机 8h17–9h50 · 全程 `fast state`
> 构建：v50（引擎改 4 个文件，SO 重编）· HAP `1000050` → `1000051`（加入口 86）
> 证据：`port/testdata/r40/`（v49 补 16 趟）、`port/testdata/r41/`（v50 的 84/85/86 共 8 趟）
> 后续：§七 的 CQ/4K/判据已由 `docs/43` 完成（v51–v53）

## 一、结论

- **尾变体不是偶发，是半常态**。v49 默认路径（入口 53，1080p 预取 + CBR40）累计 20 趟：
  **逐字节复现 10 趟（50%）**、尾变体 10 趟（50%），变体共 **8 种不同码流**。
  `docs/41` 的“1/4”只是 4 趟的抽样噪声。
- **尾段节流（按编码器消费速率喂帧）实测是空转**，v50 入口 84（末 12 帧）/85（末 60 帧）
  4 趟全部仍是尾变体，且其中 2 趟**逐字节复现了 v49 的既有变体**（`687a5275…`、`82ce969a…`）。
  diag 给出硬证据：`tail pace: last 12 frames, queue depth 2, waits 0, 0.0ms waited`——
  drain=4 早已把编码器队列压在 2 帧，节流没有一次真正等待。
- **VBR 不是“换个码控就稳定”**：入口 86（同 40M 请求、VBR）4 趟里 3 种码流、2 趟同字节；
  但码率落到 5.96MB（CBR 13.54MB），与 CBR 锚点 119/120 帧不同（平均 PSNR 46.0dB）——
  它是**另一个工作点**，不能当 CBR 的逐字节替代。
- **CQ（恒定 QP）这条路在公开 NDK 上是开的**：H.264 1080p 硬件编码器
  `cbr=true vbr=true cq=true`。所以“固定 QP”对照实验可以做，而且不用改码控之外的东西（见 §七）。
- 默认不动：1080p 仍是入口 53 预取（`decodeAhead=true`）。本轮没有再翻默认，
  结论是“要逐字节就得换码控模式去试 CQ，靠喂帧节奏这条路已经证伪”。

## 二、v49 默认 20 趟：尾变体频率 50%

20 趟 = `r39` 的 a–d + `r40` 的 e–t，同一构建（`1000049`，SO `5935c536…` 未变）。

| 标签 | 总 ms | MP4 | 与锚点差 | 差帧区间 | PSNR avg / min |
|---|---|---|---|---|---|
| `53a` | 2536 | `e5b4d617…` | —（锚点） | — | — |
| `53b` | 2395 | `f0ed28ae…` | 5 帧 | 115–119 | 73.409 / 58.356 |
| `53c` | 2524 | `e5b4d617…` | 0 | — | — |
| `53d` | 2325 | `e5b4d617…` | 0 | — | — |
| `53e` | 2360 | `bda98bae…` | 2 帧 | 118–119 | 77.637 / 58.356 |
| `53f` | 2321 | `be23fe25…` | 3 帧 | 117–119 | 75.382 / 58.356 |
| `53g` | 2547 | `38cb8ec1…` | 12 帧 | 108–119 | 69.089 / 58.064 |
| `53h` | 2427 | `82ce969a…` | 6 帧 | 114–119 | 72.366 / 58.282 |
| `53i` | 2330 | `e5b4d617…` | 0 | — | — |
| `53j` | 2307 | `e5b4d617…` | 0 | — | — |
| `53k` | 2226 | `e5b4d617…` | 0 | — | — |
| `53l` | 2311 | `e5b4d617…` | 0 | — | — |
| `53m` | 2342 | `e5b4d617…` | 0 | — | — |
| `53n` | 2380 | `687a5275…` | 4 帧 | 116–119 | 74.643 / 58.356 |
| `53o` | 2315 | `e5b4d617…` | 0 | — | — |
| `53p` | 2334 | `3b226657…` | 1 帧 | 119 | 79.148 / 58.356 |
| `53q` | 2384 | `f0ed28ae…` | 5 帧（同 b） | 115–119 | 73.409 / 58.356 |
| `53r` | 2425 | `e90be638…` | 7 帧 | 113–119 | 71.585 / 58.282 |
| `53s` | 2302 | `e5b4d617…` | 0 | — | — |
| `53t` | 2362 | `be23fe25…` | 3 帧（同 f） | 117–119 | 75.382 / 58.356 |

- **分布**：锚点 10/20（a,c,d,i,j,k,l,m,o,s）；变体 10/20，落在 **8 种**码流上——
  `f0ed28ae…` 与 `be23fe25…` 各出现 2 次，其余 6 种各 1 次。
- **变体空间是有限的重复集合**，不是每趟一个新码流：同一码流会在不同 uptime 重现
  （`f0ed28ae…` 在 a 段 b 与末段 q；`be23fe25…` 在 f 与 t），说明 VENC 落到某个
  “稳定态”而非连续谱。
- **差异只在尾 GOP**：1–12 帧（108–119），最差平均 PSNR 69.1dB、min 58.1dB；
  没有一趟动到画面（编码前 NV12 摘要在 `docs/40` 已封口）。
- **耗时**：20 趟 2226–2547ms，均 **2373ms**、中位 2351ms；变体趟与锚点趟的耗时分布相同
  （变体 2302–2547，锚点 2226–2536），**变体不是“慢了才出现”**。
- **与 uptime 无关**：`r39`（8h17–8h28）已有 1 趟变体，`r40`（8h43–9h25）9 趟变体；
  50% 落在整个 9h 区间，不是热积累、不是会话耗时。

## 三、尾段节流：实现了，但在这条管线上是空转

### 3.1 实现（v50 引擎改动，4 个文件）

- `concat-ohcodec/src/encoder.rs`：新增 `VideoEncoder::bitrate_modes(mime, w, h)`
  能力探针（`OH_AVCapability_IsEncoderBitrateModeSupported` × CBR/VBR/CQ）。
- `concat-media/src/encode/oh.rs`：`tail_pace` / `tail_total` / `tail_pending` /
  `tail_waits` / `tail_wait_ns` / `tail_gave_up`；`set_tail_pace(total, tail)`；
  `pace_tail()` 在每次 `write_rows` / `push_external` 之前调用——进入尾段后先取
  当时的队列深度 `pending = fed - out_count` 作为基线，再要求编码器把队列吐回这个深度
  才推下一帧；`TAIL_PATIENCE = 250ms` 内等不到就 `gave_up`，不把整趟拖死。
  `out_count` 只统计图像包（跳过 `codec_config`），EOS 空包不计。
- `concat-media/src/encode.rs`：`set_tail_pace` / `tail_pace_report` 转发（非 ohos 后端为 no-op）。
- `concat-harmony/src/lib.rs`：`render_video_slice` 新增第 19 参 `tail_pace`，
  入口 diag 打 `tail pace requested: N frames` 与收尾
  `tail pace: last N frames, queue depth D, waits W, T ms waited`。

### 3.2 真机实测（入口 84 = 末 12 帧，入口 85 = 末 60 帧）

| 标签 | 入口 | 总 ms | MP4 | 与 v49 锚点差 | 说明 |
|---|---|---|---|---|---|
| `84a` | 84 | 2689 | `687a5275…` | 4 帧、74.643dB | **与 v49-53n 逐字节相同** |
| `84b` | 84 | 2467 | `4ab27f3e…` | 9 帧、111–119、70.617dB | 新变体 |
| `85a` | 85 | 2456 | `82ce969a…` | 6 帧、72.366dB | **与 v49-53h 逐字节相同** |
| `85b` | 85 | 2564 | `464d4617…` | 10 帧、110–119、70.083dB | 新变体 |

- 4 趟**全部**是尾变体，0 趟回到锚点 `e5b4d617…`；节流没有把码流钉住，
  反而有 2 趟直接复现既有变体 ⇒ 提交节奏对 VENC 的影响**不是**“喂多快”这一维。
- diag 硬证据（`84a`）：
  - `tail pace on: last 12 frames fed one in one out`
  - `tail pace: last 12 frames, queue depth 2, waits 0, 0.0ms waited`
  - `decode ahead: 125 frames on thread, 2233.4ms decoded, main waited 526.1ms`
- **为什么空转**：`drain_every=4` 的 drain 已经把编码器输出队列压在 2 帧，
  `pace_tail` 的判据 `fed > out_count + 2` 在正常 drain 节奏下永不成立，
  所以一次 `query_output(WAIT)` 都没发生。换言之“喂帧节奏”早就由 drain 决定了，
  尾段没有“突然灌满”这回事。
- **代价**：84/85 的四趟 2456–2689ms，比 v49 均值 2373ms 高 80–320ms，
  属于节流判断与两次额外磁盘读的噪声级开销，不是收益。

## 四、VBR 对照（入口 86）：另一个工作点，不是稳定器

| 标签 | 总 ms | MP4 | 大小 | 与 v49 锚点 |
|---|---|---|---|---|
| `86a` | 2678 | `52da4dff…` | 5,959,591B | 119/120 帧不同、avg 46.02dB、min 44.99 |
| `86b` | 2300 | `88b52181…` | 5,954,941B | — |
| `86c` | 2450 | `ae0789c4…` | 5,958,595B | — |
| `86d` | 2442 | `52da4dff…` | 5,959,591B | 与 86a **IDENTICAL** |

- **码率落点**：请求 40Mbps 的 VBR，实际 5.96MB / 120 帧（≈11.9Mbps），
  只有 CBR40 的 13.54MB 的 44%。VBR 在 OH 里把 bitrate 当提示、质量优先，
  所以这一档不是“同质量换确定性”。
- **重复率**：4 趟 2 趟同字节（50%），与 CBR 的 50% 同量级；3 种码流在 4 趟里出现，
  说明 VBR 同样吃提交时序，**没有变成确定性**。
- **像素代价**：`86a` vs `53a` 有 119/120 帧不同、平均 46.0dB（≈1–2 LSB 级但遍布全片）——
  这是量化决策不同，不是尾 GOP 抖动。要试 VBR 就必须重立锚点、并重新确认画质口径。
- 另有一处值得记：`86a`/`86d` 逐字节相同 ⇒ VENC 的 VBR 状态也会锁存到某个稳定态，
  与 `docs/35` 里 4K 的“变体会锁存、不是每趟随机”是同一类现象。

## 五、码控能力探针：CBR / VBR / CQ 全支持

每趟 diag 都打了这一行（本轮 8 趟全部相同）：

```
encoder ok: oh_avc hw=true 1920x1080 input=Nv12
encoder bitrate modes: cbr=true vbr=true cq=true
```

- 位置：`concat-harmony/lib.rs` 建编码器后立即问 `bitrate_modes`，
  对应 `OH_AVCapability_IsEncoderBitrateModeSupported`。
- **含义**：CQ = 恒定 QP，是公开 NDK 里唯一的“质量档”；它支持 ⇒ 下一轮可以直接做
  “固定 QP/CQP”对照，不必碰私有接口。
- 配置约束（官方文档，写进下一轮实现前必读）：CQ 模式**不能再设 bitrate**
  （`bitrate` 与 `quality` 同时给会 `AV_ERR_INVALID_VAL`），质量值走
  `OH_MD_KEY_QUALITY`，取值范围要先问 `OH_AVCapability_GetEncoderQualityRange`。
  另有 SQR 模式（仅 HEVC，`OH_MD_KEY_MAX_BITRATE` + `OH_MD_KEY_SQR_FACTOR`）作为备选。

## 六、判据与回归口径（本轮没有改判据）

- **MP4 哈希不是正确性判据**，这段结论继续有效：v49 的 20 趟里 10 趟哈希不同、
  全部只差尾 GOP，像素摘要（`docs/40`：4K `410f9362…`、1080p `933a6fe4…`）没变。
- 回归顺序保持：先 `hash-diff.ps1` 比编码前 NV12 摘要 → 再 `regress.ps1` 看帧差与 PSNR；
  尾 GOP 1–12 帧、avg ≥ 45dB 判 WARN，不判 FAIL。
- **“逐字节”这条线现在的状态**：CBR 50% 复现（8 种变体）、尾段节流无效、VBR 50% 复现
  且换工作点。剩下没试的只有 CQ。

## 七、下一步（下一轮的入口与判据都定好）

1. **CQ 入口 87**：1080p 预取 + CQ，质量值取 `GetEncoderQualityRange` 的
   三个点（min / mid / max）各跑 2–3 趟，看 (a) 是否逐字节稳定、(b) 画质与 CBR40 谁高。
   实现面：`ffi::keys::QUALITY = "quality"`、`OH_AVRange` 结构 + `GetEncoderQualityRange`、
   `VideoConfig.quality`、`BitrateMode::Cq`；`options.quality` 传到 `lib.rs`，
   `render_video_slice` 加第 20 参。**别在管线上加等待**（本轮已证伪）。
2. 若 CQ 稳定但画质掉，做“CQ 定质量 + 尾段固定”的混合验证：先用 CQ 拿到确定性锚点，
   再回头量 CBR 的 50% 变体到底值不值 0.5–1.4s 的预取收益。
3. 4K 默认不动（52 预取 / 77 串行）；4K 是否也吃这 50% 变体，用 52/77 各 5 趟顺手记。
4. 若三条路都钉不住，就把“逐字节”降级为“像素一致 + 尾 GOP WARN”，
   把产品口径固定在 `docs/41` §三的默认矩阵上。

## 八、构建与设备

- **引擎重编**（v50，4 个文件）：SO 35,353,088B、SHA256
  `80f5d5a5…`（未 strip）；打进 HAP 的 strip 版 30,564,480B、SHA256 `a53bf80e…`。
  v49 的 SO 是 `5935c536…`（35,350,864B），差 2,224B。
- **HAP**：`1000050` 185,228,280B（尾段节流 + 84/85）；加入口 86 后重打为 `1000051`
  185,227,388B、SHA256 `6082956f…`，`pack.info` 两次都对上。
  `hvigor BUILD SUCCESSFUL`，18s 级（引擎已编好，只打 HAP）。
- **构建坑（新增，记牢）**：`PackageHap` 报 `Error Code: 00308018 Unknown Error` 时，
  真正的原因在 `.hvigor/outputs/build-logs/build.log` 里：`spawn java ENOENT`。
  只设 `JAVA_HOME` 不够，**必须把 `%JAVA_HOME%\bin` 加进 PATH**，否则打不出 HAP。
- 设备：开机 29,805–35,437s（8h17–9h50），20 趟 v49 + 8 趟 v50 全部 `fast state`
  （13.0–19.0ms/帧、1.6–2.3ms/MP）；收尾电池 28.0°C、充电口 27.9°C、射频板 26.6°C、
  system_h 28.15°C，无热积累。

## 九、证据清单

- `port/testdata/r40/`：v49 补的 16 趟（`v49-53e…t.*`）、`results.txt`、
  `cmp-53a-53{e,f,g,h,n,p,r,t}.txt`（8 份，全部 WARN·尾 GOP）。
- `port/testdata/r41/`：v50 的 8 趟（`v50-84a/b`、`85a/b`、`86a–d`）、`results.txt`、
  `v50-84a.diag.txt`（节流空转证据）、`cmp-anchor-84a/84b/85a/85b.txt`、
  `cmp-anchor-86a.txt`、`cmp-86a-86d.txt`（PASS·逐字节）、`sha256.txt`、
  `r41-hap-build.txt`、`r41-hap-build3.txt`（失败/成功两次构建）。
- 上一轮：`port/testdata/r39/`（v49 的 a–d 与锚点）、`docs/41`。
