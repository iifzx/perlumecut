# r141 — M9 第一轮：合规盘点与许可证落地

> 2026-12-07 · 包 `com.concutharmony.editor` versionCode **1000113**（仅平板包）
> 本轮改了两条资源文案、`deviceTypes` 去掉 2in1，已重打 HAP 并 `install -r`。
> 产物：仓库根 `LICENSE`、`NOTICE`、`PRIVACY.md`；本文件为盘点与缺口清单。

## 一、本轮做了什么

M9（合规与上架）第一件事不是写文档，而是先把**许可证事实**查清：应用里到底有哪些第三方代码、
各自什么许可、哪些会传染、哪些需要提供源码或可重链接形式。查完在仓库根落三份文件：

| 文件 | 内容 |
| --- | --- |
| `LICENSE` | AGPL-3.0 全文（661 行，取自 `concat-upstream/LICENSE`，未改一字） |
| `NOTICE` | 本项目版权声明 + 8 项随包分发的第三方组件 + 7 个运行时下载模型的许可 |
| `PRIVACY.md` | 不收集、权限与用途、网络请求清单（模型下载 / GitHub 版本检查）、本地数据、导出 |

## 二、许可证事实（逐项核实过）

| 组件 | 许可 | 依据 | 义务 |
| --- | --- | --- | --- |
| Concat（引擎 + 官方 Slint 前端） | **AGPL-3.0-or-later** | `concat-upstream/LICENSE` 首行 `GNU AFFERO GENERAL PUBLIC LICENSE Version 3` | 分发即须提供完整对应源码；网络使用同义务（§13） |
| 鸿蒙移植层（`i-slint-backend-ohos`、`concat-ohos`、`projects/`） | AGPL-3.0-or-later | `concat-ohos/Cargo.toml` 的 `license` 字段 | 同上 |
| Slint 1.18.1 | **GPL-3.0-only / Slint Royalty-free 2.0 / 商业** 三选一 | crate `LICENSES/` 三个文件 | 本应用整体 AGPL，按 GPL-3.0-only 结合（AGPL §13 允许）；若将来闭源，须改走 Royalty-free 2.0 或商业许可 |
| FFmpeg 8.1（静态链接） | **LGPL-2.1-or-later** | `port/tools/ffmpeg-ohos.sh` 注释「仍是 LGPL FFmpeg（无 --enable-gpl/--enable-nonfree）」 | LGPL §6：静态链接须让接收者能重新链接 → 由 AGPL 全源码 + 构建脚本满足 |
| whisper.cpp | **MIT** | `port/vendor/whisper/whisper.cpp/LICENSE` 首行 | 保留版权与许可声明 |
| ONNX Runtime 1.23.2 | **MIT** | `libonnxruntime.so` 来自 ohpm `@ohos/onnxruntime` | 同上 |
| OpenCC t2s 表 | **Apache-2.0** | `concat-speech/src/t2s.rs` 注释「tables are OpenCC's … Apache-2.0」 | 保留声明 |
| Rust crates | MIT / Apache-2.0 为主 | `Cargo.lock` | 随 NOTICE 汇总 |

**运行时下载、不随包分发**的模型：Whisper ggml（MIT）、Chatterbox Turbo（Resemble AI，**待核**）、
RVM（GPL-3.0）、ISNet（Apache-2.0）、SlimSAM（Apache-2.0）、Real-ESRGAN（BSD-3-Clause）、
Spleeter（MIT）。下载源在 `concat-speech/src/chatterbox.rs` 与 `concat-vision/src/models.rs` 里可逐条对上。

## 三、权限事实

`projects/entry/src/main/module.json5` 只声明两条：

```json
{ "name": "ohos.permission.INTERNET" }
{ "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone_reason", "when": "inuse" }
```

素材导入、工程打开、导出落盘全走系统选择器（`picker` / `photoAccessHelper` 的系统 UI），
因此没有存储/相册权限——这是**加分项**，商店审核时可直接说明「零存储权限」。

## 四、缺口（按优先级）

1. **AGPL 源码提供**（阻断上架）：NOTICE 里源码地址仍是「随说明提供」的占位。上架前必须有公开仓库
   （或随包/网页提供源码包），并写进应用详情页。**需要你决定仓库放哪（gitee/gitcode/github）**。
2. **隐私政策需要可访问 URL**（阻断上架）：`PRIVACY.md` 只是仓库文件，商店要 http(s) 链接。
3. **`string.json` 占位文案**（**本轮已修**）：`module_desc = "module description"`、
   `EntryAbility_desc = "description"` 改为
   「离线视频剪辑：多轨时间线、字幕、特效与导出（平板 / PC）」与
   「ConcutHarmony 主界面：媒体库、预览、检查器与时间线」；
   `versionCode` 1000111 → **1000112**，HAP 重打 **20.9 s**、`hdc install -r` 成功
   （`bm dump` 的 `minCompatibleVersionCode` 已是 1000112），新包启动正常（`port/testdata/r141/01-launch.jpeg`）。
   随后按产品决定 `deviceTypes` 去掉 `2in1`，版本再升到 **1000113**，HAP 18.99 s、`install -r` 成功，
   `bm dump` 确认 `deviceTypes: ["tablet"]`，新包启动正常（`port/testdata/r142/01-launch.jpeg`）。
4. **应用名与商标**：`ConcutHarmony` 含上游 `Concat` 字样。AGPL 不授商标权；若商店要求，
   需在详情页注明「非官方移植，基于 Concat」，或改名。
5. **版本语义**：`app.json5` 是 `versionName 1.0.0 / versionCode 1000111`，而 About 页显示引擎
   `Concat 0.2.12`。两个号都对，但要在详情页说明「应用 1.0.0（引擎 0.2.12）」，避免审核质疑。
6. **模型许可复核**（**本轮已核**）：Chatterbox 上游仓库 `resemble-ai/chatterbox` 为 MIT，HF 模型卡
   未单列许可，按上游 MIT 记入 NOTICE（并注明含 PerTh 隐水印）；RVM 上游 README 明写
   「Code is re-released under GPL-3.0 license」，与 AGPL 兼容，NOTICE 已按 GPL-3.0 记。
7. **崩溃日志**：本地 `logs/concat-*.log` 与崩溃兜底文件都不上传，隐私政策已写明；商店若要求
   「崩溃收集开关」，当前实现是「无收集」，如实填写即可。

## 五、上架材料清单（现状）

| 项 | 状态 |
| --- | --- |
| 应用图标 | 已有 1024×1024 分层图标（`foreground.png` / `background.png`，RGBA） |
| 启动图标 | `startIcon.png` 152×152 |
| 应用名 | `ConcutHarmony`（`app_name`） |
| 简介 / 详细描述 | 待写（建议突出：离线、无账号、平板/PC、专业时间线） |
| 截图 | 可直接用 `port/testdata/r136–r140` 的 2880×1920 真机图，需挑 6–8 张并去调试 HUD |
| 隐私政策 URL | 待托管 |
| 权限说明 | INTERNET（模型下载）、MICROPHONE（旁白），文案已有中文 reason |
| 测试说明 | 无需账号；建议注明「首次启动无网可用，模型需联网下载」 |
| 支持设备 | **`tablet` 单一类型**（2026-12-07 决定去掉 `2in1`）：鸿蒙 PC 可直接安装平板应用；若声明为 2in1/PC 应用反而失去小窗和分屏 |

## 六、下一步

1. 你定仓库位置 → 我把 `LICENSE`/`NOTICE`/`PRIVACY.md` 推上去，NOTICE 里补真实地址。
2. ~~改 `string.json` 两条占位文案~~ 已完成（见 §四-3）。
3. 写商店简介/详细描述 + 挑截图 → 见 `docs/132`。
4. 复核 Chatterbox 与 RVM 的模型许可，补进 NOTICE。
