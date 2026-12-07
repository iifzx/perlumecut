# 第二十二轮：真实导出接入 wgpu 外部纹理与 EOS 队列回归

> 日期：2026-11-25 · 承接 `docs/25` §10.7
> 设备：45P0225805000443 · MatePad Pro 13.2 · Kirin 9020 / Maleoon 920 · API 26
> 构建：`versionCode 1000027`（v27）

## 一、目标与结论

把第 21 轮 44 号探针验证过的 `wgpu → VkImage → OH_AVCodec input buffer` 通路接入真实切片导出，不替换既有 31/33/34 号读回基准。

- `concat-media` 新增外部 RGBA 输入窄口：可用性判断、等待空闲输入槽、推入已渲染 native buffer；帧计数与 PTS 仍由编码器统一管理。
- `concat-harmony` 新增 `ExternalRenderer`，按输入槽缓存 wgpu 外部纹理；GPU `poll(Wait)` 成功后才 push。每帧推入后，下一帧解码/合成与上一帧编码重叠。
- 导入、包装、渲染或 GPU 轮询失败时，丢弃外部纹理并重建合成器，当前帧切回 RGBA 读回；push 失败直接终止，避免重复或丢帧。
- `render_into` 增加 OOM/Validation/未捕获错误检查，GPU 拒绝的帧不会推入编码器。
- EOS 包队列抽成无平台依赖模块，重复 PTS 包被丢弃；同时修复“首个实际输出包才附加 codec config”，避免首项被丢弃时配置一起丢失。

## 二、代码改动

| 文件 | 改动 |
|---|---|
| `concat-media/src/encode.rs` | `ExternalInput`；`external_rgba_available` / `begin_external_rgba` / `push_external_rgba`；接入独立包队列模块 |
| `concat-media/src/encode/oh.rs` | 外部输入 query/native/capacity/push；fed/written/drain 统一计数； packet queue 委托 |
| `concat-media/src/encode/oh_packet_queue.rs` | 无 FFmpeg/OH 依赖的 PTS 过滤与 codec config 附加策略；两条宿主回归测试 |
| `concat-harmony/src/lib.rs` | `ExternalRenderer`；真实导出外部纹理分支、失败退路、帧数断言；`renderClipExternal` NAPI 入口 |
| `concat-render/src/gpu.rs` | `render_into` 的错误域检查 |
| `projects/entry/.../Index.ets` / `Index.d.ts` | 45（4K）/46（1080p）外部纹理 A/B 入口 |
| `projects/AppScope/app.json5` | `versionCode 1000027` |

## 三、验证

### 已通过

- OHOS release 交叉编译：`cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos`。
- EOS 队列宿主测试：`rustc --edition=2024 --test crates/concat-media/src/encode/oh_packet_queue.rs`，2/2 通过。
- ArkTS 编译与 HAP 打包。

### 真机结果：未通过，已阻断

- v27 安装成功；45 号 4K 与 46 号 1080p 点击后进程均以 `SIGABRT(SI_TKILL)` 退出，未产生有效报告或 MP4。
- 崩溃线程 `OS_FFRT_2_2`，栈顶为 Rust panic/abort，经 `napi_ohos::async_work::execute<RenderRateTask>`；平台编码器日志显示 `input cnt: 0`，尚未推送首帧。
- 证据：`port/testdata/r21/crash-hilog.txt`、`build.txt`、`sha256.txt`。结构化 faultlog 位于系统受限目录，hdc 无读取权限。
- 因此本轮只确认“代码可编译、测试可运行、新入口可调用”，**不确认零拷贝真实导出正确性或性能收益**。旧 31/33/34 号入口未改行为。

## 四、下一轮（第一优先：修复真机 panic）

1. 给 Rust panic hook 接入 hilog，或在 quick/debug 符号构建中复现 45/46，取得 panic 文本与准确源码行。
2. 重点审计 `ExternalRenderer::render` 的 native guard 移动、wgpu 外部纹理 drop 回调、错误域 `pop` 与 NAPI 异步错误返回；不得用捕获 panic 掩盖生命周期错误。
3. 修复后先跑 46 号 12 帧 smoke，再跑 45 号 120 帧；最后与 31/33/34 号同机交替 A/B。
4. 检查真实素材解码帧数、封装帧数、EOS 重复 PTS 丢弃数。
5. 固定开销、1080p 解码异常、10-bit 与人眼对比仍按 `docs/24` 顺延。
