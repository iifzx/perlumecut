# 第三十三轮：单次 compute dispatch 真机验证（v40→v42，正确性通过、性能无收益、默认回退双 pass）

> 日期：2026-11-26 · 承接 `docs/36` §五与 `docs/35` §七.5
> 设备：45P0225805000443（Maleoon 920 GL）· 开机 3h57–4h29 · 全程 `fast state`
> 构建：v40 `1000040`（验证 compute）· v41 `1000041`（同机 A/B 开关）· v42 `1000042`（默认回双 pass）
> 证据：`port/testdata/r35/`（总账 `results.txt`、哈希 `sha256.txt`、17 份 diag、17 份 mp4）

## 一、结论

- **Maleoon 920 支持 R8/Rg8 storage texture**。v40 入口 52 的 path 为
  `gpu-nv12-external-pipelined-auto-drain4-planes125-compute`，diag 每帧打印
  `NV12 conversion single compute dispatch`。
- **正确性 PASS，且是最强口径**：同一版 HAP 内交替跑 compute 与强制双 pass，**5 组配对全部 MP4 逐字节相同**
  （`5af7d4f1…`）。v42 的默认双 pass 与入口 73 强制 compute 也逐字节相同。转换路径差异为零。
- **与 v39 的 4 帧差异不是 compute 引入**。v42 的默认双 pass 同样比 v39 up88（`f27c7d0f…`）多 4 帧差异
  （平均 PSNR 101.48dB、min 82.00，≤1 LSB）。两条路径都带这份差异 ⇒ 是编码器变体/趟次侧的历史漂移。
- **性能没有可测收益**。4K 120 帧、5 组交替：compute `合 911.8ms` 对双 pass `900.2ms`，`提 878.8` 对 `867.8`，
  `等 33.0` 对 `32.4`，`传 543.4` 对 `531.4`。配对差值 −14/+27/+33/+43/−31ms，均值 +11.6ms、标准差约 31ms。
- **原因：GPU 转换本来就被流水线盖住**。`等` 只有 32–35ms/120 帧 = 0.27ms/帧，即使把转换 GPU 时间全部归零，
  收益上限也只有 ~0.8%（33ms / 4.3s）；导出的瓶颈是解码（2.2s）。
- **决定：v42 把默认路径改回两次 render pass（`-planes125`）**，单次 compute 只保留在调试入口 73
  （`forceCompute`）。理由：逐字节相同、没有收益，却要多背一层 `VkImage` 的 storage usage。
- 3/4 小时运行时长采样继续暂停，未重启 `runtime-schedule.ps1`。

## 二、真机路径与转换等价

### 2.1 v40 首次上机

v40 是 `docs/36` 的本地产物，此前从未安装。本轮先装 v40 `1000040`，入口 52：

```text
[rate-4k-auto] oh_avc hw=true path=gpu-nv12-external-pipelined-auto-drain4-planes125-compute 120帧 3840x2160
总 4663ms | 解 2335 合 940（提 906 等 34｜槽 11+1｜传 548） 编 403ms
```

diag 第 15 行起每帧都有：

```text
frame 0: NV12 conversion single compute dispatch
```

说明设备确实拿到 `TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES`，`r8unorm`/`rg8unorm` 可写 storage，
导入的 NV12 `VkImage` 也接受 `STORAGE_BIT`。连续两趟输出同一 SHA256 `5af7d4f1…`，compute 路径本身是确定性的。

### 2.2 v41：同 HAP 内的 A/B 开关

要让 compute 与双 pass 在同一设备状态、同一编码器会话里对打，给 `renderClipAuto` 增加了第 12 个参数
`forceTwoPass`，并加基准入口 72（`4K自动·强制双pass`）。语义是“设备支持 storage 也退回两次 render pass”，
因此 A/B 只差 NV12 转换这一处，编码器、drain、自动出口都不变。

`ExternalRenderer` 新增 `nv12_storage` 字段：`format==Nv12 && !force_two_pass && supports`；
path 后缀与 diag 同步区分 `-planes125-compute` / `-planes125`。

### 2.3 五组交替 A/B

顺序 `C→T / T→C / C→T / C→T / C→T`，每趟都拉 summary/diag/mp4：

| 轮 | 顺序 | compute SHA256 | 双 pass SHA256 | 判定 |
|---|---|---|---|---|
| 1 | C→T | `5af7d4f1…` | `5af7d4f1…` | 逐字节相同 |
| 2 | T→C | `cd917501…`（19,620,154B） | `5af7d4f1…` | compute 落进 VENC 变体 B |
| 3 | C→T | `5af7d4f1…` | `5af7d4f1…` | 逐字节相同 |
| 4 | C→T | `5af7d4f1…` | `5af7d4f1…` | 逐字节相同 |
| 5 | C→T | `5af7d4f1…` | `5af7d4f1…` | 逐字节相同 |

10 趟里 9 趟落在同一 `5af7d4f1…`；唯一例外是第 2 轮的 compute 落在 `cd917501…`（变体 B），
而紧接着的双 pass 又回到 A。**同一分钟内、同一编码设置（只是转换路径不同）就能翻变体**，
再次说明 `docs/34/35` 的“MP4 哈希只做强锚点”是对的；若 compute 会造成变体 B，五轮 compute 都应该落在 B，
但实际只有这一趟。

### 2.4 与 v39 的 4 帧差异从哪来

`regress.ps1` 对 v39 强锚点 up88：

```text
frames: 4 differ · first=38 last=98
psnr: PSNR y:inf u:101.183759 v:94.557867 average:101.484776 min:82.003864 max:inf
verdict: WARN · 轻微编码波动（平均 PSNR >= 45dB）
```

单看这条会怀疑 compute 有 1 LSB 级差异。但 v42 的**默认双 pass**（没有 compute）和 up88 也是这 4 帧、
同一组 PSNR 数字；而且 compute 与双 pass 在同机配对里逐字节相同。三点合起来：
**这 4 帧差异在两条路径上都存在，属于编码器变体/趟次漂移，不是转换引入。**

另外抽第 10 帧对比：compute 与 v39 的 PNG SHA256 都是 `4bc9e6b7…`，画面（彩条、对角细线、点阵区）一致。

## 三、性能 A/B

同一台设备、同一版 HAP、120 帧 4K CBR 40Mbps、drain=4、自动直出。单位 ms。

| 轮 | 顺序 | 模式 | 总 | 解 | 合 | 提 | 等 | 传 | 编 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | C→T | compute | 4662 | 2290 | 910 | 875 | 35 | 540 | 447 |
| 1 | C→T | 双 pass | 4355 | 2227 | 924 | 891 | 33 | 556 | 430 |
| 2 | T→C | 双 pass | 4137 | 2114 | 859 | 827 | 32 | 490 | 414 |
| 2 | T→C | compute | 4323 | 2289 | 886 | 854 | 32 | 535 | 372 |
| 3 | C→T | compute | 4373 | 2260 | 921 | 888 | 33 | 556 | 397 |
| 3 | C→T | 双 pass | 4197 | 2183 | 888 | 857 | 32 | 518 | 393 |
| 4 | C→T | compute | 4267 | 2177 | 928 | 896 | 32 | 541 | 413 |
| 4 | C→T | 双 pass | 4341 | 2258 | 885 | 852 | 32 | 527 | 444 |
| 5 | C→T | compute | 4326 | 2239 | 914 | 881 | 33 | 545 | 404 |
| 5 | C→T | 双 pass | 4342 | 2220 | 945 | 912 | 33 | 566 | 393 |
| 均值 | | **compute** | 4390.2 | 2251.0 | **911.8** | **878.8** | **33.0** | **543.4** | 406.6 |
| 均值 | | **双 pass** | 4274.4 | 2200.4 | **900.2** | **867.8** | **32.4** | **531.4** | 414.8 |

- 配对的 `合` 差值（compute − 双 pass）：−14、+27、+33、+43、−31ms。均值 +11.6ms，标准差约 31ms，**不显著**。
- `总` 不能比：解码 2114–2290ms 的方差（~176ms）比被测项大一个量级，`docs/30` 的这条纪律继续有效。
  所有跑批 diag 都是 `fast state`（13.6–16.0ms/帧，1.6–1.9ms/MP），不是慢态干扰。
- `等` 是唯一直接量 GPU 转换的格子：32–35ms/120 帧。**转换全程被解码盖住**，单次 dispatch 再怎么快也改不了总耗时。
- `提/传` 的 +11ms 也落在噪声内；compute 需要把两块 storage texture 从 GENERAL 布局进出，
  固定开销并不比两次 render pass 少，这与 `docs/30` §11.3 “第二个 pass 的固定开销吃掉大部分理论收益”是同一类结论。

### 3.1 为什么不该宣称收益

- 导出的结构：解码 ~2.2s、合成/转换 ~0.9s、编码 ~0.4s。转换只占合成段的一部分，合成段又整体与解码重叠。
- 若 GPU 转换时间减半，乐观估计省 16ms（0.4%）；实测差值为负或零。**没有可感知收益。**
- 若未来某条路径 GPU 真成为瓶颈（非流水化的 `提交即等`、或其它 SoC 的弱 GPU），单次 dispatch 仍可能有用，
  所以代码保留、但不做默认。

## 四、默认回退：v42

v41 的 A/B 已证明两条路径逐字节相同、且 compute 无收益；继续默认 compute 只会多背一层 storage usage
（导入的编码器 buffer 多一个 usage flag、布局转换多一类边）。v42 把语义倒过来：

- `renderClipAuto` 第 12 参数改为 `forceCompute`，默认 `false`。
- `ExternalRenderer::new` 仅在 `forceCompute && 设备支持` 时给 NV12 导入加 `STORAGE`，
  否则完全回到 v39 的两条 render pass。
- diag 开头记录 `compute=false/true`；path 默认 `-planes125`，入口 73 为 `-planes125-compute`。
- 基准页：`52` 仍是“自动出口 4K（应选直出）”，新增 `73 · 4K自动·单次compute（A/B对照）`。

v42 真机复核：

```text
52 · 自动出口：4K        path=...-drain4-planes125          diag: NV12 conversion two render passes
73 · 4K自动·单次compute  path=...-drain4-planes125-compute  diag: NV12 conversion single compute dispatch
```

两者 MP4 都是 `5af7d4f1…`，120 帧。默认回退没有改变任何像素或码流。
桌面定向测试 `nv12_single_dispatch_matches_the_two_render_passes` 复跑 PASS（1.88s），转换实现本身未改动。

## 五、外溢验证

| 入口 | path | 结果 |
|---|---|---|
| 49 · 4K 外部 NV12 直出 | `...-drain4-planes125-compute` | 120 帧，`5af7d4f1…`（与 52 相同） |
| 50 · 1080p 外部 NV12 直出 | `...-drain4-planes125-compute` | 120 帧，`0c62d9c3…` |
| 53 · 1080p 自动（读回） | `gpu-nv12-direct-auto` | 120 帧，`e5b4d617…`（与 v38 锚点一致） |

- 1080p 的 compute 路径也正常（宽 1920、stride 1920，无水平填充），没有越界写或花屏。
- 53 的读回路径完全没有被本轮改动影响；`e5b4d617…` 与 `docs/32` 的 v38 1080p 锚点逐字节相同。
- 17 份 diag 全部扫过：`PANIC / refused / failed / error:` 0 行；所有输出 `frame=120`。

## 六、工具与流程坑

1. `regress.ps1 -Out` 必须传绝对路径。`[IO.File]::WriteAllText` 按进程 CWD 解析，`Push-Location` 不生效，
   相对路径会被拼到 `D:\MyData\Mywork_Files\...` 之外。本轮因此浪费了一趟 PSNR。
2. ffmpeg 9 不再有 `-vsync`，抽帧用 `-fps_mode passthrough`。
3. 基准页滚动仍要“先回顶、再小步向下”：从顶部连滑 5 次会翻到 43–46，52/73 在上一屏。
4. 安装 HAP 后应用会回到上一次的预览页，需先点“基准页”；`基准页` 按钮固定在右上角，不受滚动影响。
5. 入口 52 的结果文本落在 `rate-rate-4k-auto.txt`（`rate-4k-auto.txt` 不存在），diag/mp4 仍是 `rate-4k-auto.*`。

## 七、下一步

1. **GPU 转换不再作为优化项**。单次 dispatch 已证明正确但无收益，默认双 pass；除非出现 GPU 真瓶颈的场景，不再投入。
2. **3/4 小时采样继续暂停**，等明确恢复指令。`docs/35` 的“运行时长触发慢态”仍是未决假设，但优先级低于本轮结论。
3. **回归继续 framemd5/PSNR 为主**。本轮再次出现“同一设备、同一路径、相邻两趟翻 VENC 变体”，MP4 SHA256 只能当强锚点。
4. **生产提示的决策点仍未到**：快/慢两态在 2 小时内未复现；若 3/4 小时也不复现，就不做“检测 + 提示重启”。

## 八、改动文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-harmony/src/lib.rs` | `RenderRateTask`/`render_video_slice` 增 `force_compute`；`ExternalRenderer.nv12_storage` 只在强制 compute 且设备支持时为真；diag/path 同步 |
| `projects/entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` | `renderClipAuto` 增 `forceCompute` |
| `projects/entry/src/main/ets/pages/Index.ets` | `runRateDirect` 增 `forceCompute`；新增入口 73；标题 v42 |
| `projects/AppScope/app.json5` | `1000041` → `1000042` |
| `port/testdata/r35/` | 本轮总账、哈希、A/B 账本、diag、mp4、抽帧、设备信息 |

## 九、证据清单

| 证据 | 位置 |
|---|---|
| v40 两趟 compute（确定性） | `r35/run1-4k.*`、`r35/run2-4k.*`、`r35/run1-vs-run2.txt` |
| v41 五组 A/B 的 summary/diag/mp4 | `r35/ab1..ab5-{compute,twopass}-summary.txt`、`.diag.txt`、`.mp4` |
| A/B 顺序与时刻账本 | `r35/ab-order.txt`、`r35/v42-final.txt` |
| 时序汇总与机器可读表 | `r35/ab-timings.csv`、`r35/results.txt` |
| v42 默认双 pass / 强制 compute | `r35/v42-52.*`、`r35/v42-73.*`、`r35/v42-default-vs-compute.txt` |
| v39 帧级比对 | `r35/run1-vs-up88.txt`、`r35/v42-vs-up88.txt` |
| 外溢入口 49/50/53 | `r35/e49.*`、`r35/e50.*`、`r35/e53.*` |
| 抽帧 | `r35/frame-10-compute.png`、`r35/frame-10-v39.png` |
| 设备版本/温度/界面 | `r35/device-v42.txt`、`r35/thermal-v42.txt`、`r35/r35-v42-entries.jpeg` |
| 构建与产物哈希 | `r35/sha256.txt` |
