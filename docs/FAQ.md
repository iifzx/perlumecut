# 常见问题

先看这里，再开 Issue。构建与签名的问题通常能在 [README 的构建章节](README.md#从源码构建)、
[签名与分发](SIGNING.md) 和
`docs/02`–`docs/06` 里找到答案。

## 设备与安装

### 支持哪些设备？

目前只声明平板（tablet），要求 HarmonyOS 6.0.0 及以上。手机和 PC 的布局尚未适配，
不在 1.0.0 的支持范围内。

### 从哪里下载？有安装包吗？

只通过[华为应用市场](https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor)分发，
包名 `com.perlumecut.editor`。仓库不提供签名的 HAP / App Pack：签名材料不在仓库里，
安装包也超出 Git 仓库的合理体积。想自己装，请按 README 从源码构建并用自己的证书签名。

### 应用市场详情页的分享链接怎么获取？

按包名拼即可：`https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor`。
在平板的应用市场里打开应用页，点分享生成的 `C1...` 短链也可以，但按包名的链接更稳定，
不随分享渠道变化。

### 为什么安装包这么大？

安装包包含 Rust 引擎、Slint 界面、FFmpeg、字体、ONNX Runtime 与各架构运行库，约两百多 MB。
语音识别、人声分离和画质增强的模型不打进安装包；需要时由你导入，或用开发构建放进应用沙箱。

### 更新会丢工程吗？

不会。工程与素材都在本机，更新只替换应用。仍建议在升级前把重要工程导出备份，
卸载应用会删除应用私有目录。

## 使用

### 支持哪些导入和导出格式？

导出支持 1080p / 4K，H.264 / HEVC，码率与帧率可调，编码走系统 `OH_AVCodec` 硬编。
导入由 FFmpeg 解容器与软解兜底，常见相机、手机和下载视频都可以导入；冷门编码在平板上
可能只能软解，4K 多轨会明显变慢。

### 模型从哪里下载？

PerlumeCut 不内置模型，也不预置下载源。Whisper 的 6 个文件可从本仓库的
[`whisper-models-v1`](https://github.com/iifzx/perlumecut/releases/tag/whisper-models-v1) Release 直接取，
把直链粘贴到设置 → 离线语音识别模型 → “从这个地址下载”即可。其余模型的上游链接、大小、
SHA-256 与许可证汇总在 [模型下载](MODELS.md)。

1.0.0 的设置页只有语音识别模型提供“从这个地址下载 / 选择已下载的模型文件”；抠像、增强、
人声分离和 Studio voice 没有应用内导入入口，详见该页顶部的“1.0.0 里哪些能直接用”。

### 模型下载失败怎么办？

先确认你粘贴的地址能在浏览器里打开，再对照 [模型下载](MODELS.md) 检查文件名和大小。
应用只从你给的地址取文件，没有内置的备用源；GitHub 打不开就换同一行的 Hugging Face 链接，
或把 `huggingface.co` 换成 `hf-mirror.com`。公司网络或代理拦截大文件时，换一个网络，
或在电脑上下载后，用“选择已下载的模型文件”导入（目前只有语音识别模型有这一入口）。
如果文件哈希与清单不一致，应用会删除并拒绝，不会把它装成模型。

### 导出很慢、设备发热正常吗？

4K、多轨、特效叠加会持续占用 GPU 与编解码器，发热和耗电是正常的。导出时保持充电、
别切到太重的前台应用；如果只是 1080p 单轨也很慢，请附上工程复杂度与设备型号开 Issue。

### 为什么有些界面文字是英文？

仓库里有 26 种语言包，英文是基准。部分语言缺少新加的键时会回落英文，等翻译补齐即可。
欢迎直接改 `port/engine/crates/concat/locales/<语言>.json` 提 PR。

### 会上传我的素材吗？

不会。剪辑、识别、导出都在本机完成，没有账号、广告、埋点与崩溃上报。联网只用于导入模型
和查看版本。详见 [PRIVACY.md](../PRIVACY.md)。

### 闪退或工程打不开怎么办？

先确认系统版本（设置 → 关于本机）与应用版本（应用内设置 → 版本），重启应用再试。
仍复现的话，在应用内「设置 → 关于 → 分享日志」导出日志，开 Issue 时附上设备型号、
系统版本、复现步骤和日志。日志可能包含素材路径，发之前请检查一遍。

## 构建与签名

### `hvigorw assembleHap` 报签名错误？

仓库里的 `projects/build-profile.json5` 是**无签名模板**。在 DevEco Studio 打开工程，
File → Project Structure → Signing Configs，勾选自动签名，或填入自己的 `.p12`、`.cer`、
`.p7b` 与 Profile。调试证书要包含设备 UDID；发布 Profile 的包名必须是 `com.perlumecut.editor`。
完整步骤与发布来源见 [签名与分发](SIGNING.md)。

### 运行时提示找不到 `libconcat_ohos.so`？

Rust 的 cdylib 没有编或没有拷。确认在 `port/engine/` 下执行了

```
cargo build -p concat-harmony -p concat-ohos --target aarch64-unknown-linux-ohos --profile app
```

并把 `libconcat_harmony.so`、`libconcat_ohos.so` 放进 `projects/prebuilt/`。`projects/prebuilt/`
里的 `.so` 不入库，需要本地生成。

### FFmpeg 或 whisper.cpp 编不过？

按 `docs/03`、`docs/04` 的顺序来：先跑 `port/tools/ffmpeg-ohos.sh` 并导出 `FFMPEG_DIR`，
再跑 `build-whisper-ohos.sh`。脚本默认 NDK 在 `D:/ohos-ndk`，路径不同就改脚本或环境变量。
Windows 上需要 Git Bash，纯 PowerShell 跑不了这些 shell 脚本。

### 可以在 CI 里构建吗？

可以，但需要自备 DevEco Studio / OHOS SDK、NDK、签名材料和数 GB 的依赖缓存，
仓库没有附带这些。当前的 CI 只做语言包与仓库卫生检查，不构建 HAP。

## 许可证

### 可以商用吗？

AGPL-3.0-or-later 允许商用，但分发修改版或通过网络提供服务时，需要按 AGPL 提供对应源码、
保留许可证与 notices。闭源分发或商店上架修改版通常不满足 AGPL，除非得到所有版权方
（包括上游 Concat contributors）的另行授权。具体请咨询律师，这里不构成法律意见。

### 为什么是 AGPL，不是 MIT？

界面与引擎主体来自 Concat（AGPL-3.0-or-later），衍生作品必须沿用同一许可证。
Slint 以 GPL-3.0-only 结合，FFmpeg 以 LGPL 静态链接，详见 [NOTICE](../NOTICE)。

### 可以去掉 PerlumeCut 的品牌再发布吗？

AGPL 允许 Fork，但必须保留版权与许可证声明，不能暗示原作者为你的版本背书，
也不能使用 PerlumeCut 的图标与字标冒充官方版本。应用市场对名称、图标和签名有额外要求；
完整规则见 [TRADEMARK.md](../TRADEMARK.md)。
