# 第三十二轮：NV12 单次 compute dispatch（v40，本地验证）

> 日期：2026-11-26 · 承接 `docs/30` §11.3 与 `docs/35` §七.5
> 构建：`versionCode 1000040`（v40）
> 状态：本地实现与构建完成；真机部署、性能 A/B、帧级回归按用户要求暂停
> 证据：`port/testdata/r34/results.txt`、`port/testdata/r34/sha256.txt`

## 一、结论

- 外部 NV12 的 Y/UV 转换从**两次 render pass**改为**一次 compute dispatch**：每个 invocation 处理一个 2×2 色度块，读取 4 个画布 texel，同时写出 4 个 Y texel 和 1 个 UV texel。
- 单次 dispatch 不仅少一次 pass，还把纹理读取量从约 **5N 降到 4N**：原 Y pass 读 N 次、UV pass 读 4N 次；新实现复用同一块的 4 次读取。
- 设备不支持 R8/Rg8 storage texture 时自动保留原双 pass 路径，不改变既有可用性。运行时 path 分别记录为 `-planes125-compute` 与 `-planes125`。
- 定向 GPU 测试通过：full/limited range、stride 18/24/32 下，**可见 Y 与完整 UV 均和双 pass 参考逐字节一致**。
- 鸿蒙交叉编译与 HAP 构建通过，产物版本号为 `1000040`。本轮没有安装到真机，也没有性能收益结论。

## 二、实现

### 2.1 shader

`port/engine/crates/concat-render/src/gpu.rs`：

- 新增 `cs_nv12`，workgroup 为 `8×8`，每个 invocation 对应一个 UV texel。
- 复用 `encoded_at`、BT.709 luma 与 chroma 公式，保证和原 fragment shader 同一数学路径。
- 对 stride padding：Y padding 写 0；UV padding 沿用原实现的边缘钳制。
- 为避开本地后端在分支式 Y 写入上的问题，4 个 Y 写入改为无条件 `textureStore`，用 `select` 选择可见像素或 0。

### 2.2 pipeline 与分派

- 新增按 range 缓存的 compute pipeline 与 bind group layout。
- binding 0 绑定画布纹理，binding 1/2 分别是 `r8unorm` 与 `rg8unorm` write-only storage texture。
- dispatch 网格按 UV 尺寸计算：`ceil(uv_width / 8) × ceil(uv_height / 8)`。
- `render_into_nv12` 在设备特性与纹理 usage 都满足时走 compute，否则走原两次 `Self::copy`。

### 2.3 外部 native buffer

`port/engine/crates/concat-harmony/src/vulkan_surface.rs`：

- `import_nv12` 增加 `storage` 参数；只有启用单 dispatch 时才给 VkImage 增加 `VK_IMAGE_USAGE_STORAGE_BIT`。

`port/engine/crates/concat-harmony/src/lib.rs`：

- wgpu 外部纹理描述与 wgpu-hal `TextureUses` 同步增加 storage usage。
- diag 增加 `NV12 conversion single compute dispatch / two render passes`。
- path 后缀区分 `-planes125-compute` 与 `-planes125`。
- 设备创建时仅在 adapter 支持 `TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES` 的情况下请求该特性。

### 2.4 版本

- `projects/AppScope/app.json5`：`1000039` → `1000040`。
- `projects/entry/src/main/ets/pages/Index.ets`：标题 v39 → v40。

## 三、验证

### 3.1 定向 GPU 一致性

新增测试 `nv12_single_dispatch_matches_the_two_render_passes`：

- 画面：18×10 渐变。
- range：full / limited。
- stride：18 / 24 / 32。
- 比较口径：可见 Y 逐字节、完整 UV 逐字节。

结果：**PASS**。

### 3.2 鸿蒙交叉编译

```powershell
cargo build -p concat-harmony --release --target aarch64-unknown-linux-ohos
```

结果：**PASS**。现有 workspace 警告与本轮改动无关。

### 3.3 HAP

```powershell
node "D:/Program Files/DevEco Studio/tools/hvigor/bin/hvigorw.js" --mode module -p product=default assembleHap --no-daemon
```

结果：**BUILD SUCCESSFUL**；`pack.info` 中 `version.code=1000040`。

SHA256：

```text
7ac333c582cc8eef140f1ad4f0a17d2d92615a441ddb548abf8e66a11ac3b4cc  entry-default-signed.hap
f6f41a79e8edebc16c0d09b651d1dd23e3a5a1d4cbf9edffbd66d85c0dcbf45e  libconcat_harmony.so
```

### 3.4 全量测试与静态检查

最终定向复测再次 **PASS**。并行全量测试因多个 GPU 测试互相等待被停止；随后改为 `cargo test -p concat-render -- --test-threads=1`，结果 **131 passed / 0 failed / 1 ignored**（唯一 ignored 为需要下载模型的 `upscale_speed` benchmark），耗时 604.82s。

`cargo clippy -p concat-render --lib --no-deps -- -D warnings` 被既有 `chunks_exact*` 新 lint 挡住，告警位于 `gpu.rs`、`metrics.rs`、`reference.rs`、`transitions.rs`、`upscale.rs` 的既有代码；本轮新增代码没有对应告警。

## 四、采样暂停

按用户指示，3/4 小时真机采样暂不执行：

- 调度进程 `runtime-schedule.ps1` pid 25588 已停止。
- `port/testdata/r33/runtime-scheduler.log` 已记录 `up180/up240 deferred`。
- 现有 v39 采样账本保持不变，未安装 v40，未新增真机样本。

## 五、下一步

1. 全量测试结束后复跑定向 NV12 测试并补齐本文件结果。
2. 用户明确恢复真机工作后，再安装 v40 并验证 Maleoon Vulkan 上的 R8/Rg8 storage 写入。
3. 真机首轮只做正确性：检查 path 是否为 `-planes125-compute`，拉取 diag/MP4，走 `regress.ps1` 做 framemd5/PSNR。
4. 正确性通过后再做性能 A/B；当前不宣称 1%–2% 收益。
5. 3/4 小时采样继续暂停，直到用户明确要求恢复。

## 六、改动文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-render/src/gpu.rs` | compute shader、pipeline/bind layout、单 dispatch、设备特性请求、回退路径 |
| `port/engine/crates/concat-render/src/gpu/tests.rs` | 新增单 dispatch 与双 pass 的逐字节一致性测试 |
| `port/engine/crates/concat-harmony/src/vulkan_surface.rs` | 外部 NV12 VkImage 条件增加 storage usage |
| `port/engine/crates/concat-harmony/src/lib.rs` | wgpu 外部纹理 storage usage、path/diag、v40 接入 |
| `projects/entry/src/main/ets/pages/Index.ets` | 标题 v40 |
| `projects/AppScope/app.json5` | `versionCode 1000040` |
| `port/testdata/r34/` | 本轮本地验证账本与产物哈希 |
