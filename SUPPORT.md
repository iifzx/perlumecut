# 获取帮助

## 先自己查

1. [FAQ](docs/FAQ.md)：设备、安装、模型、导出、构建与许可证。
2. [模型下载](docs/MODELS.md)：Whisper 的 GitHub 下载源、模型上游链接、校验值，以及 1.0.0 里哪些模型能导入。
3. [README](README.md#从源码构建)：依赖、构建步骤与签名。
4. [签名与分发](docs/SIGNING.md)：DevEco 签名、应用市场发布、不要提交的文件。
5. [docs/README.md](docs/README.md)：156 篇移植日志，按阶段编号；构建问题多在 `02`–`06`。
6. [现有 Issue](https://github.com/iifzx/perlumecut/issues?q=is%3Aissue)：先用关键词搜一遍，避免重复。

## 在哪里问

| 类型 | 去处 |
| --- | --- |
| 可复现的 Bug | [Bug Report](https://github.com/iifzx/perlumecut/issues/new?template=bug_report.yml) |
| 新功能 / 改进 | [Feature Request](https://github.com/iifzx/perlumecut/issues/new?template=feature_request.yml) |
| 构建、签名、环境 | [Issue](https://github.com/iifzx/perlumecut/issues/new) 或先看 [FAQ](docs/FAQ.md) / [签名与分发](docs/SIGNING.md) |
| 安全漏洞 | **不要开 Issue**，按 [SECURITY.md](SECURITY.md) 发邮件 |
| 上游引擎 / Slint 通用问题 | [Concat](https://github.com/jub0t/Concat) / [Slint](https://github.com/slint-ui/slint) |

## 提问时附上

- 应用版本（应用内 设置 → 版本）与版本号；自己构建的话附 commit。
- 设备型号、HarmonyOS 版本、内存与剩余存储。
- 复现步骤：从哪个页面开始、导入了什么素材、点了什么、期望与实际结果。
- 日志：应用内「设置 → 关于 → 分享日志」。发之前确认不含私人素材路径。
- 构建问题：完整命令、报错前后 30 行、DevEco Studio / SDK / NDK / Rust 版本。

## 响应预期

这是个人维护的项目，不承诺 SLA。一般会在几天内看 Issue；安全报告按
[SECURITY.md](SECURITY.md) 的 48 小时确认。节假日或发版前后会慢一些。

## 不处理的范围

- 从非应用市场渠道下载的修改版、破解版。
- 要求提供签名安装包、证书或绕过应用市场审核。
- 华为系统组件、应用市场本身的问题（请报给华为）。
- 需要 root、解锁 bootloader 或物理接触设备才能复现的问题。
