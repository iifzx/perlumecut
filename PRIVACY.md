# PerlumeCut 隐私政策

生效日期：2026-12-11
适用应用：PerlumeCut（包名 `com.perlumecut.editor`）

## 一句话

PerlumeCut 是一个**在本机完成剪辑**的视频编辑器。它没有账号、没有云同步、没有统计与广告，
不上传你的素材、工程或字幕。

## 我们收集什么

**不收集。** 应用不含账号体系、埋点、崩溃上报、广告 SDK 或任何第三方分析服务；
不读取 OAID 等设备标识符，不申请位置、通讯录或相册遍历权限。
所有工程、素材引用、字幕、日志、模型都保存在应用沙箱内，卸载即删除。

## 权限与用途

| 权限 | 用途 | 触发时机 |
| --- | --- | --- |
| `ohos.permission.INTERNET` | 下载你指定地址的模型文件；手动检查新版本 | 仅在你点「从这个地址下载」或「检查更新」时 |
| `ohos.permission.MICROPHONE` | 录制旁白（Voiceover） | 仅在你点录制按钮时申请，可随时在系统设置撤回 |
| `ohos.permission.KEEP_BACKGROUND_RUNNING` | 导出期间保持任务不被系统冻结（backgroundModes: dataTransfer） | 仅导出期间，导出结束即停止 |

读取素材、导入工程、导出视频都通过**系统文件/相册选择器**完成，应用只拿到你亲手选中的文件，
不申请、也无法遍历相册或文件系统。

## 网络请求

应用只在下列情况发起网络请求，且请求由你的操作触发：

1. **模型下载**：只从你粘贴的模型地址（例如 GitHub Releases 或 Hugging Face 的链接）下载；
   应用不预置任何模型下载源。请求只包含你提供的 URL 与文件路径，不包含你的素材或工程内容。
   可选模型的 GitHub 下载源与上游链接见 [模型下载](docs/MODELS.md)。
2. **版本信息**：首次打开 设置 → 版本 时会请求 GitHub 的发布记录，服务端可见你的 IP
   （GitHub 的常规日志）。应用市场安装的版本由应用市场负责更新；应用内不下载、不安装其他版本。

除此之外应用不发起任何网络请求。

## 本地数据

- 工程与缓存：应用沙箱 `files/Desktop/PerlumeCut/`（工程）、`cache/`（代理与临时文件）、
  `files/imported/`（导入素材副本）。
- 模型：`whisper-models/`、`cutout-models/`、`tts-models/`；模型不随安装包分发，也不预置下载源。
- 日志：`logs/concat-*.log`，仅本机，用于排查问题；可在设置里调整级别或清理。
- 以上数据**不上传**，也不随备份以外的途径离开设备（是否参与系统备份由系统设置决定）。

## 导出

导出的视频写入你通过系统选择器指定的位置（文件或相册）。应用不会在未授权的位置写入文件。

## 第三方组件

本应用包含 AGPL-3.0 的 Concat 引擎、GPL-3.0 的 Slint、LGPL 的 FFmpeg、MIT 的 whisper.cpp 与
ONNX Runtime 等开源组件，清单与许可证见同目录 `NOTICE`，完整许可证见 `LICENSE`。

## 儿童

应用不含面向儿童的内容与收集行为。

## 变更与联系

政策变更会随应用版本更新并在本文件体现。本政策同时发布于源码仓库
https://github.com/iifzx/perlumecut/blob/main/PRIVACY.md 。
问题与请求：iifzx@outlook.com，或在仓库开 Issue。
