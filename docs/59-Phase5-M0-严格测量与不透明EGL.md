# 第六十二轮：严格测量纠偏、弹窗归因修正与 EGL 实验否决（v79）

> 日期：2026-11-28 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 稳定构建：`1000072` · HAP 254,847,949 B `8ccf7187…` · SO 234,091,840 B `811175af…` · 证据 `port/testdata/r63/`
> 承接：docs/58 §六第 1 条。官方 `ui/`、`locales/`、`cards/`、`text-presets/` 260 文件零改写。

## 一、结论

- **修正测量污染**：`measure62.ps1` 的中文按钮名被 PowerShell 5.1 按 ANSI 解码，“清空统计”实际没有点中；
  此前 r62 的部分场景统计是累计值，不能继续当作严格的单场景 A/B。脚本已改用 Unicode 码点构造按钮名，
  并新增 `modal-isolated` / `modal-idle-isolated`，每轮先确认清零再开始。
- **修正弹窗归因**：官方 `primitives/modal.slint` 的新建弹窗 `drop-shadow-blur=0`、颜色透明；
  慢帧不是“对话框阴影”，而是**整屏半透明 dim + Femtovg 全场景重绘**。
- **不透明 EGL 实验否决**：`EGL_ALPHA_SIZE=0` 在正确接入预构建库后真机黑屏，
  `gl_surface=0x0`、`frames=0`。已恢复 `ALPHA_SIZE=8` 稳定基线；不采用该优化。
- **严格基线仍不达标**：RGBA8 隔离样本 render p50 6–8ms，p95 25–50ms，`gl_swap_over=0`；
  M0 的稳定 ≤16.7ms 门禁尚未通过。
- **修复 HAP 重复打包**：旧的 `projects/entry/libs/arm64/libconcat_ohos.so` 与 CMake 的
  `libs/arm64-v8a/libconcat_ohos.so` 同时入包，导致 422MB。删除旧原始副本、统一从 `projects/prebuilt/` 接入后，
  HAP 恢复 **254.85MB**，包内只保留一份 UI SO。docs/51 的复现命令已同步修正。

## 二、测量与归因

### 2.1 脚本修复（`port/tools/measure62.ps1`、`stats.ps1`）

- 按钮名改用 `[char[]]` 码点构造，避免 PowerShell 5.1 的 ANSI/UTF-8 解码问题。
- 左下角热区改为设备上验证过的 `(20,1850)`。
- 新增隔离场景：清零 → 隐藏 HUD → 打开弹窗 → 等待 → 关闭 → 显示 HUD → 读数。
- `stats.ps1` 从任意包含 `running=` 的文本节点提取统计，不再要求文本必须以它开头。

### 2.2 官方弹窗没有阴影

`ui/primitives/modal.slint:123-125` 对非 floating 弹窗设置：

- `drop-shadow-blur: 0px`
- `drop-shadow-offset-y: 0px`
- `drop-shadow-color: Colors.transparent`

Femtovg 的 `draw_box_shadow` 对透明颜色直接返回，因此新建弹窗没有阴影纹理成本。
剩余成本是每次光标/控件重绘都遍历并绘制整屏，包括覆盖全屏的半透明 `Theme.overlay`。

## 三、严格 RGBA8 基线（`port/testdata/r63/r63-strict-ab.txt`）

| 样本 | frames | frame avg/p50/p95 | render avg/p50/p95 | jank |
|---|---:|---|---|---:|
| open A | 20 | 10.97 / 6 / 25ms | 10.09 / 6 / 25ms | 30.0% |
| open B | 20 | 9.82 / 8 / 25ms | 8.98 / 6 / 25ms | 25.0% |
| 恢复后最终包 open | 19 | 10.71 / 6 / 50ms | 9.90 / 6 / 50ms | 26.3% |
| idle 5s + close | 26 | 11.83 / 8 / 25ms | 10.72 / 8 / 25ms | 38.5% |

- 所有有效样本 `gl_swap_over=0`、`gl_surface_error=none`、`present_fails=0`；慢帧仍在 render。
- p95 有 25–50ms 波动，说明当前不能宣称弹窗性能稳定达标。

## 四、不透明 EGL 否决与构建坑

1. 初次实验把新 SO 复制到 `entry/libs/arm64/`，但 CMake 实际从 `projects/prebuilt/` 取库；
   设备仍加载旧 RGBA SO，导致最初几组“不透明 A/B”无效，已从证据汇总中删除。
2. 修正接入路径后，`ALPHA_SIZE=0` 包真机 `gl_surface=0x0`、`frames=0`、截图全黑；
   证据为 `r63-alpha0-reject.jpeg` 与 `r63-alpha0-reject-stats.txt`。
3. 源码恢复 `ALPHA_SIZE=8`，重新构建并安装后 `gl_surface=2880x1920`、渲染与输入恢复正常。
4. 旧 `entry/libs/arm64/libconcat_ohos.so` 会被 Hvigor 直接打包，与 CMake 输出重复；
   本轮删除该会话生成的旧副本，后续只写 `projects/prebuilt/libconcat_ohos.so`。

## 五、验证

- `cargo test -p i-slint-backend-ohos --lib`：**8 passed, 0 failed**。
- `cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos`：通过。
- Hvigor 全清后 `assembleHap`：通过；HAP 254,847,949 B，包内一份 `libconcat_ohos.so`。
- 真机恢复验证：默认 GL、`gl_surface=2880x1920`、`gl_surface_error=none`、`present_fails=0`。
- 官方资产：`TOTAL fork_files=260 diff_entries=0`。

## 六、证据

`port/testdata/r63/`：

- `r63-strict-ab.txt`：有效严格 RGBA8 基线；无效 alpha=0 行已删除并注明原因。
- `r63-final-stats.txt` / `r63-restored-stats.txt`：恢复后最终包测量。
- `r63-alpha0-reject-stats.txt` / `r63-alpha0-reject.jpeg`：不透明 EGL 黑屏否决证据。
- `r62-hud-gl.jpeg`：恢复后 HUD，GL 与 surface 状态正常。
- `r63-hashes.txt`：稳定 SO/HAP、否决包哈希与测试摘要。

## 七、决定与下一轮

**决定：保留 RGBA8 稳定基线；不透明 EGL 列入平台不兼容项，不再尝试。**

下一轮优先做真正的局部重绘：为 GL 后端增加持久帧缓冲（或验证 preserved back buffer），
接入 Slint `PartialRenderingState` 的脏矩形，只重绘光标/控件变化区域。若平台不支持可靠保留，
则用离屏纹理 + 全屏 blit，并以同内容 PSNR 和 30 分钟 surface 重建长稳作为门禁。
设置/媒体各页逐屏验证排在局部重绘之后；docs/58 的累计帧数据保留为历史，但不再作为性能结论依据。
