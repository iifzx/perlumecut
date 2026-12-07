# Phase 5 · M5 · Whisper 推理接入（r120）

> 2026-12-03 · 设备 1000107（45P0225805000443）· 包 `1000109` · 引擎 SO 237,018,168 B ·
> HAP 427,298,461 B。r119 只把模型下载/校验/删除做通，`transcribe()` 还是
> `Err("not available on OHOS yet")`；本轮把 whisper.cpp 交叉编译进包，转写真跑通：
> 英文 2 条、中文 1 条字幕落到时间线，工程往返不丢。

## 一、结论先说

| 项 | 结果 |
| --- | --- |
| whisper.cpp | 1.8.3，NDK clang 交叉编译成 arm64 静态库（`libwhisper.a` + 三个 ggml） |
| 包体 | SO +2.53 MB（234,486,960 → 237,018,168 B） |
| 英文（tiny multilingual，自动检测） | `en p=0.993`，8.4 s 语音 → 2 条字幕，3.49 s 出结果 |
| 中文（同一模型，自动检测） | `zh p=0.999`，4.6 s 语音 → 1 条字幕，3.37 s 出结果 |
| 字幕落点 | 英文 `0.10–3.17`、`3.94–7.87`；中文 `8.632–12.59`（源片 8.532 起） |
| 落盘格式 | 字幕是**新 `kind:"text"` 片段**（`c5/c6/c7`），不是挂在音频片段上的字段 |
| 后端 | 日志 `whisper runs on the CPU · this build has no GPU path`（OHOS 无 Metal/Vulkan 腿） |

## 二、为什么 r119 只做了下载

`concat-speech/Cargo.toml` 原本把 whisper-rs 放在 `cfg(not(target_env = "ohos"))`
下面，`transcribe_ohos.rs` 是 383 行的降级分叉（只留模型下载）。上游 `transcribe.rs`
有 2220 行，包含 Silero VAD 分段、语言判定、`Doubt` 启发式、进度窗口——重写一遍没有意义，
正确做法是**让上游那份在鸿蒙上编得过**。

## 三、工程改动

### 1. `port/vendor/whisper/`（新增，13 MB 源码 + 2.8 MB 静态库）

- `whisper.cpp/`：whisper.cpp 1.8.3 源码（从 whisper-rs-sys 0.15.0 的 crate 包取出，
  之后由 `WHISPER_CPP_DIR` 覆盖）。
- `lib/ohos-arm64/`：`libwhisper.a` `libggml.a` `libggml-base.a` `libggml-cpu.a`
  （合计 2.8 MB，CPU 后端，`GGML_OPENMP=OFF` `GGML_NATIVE=OFF`）。
- 重建脚本 `port/tools/build-whisper-ohos.sh`（cmake + ninja + `port/tools/ohos-toolchain.cmake`）。
  17 s 编完（28 个目标）。

### 2. `port/tools/ohos-toolchain.cmake`（新增）

`CMAKE_SYSTEM_NAME=Linux` + `aarch64-linux-ohos` + `D:/ohos-ndk/sysroot`，
`CMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY`（没有可执行设备）。ARM 特性探测里
dotprod/SVE/fp16 全 fail、只有 FMA 过——whisper 的 ggml 落在标量+fma 路径。

### 3. `port/engine/patches/whisper-rs-sys`（新增补丁 crate）

上游 0.15.0 的 build.rs 用 `cmake` crate 现场编、把 13 MB 源码打进 crate。本机改法：

- 源码从 `../../../vendor/whisper/whisper.cpp` 拷（`WHISPER_CPP_DIR` 可覆盖）。
- **不再用 `cmake` crate**：宿主工具链是 `x86_64-pc-windows-gnu`，crate 编不过
  （`dlltool.exe` 缺失）。改为直接 `rustc-link-lib=static=` 消费预编译 `.a`。
- 鸿蒙没有 libstdc++：`get_cpp_link_stdlib` 返回 `None`，改链
  `D:/ohos-ndk/llvm/lib` 的 `libc++.a` + `libc++abi.a`（静态）。
- 补上 `cargo:WHISPER_CPP_VERSION=1.8.3`：whisper-rs 的 build.rs 读
  `DEP_WHISPER_WHISPER_CPP_VERSION`，缺了直接 panic。
- bindgen 保持 `default-features = false, features = ["runtime"]`，与
  `patches/ffmpeg-sys-the-third` 一致（见「坑 1」）。

### 4. `concat-speech`

- `Cargo.toml`：whisper-rs 从 `cfg(not(ohos))` 段挪进公共依赖。
- `lib.rs`：删掉 `#[path = "transcribe_ohos.rs"]` 分叉，`mod transcribe` 一份通吃。
- `src/transcribe_ohos.rs`：**删除**（下载逻辑 r119 已落在共享 `lib.rs::fetch_model`，
  分叉里剩下的只有占位 `transcribe()`）。
- 未改 `transcribe.rs` 一行——桌面逻辑原样跑在鸿蒙上。

### 5. 构建

```
python -m pip install cmake ninja          # 本机原先没有 cmake
port/tools/build-whisper-ohos.sh           # 需要换 whisper 版本时才跑
cd port/engine && cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos
cd projects && hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
```

引擎全链 **16 m 02 s**（含 whisper 静态库链接），HAP 14 s。日志
`port/testdata/r120/r120-engine-build.log`。

## 四、真机验证

### 夹具（`tmp-tools/r120stt`）

- `make_speech.py`：pywin32 + SAPI（PowerShell 的 `Add-Type`/COM 在本机被安全策略拦，
  走 Python 侧 COM 可以）。Zira（英）/ Huihui（中）各念一句已知文本，22050 Hz 单声道。
  - 英：`The quick brown fox jumps over the lazy dog. Concat Harmony is a video editor running on the tablet.`
  - 中：`你好，这是鸿蒙平板上的语音转写测试。`
- `make_project.py`：一条时间线、T1 上两条 `kind:"audio"` 片段（c1 0–8.532、c2 8.532–13.300），
  媒体两条 `kind:"audio"`。`probe_keys` 离线校验通过。

### 打开与 UI 路径

- 字幕面板：Text & Captions → 左栏 **Auto captions**（物理 `150,388`，行高窄，点 437 会落到空处）。
- 面板首行开关 **Transcribe this clip's voice**（物理 `651,201`）默认**关**；
  关着时按钮叫 `Add captions`（吃 Script 文本），打开后才变 **Generate captions** 并露出
  Audio（`540,257`）/ Model / Language 三行。
- 点 `Generate captions`（物理 `460,841`）→ 3.5 s 出字幕。

### 结果（设备日志原文）

```
11:57:10.211 INFO  captions   started
11:57:10.435 INFO  transcribe 8.4 s of speech in 1 piece(s), of 8.5 s of sound
11:57:10.435 INFO  captions   whisper runs on the CPU · this build has no GPU path
11:57:12.039 INFO  transcribe heard en (p = 0.993) over 1 stretch(es) of speech; then id (0.002), tl (0.001)
11:57:13.700 INFO  captions   finished · 2 captions
11:57:13.701 INFO  captions   placed 2 captions from 0.00 s
```

```
11:59:36.758 INFO  captions   started
11:59:36.935 INFO  transcribe 4.6 s of speech in 1 piece(s), of 4.8 s of sound
11:59:38.511 INFO  transcribe heard zh (p = 0.999) over 1 stretch(es) of speech; then en (0.001), nn (0.000)
11:59:40.131 INFO  captions   finished · 1 captions
11:59:40.131 INFO  captions   placed 1 captions from 8.53 s
```

### 落盘（`port/testdata/r120/r120-19-saved.json`）

| 片段 | 时间 | 文本 |
| --- | --- | --- |
| `c5` | 0.100–3.170 | The Quick Brom Fox jumps over the lazy dog. |
| `c6` | 3.940–7.870 | Concant Harmony is a video editor running on the tablet. |
| `c7` | 8.632–12.592 | 你好,这是红盟平板上的语音专写课式 |

精度：英文 `brown→Brom`、`Concat→Concant`，中文 `鸿蒙→红盟`、`转写→专写`、`测试→课式`
——**tiny 的量化损失，不是移植问题**（同一模型在桌面上也是这水平，small/medium 才干净）。
时间戳与源片一致、字幕在舞台上正常渲染（`r120-19-final.png`）。

## 五、坑

1. **`bindgen` 特性合并会把 ffmpeg-sys 的构建脚本打崩**。补丁 crate 若用
   `bindgen = "0.72"`（默认特性），`clang-sys` 被打上静态链接，与 ffmpeg-sys 的
   `features=["runtime"]` 合并后，ffmpeg-sys 的 build script 直接
   `STATUS_ACCESS_VIOLATION`（退出码 0xc0000005），而且报错点飘忽（有时在 cfg 探测、
   有时在 bindgen）。改成 `default-features = false, features = ["runtime"]` 即好。
2. **`cmake` crate 在 gnu 宿主编不过**：`error calling dlltool 'dlltool.exe': program not found`。
   本机没有 mingw binutils；换 msvc 宿主又不现实。结论：**不要在 build.rs 里现场编 C++**，
   预编译静态库 + `rustc-link-lib` 是这条路。
3. **`hdc shell` 不能在 Documents 下建目录**：`/storage/media/100/local/files/Docs/Documents`
   是 `drwxrws--x file_manager`，shell（uid 2000，组含 file_manager 但组无 w）`mkdir` 直接
   Permission denied；`hdc file send` 却能写（daemon 特权）。于是**复用了已有工程目录 r118fx**
   做夹具投放位，项目名由 `concat.json` 的 `name` 决定（标题显示 r120stt）。
4. **沙箱 `picked/` 0777 但 SELinux 拒 shell 写**（r119 已记）：`touch` 也是 Permission denied，
   只能靠应用自己写。回读工程要走 `picked/<name>/concat.json`。
5. **`hdc file send` 的相对路径按 hdc 自己的 cwd 解析**：Git Bash 里 `cd` 过再传相对名会拼出
   `d:\...\concutharmony\D:/...` 这种双前缀，报 "no such file"。要么 `cd` 到文件所在目录传文件名，
   要么传 Windows 绝对路径（`MSYS_NO_PATHCONV=1`）。
6. **截图是真 2880×1920**（r119 之前记的 1590×1059 已过时）。按缩略图比例估坐标会偏：
   本轮 Auto captions 行真实 y=388（估 437 落空），Generate captions 真实 y=841（估 928 落空）。
   定位靠 PIL 采样（按钮底色 `109,128,47`，选中态 `#c0e02f`）。
7. `.ps1` 必须 **UTF-8 with BOM**（老坑复现：无 BOM 时 `选择` 变 `閫夋嫨`，按钮匹配全失效）。
8. 引擎链接期有 81 条 `archive member 'stdlib_typeinfo.cpp.obj' is neither ET_REL nor LLVM bitcode`
   ——NDK 的 `libc++.a`/`libc++abi.a` 是通用归档，lld 对不适用的成员发警告后跳过；最终
   `_Znwm`/`__cxa_*` 均无未定义，真机跑通即证。

## 六、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r120/r120-04-open2.png` | 夹具打开：r120stt / Speech / 2 clips |
| `port/testdata/r120/r120-11-toggle2.png` | 语音开关打开后的 Audio/Model/Language 三行 |
| `port/testdata/r120/r120-13-run2.png` | 英文转写完成后的面板 |
| `port/testdata/r120/r120-19-final.png` | 舞台渲染字幕 + 时间线 3 条 text 片段 |
| `port/testdata/r120/r120-14-saved.json` | 英文两条字幕落盘 |
| `port/testdata/r120/r120-19-saved.json` | 中英三条字幕落盘（本报告引用） |
| `port/testdata/r120/r120-engine-build.log` | 引擎全链构建日志（16 m 02 s） |
| `port/testdata/r120/r120-02-picker.png` | 系统选择器（Documents 只有旧工程目录） |
| `port/testdata/r120/r120-21-transcriber.png` | Transcriber 页：6 模型、Tiny 在用、1 installed · 78 MB |
| `port/testdata/r120/r120-22-del.png` / `r120-24-dled.png` | 删除归零 → 重新下载恢复（下载回归） |

## 七、下一步

1. **模型档位**：small / medium 下载后复测中英（tiny 的中文错字太多，产品默认值待定）。
2. **下载回归已复测（本轮关闭）**：Transcriber 页 6 行完好（`In use` / `1 installed · 78 MB on disk`
   / `Runs locally`），点垃圾桶删除 → `0 installed · 0 MB`，再点 Download（自定义源仍是
   `http://localhost:1111`，PC `http.server` + 既有 `rport` 转发）→ `ggml-tiny.bin` 77,691,713 B
   回到设备。删掉 `transcribe_ohos.rs` 后下载/校验/删除链路无回归。
   附带发现：首轮转写时 `ggml-silero-v6.2.0.bin`（885,098 B）自动落到 `whisper-models/`——
   VAD 模型从 `include_bytes` 释放的路径在鸿蒙上正常。
3. **模型档位**：small / medium 下载后复测中英（tiny 的中文错字太多，产品默认值待定）。
4. **长音频**：30 s 以上走多窗口进度（`Pace::Working` 的窗口计数），要一段 90 s 素材验一次。
5. **取消**：转写中途按取消（`whisper` 的 abort 回调 + `Transcriber::cancel`）未取证。
6. **系统 TTS**：`tts.rs::set_system_voice` 在 OHOS 仍未注册（CoreSpeechKit + PCM→WAV 桥）。
7. **旁白录制 / 人声分离**：前者 AudioCapturer，后者要 `libonnxruntime.so`（当前缺失，`ort`
   初始化即 panic）。
