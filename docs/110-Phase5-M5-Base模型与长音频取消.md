# Phase 5 · M5 · Base 模型 + 长音频多窗口 + 取消（r121）

> 2026-12-03 · 设备 1000107 · 包仍 `1000109`（本轮**未改代码**，只换模型和夹具）。
> r120 用 Tiny 验通了链路；本轮回答三个产品问题：换 Base 值不值、93 s 长音频怎么走、
> 中途取消会不会留半截字幕。

## 一、结论

| 项 | 结果 |
| --- | --- |
| Base (Multilingual) 下载 | 147,951,465 B，sha256 `60ed5bc3…fba2efe` 通过，设备 `2 installed · 226 MB` |
| 英文长音频（92.934 s） | VAD 判 92.5 s 语音 / 3 段，**4 个 30 s 窗口**，**12 条字幕**，29.3 s 出结果（3.2× 实时） |
| 英文准确度（Base） | 12 句**全部正确**，`30`/`90` 直接出数字，`canceled` 用美式拼写 |
| 中文（Base，4.6 s） | `zh p=1.000`，1 条字幕，但输出**繁体**且 `鸿蒙→紅盟`、`转写→專寫` |
| 中途取消 | 第 12.9 s 取消 → 日志 `failed: cancelled; no captions were made`，时间线 **0 条** 字幕 |
| 回归 | 无代码改动，工程往返、保存、字幕渲染照常 |

**产品建议**：默认 **Base (Multilingual)**。三档实测（见 §二）：
Tiny 英文有错字、中文几乎不可用；Base 英文 12/12 全对、速度 3.2× 实时；
Small 中文满分但英文出现 `A` 大小写伪影、速度掉到 **1.15× 实时（比实时还慢）**。
Small 只该作为「中文优先」的可选档，不做默认。

## 二、三档模型对比

### 中文 4.6 s（同一段 SAPI Huihui 语音）

| 模型 | 判定 | 文本 | 耗时 |
| --- | --- | --- | --- |
| Tiny | `zh p=0.999` | `你好,这是红盟平板上的语音专写课式` | 3.4 s |
| Base | `zh p=1.000` | `你好,這是紅盟平板上的語音專寫測試。` | 6.7 s |
| **Small** | `zh p=0.999` | **`你好,这是鸿蒙平板上的语音转写测试。`** | 26.4 s |

Small 是唯一把「鸿蒙/转写/测试」和简体全写对的档；Base 更准但仍繁体、专名错。

### 英文 92.9 s 长音频

| 模型 | 结果 | 耗时 | 实时倍率 |
| --- | --- | --- | --- |
| Base | **12 条，12 句全对**，`30`/`90` 出数字 | 29.3 s | 3.2× 实时 |
| Small | 13 条，**`at A time` / `When A clip` / `than A desktop`**（多出大写 A 伪影） | ≈106 s | **1.15× 实时（更慢）** |

Small 的 `A` 伪影是它在长上下文里对冠词的大小写漂移，同一夹具 Base 没有。
三档全文可见 `port/testdata/r121/`：`r121-12-saved.json`（Base 12 条）、
`r121-43-saved.json`（Small 中文）、`r121-46-saved.json`（Small 长英文）。

## 三、长音频（92.934 s）

夹具 `tmp-tools/r121long`：SAPI Zira、`Rate=-3`，12 句已知文本，92.934 s / 22050 Hz 单声道。

```
12:26:31.322 INFO  captions   started
12:26:34.139 INFO  transcribe 92.5 s of speech in 1 piece(s), of 92.9 s of sound
12:26:44.161 INFO  transcribe heard en (p = 0.981) over 3 stretch(es) of speech; then th (0.003), km (0.002)
12:27:00.582 INFO  captions   finished · 12 captions
12:27:00.583 INFO  captions   placed 12 captions from 0.00 s
```

落盘（`port/testdata/r121/r121-12-saved.json`，12 条，时间单调、句界对齐）：

| 时间 | 文本 |
| --- | --- |
| 0.10–5.25 | This is the long recording for the caption window test. |
| 6.34–15.81 | The editor reads 30 seconds of sound at a time, and each window is transcribed on its own. |
| 16.90–24.70 | When a clip runs past the first window, the progress bar should move in steps. |
| 25.79–34.14 | A tablet has less memory than a desktop, so the windows must not pile up. |
| 35.36–42.01 | Silence between sentences is dropped before whisper hears anything. |
| 43.07–50.30 | The last window is shorter than the others and must still come back with text. |
| 51.36–59.71 | If a run is canceled in the middle, no captions should land on the timeline at all. |
| 60.77–65.47 | That is the contract this recording exists to check. |
| 66.53–73.53 | One more sentence, so the recording runs well past 90 seconds. |
| 74.66–80.64 | The quick brown fox jumps over the lazy dog one final time. |
| 81.73–88.13 | Number 11 keeps the tail of the recording longer than the third window. |
| 89.15–91.97 | Number 12 closes it out. |

要点：92.5 s ÷ 30 = 3.08 → **4 个窗口**，跨窗口句子（第 2、4、7 条）没有被切断，
末窗口（3 s）也正常出字。速度 29.26 s ÷ 92.93 s = **0.315（3.2× 实时）**，
Tiny 在 8.4 s 素材上是 0.41，Base 慢不了多少。

## 四、取消

面板运行中显示 `Transcribing` + 进度（截图 `r121-23-running.png`）+ `Cancel`（物理 `275,302`）。

```
12:36:02.484 INFO  captions   started
12:36:05.397 INFO  transcribe 92.5 s of speech in 1 piece(s), of 92.9 s of sound
12:36:15.356 INFO  transcribe heard en (p = 0.981) over 3 stretch(es) of speech; then th (0.003), km (0.002)
12:36:15.385 ERROR captions   failed: cancelled; no captions were made
```

取消发生在 whisper 已经开跑的窗口中间（12.9 s 处），结果：
- 回读工程 `text clips 0`——**一条字幕都没落**；
- 面板回到空闲态，不弹错误条（`cancelled` 属正常路径，日志记 ERROR 只是分级）。

## 五、坑

1. **打开另一个工程后语音开关会被复位成「关」**。此时按钮叫 `Add captions`（吃 Script 文本），
   点它不报错也不干活，日志里连 `captions started` 都没有。每次换夹具/换工程后都要先看开关
   （物理 `651,201`），确认出现 Audio/Model/Language 三行再点 Generate。
2. **Cancel 在 `275,302`**（`X  Cancel` 整行），不是进度条左端的 152。
3. **Ctrl+Z 的撤销粒度不是「一批」**：一次 12 条字幕的投放，撤销一次后剩 13 条（当时 24→13），
   不是回到 12。撤完要回读工程确认，别假设一条命令一条撤销。
4. **截图可以整帧相同**：连点无效时 `r121-22/23/24` 三张 md5 完全一致，靠哈希比对才能判定
   「界面没动」而不是「动作生效但看不见」。
5. `python -m http.server` 不能 `nohup ... &`（工具结束即被杀），要走**后台任务**常驻；
   杀掉进程后 `hdc fport rm tcp:1111 tcp:1111` → `hdc rport tcp:1111 tcp:1111` 重挂，
   否则模型页报 `The download servers could not be found`。
6. whisper 的汉语输出是**繁体**（`這是…語音專寫測試`），要简体得自己做转换或加 prompt——上游行为，
   产品侧要么加 S2T 转换，要么在字幕设置里给个「简体」开关。
7. 模型页的计数是所有已装模型之和（本轮末 `3 installed · 713 MB`）；切「在用」点行首圆圈
   （Tiny `550`、Base `550`(=第 4 行)、Small 多语 `784`，x 均为 `868`）。
8. **系统「软件更新」弹窗会盖住应用**（AppGallery 推送，477.35 MB）：它挡住输入，且应用被重启后
   落在欢迎页。关掉弹窗（`1440,1144` 稍后）后，欢迎页的 **Open project**（物理 `237,221`）
   与 Ctrl+O 走同一个选择器；选择器里点行首 checkbox（`547,453`）+「选择」（`2248,1608`）。
9. Small 模型在长英文上会插入大写 `A`（`at A time`），同一夹具 Base 没有——不是夹具问题。

## 六、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r121/ggml-base.bin` | PC 侧源文件（147,951,465 B，sha256 已校验） |
| `port/testdata/r121/r121-05-dlbase4.png` | Base 下载完成的模型页 |
| `port/testdata/r121/r121-06-inuse.png` | Base In use / 2 installed · 226 MB |
| `port/testdata/r121/r121-07-long.png` | 92.9 s 夹具打开（r121long / Long / 1:32） |
| `port/testdata/r121/r121-12-saved.json` | 长音频 12 条字幕落盘 |
| `port/testdata/r121/r121-23-running.png` | 运行中：Transcribing + 进度 + Cancel |
| `port/testdata/r121/r121-26-saved.json` | 取消后回读：0 条 text 片段 |
| `port/testdata/r121/r121-29-saved.json` | Base 中文 1 条字幕（繁体） |
| `port/testdata/r121/r121-34-small-inuse.png` | Small In use / 3 installed · 713 MB |
| `port/testdata/r121/r121-43-saved.json` | **Small 中文全对**（简体、鸿蒙/转写/测试） |
| `port/testdata/r121/r121-46-saved.json` | Small 长英文 13 条，`A` 伪影 |

## 七、下一步

1. **模型默认值落地**：`prefs.transcriber_model` 现在取「第一个下载完成的模型」（`settings.rs` 约 598 行），
   等于谁先下谁默认。建议：首次进 Transcriber 页不给预设，字幕面板在未选模型时提示「推荐 Base」；
   Small 行文案标「中文最佳，约 1× 实时」。
2. **简体输出**：字幕落盘前做繁→简（`opencc` 或内置表），或在 `TranscribeRequest` 里给 initial prompt。
3. **专名纠正**：给字幕面板加「自定义词表」（whisper 的 `prompt` 字段）——「鸿蒙/Concat/转写」这类词一次配置长期生效。
4. **多段 VAD**：本轮 VAD 只切出 3 段（92.5 s），跨段拼接的时间戳是否随段偏移需要一段「说话—静音—说话」的真实录音复验。
5. 系统 TTS、旁白录制、人声分离（缺 `libonnxruntime.so`）仍未动。
