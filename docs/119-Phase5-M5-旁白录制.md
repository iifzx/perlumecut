# Phase 5 · M5 · 旁白录制（r130）

> 2026-12-04 18:05–18:55 · 包 `com.concutharmony.editor` versionCode **1000110**
> 结论：鸿蒙 `AudioCapturer` 采 16 kHz / 16 bit / 单声道 PCM，经 NAPI 桥接官方
> `concat-host::record` 的 `Microphone`，浮动旁白面板的**开麦、电平、计时、录制、落时间线**全通。
> 真机录 14.5 s → `voiceover-1796381460826.wav`（464,044 B），工程 JSON 记为 1 ch / 16 kHz / pcm_s16le，
> 片段落在 T2、起点 0.0，toast「Voiceover added to the timeline」。
> **旁白录制收口**；M5 只剩系统 TTS 原生英文音色（本机缺 en-US 包，见 docs/120）、人声分离、粤语/公网复测等低优先项。

## 一、为什么在 record 上加钩子

OHOS 上 cpal 是 Null host，官方 `record::microphones()` 永远为空，面板停在
"No microphone / needs your permission"。不改 cpal，也不改官方 UI，只在
`concat-host::record` 加一个与 `concat-speech::tts::set_system_voice` 同构的「系统麦克风」抽象：

| 层 | 文件 | 作用 |
| --- | --- | --- |
| 官方宿主 | `port/engine/crates/concat-host/src/record.rs` | 新增 `SystemMicrophone` trait（`name/rate/begin/pause/resume/set_gain/end/level/seconds/heard/failed`，全 `&self`，内部锁）、`SystemMicrophoneHost { names, open }`、`install_system_microphone(host)`；`microphones()` 优先返回 host.names；`Microphone` 从单一 cpal 结构改成 `Backend::Cpal` / `Backend::System` 枚举，所有方法按 backend 分派。 |
| 鸿蒙桥 | `port/engine/crates/concat-ohos/src/audio.rs`（新） | `ThreadsafeFunction` 把 `open/begin/pause/resume/end/close` 投给 ArkTS；`open` 等 60 s（首次授权框），`begin/end` 各等 15 s；`level()` 取走 peak/rms/clipped 累积值；`Drop` 发 `close`。 |
| 导出 | `port/engine/crates/concat-ohos/src/lib.rs` | `mod audio`；`tts::install()` 后 `audio::install()`；napi 导出 `ui_attach_audio` / `ui_audio_opened` / `ui_audio_begin` / `ui_audio_finished` / `ui_audio_level` / `ui_audio_error`。 |
| 放行 | `port/engine/crates/concat/src/platform_ohos.rs` | `microphone_allowed()` 由 `false` 改 `true`；否则官方面板不去要权限、永远显示 "No microphone"。真正授权交给 ArkTS `requestPermissionsFromUser`。 |
| 采集 | `projects/entry/src/main/ets/common/Recorder.ets`（新） | `SystemRecorder`：`audio.createAudioCapturer(16000/CHANNEL_1/S16LE/RAW, SOURCE_TYPE_MIC)`；`open` 里申请 `ohos.permission.MICROPHONE`；20 ms `setInterval` 读 100 ms 块（3200 B），算 peak/rms/clipped、按 gain 缩放、`fs.writeSync(fd, buffer)` 写 PCM；`begin` 先写 44 B 占位 WAV 头；`end` 用 `writeSync(header, {offset:0,length:44})` 补头再 close。 |
| 接线 | `projects/entry/src/main/ets/pages/UiProbe.ets` | `attachAudio()` 注入 `UIAbilityContext`，回调转 `handle`，异常回 `uiAudioError`；`aboutToAppear` 调用。 |
| 声明/权限 | `Index.d.ts`、`module.json5`、`string.json` | `AudioRequestCallback`、6 个 `uiAudio*`；`ohos.permission.MICROPHONE`（reason `$string:microphone_reason`，EntryAbility/inuse）。 |

### 关键决定

1. **采样格式由面板决定，不写死路径**：官方 `Microphone::begin(path)` 给 WAV 路径，
   ArkTS 侧按 16 kHz/16 bit/单声道写，Rust 侧 `rate()` 回报 16000，官方按此算时长。
2. **电平不轮询文件**：ArkTS 每 100 ms 回一次 `uiAudioLevel(id, peak, rms, clipped, seconds, heard)`，
   Rust 存进 `State.meter`，官方定时器 `level()` 取走并清零，面板电平条才跟手。
3. **权限在 open 时弹**：面板先列出 "Default microphone"（host.names 提供），
   用户点 Record 才 `open`，此时弹系统授权；授权后 `opened` 回 `rate=16000`。
4. **close 用 Drop 兜底**：面板关闭/切工程时 `Microphone` 析构，`Backend::System` 的 Box 析构
   触发 `OhosMicrophone::Drop` 发 `close`，ArkTS 停表、`stop/release` capturer。
5. **napi 不支持 f32 参数**：`ui_audio_level` 的 peak/rms 用 `f64` 传入再 `as f32`；
   `fs.openSync` 在 ArkTS 返回 `File`，必须取 `.fd`。

## 二、构建与安装

- 引擎：`cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos`
  （本轮含 UI 改动，18:08–18:29 一次全链 ≈21 min；随后只加两条调试日志的增量编 8m26s）。
- SO 同步：`Copy-Item port/engine/target/aarch64-unknown-linux-ohos/quick/libconcat_ohos.so projects/prebuilt/libconcat_ohos.so -Force`。
  **必须先同步再跑 hvigor**，否则 HAP 里仍是旧 SO（CMake `copy_if_different` 只看 prebuilt）。
- HAP：`DEVECO_SDK_HOME=D:\Program Files\DevEco Studio\sdk`，
  PATH 前置 `tools\node`、`jbr\bin`，`hvigorw.js assembleHap --mode module -p product=default -p buildMode=debug --no-daemon`。
- 安装：`hdc install -r projects/entry/build/default/outputs/default/entry-default-signed.hap`。
  versionCode 1000110（`AppScope/app.json5`）。

## 三、真机验收（r123rare / rare 工程）

设备 `WEB-W00` 2880×1920，scale 1.816。**坐标必须按 2880×1920 原图读**，不能按 1590 缩略图估。

1. 托盘麦克风 `(1171,1273)` → 面板打开，麦克风下拉显示 **Default microphone**，电平条实时跳动。
2. 首次打开弹系统授权「允许 ConcatHarmony 访问你的麦克风」，点 `(1660,1088)` 允许；
   `hilog` 可见 `concat-ohos audio: microphone open at 16000 Hz` 与 `NormalCapturer MONO=182`。
3. 红色 Record 在 **`(2588,502)`**（不是面板底部）；点击后：
   - 标题变红字 **Recording**，计时 `0:02.9` → `0:14.5`；
   - 时间线播放头随录随走，主 transport 出现红色录音指示；
   - Stop `(2668,502)` 后 toast **Voiceover added to the timeline**，
     媒体池多出 `voiceover-1796381460826.wav`（0:14），T2 出现绿色音频片段。
4. 产物校验（拉回 `port/testdata/r130/voiceover-1796381460826.wav`）：
   - `RIFF/WAVE`，`ch=1`，`rate=16000`，`bits=16`，`data` 块存在；
   - 232,000 samples = 14.5 s，peak 1296（环境底噪，非静音）；
   - `concat.json`：`media m5` 有 `audioTracks[0] = {channels:1, codec:pcm_s16le, sampleRate:16000}`，
     `clips` 有 `voiceover-1796381460826.wav`，`duration 14.5`、`start 0.0`、`trackId T2`。
5. Teleprompter：点**箭头** `(2282,708)` 展开（Slow/Steady/Fast + 多行输入框）；
   点整行文字区（如 2320,708）不展开——官方只把箭头做成按钮，不是 bug。

### 排障记录：Record "没反应" 其实是点错了

前几轮把缩略图上的 y=403 当成 Record，换算到 2880 原图是 y≈730，正好落在
**Teleprompter 行**；真正的 Record 在面板中部 y≈502。点 730 既不会录音，也不会展开
Teleprompter（它只认箭头），于是误判为「按钮点击丢失」。用原图裁剪 + 红色像素扫描定位后，
一次点击即成功。教训已写进记忆：**截图文件是 2880×1920，Read 显示的是 1590 缩略图，
坐标一律按原图取，或先裁剪确认**。

## 四、遗留

- 本轮为定位点击问题在 `lib.rs`（`voice: panel action {verb:?}`）和
  `panes/voiceover.rs::record`（phase/mic/session/countdown）加了两条 `log::info!` 调试日志；
  调试版 18:48 编完但**未装**，线上 1000110 仍是 18:29 的干净 SO。下次正式构建可保留（量很小）
  或降为 `log::debug!`。
- 系统 TTS 英文路径：已用文字夹具补验（见 `120-Phase5-M5-系统TTS英文.md`）——en-US/person 8
  建引擎失败（1002300005，本机缺 en-US 离线音色），按设计回退 zh-CN/person 13，41 字符英文合成
  3.16 s / 101,030 B 并上时间线；**原生英文音色待装语音包后再验**。
- App 冷启动偶发 "audio output unavailable: no audio output device; will keep trying"，
  本轮未深究；旁白采集不受影响，但播放输出可能时有时无。
- Retake / Count-in 3 秒 / 录音中暂停未逐项验收；核心「开麦→录→落时间线」已通。
