# Phase 5 · M5 · 系统 TTS 英文路径（r130 附）

> 2026-12-04 18:56–19:00 · 包 `com.concutharmony.editor` versionCode **1000110**
> 结论：英文检测正确（`language:"en-US"`、`person:8`），但本机 **没有安装 en-US 离线音色**，
> `createEngine` 报 `1002300005 HyVoiceSynthesizer error: Invalid relative path`，代码按设计回退
> `zh-CN/person 13`，把 41 字符英文合成成 **3.16 s / 100,986 B** 并落到时间线 0.00 s。
> 即**英文路径的检测+回退已验证**，原生英文音色待装 en-US 语音包后再验。

## 一、怎么绕过英文输入

`uitest uiInput inputText` 在中文 IME 下会把整句打成
`theQ有日本想你呢protocolisready头run`（空格被吃、插入汉字），r129 已踩过。本轮改用**文字夹具**：

1. 本地 `tmp-tools/r130tts/concat.json`：单条 `kind:"text"` 片段，内容
   `The Quorbexnine protocol is ready to run.`，6 s，TL1/T1，1280×720@30。
2. `aa force-stop` 后把夹具推到 `picked/rare/concat.json`，重启 App，打开工程 **r130tts**。
3. **先选中文字片段，再开语音面板**：官方 TTS 的 Script 只在面板打开时从当前选中片段预填；
   面板开着再选片段不会刷新（一直 "Nothing to read yet"）。
4. 片段真实矩形是物理 `(359,1806)-(573,1849)`（粉色像素扫描），点 `(500,1828)`；
   之前点 y≈1771 落在片段上方的空白轨，只会移动播放头，DETAILS 仍是 PROJECT。
5. 选中后 DETAILS 变 **Text** 检查器、画布出现选框；再点托盘 TTS 喇叭 `(1118,1273)`，
   Script 预填 41 字符，Model **Phone voice**、Voice **Default**。

> 坐标坑：TTS 面板的关闭 X 在 `(2756,176)`，不是旁白面板的 `(2818,125)`；
> 点错会关不掉面板，后续点全被面板挡住。

## 二、引擎日志（18:58:03–04）

```
AI_TEXT: initCreateParams ... language:[en-US]
AI_TEXT: createEngine by promise failed!
tts: en-US engine unavailable (1002300005 HyVoiceSynthesizer error: Invalid relative path...); falling back to zh-CN
AI_TEXT: initCreateParams ... language:[zh-CN]
tts: engine ready: zh-CN person 13
tts: _system-voice reading 41 characters with voice 3000 (system_default), speed 1.00
tts: start concat-tts-1796381884574-0: 16000Hz/16bit/1ch
HiAI_OfflineTtsService: synthesis complete, sequence: 8 audioSize: 100986
tts: wrote .../speech-system_default-1796381883598.part0.wav: 100986 bytes, 16000Hz/16bit/1ch
tts: wrote .../speech-system_default-1796381883598.wav (3.16s) in 1.3s
```

- 产物：`speech-system_default-1796381883598.wav`，101,030 B（44 B 头 + 100,986 B），
  50,493 samples = 3.156 s，1 ch / 16 kHz / 16 bit，peak 16,810（约 -5.8 dBFS，非静音）。
- 时间线：toast **Voice added to the timeline**，T1 起点 0.00 s 出现 3 s 绿色音频片段；
  `Generated > Speech` 计数 1。
- 说明：voices 表里 `Default` 仍是 system_default，ArkTS 侧按文本有无 CJK 选 en-US；
  本机 en-US 引擎初始化失败后回退中文引擎，所以服务报告里是 `"language":"zh_CN","person":13`。
  中文引擎可以读英文，但音色/发音不是原生英文，**不能据此宣称英文音色通过**。

## 三、结论与遗留

- **通过**：英文文本识别、en-US 建引擎尝试、失败回退、合成、WAV 落盘、上时间线全链路无崩溃。
- **限制**：设备无 en-US 离线语音包（错误码 1002300005），原生英文音色未验；
  要真正验英文，需要先在系统「语音合成」里下载 English 音色，或换一台有 en-US 包的设备。
- 输入通道结论沿用 r127：ASCII 可试 `inputText + ENTER`，但中文 IME 下不可靠；
  文本类验收优先用**夹具 + 选中片段预填**。
- 证据：`port/testdata/r130/r130-51..64*.jpeg`、`speech-system_default-1796381883598.wav`、
  `tmp-tools/r130tts/concat-after-tts.json`（含文字+TTS 两条片段的工程）。
- 原 `picked/rare` 工程（r123rare：speech-rare + 旁白 take）已用
  `tmp-tools/r130tts/rare-after-record.json` 恢复，设备回到 r123rare、2 媒体/2 片段。
