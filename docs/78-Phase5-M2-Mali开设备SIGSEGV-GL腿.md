# Phase 5 · M2：Mali 开设备 SIGSEGV 的 GL 腿（r88）

> 日期：2026-12-01 21:20–22:10 CST
> 设备：HarmonyOS `WEB-W00` / `45P0225805000443`，2880×1920，Mali-G920（Maleoon 920）
> 包：`com.concutharmony.editor`，versionCode **1000101**（沿用 r87，未升版本）
> 结论：**稳定性硬门槛找到可复现的规避路径**——OHOS 的合成器改为 **OpenGL ES 优先**，Vulkan 只作后备；启动画卡片、打开工程开预览这两个“开设备窗口”都走 GL 后，37 次干净启动 + 8 次导入/预览 + 4 次导出 **0 崩溃**。功能闭环（1080p 导入/预览、720p 多素材导出、带特效导出、CPU 兼容模式）全部复验通过。

## 一、归因：崩溃有两个窗口，不只在“导入”

r86 的 20 次 soak 中 4 次死在 33 s，脚本把它记成“导入开工程时”；r87 又把两次真实样本记成 `libEGL_impl.so`。r88 先做了一次**不点任何 UI**的裸启动探针（`bm clean -d` → `aa start` → 每秒查 pid），把时间线拆开：

| 观察 | 数字 | 说明 |
|---|---|---|
| 裸启动探针 | **1/6 崩溃**，死在启动后 **1 s** | `cards=0`、`gpu-open.lock` 还在；什么都没点，进程已没 |
| r85 hd14 cppcrash | `Process life time:5s`，线程 **`concat cards`** | 栈顶两帧 `libmaleoon_v200.so`，`create_bind_group_layout` |
| r88 基线日志 | `cards: drawing 107 cards on ...` 之前就死 | 卡片线程正在给 107 张特效卡建合成器 |

结论：`Studio::reload_packages` 在启动时调 `plan_cards()`，卡片线程用 `WgpuCompositor::new()` 开**第一个** Vulkan 设备（`Backends::VULKAN`）；打开工程后，预览的 headless `Ladder` 再开**第二个** Vulkan 设备（R1 读回）。两次都走 Mali 的 `request_device → vkCreateDescriptorSetLayout`，随机 SIGSEGV：

- 启动窗口：r88 裸探针 1/6；r85 cppcrash 线程名是 `concat cards`。
- 导入窗口：r86 4/20（33 s），此时卡片早已画完并释放设备，开的是预览设备。

r87 文档里的 `libEGL_impl.so+0x594e60` 应读作 `libmaleoon_v200.so+0x594e60`（r85 cppcrash 的真实栈）；r87 的 `r87-real-crash-sig11.txt` 只有 signal 与 maps、没有栈，不能定位到库。两个窗口合计约 **5/26 ≈ 19%** 的失败率。

## 二、改动

### 2.1 OHOS 的 rung 首选 GL

`port/engine/crates/concat-render/src/gpu.rs::WgpuCompositor::rungs_for`：

```rust
let own = if cfg!(target_env = "ohos") {
    wgpu::Backends::GL
} else if android && safe {
    wgpu::Backends::GL
} ...
```

- 只改 `own`（首选 rung）。`[own, wgpu::Backends::all()]` 的结构不变，GL 适配器打不开时仍会落到 `all` 里的 Vulkan，再落到软件适配器/CPU。
- 桌面、Android、Apple 的分支未动；`CONCAT_GPU=software` 的 `software_only` 语义未动（OHOS 上仍会落到 CPU，r87 compat 已复验）。
- 预览/导出仍是 R1 读回（`Monitor` 在 OHOS 没有窗口设备），GL 只替换设备后端，不改变上屏路径。

### 2.2 卡片日志带上后端

`port/engine/crates/concat-host/src/cards.rs`：建好 Painter 后打一行

```text
cards: drawing 107 cards on Maleoon 920 (Gl)
```

启动探针据此逐轮断言“这一轮真的走 GL”，而不是只看“卡片画出来了”。

## 三、真机验证

### 3.1 干净启动：1/6 → 37/37

| 组 | 次数 | 结果 |
|---|---|---|
| 基线（Vulkan 优先，r87 包） | 6 | 5 PASS / **1 CRASH**（1 s，`cards=0`，`lock=True`） |
| GL 包第一批 | 1 | PASS，日志 `cards: drawing 107 cards on Maleoon 920 (Gl)` |
| GL 包第二、三批 | 12 + 12 | 24/24 PASS，`cards=108`、`lock=False` |
| GL 包第四批（逐轮读后端） | 12 | 12/12 PASS，`backend=Gl`、`cards=108`、`lock=False` |

合计 **37 次干净启动 0 崩溃**；若失败率仍是 20%，37 次全过的概率约 0.8^37 ≈ 0.03%。

### 3.2 打开工程 / 预览 / 导出

脚本 `keyboard88.ps1`（`flow` / `effect` / `soak`）。坐标按 2880×1920 标定。

| 场景 | 结果 |
|---|---|
| 四素材 36 s / 720p，`concat-multi.json` | `assets=4 copied=4`；预览 `previews draw on Maleoon 920 (Other, Gl)`；进程 6 s 内 pid 不变 |
| 导出 | `Movies/r82multi.mp4` **13,122,502 B / 36.000 s / avc1 / 1280×720**；日志 `export drawing on Maleoon 920 (Other, Gl)`，无 `drawn on the CPU` |
| 1080p 单素材 60 s | `assets=1 copied=1 bytes=105,907,551`；界面 1920×1080 / 1:00；预览同一 GL 行 |
| 特效工程 `concat.vignette` 6 s | 预览可见暗角；导出 **1,807,439 B / 6.000 s / 1280×720**；抽帧 `r88-gpu-frame3.png` 暗角在片子里（清单 `tmp-tools/r82proj/concat-effect.json`，`keyboard88.ps1 -Mode effect` 推送） |
| 导入/预览 soak | **8/8 PASS**，每轮 `alive=True`、`preview=Gl`、`late_open_done=1` |

四素材导出连跑三次的字节数：13,123,057 / 13,122,946 / 13,122,502 B（差 ≤555 B），说明 GL 合成是确定性的，不是“某次碰巧”。

导出计时：21:37:21 开工程、21:37:37 完成，**约 16 s 出 36 s / 720p（≈67 fps，含 4 路解码）**。

### 3.3 兼容模式与熔断回归

- `keyboard87.ps1 -Mode compat`：设置关 GPU → 启动日志 “the setting to draw on the GPU is off” → CPU 预览 → CPU 导出 **1,024,535 B / 6.000 s**、`done in 1.86 s · 180 frames at 97.0 fps, drawn on the CPU` → 设置开回 GPU → 清标记 → 重启后无 CPU rung。**PASS**。
- `keyboard86.ps1 -Mode breaker`：锁 → 强杀 = `origin=unclean`；设置开回清 `flag/lock`；HUD 崩溃夹具仍能落 `origin=crash`。**PASS**。
- 说明：GL 设备打开仍走 `note_device_open_started/clear_device_open_note`，熔断标记与 r86/r87 完全同一套；真实锁里的 `backends=GL` 会替代 fixture 的 `VULKAN`，归因代码不依赖该字段。

## 四、结论

1. **M2 稳定性的 Mali 硬门槛有了平台腿解法**：OHOS 引擎不再默认走 Vulkan。卡片、预览、导出三条开设备路径都验过；37 次启动 + 8 次导入 + 3 次导出 0 崩溃。
2. **功能不回退**：720p 多素材、1080p 单素材、带特效工程、CPU 兼容模式、熔断恢复全部通过；导出仍用 `oh_avc` 硬件编码。
3. **官方 UI/资产零改动**：`official-assets.ps1`：ui 82/82、locales 26/26、cards 107/107、text-presets 45/45，**260 文件 diff=0**。
4. **Vulkan 仍在后备链**：GL 适配器打不开时会落回 Vulkan，届时 Mali 驱动仍可能随机崩；熔断会在下一次启动按住它。是否在 OHOS 上彻底去掉 Vulkan，留待 GL 腿跑更长稳（如 2 小时压力 + 4K/HDR 样本）后再定。

## 五、构建与产物

| 项 | 值 |
|---|---|
| SO | `projects/prebuilt/libconcat_ohos.so`，**234,455,856 B**，SHA256 `5BD76AEB2335997E400CA7DEAF50D591D7AE8A022A0594BA121CBBE9999BD0C1` |
| HAP | `projects/entry/build/default/outputs/default/entry-default-signed.hap`，**422,412,194 B**，SHA256 `B3EF57903884A454D0862773462435D7636B56DF6A4899E45015C9FD1E061CD7`（前缀 `B3EF5790`） |
| 版本 | versionCode **1000101**（沿用 r87；本轮未改 manifest） |
| 构建 | `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`：**9 min 02 s**（改动 `concat-render`/`concat-host` 触发的全链重编，非增量 20 s）；`hvigorw assembleHap`：**16.905 s** |
| 官方资产 | 260 文件 diff=0（见 §四.3） |
| 脚本 | `port/tools/startup88.ps1`（启动裸探针）、`port/tools/keyboard88.ps1`（`flow` / `effect` / `soak` / `startup`） |
| 证据 | `port/testdata/r88/`：`r88-startup-summary.txt`（基线 1/6）、`gl1/`、`gl12/`、`gl12b/`、`gl12c/`、`flow4/`、`effect1/`、`hd2/`、`soak8/`、`compat/`、`breaker/` |

## 六、遗留

- **GL 腿的 HDR/半浮点**：`gpu.rs` 对不能渲染到 `Rgba16Float` 的 GLES 设备走 `WORK_FALLBACK`（8 bit + sRGB）。Maleoon 920 本轮只验 SDR；HDR 素材在 GL 腿上的表现未测。
- **4K / HEVC / 硬件解码**：本轮仍是 720p/1080p、H.264、软解；`oh_avc` 硬件编码只验 720p。
- **Vulkan 后备风险**：GL 适配器在后台/上下文丢失后重建失败时，链会落到 Vulkan；这条路径需要长稳样本。
- **两个 GL 设备**：卡片线程一个、预览 headless 一个，先后使用；尚未合并成进程级单设备。合并能省一次开设备，但改动面比本轮大，留待 M3 前评估。
- **r87 文档勘误**：`docs/77` §3.4 的 `libEGL_impl.so+0x594e60` 实为 `libmaleoon_v200.so+0x594e60`（r85 cppcrash 栈）；r87 的 sig11 报告无栈。后续引用以 r88 §一 为准。
