# Phase 5 · M5 · 人声分离收口：ORT 通了，两首词干都落盘；「片段选不中」是坐标看错

> 2026-12-04 19:50–21:35 · 包 `com.concutharmony.editor`（versionCode 1000110）
> 结论：**ORT 1.23.2 的 C API 全链路可用**（`CreateEnv` → `CreateSessionOptions` → `CreateSession`
> → `SessionGetInputCount` 全 ok）；Spleeter 2stems 与 DFN3 两条产品路径都在真机产出了词干；
> docs/121 §六「时间线片段选不中」**不成立**——是点击落在片段上方空白或音量线上，
> 片段命中正常（`press: clip c1`）。

## 一、ORT：绕开 `ort` crate 的分步探针

docs/121 排到只剩「`ort::init_from` + Session 必 SIGABRT」。r132 在 `concat-ohos/src/lib.rs`
加了 `uiOrtSteps()`：不碰 `ort` 的 Session 封装，直接拿 `ort::api()` 的 C 函数表逐调用、
每步先落 `files/ort-steps.log`（`sync_data`，abort 也留得下）。真机（pid 18111，21:10 启动）：

```
== start pid=18111 ==
1 init_from ok commit=true
2 ort::api ok
3 CreateEnv status_null=true env_null=false
4 CreateSessionOptions status_null=true options_null=false
5 model exists=true
6 CreateSession status_null=true session_null=false
7 SessionGetInputCount status_null=true inputs=1
8 SessionGetOutputCount status_null=true outputs=1
9 ReleaseSession ok
10 ReleaseSessionOptions ok
11 ReleaseEnv ok
== done ==
```

读法：`status_null=true` 是 `OrtStatus*` 为空（成功），`env/options/session_null=false` 是对象建出来了；
19.7 MB 的 `spleeter-vocals.onnx` 一路建到 Session，输入 1 / 输出 1。**库、API 表、模型、
线程池、日志器在 OHOS 上都成立**。真正的根因在依赖特性：`concat-vision/Cargo.toml` 给非 Apple
目标默认开 `ort/api-27`，而鸿蒙包里只有 1.23.2（最高 API 23），`ort` 的 `MINOR_VERSION=27`
在 `init_from` 之后拒绝 1.23.2 并 abort。r132 把 `target_env="ohos"` 从 `api-27` 分支排除
（见该文件的注释），改用默认 API 23；随后 `Model::from_bytes_on_cpu`（同一个 crate 的轻封装）
也过了：

```
selftest 0 ort init ok
selftest 1 vocals read 19681017 bytes
selftest 2 vocals session ok
selftest 1 accompaniment read 19681024 bytes
selftest 2 accompaniment session ok
selftest 3 separate start
```

## 二、自检与产品路径都出了词干

- **自检**（`uiVoiceSelftest`，20:43）：`speech-rare.wav` 4.82 s 跑完写
  `files/voice-selftest.done`，`voice.wav` / `rest.wav` 各 425,428 B。
- **产品路径 Song**（`Voice isolation` → `Song` → 命令 `SetClipVoice{kind: Vocals}` →
  `studio/voice.rs::ensure_voices` → `concat_speech::vocals::separate`）：
  `picked/rare/cache/voice/42fc621c2b79807a-a-spleeter2/{voice,rest}.wav`，20:52 生成。
- **产品路径 Speech**（`kind: Speech` → DFN3）：同目录 `...-dfn3/{voice,rest}.wav`，
  21:32 生成，用时 < 10 s。
- **词干体检**（拉回 PC 用 `wave` 读）：44.1 kHz / 16 bit / 单声道 / 4.823 s（212,692 帧），
  与源等长；voice `peak 21,920 / rms 1,855`，rest `peak 316 / rms 75`。样例本身是纯语音，
  能量几乎全在 vocals，符合 Spleeter 2stems 的预期。
- 模型不再依赖网络：`UiProbe.ets` 把 rawfile 里的两网拷进官方
  `app.concat.editor/cutout-models/spleeter-2stems-{vocals,accompaniment}.fp16.onnx`，
  `fetch_model` 的 `installed()` 直接命中；平板无 Wi-Fi 也能跑。

## 三、片段选择：不是坏了，是坐标落在片段外

r132 在 `clip_pressed` 与 `band_selected` 各加了一行取证日志（`press: clip …` / `press: band …`）。
21:31–21:34 逐点实测（2880×1920）：

| 物理点 | 命中的是 | 日志 |
| --- | --- | --- |
| (450,1750) | 片段上方空白轨 | `press band 2.54..2.54` |
| (420,1712) | 片段上方空白轨 | `press band 1.71..1.71` |
| (460,1850) | 音量线抓取带（约 1848–1862） | 无 press（进了 volume-drag） |
| (445,1782) | 片段标题条 | `press clip c1 additive=false edge=-1` |
| (460,1880) | 片段波形下半部 | `press clip c1 …` |

片段真实矩形由像素扫描得 x 358–531、y 1768–1900（绿色标题条 1768–1797）。
docs/120 记的 `(500,1828)` 正好落在音量线上，r132 前几轮又试了 1750/1712（在片段上方），
于是 probe 的 `selection_count` 恒 0，被误判成「命中链路坏了」。

**结论**：坐标必须按 1:1 原图量（Read 的 1590 宽预览 × 1.811 只是估算，误差 20–50 px）；
选片段点标题条 `(445,1782)` 最稳；音量线 10 px 带按设计吃按下事件，别拿它当选片段。

## 四、坑

1. **`uiOrtSteps()` 每次启动都跑**：会建/毁一个 20 MB Session，启动多几百毫秒、每次覆盖
   `ort-steps.log`。收口时应把它从 `stageVoiceSelftest()` 拿掉，只留 `uiOrtProbe()` 或整段关掉。
2. **自检只在 done 标记不存在时跑**；要重跑必须删 `files/voice-selftest.done` 与输出目录。
3. **模型种子只在目标文件不存在时拷**；换模型版本要同时删 `cutout-models` 里的旧文件。
4. `voice: splitting …` 是 debug 级，info 日志里只看得到失败；验收以词干文件与 cache 目录为准。
5. 调试日志 `press: clip` / `press: band` 暂时保留，M5 收尾时一起删。

## 五、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r132/ort-steps.log` | 11 步 FFI 探针 + 自检三步 |
| `port/testdata/r132/voice.wav`、`rest.wav` | 自检词干（425,428 B） |
| `port/testdata/r133/04-clip-click.png` | 点 (445,1782) 后 DETAILS 变 Audio，Voice isolation 面板 |
| `port/testdata/r133/06-voice-on.png`、`07-song.png` | 开关复位为 Speech、再切 Song（Vocals 100 / Music 0） |
| `port/testdata/r133/spleeter-voice.wav`、`spleeter-rest.wav` | 产品路径词干（44.1k/16/1ch/4.823 s） |
| 设备 `picked/rare/cache/voice/42fc621c2b79807a-a-spleeter2/` | Song 词干，20:52 |
| 设备 `picked/rare/cache/voice/42fc621c2b79807a-a-dfn3/` | Speech 词干，21:32 |

## 六、M5 剩余

- 公网模型源复测（平板无 Wi-Fi，需连网后跑默认 Automatic）。
- 离线 Choose file（文件选择器「打开」的 108 px 命中偏移，用 `dumpLayout` 精确点）。
- 粤语（Base 仍普通话化，需换模型或明确不支持）。
- 系统 TTS 原生英文音色（本机缺 en-US 离线包）/ 试听 / 取消。
- 人声分离的导出混音与试听（词干已被 flattener 使用，未做导出取证）。
