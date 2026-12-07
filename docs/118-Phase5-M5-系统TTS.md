# Phase 5 · M5 · 系统 TTS（r129）

> 2026-12-04 17:35–17:53 · 包 `com.concutharmony.editor` versionCode **1000107**（未升版本）
> 结论：鸿蒙 **Core Speech Kit 离线 TTS** 接进官方 `concat-speech` 的「手机自己的声音」。
> 语音面板的 Model 出现 **Phone voice**，Voice 出现 **Default**；中文字幕 18 字 → **4.13 s WAV**
> （132,026 B，16 kHz/16 bit/单声道），首次 0.9 s、第二次 0.2 s 合成完并自动落到时间线 0.10 s。
> **系统 TTS 收口**；M5 AI 线只剩旁白录制、人声分离、粤语/公网复测/离线 Choose file。

## 一、实现（Rust 桥 + ArkTS 合成）

官方的系统声音是一个**同步钩子**：`concat_speech::tts::set_system_voice(Box<dyn Fn(&str, &Path, f32) -> Result<(), String>>)`，
给文字、WAV 路径、语速，写完才返回。鸿蒙 TTS 是 ArkTS 的异步引擎，所以分成两层：

| 文件 | 作用 |
| --- | --- |
| `port/engine/crates/concat-ohos/src/tts.rs`（新） | `ThreadsafeFunction` 把 `(id, text, path, speed)` 投给 ArkTS；合成线程 `recv_timeout(600s)` 等回信；`ui_tts_result` 按 id 唤醒。与 `picker.rs` 同一条路。 |
| `port/engine/crates/concat-ohos/src/lib.rs` | `mod tts`；启动 UI 线程时 `tts::install()`（在 `concat::run` 之前，保证 settings 读模型时已注册）；导出 `ui_attach_tts` / `ui_tts_result`。 |
| `port/engine/crates/concat-ohos/Cargo.toml` | 直接依赖 `concat-speech`，调用 `set_system_voice`。 |
| `projects/entry/src/main/ets/common/Tts.ets`（新） | `textToSpeech.createEngine({language, person, online:1})`（**1=离线**）；`speak` 用 `playType:0`（只回数据不播）、`audioType:'pcm'`；`onData` 按 `sequence` 收片，`onComplete(type 0)` 合并写 WAV；失败/停止走 `onError`/`onStop`。 |
| `projects/entry/src/main/ets/pages/UiProbe.ets` | `attachTts()` 在 `aboutToAppear` 注册；`SystemTts.speak(...).then(uiTtsResult(true)).catch(uiTtsResult(false, msg))`。 |
| `projects/entry/src/main/cpp/types/libconcat_ohos/Index.d.ts` | `TtsRequestCallback`、`uiAttachTts`、`uiTtsResult` 三条声明与 default 对象。 |

### 关键决定

1. **采样参数不写死**：WAV 头用 `onStart` 回的 `sampleRate/sampleBit/audioChannel`，真机回报
   16000 Hz / 16 bit / 1 ch；写文件日志同时记这三个值，格式漂了能立刻看见。
2. **语言按字判**：文本里有 CJK（`U+4E00–U+9FFF`）走 `zh-CN`（person 13），纯英文走 `en-US`
   （person 8）；`en-US` 建引擎失败就退回 `zh-CN`（中文引擎可读中文语境下的英文）。
3. **引擎缓存**：按语言各留一个实例（系统上限 3），一次 `setListener`，按 `requestId` 路由；
   连续两次合成复用同一实例，第二次 0.2 s。
4. **超时 600 s**：合成线程阻塞等 ArkTS，绝不无限卡死；超时清 pending，晚到的 result 按 id 丢弃并告警。
5. **`online:1` 是离线**：与直觉相反，SDK 文档 1=离线、0=在线（在线不支持）；真机日志
   `online:1, person:13, style:interaction-broadcast` 且无网合成成功。
6. **不碰 Slint**：模型注册后官方 `installed(&settings.voices)` 自动出现 Phone voice，
   Voices 货架自动出 Built-in voices → Default；UI 零改动，避免 15 分钟全链重编。

## 二、真机证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r129/r129-10-speech.png` | 语音面板：Model **Phone voice**、Voice **Default**、Speed 1× |
| `port/testdata/r129/r129-14-prefill.png` | 点中文字幕片段后开 TTS，Script 预填「你好,这是遥历平板上的语音转写测试。」18 字 |
| `port/testdata/r129/r129-15-generate.png` | Generate 后新音频片段 `speech-syst…` 落 0.10 s，波形有声 |
| `port/testdata/r129/r129-20-voices.png` | Audio → Voices 货架出 **Built-in voices / Default** |
| `port/testdata/r129/r129-21-second.png` | 第二次生成，两条 `speech-syst…` 并存（复用引擎） |
| `port/testdata/r129/r129-22-shelfopen.png` | 从 Voices 货架点 **Default** 直接开面板：Phone voice/Default，Script 仍预填 18 字 |
| `port/engine/build-r129.log` | 引擎构建 `Finished quick profile in 18.01s`（只动 Rust） |
| `projects/hap-r129b.log` | HAP `BUILD SUCCESSFUL in 13s 797ms` |

### 日志关键行

```
tts: system-voice reading 18 characters with voice 3000 (system_default), speed 1.00
tts: wrote .../speech-system_default-1796377778203.wav: 132026 bytes, 16000Hz/16bit/1ch
concat_speech::tts: wrote ... (4.13s) in 0.9s
concat::studio::edit: voice: finished · .../speech-system_default-1796377778203.wav
第二次: wrote ...1796377941470.wav: 132160 bytes, 16000Hz/16bit/1ch ... (4.13s) in 0.2s
```

Core Speech Kit 侧同轮日志：`createEngine ... result_code:0 init success`、
`onTtsComplete ... synthesis complete`、`onResult code:4 ... {"type":0,"count":11}`；
共 11 片、最后两片 17,880 + 9,600 B，合并 132,026 B 与写盘一致。

## 三、坑

1. **中文不能靠 `uitest uiInput inputText` 灌**：会进系统拼音候选条（顶部 `1 world 2 我忍了…`），
   ENTER 也不提交；且之后软键盘不再弹，必须 force-stop。中文验收走**现成中文字幕**：
   点文字片段 → 点 TTS，`Script` 自动预填该片段全文。
2. **Voices 子项坐标是 y≈340，不是 295**：295 是 `Voices` 组头，点它只会折叠/展开；点 340 才进子页。
3. **时间线托盘三个图标挨得近**：T(生成字幕) ≈1062、喇叭(TTS) ≈**1118**、麦克风(旁白) ≈1171；
   点 1175 会开 Voiceover。物理坐标 2880×1920，不要拿缩略图比例估。
4. **`hdc` 拿不到沙箱 WAV**：`/data/storage/el2/base/haps/entry/files/picked/rare/audio/` 对 shell denied，
   `run-as` 也不存在；验收靠 UI 波形 + `logs/concat-*.log` 的字节数/时长/采样率三件套。
5. **ArkTS 禁交叉类型**：`err as Error & {code?: number}` 报 `arkts-no-intersection-types`，
   改独立 `interface TtsError { code?: number; message?: string }`。
6. **`speech.rs` 每 3,900 字调一次系统声音**，单次 `speak` 上限 10,000 字；超长稿会分片合成再拼，
   本轮未测。

## 四、遗留

1. **英文未真机验**：`inputText` 中文失败后软键盘挂了，纯英文路径没跑成；代码上 `Hello…` 会走
   `en-US` person 8，若该音色未下载则回退 `zh-CN`。下轮重启应用后 5 分钟可补。
2. **试听/导出音频证据**：本轮只证波形与 WAV 头；没按住播放听、也没把旁白导出成文件做 RMS。
3. **取消/超时**：面板关掉是否停引擎、600 s 超时、连续快速点击，均未压。
4. **多语言引擎同名**：`ConcatNarration` 同时建 zh/en 两个实例是否触发同名限制未验；若报错，
   改为按语言起名或只留一个实例。
5. 旁白录制（AudioCapturer）、人声分离（缺 `libonnxruntime.so`）、公网模型源、离线 Choose file、
   粤语仍在。

## 五、下一步

1. 旁白录制：`concat-ohos/src/input.rs` 已有触摸/键盘桥，照它的 ThreadsafeFunction 接
   `AudioCapturer`（16 kHz/单声道），按官方 `voiceover` 的起止/倒计时/电平写。
2. 系统 TTS 补英文与试听证据（重启应用 → 空工程 → `inputText` ASCII + ENTER）。
3. 人声分离先解决 `libonnxruntime.so` 打包，再谈模型。
