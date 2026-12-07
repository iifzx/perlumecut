# HAP 集成暂存区（Phase 1 真机验证）

DevEco Studio 生成工程后，按下面的映射把本目录内容放进工程（假设工程名 `ConcutHarmony`、
模块名 `entry`、包名 `com.concutharmony.editor`——包名以你创建时填的为准，不影响集成）。

## 文件映射

| 暂存文件 | 目标位置（DevEco 工程内） |
|---|---|
| `libs/arm64/libconcat_harmony.so` | `entry/libs/arm64/libconcat_harmony.so` |
| `cpp/types/libconcat_harmony/Index.d.ts` | `entry/src/main/cpp/types/libconcat_harmony/Index.d.ts` |
| `cpp/types/libconcat_harmony/oh-package.json5` | `entry/src/main/cpp/types/libconcat_harmony/oh-package.json5` |
| `cpp/types/libconcat_harmony/package.json` | `entry/src/main/cpp/types/libconcat_harmony/package.json` |
| `ets/pages/Index.ets` | `entry/src/main/ets/pages/Index.ets`（覆盖模板页） |
| `rawfile/bbb.mp4` | `entry/src/main/resources/rawfile/bbb.mp4` |
| `oh-package-snippet.json5` | 手工合并进 `entry/oh-package.json5` 的 `dependencies` |

## DevEco Studio 操作步骤（3 步）

1. **New Project** → 模板选 **Empty Ability**（不要选 Native C++，我们不需要 CMake）：
   - Project name: `ConcutHarmony`；Bundle name: `com.concutharmony.editor`
   - Compatible SDK: 保持默认（本机 SDK 是 API 26 / platformVersion 26.0.0）
   - Compile SDK / Model: `stage`；语言 ArkTS
2. 按上表把文件放进工程；`entry/oh-package.json5` 的 `dependencies` 加一行：
   `"libconcat_harmony.so": "file:./src/main/cpp/types/libconcat_harmony"`
3. 设备选择 MatePad Pro（hdc 已连通），点 **Run**。

## 页面行为

Index 页两个按钮：
- **Probe**：拷贝 rawfile 测试视频到沙箱 → `probeMedia()` → 显示编码器/分辨率/帧率/时长
- **Render 90 帧**：`renderClip(sandbox 路径, filesDir/out.mp4, 90, 15)` →
  显示编码器/耗时/输出大小，导出文件落在应用沙箱 `files/out.mp4`

## 预期（Phase 1 验证点）

- probe：codec=h264, 640x360, 30fps, 10000ms
- render：encoder=mpeg4（FFmpeg 原生 LGPL 编码器，Phase 2 换 OH_AVCodec 硬编），
  GPU 合成走 wgpu（真机预期 Vulkan，Maleoon 910）
- 耗时数据记入 docs/05 性能基线
