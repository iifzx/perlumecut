# 参与 PerlumeCut

感谢愿意帮忙。这个项目是鸿蒙移植层 + 官方 Concat 引擎，改动横跨 Rust、Slint、ArkTS 和构建脚本，
下面的约定能省掉很多来回。

## 先讨论，再动手

- 拼写、注释、文档、明确的小 bug：直接开 PR。小而聚焦的改动最容易合并；大改先开 Issue。
- 新功能、界面改版、依赖升级、动到 `port/engine/patches/` 的改动：先开 Issue 说清楚场景与做法。
- 翻译界面文字：直接改 `port/engine/crates/concat/locales/*.json`，规则见
  [TRANSLATING.md](TRANSLATING.md)；不需要先开 Issue。
- 上游通用的问题（Concat 引擎本身、Slint 的通用行为）优先提到
  [Concat](https://github.com/jub0t/Concat) / [Slint](https://github.com/slint-ui/slint)；
  只属于 OHOS 的适配再放进本仓库的 `patches/`。

## 开发环境

构建步骤、依赖和签名配置见 [README](README.md#从源码构建)。简单说：DevEco Studio 6.0（API 26）、
Rust 1.93 + `aarch64-unknown-linux-ohos`、OHOS NDK、FFmpeg 与 whisper.cpp 的交叉构建脚本。
签名材料（`.p12`、`.cer`、`.p7b`）只放本机，`.gitignore` 已经排除。

## 提交前自查

- Rust 侧跑过 `cargo fmt`（在 `port/engine/` 下）；Slint 与 ArkTS 保持现有缩进与命名。
- 跑过 `python scripts/check_locales.py` 与 `python scripts/check_repo.py`；CI 会重复这两项检查。
- 触摸、布局、输入法、窗口避让相关的改动要在真机上过一遍，不接受只看截图。
- 改了界面文案就补语言包：至少 `zh-Hans.json` 与 `en.json`，其余 24 种可以后补，缺失会回落英文；
  具体规则见 [TRANSLATING.md](TRANSLATING.md)。
- 改了默认快捷键就同步更新 [docs/KEYBOARD_SHORTCUTS.md](docs/KEYBOARD_SHORTCUTS.md)。
- 改了模型表（文件名、上游地址、大小、SHA-256、许可证）就同步更新 [docs/MODELS.md](docs/MODELS.md)、
  `.github/workflows/publish-whisper-models.yml` 里的 `SHA256SUMS` 与 [NOTICE](NOTICE)。
- 不要提交：`port/testdata/`、`**/rawfile/` 的测试视频与模型、`projects/prebuilt/` 的 `.so`、
  `projects/signature/`、任何 `.p12` / `.cer` / `.p7b` / 本机路径的签名配置。
- 新增第三方代码、字体、图标、模型前先确认许可证，并同步更新 [NOTICE](NOTICE)。

## 提交信息

一句话说清楚改了什么，必要时加正文解释原因与验证方式。常用前缀：

```
engine:     引擎 / 渲染 / 导出
ui:         Slint 界面
ohos:       ArkTS 外壳、系统能力、XComponent
build:      构建脚本、依赖、打包
docs:       文档与日志
fix:        修 bug
```

## 许可证

本项目以 AGPL-3.0-or-later 发布。提交 PR 即表示你同意以同一许可证授权你的贡献
（inbound = outbound），并确认你有权提交这些代码与素材。

名称与图标不在 AGPL 授权范围内。Fork 后分发修改版时请换用自己的名称与图标，
具体见 [TRADEMARK.md](TRADEMARK.md)。
