# ConcutHarmony 隐私政策

生效日期：2026-12-07
适用应用：ConcutHarmony（包名 `com.concutharmony.editor`）

## 一句话

ConcutHarmony 是一个**在本机完成剪辑**的视频编辑器。它没有账号、没有云同步、没有统计与广告，
不上传你的素材、工程或字幕。

## 我们收集什么

**不收集。** 应用不含账号体系、埋点、崩溃上报、广告 SDK 或任何第三方分析服务。
所有工程、素材引用、字幕、日志、模型都保存在应用沙箱内，卸载即删除。

## 权限与用途

| 权限 | 用途 | 触发时机 |
| --- | --- | --- |
| `ohos.permission.INTERNET` | 下载语音识别 / 人声分离 / 增强等模型；手动检查新版本 | 仅在你点「Download」「Choose file」或「Check for updates」时 |
| `ohos.permission.MICROPHONE` | 录制旁白（Voiceover） | 仅在你点录制按钮时申请，可随时在系统设置撤回 |

读取素材、导入工程、导出视频都通过**系统文件/相册选择器**完成，应用只拿到你亲手选中的文件，
不申请、也无法遍历相册或文件系统。

## 网络请求

应用只在下列情况发起网络请求，且请求由你的操作触发：

1. **模型下载**：从 `github.com`、`huggingface.co`、`hf-mirror.com` 或你在设置里填写的自定义地址
   下载模型文件；请求只包含文件路径，不包含你的素材或工程内容。
2. **版本检查**：设置 → Version → Check for updates 会请求
   `https://api.github.com/repos/jub0t/Concat/releases`，服务端可见你的 IP（GitHub 的常规日志）。

除此之外应用不发起任何网络请求。

## 本地数据

- 工程与缓存：应用沙箱 `files/Desktop/Concat/`（工程）、`cache/`（代理与临时文件）。
- 模型：`whisper-models/`、`cutout-models/`、`tts-models/`。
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

政策变更会随应用版本更新并在本文件体现。问题与请求：随应用说明中的联系邮箱。
