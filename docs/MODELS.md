# 模型下载与安装

PerlumeCut 不把模型打进安装包，也不预置任何下载源。这份清单把项目用到的可选模型集中到一处：
GitHub 下载源、官方上游地址、文件大小、SHA-256、许可证和落盘位置。Whisper 的 6 个文件已经
托管在本仓库的 Release 里，把直链粘贴到应用的模型导入框即可；其余模型没有应用内单文件入口，
链接供开发 / 调试或后续版本使用。

> [!IMPORTANT]
> 本仓库只在 [`whisper-models-v1`](https://github.com/iifzx/perlumecut/releases/tag/whisper-models-v1)
> Release 里托管 Whisper 的 6 个文件（约 1.33 GiB），不托管其他模型。Release 文件是上游固定
> commit 的逐字节副本，SHA-256 与下表一致；应用在下载 / 导入时会校验。GitHub 下载会 302 到
> `release-assets.githubusercontent.com`，下载器需要能跟随跳转。如果 GitHub 打不开，用下面的
> Hugging Face 官方链接或 `hf-mirror.com` 镜像。

## 1.0.0 里哪些能直接用

| 模型组 | 应用内入口 | 能否用这里的链接安装 |
| --- | --- | --- |
| 语音识别（Whisper） | 设置 → 离线语音识别模型 → 每行的“从这个地址下载” / “选择已下载的模型文件” | **可以**，这是 1.0.0 唯一完整的单文件模型导入入口；GitHub Release 里就有 6 个文件 |
| 抠像 / 画质增强 / 人声分离 | 没有独立的模型导入行；功能首次使用时会尝试取模型 | **不可以**。商店版既不预置下载源，也没有导入入口；链接供开发 / 调试构建或后续版本使用 |
| Studio voice（Chatterbox） | 设置 → 语音 → 下载 | **不可以**。它是 9 个文件的多文件包，没有单文件导入入口 |

“下载 / 导入时校验”指应用会把文件读一遍并比对 SHA-256；如果你绕过应用，直接把文件放进
应用沙箱目录，应用只检查文件存在且非空，**不会**替你重新算哈希。手动摆放时请自己核对。

## 语音识别（Whisper）

用途：把视频里的语音转成字幕，全程在本机运行。模型来自
[`ggerganov/whisper.cpp`](https://github.com/ggerganov/whisper.cpp) 的官方 ggml 转换，
上游固定 commit 为 `5359861c739e955e79d9a303bcbc70fb988958b1`。

| 应用内名称 | 文件 | 大小（字节） | 许可证 | 下载源 |
| --- | --- | ---: | --- | --- |
| Tiny (English) | `ggml-tiny.en.bin` | 77,704,715 | MIT | [GitHub](https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-tiny.en.bin) · [HF](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-tiny.en.bin) |
| Tiny (Multilingual) | `ggml-tiny.bin` | 77,691,713 | MIT | [GitHub](https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-tiny.bin) · [HF](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-tiny.bin) |
| Base (English) | `ggml-base.en.bin` | 147,964,211 | MIT | [GitHub](https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-base.en.bin) · [HF](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.en.bin) |
| Base (Multilingual) | `ggml-base.bin` | 147,951,465 | MIT | [GitHub](https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-base.bin) · [HF](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin) |
| Small (English) | `ggml-small.en.bin` | 487,614,201 | MIT | [GitHub](https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-small.en.bin) · [HF](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.en.bin) |
| Small (Multilingual) | `ggml-small.bin` | 487,601,967 | MIT | [GitHub](https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-small.bin) · [HF](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.bin) |

推荐：中文选 **Base (Multilingual)**，想更准就选 **Small (Multilingual)**，但会更慢；
只做英文草稿选 Tiny / Base 的 English 版本。

> 上表的 HF 链接把 `https://huggingface.co` 换成 `https://hf-mirror.com` 就是同一文件的镜像，
> 路径和 commit 不变。例如 Base (Multilingual)：
> `https://hf-mirror.com/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin`。

<details>
<summary>SHA-256 校验值</summary>

| 文件 | SHA-256 |
| --- | --- |
| `ggml-tiny.en.bin` | `921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f` |
| `ggml-tiny.bin` | `be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21` |
| `ggml-base.en.bin` | `a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002` |
| `ggml-base.bin` | `60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe` |
| `ggml-small.en.bin` | `c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d` |
| `ggml-small.bin` | `1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b` |

</details>

### 在应用里导入

1. 复制下面“GitHub 直链”里对应文件的一整行；也可以在表格里点 **GitHub**。
2. 设置 → **离线语音识别模型**，找到对应的模型行。
3. 点“导入”，粘贴链接，再点 **从这个地址下载**；也可以先把文件下载到设备，再点
   **选择已下载的模型文件**。
4. 等校验完成，行上显示“模型已就绪”。

<details>
<summary>复制到应用的 GitHub 直链（6 条）</summary>

```text
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-tiny.en.bin
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-tiny.bin
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-base.en.bin
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-base.bin
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-small.en.bin
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-small.bin
```

</details>

GitHub 链接超时的话，换成同一行的 **HF** 链接，或把 HF 域名换成 `hf-mirror.com`；应用只要求
地址最终返回文件本身，不要求域名。文件最终位于 `<app data>/whisper-models/ggml-<id>.bin`。
应用私有目录在普通文件管理器里不可见；正常使用请走上面的导入入口，不要手动搬文件。

## 抠像、画质增强与人声分离

这 7 个 ONNX 文件由 `concat-vision` 使用，最终都放在 `<app data>/cutout-models/`，
文件名必须与下表一致。

| 用途 | 文件 | 大小（字节） | 许可证 | 下载 |
| --- | --- | ---: | --- | --- |
| 人像抠像（RVM MobileNetV3） | `rvm-mobilenetv3.onnx` | 14,975,696 | GPL-3.0 | [下载](https://github.com/PeterL1n/RobustVideoMatting/releases/download/v1.0.0/rvm_mobilenetv3_fp32.onnx) |
| 物体抠像（IS-Net general use） | `isnet-general-use.onnx` | 178,648,008 | Apache-2.0 | [下载](https://github.com/danielgatis/rembg/releases/download/v0.0.0/isnet-general-use.onnx) |
| 画笔抠像编码器（SlimSAM 77） | `slimsam-77-encoder.onnx` | 23,276,014 | Apache-2.0 | [下载](https://huggingface.co/Xenova/slimsam-77-uniform/resolve/5850ab45f587c112167512ffef949107115e26a0/onnx/vision_encoder.onnx) |
| 画笔抠像解码器（SlimSAM 77） | `slimsam-77-decoder.onnx` | 16,557,892 | Apache-2.0 | [下载](https://huggingface.co/Xenova/slimsam-77-uniform/resolve/5850ab45f587c112167512ffef949107115e26a0/onnx/prompt_encoder_mask_decoder.onnx) |
| 画质增强（Real-ESRGAN general x4v3） | `realesr-general-x4v3.onnx` | 4,866,417 | BSD-3-Clause | [下载](https://huggingface.co/CoderViking/realesr-general-x4v3-onnx/resolve/c6a971706797c7502945a2b4c4274fce4900d4ab/realesr-general-x4v3.onnx) |
| 人声分离：人声（Spleeter 2stems） | `spleeter-2stems-vocals.fp16.onnx` | 19,681,017 | MIT | [下载](https://huggingface.co/csukuangfj/sherpa-onnx-spleeter-2stems-fp16/resolve/93ba771920ade509f8cbd6825b1a90856c797e08/vocals.fp16.onnx) |
| 人声分离：伴奏（Spleeter 2stems） | `spleeter-2stems-accompaniment.fp16.onnx` | 19,681,024 | MIT | [下载](https://huggingface.co/csukuangfj/sherpa-onnx-spleeter-2stems-fp16/resolve/93ba771920ade509f8cbd6825b1a90856c797e08/accompaniment.fp16.onnx) |

总计约 264.7 MiB。Spleeter 的文件是 sherpa-onnx 导出的 fp16 版本；上游 Spleeter 为 MIT，
该 ONNX 转换仓库没有单独标注许可证，本仓库按上游 MIT 处理。

> 上表 Hugging Face 的链接同样可以把 `huggingface.co` 换成 `hf-mirror.com`；GitHub Releases
> 的 RVM / IS-Net 没有镜像。这 7 个文件不在 `whisper-models-v1` Release 里。

<details>
<summary>SHA-256 校验值</summary>

| 文件 | SHA-256 |
| --- | --- |
| `rvm-mobilenetv3.onnx` | `88d4531297118f595bf2fd60f6f566aec2e559393802d1f436c380f0cbbd2828` |
| `isnet-general-use.onnx` | `60920e99c45464f2ba57bee2ad08c919a52bbf852739e96947fbb4358c0d964a` |
| `slimsam-77-encoder.onnx` | `9f8433273a6750b587779baa0cf5508111001bf7e7acfcf585d370139fd366d0` |
| `slimsam-77-decoder.onnx` | `f4514391764fbd56e08e119060d874ecd7d52994bfb1968af159e12d4943b5bb` |
| `realesr-general-x4v3.onnx` | `1940a93ee08283a0a7286183186357b1688fe9fa8ede74604b424586aaddf112` |
| `spleeter-2stems-vocals.fp16.onnx` | `24cef84aedcd1fe87c0b743ef3370ad34dc1fabf6c9014d6128a75a538c7b668` |
| `spleeter-2stems-accompaniment.fp16.onnx` | `d14cea55793cc531a5875f5f4da08207d1c5ab9292e8e0099a104eecb014fcc0` |

</details>

### 安装方式（仅开发 / 调试构建）

1.0.0 的设置页没有这些模型的导入行，商店版也没有预置下载源。下面的做法只适用于自己构建、
能访问应用沙箱的调试版本：

1. 按上表下载 7 个文件，保持文件名不变。
2. 把它们放进 `<app data>/cutout-models/`。
3. 首次使用抠像、增强或人声分离时，应用会发现文件已存在并直接加载。
4. 如果加载失败，先核对 SHA-256 和文件名；手动摆放不会经过应用的下载校验。

> 人像抠像在模型不可用时会退回安装包里自带的自拍分割模型；物体抠像、画质增强和
> 人声分离没有这个兜底，缺模型时对应功能会失败。

## Studio voice（Chatterbox Turbo）

用途：用一段参考录音克隆音色，在本机朗读文字。模型是 Resemble AI 的
[`chatterbox-turbo-ONNX`](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX) 量化导出，
9 个文件，总计 1,123,738,092 字节（约 1.05 GiB）。上游固定 commit 为
`d21799bd0354adb85e348b8a0442a8405110a2cf`，许可证 MIT。

| 用途 | 保存路径（相对 bundle） | 上游文件 | 大小（字节） | 下载 |
| --- | --- | --- | ---: | --- |
| 分词器 | `tokenizer.json` | `tokenizer.json` | 3,562,272 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/tokenizer.json) |
| 文本嵌入（图） | `onnx/embed_tokens_quantized.onnx` | `onnx/embed_tokens_quantized.onnx` | 2,887 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/embed_tokens_quantized.onnx) |
| 语言模型（图） | `onnx/language_model_quantized.onnx` | `onnx/language_model_quantized.onnx` | 279,670 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/language_model_quantized.onnx) |
| 语音编码器（图） | `onnx/speech_encoder_quantized.onnx` | `onnx/speech_encoder_quantized.onnx` | 1,205,728 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/speech_encoder_quantized.onnx) |
| 条件解码器（图） | `onnx/conditional_decoder_quantized.onnx` | `onnx/conditional_decoder_quantized.onnx` | 2,202,035 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/conditional_decoder_quantized.onnx) |
| 文本嵌入（权重） | `onnx/embed_tokens_quantized.onnx_data` | `onnx/embed_tokens_quantized.onnx_data` | 67,297,376 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/embed_tokens_quantized.onnx_data) |
| 条件解码器（权重） | `onnx/conditional_decoder_quantized.onnx_data` | `onnx/conditional_decoder_quantized.onnx_data` | 326,548,688 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/conditional_decoder_quantized.onnx_data) |
| 语音编码器（权重） | `onnx/speech_encoder_quantized.onnx_data` | `onnx/speech_encoder_quantized.onnx_data` | 354,676,576 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/speech_encoder_quantized.onnx_data) |
| 语言模型（权重） | `onnx/language_model_quantized.onnx_data` | `onnx/language_model_quantized.onnx_data` | 367,962,860 | [下载](https://huggingface.co/ResembleAI/chatterbox-turbo-ONNX/resolve/d21799bd0354adb85e348b8a0442a8405110a2cf/onnx/language_model_quantized.onnx_data) |

> 这 9 个文件不在 `whisper-models-v1` Release 里；上面的 Hugging Face 链接可以把
> `huggingface.co` 换成 `hf-mirror.com`。

<details>
<summary>SHA-256 校验值</summary>

| 文件 | SHA-256 |
| --- | --- |
| `tokenizer.json` | `3f04e34bea22f9144d1a19151154095bc9ce0430bf421304f5797e716288a906` |
| `onnx/embed_tokens_quantized.onnx` | `0efe1bc01c2c48a98425a74444fd9887924d887f922c2722a6ec961ebb9e1db6` |
| `onnx/language_model_quantized.onnx` | `0b40581277e30b7034331ec8c3ad47ed71d321f015b387a95221e54e2fcbfde8` |
| `onnx/speech_encoder_quantized.onnx` | `5b6f15870a43cf97892df86fc550a0ef4763522d527cde72b2a4316f80a34de4` |
| `onnx/conditional_decoder_quantized.onnx` | `2af3b150196d9d559cd3c91e03da80eb27a466032369dc2b57ea729cddad3ebb` |
| `onnx/embed_tokens_quantized.onnx_data` | `9025d04c124899823124b1d7bb7069b1f535fb8a6c2d88f97520eb6fecced986` |
| `onnx/conditional_decoder_quantized.onnx_data` | `4918ca09e05e41d2b4aa1ace6201d1cd911ffc58a42801002bab177d495cfe0a` |
| `onnx/speech_encoder_quantized.onnx_data` | `d59861fb55e806fbeee731da9d4f8ff819fb5735de5d15e262d902594ee4dbb6` |
| `onnx/language_model_quantized.onnx_data` | `ec9945df36cb5d131d46688f2609fd715fbfcb0b8ee9681af5c84118de2d55a2` |

</details>

### 安装方式（仅开发 / 调试构建）

1.0.0 没有 Chatterbox 的单文件导入入口。多文件包需要按下面的结构放进
`<app data>/tts-models/chatterbox-turbo-q8/`：

```
chatterbox-turbo-q8/
├── tokenizer.json
└── onnx/
    ├── embed_tokens_quantized.onnx
    ├── embed_tokens_quantized.onnx_data
    ├── language_model_quantized.onnx
    ├── language_model_quantized.onnx_data
    ├── speech_encoder_quantized.onnx
    ├── speech_encoder_quantized.onnx_data
    ├── conditional_decoder_quantized.onnx
    └── conditional_decoder_quantized.onnx_data
```

应用会检查 9 个文件都存在且非空；手动摆放同样不会重新算哈希。少一个文件，Studio voice
就不会被视为已安装。

## 校验下载

下载完先核对 SHA-256，再导入或摆放：

- Windows PowerShell：
  `Get-FileHash -Algorithm SHA256 .\ggml-base.bin`
- macOS / Linux：
  `shasum -a 256 ggml-base.bin`

输出的十六进制串应与上表完全一致（不区分大小写）。不一致就重新下载，不要继续导入。

## 为什么只托管 Whisper

- 1.0.0 只有 Whisper 有“输入链接下载”的单文件入口；抠像 / 增强 / 分离没有导入行，Chatterbox
  是 9 个文件的多文件包。把它们的权重放进 Release，商店版也无法通过输入链接安装。
- Whisper 6 个文件约 1.33 GiB；全部 22 个约 2.8 GB，其中 Chatterbox 约 1.05 GiB。只托管
  能在应用内直接使用的部分，下载源更轻。
- Whisper 权重是 MIT，Release 里保留文件名、大小、SHA-256 和上游 commit；RVM 是 GPL-3.0，
  Chatterbox 的再分发声明也更重，继续指向上游更清楚。
- Release 是固定 commit 的逐字节副本，SHA-256 与源码表一致；GitHub 只是另一个下载源，
  不改变应用“不预置下载源”的行为。

## 维护下载源

[`.github/workflows/publish-whisper-models.yml`](../.github/workflows/publish-whisper-models.yml)
是手动触发的发布工作流：从固定 commit 下载 6 个文件，按上表校验 SHA-256，再上传到
`whisper-models-v1`。它只发布模型资产，不参与应用构建。

改模型表、文件名或哈希时，同步更新工作流里的 `SHA256SUMS`、本页和 [NOTICE](../NOTICE)。

## 链接失效或哈希不符

- 先确认链接完整、没有在聊天软件里被截断；Hugging Face 和 GitHub Release 的大文件都会
  302 到 CDN，下载器要能跟随跳转。
- GitHub Release 链接 404 时，确认 tag 是 `whisper-models-v1`、文件名大小写一致；仍打不开就
  换 HF 或 `hf-mirror.com`。
- 404 时把模型名、链接和 HTTP 状态发到 [Issue](https://github.com/iifzx/perlumecut/issues)，
  不要用来源不明的“同名文件”替代；哈希对不上，应用会拒绝。
- 本页的模型表来自源码，不是应用运行时读取的清单：
  - `port/engine/crates/concat-vision/src/models.rs`
  - `port/engine/crates/concat-speech/src/transcribe.rs`
  - `port/engine/crates/concat-speech/src/chatterbox.rs`
