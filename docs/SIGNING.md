# 签名与分发

## 官方分发

PerlumeCut 只通过**华为应用市场（AppGallery）**分发，包名 `com.perlumecut.editor`：

<https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor>

仓库和 GitHub Releases **不放签名后的 HAP / App Pack**。原因有三个：安装包两百多 MB，
超出 Git 仓库的合理体积；签名材料不能入库；商店版本由应用市场负责更新与校验。
想自己安装，请按 [README 的构建章节](../README.md#从源码构建) 从源码构建，并用自己的证书签名。

## 发布来源

- 商店 1.0.0 对应 tag [`v1.0.0`](https://github.com/iifzx/perlumecut/releases/tag/v1.0.0)，
  源码即该 tag 的树。
- 后续版本在 `main` 上通过检查后打 tag，Release 正文写清版本号、versionCode 与变更。
- 应用市场的 HAP 由维护者在 DevEco Studio 中用发布证书构建、签名并上传。本仓库的 CI
  只做语言包、文档链接与仓库卫生检查，**不构建 HAP**，因为 GitHub 托管 runner 没有
  DevEco Studio、OHOS SDK 与发布证书。

这意味着商店包目前不是「CI 从 tag 自动构建」的。Release 页面会明确写源 tag，构建步骤
在本文与 README 中公开，任何人都能用同一份源码和自备证书复现。

## 本地签名

仓库里的 [`projects/build-profile.json5`](../projects/build-profile.json5) 是**无签名模板**，
`signingConfigs` 为空，产品不引用任何签名配置。首次打开工程时：

1. DevEco Studio 打开 `projects/`。
2. **File → Project Structure → Signing Configs**。
3. 调试：勾选 **Automatically generate signature**，登录华为开发者账号，让 DevEco 生成调试证书与 Profile。
4. 发布：填入自己的发布证书 `.p12`、`.cer`、`.p7b` 与 Profile。
5. 确认 Profile 的包名是 `com.perlumecut.editor`；调试 Profile 还要包含目标设备的 UDID。

调试证书只对已登记的设备有效。换一台平板调试，要在 AGC 的调试 Profile 里补上它的 UDID，
重新下载 Profile。

## 不要提交

以下内容只放本机，`.gitignore` 已排除，但仍然要在提交前检查：

- `projects/signature/`，包括 `.p12`、`.cer`、`.p7b`、`.csr`；
- 写回了 `keyPassword` / `storePassword` 的 `projects/build-profile.json5`；
- `local.properties`、`projects/prebuilt/` 的 `.so`、`port/testdata/` 的测试素材；
- 任何带本机绝对路径的签名配置。

仓库里的 `scripts/check_repo.py` 会扫描已跟踪文件中的签名口令字段、私钥块、GitHub token、
云厂商 key 与大文件；CI 每次 push 都会跑。

## 应用联网做什么

应用不收集遥测，不上传素材、工程或字幕。联网只发生在：

- 下载语音识别、人声分离、画质增强等模型；
- 打开「关于」或检查版本时读取版本信息；
- 用户主动打开应用市场页面或 GitHub 链接。

没有账号、广告、埋点与崩溃上报。完整说明见 [PRIVACY.md](../PRIVACY.md)。

## 报告问题

签名、安装、构建相关的问题先看 [FAQ](FAQ.md) 与 [SUPPORT](../SUPPORT.md)。
安全漏洞不要公开，按 [SECURITY.md](../SECURITY.md) 私下报告。
