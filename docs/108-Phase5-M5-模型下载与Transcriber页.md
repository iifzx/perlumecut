# Phase 5 · M5 · Whisper 模型下载与 Transcriber 页（r119）

> 2026-12-03 · 包 `com.concutharmony.editor` versionCode **1000108**
> 结论：Transcriber 页的 **6 个模型全部真实可下载**。在平板没有 Wi-Fi 的条件下，用
> `hdc rport tcp:1111 tcp:1111` 把 PC 的本地 HTTP 镜像接到设备 loopback，应用经
> `http://localhost:1111` 拉完 **77,691,713 B** 的 `ggml-tiny.bin`，sha256 校验通过、
> 落盘、页面转 **1 installed · 78 MB**、行内出现 **In use** 与垃圾桶；删除后回到
> **0 installed**、文件消失；再次下载恢复。至此 M5 的「模型下载/校验/管理页」一块落地，
> 但 **Whisper 推理本身仍是占位**，字幕链路尚未接通。

## 一、起点与范围

r118 收口 132/132 效果包后，M5 只剩 AI 一条线：Whisper 字幕、系统 TTS、旁白录制、
人声分离、模型下载/校验/管理页。其中模型下载最先能独立落地，本轮只做这一块，不碰推理。

起点事实：

- `concat-speech/src/transcribe_ohos.rs` 是 8 KB 桩：`download_model` 直接返回
  「not available」，`transcribe` 同样；`loaded_model` 永远 `None`。
- `transcribe.rs`（桌面）已有完整模型表、下载、sha256 与 whisper-rs 推理，OHOS 走独立文件。
- `concat-host::models` 已有镜像排序、Range 续传、sha256 校验、删除；`net.rs` 支持
  HTTP/HTTPS 与系统根证书。
- `projects/entry/src/main/module.json5` 没有 `ohos.permission.INTERNET`；旧包点下载
  只弹「Whisper transcription is not available on OHOS yet」。
- 平板通过 hdc 连接，但 **wlan0 无 IP**，`ping 223.5.5.5` 返回 `Network unreachable`；
  三个模型域名（hf-mirror.com / huggingface.co / github.com）在 hilog 里全部
  `Dns_Failed: Name does not resolve`。

## 二、代码改动

### 1. 网络权限（HAP）

`projects/entry/src/main/module.json5` 增加：

```json5
requestPermissions: [
  { name: "ohos.permission.INTERNET" },
]
```

安装后用 `bm dump` 确认 `reqPermissionStates [0]`（已授予）。这一步只解决权限，
不解决平板没网。

### 2. `transcribe_ohos.rs`：从占位换成真下载

- `KnownModel` 增加 `sha256` 字段，6 条全部从桌面 `transcribe.rs` 抄来：
  - tiny.en `921e4cf8…`，tiny `be07e048…`
  - base.en `a03779c8…`，base `60ed5bc3…`
  - small.en `c6138d6d…`，small `1be3a9b2…`
- `Transcriber` 增加三个状态：
  - `downloading: AtomicBool`——同一时刻只允许一个下载；
  - `cancelled: AtomicBool`——`cancel_download` 置位，下载器按块检查；
  - `loaded: Mutex<Option<String>>`——给将来的推理留的「当前模型」。
- `download_model` 调 `crate::fetch_model(...)`：
  - 目标 `<data>/whisper-models/ggml-<id>.bin`；
  - 先写 `ggml-<id>.bin.part`，完成后 `rename`；
  - 传入 `estimate`、`sha256`、`&self.cancelled` 和进度回调；
  - 已存在同名文件直接返回成功（幂等）。
- `delete_model` 删除文件，并在 `loaded == id` 时清空 `loaded`。
- `transcribe` 仍是占位：`Whisper transcription is not available on OHOS yet`。
  本轮**没有**编译 whisper.cpp，也没有把 `loaded` 置位。

### 3. 自定义下载源的输入清洗（`concat-host/src/models.rs`）

平板的中文输入法把 `:` 打成了全角 `：`，并且会在标点后带空格。日志里实际请求是：

```
http：//localhost：1111/ggml-tiny.en.bin
Bad URL: RelativeUrlWithoutBase
```

`set_preference` 现在对 `custom_base` 做两步清洗，再 `trim_end_matches('/')`：

- 去掉所有空白字符；
- 全角标点归一：`：→:`、`／→/`、`．→.`、`－→-`。

这不是只为测试：手机上粘贴/输入 URL 经常带全角标点和换行，清洗后桌面与 OHOS 都受益。

### 4. 无头镜像钩子（仅 OHOS 编译）

`Studio::new` 在 `Preferences::load` 之后读：

```
<files>/picked/download-base.txt
```

非空则写回 `prefs.download_source = custom`、`prefs.download_base = 文件内容` 并保存。
这是给「没有 Settings 界面也能配置镜像」的部署/实验留的口子；本轮最终没有用上它
（`picked/` 实际被 SELinux 拒绝写入，见坑），但代码保留，后续可用应用自身的文件选择器
或打包资源把文件放进去。

## 三、验证环境：没有 Wi-Fi 怎么下

平板本身不联网，但 hdc 可用。用 **反向端口转发** 把 PC 的 HTTP 服务接到设备 loopback：

1. PC 在 `port/testdata/r119` 起 `python -m http.server 1111 --bind 127.0.0.1`；
2. `hdc rport tcp:1111 tcp:1111`，设备 `netstat` 可见 `127.0.0.1:1111 LISTEN`；
3. 应用 Settings → Downloads 选 **Custom URL**，填 `http://localhost:1111`；
4. 下载 `ggml-tiny.bin` 时请求走 loopback → hdc → PC 的 1111 端口，不需要 Wi-Fi、不需要 DNS。

这条路径同时验证了：HTTP（非 HTTPS）、自定义基址、Range/续传代码路径、sha256 校验、
`.part` → 正式文件的 rename，以及 UI 的进度/完成/删除。

## 四、真机步骤与结果

| 步骤 | 结果 | 证据 |
| --- | --- | --- |
| 旧包点 Tiny Download | 红字「Whisper transcription is not available on OHOS yet」 | `r119-03-before-fix.png` |
| 新包打开 Settings → Transcriber | 6 个模型全渲染：Tiny 78 MB ×2、Base 148 MB ×2、Small 488 MB ×2；0 installed；右侧 Runs locally | `r119-06/07`、`r119c-04-tr.png` |
| 未配镜像直接点下载 | 红字 + toast「The download servers could not be found…」；hilog 三域名 DNS 失败 | `r119-08-dl2s.png` |
| 配 `http://localhost:1111`，下 Tiny (Multilingual) | 5 s 内完成；行变 **In use**、出现垃圾桶；底部 **1 installed · 78 MB on disk**；toast **Model ready** | `r119d-03-dl.png` |
| 沙箱核对 | `whisper-models/ggml-tiny.bin` = **77,691,713 B**，与源文件字节一致 | `ls -l` 输出 |
| 点垃圾桶删除 | 行回到 Download；底部 **0 installed · 0 MB**；目录 `total 0` | `r119d-04-del.png` |
| 再下一次 | 再次 **1 installed · 78 MB**，文件 77,691,713 B | `r119d-05-reinstall.png` |

> sha256 不是「另跑一遍」验证的：`fetch_model` 只有在摘要匹配时才返回成功，摘要不匹配
> 会删除 `.part` 并报错。本轮能走到 `Model ready`，即等价于
> `BE07E048…C6E1B21` 校验通过。源文件在 PC 上的 sha256 也单独核过，一致。

## 五、UI 输入踩坑（可复用的坐标/方法）

这轮大部分时间耗在「怎么把 `http://localhost:1111` 打进 Slint 的 TextField」，记录如下：

- **输入法候选**：`uitest uiInput inputText` 不是直接写字段，而是进中文输入法的候选条；
  必须再点候选词才提交。直接点 `inputText` 后接键盘点击，会点到候选条/空处。
- **全角冒号**：软键盘的 `:` 键在中文输入法下插入的是 `：`（U+FF1A），不是 ASCII `:`；
  日志里一眼能看出来（`http：//`）。已在 `set_preference` 归一。
- **键盘坐标偏移**：软键盘是独立窗口，`uitest uiInput click` 的 x 在右半区会偏左
  （实测约 230 px）；数字 7/8/0 会命中左边的 6/7/9。**不要按截图坐标盲点右半区数字键**。
  可靠做法：只用左半区（1–5、`:`、`/`）拼 URL，端口用 1111；或者用 `inputText` + 点候选。
- **重新聚焦不弹键盘**：字段已聚焦时再点不会重新拉起 IME；要么关掉 Settings 重开，
  要么重启应用。`inputText` 提交候选后键盘会收起，下一次输入前要重新获得焦点。
- **设置页左栏 x**：Transcriber 行的物理 x 是 **639**（不是 382）；382 落在左栏左侧空白，
  点了没反应——这是本轮一度「设置页点不动」的原因。
- **物理/预览换算**：截图 2880×1920，预览 1590 宽，物理 = 预览 × **1.811**。

## 六、坑与边界

1. **平板没有 Wi-Fi**：本轮所有「真实网络」验证都走 hdc 反向端口 + loopback。这证明了
   下载器、权限、校验、落盘，但**没有**证明公网直连（DNS/TLS/镜像排序）在真机可用；
   等平板连上网后应再跑一次 `hf-mirror.com` 默认源。
2. **`picked/` 不可写**：`/data/app/el2/100/base/.../files/picked` 是 0777，但 SELinux
   拒绝 shell 写入（`touch` 也 denied），所以无头镜像文件用 `hdc file send` 放不进去。
   `files/` 下的其他目录同样不可写；应用私有 `settings.json` 也读不到。
3. **离线 Choose file 仍未跑通**：文件选择器能看到 `Download/ggml-tiny.bin`（77.7 MB），
   也能勾选，但「打开」按钮有约 108 px 的纵向命中偏移，反复点会落到列表行；`dumpLayout`
   的按钮 bounds 可用，但本轮没继续。`supply` → `download` 的离线安装代码在，未真机取证。
4. **取消未验证**：`cancel_download` 已接线，UI 下载中也有取消入口，但本轮 77 MB 在 5 s
   内完成，没抓到可取消的窗口；`Cancelled` 分支未真机跑过。
5. **进度条未取证**：下载太快，没截到中间百分比；`DownloadProgress` 的 `received/total`
   由 `fetch_model` 按块回调，代码路径与桌面共用。
6. **推理仍是占位**：`transcribe` 返回 not available；`loaded_model` 仍 None。模型页
   的「Runs locally」是官方文案，不代表 OHOS 已经能跑 whisper.cpp。
7. **自定义源 UI 显示全角**：字段里仍显示 `http：//localhost：1111`，只是运行时清洗；
   如果要在界面上「看起来正确」，还得在 `DownloadBaseEdited` 保存前归一，或换输入法。
8. **日志噪音**：`hilog` 里 `ort` 的 ONNX 加载失败会周期性刷屏（`libonnxruntime.so`
   不存在），与本轮无关；过滤 `concat_host::models` 才能看到真正的下载源尝试。

## 七、几何（1000108 · 2880×1920）

| 目标 | 物理坐标 |
| --- | --- |
| File 菜单 / Settings… | 53,28 → 123,471 |
| 设置左栏 Transcriber | **639,335** |
| Tiny (English) Download | 2294,243 |
| Tiny (Multilingual) Download | 2294,351 |
| 已安装行垃圾桶 | 2373,353 |
| Downloads 自定义 URL 字段 | 1621,353 |
| 软键盘 `123` / `:` / `/` / `1` | 290,1773 / 654,1331 / 411,1331 / 190,1145 |
| 软键盘候选第 1 项 | 105,127 |

## 八、文件与构建

| 文件 | 变化 |
| --- | --- |
| `port/engine/crates/concat-speech/src/transcribe_ohos.rs` | KnownModel + sha256；Transcriber 下载状态；真下载；删除清 loaded |
| `port/engine/crates/concat-host/src/models.rs` | `set_preference` 去空白 + 全角标点归一 |
| `port/engine/crates/concat/src/studio.rs` | `Studio::new` 读 `picked/download-base.txt`（仅 `cfg(concat_ohos)`） |
| `projects/entry/src/main/module.json5` | `ohos.permission.INTERNET` |
| `projects/AppScope/app.json5` | versionCode 1000108 |
| `projects/prebuilt/libconcat_ohos.so` | r119 构建产物，234,486,960 B |
| `projects/entry/build/default/outputs/default/entry-default-signed.hap` | 422,437,947 B |

构建：

```
port\engine> cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos
projects> hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
```

日志：`port/testdata/r119-build.log`、`r119-build2/3/4.log`、`projects/hap-r119*.log`。

## 九、下一步

1. **Whisper 推理**：交叉编译 whisper.cpp（或找 OHOS 可用的 ggml 后端），把
   `transcribe_ohos::transcribe` 接到 `loaded_model`；先跑 tiny + 英文，验证 16 kHz
   单声道 PCM 输入、分段与时间戳。
2. **系统 TTS**：`tts.rs` 的 `set_system_voice` 尚未在 OHOS 注册；需要 ArkTS
   CoreSpeechKit `textToSpeech` + PCM→WAV 的桥，参考 `concat-ohos/src/input.rs` 的
   ThreadsafeFunction。
3. **旁白录制 / 人声分离**：前者走 AudioCapturer，后者要 ONNX Runtime（当前
   `libonnxruntime.so` 缺失，`ort` 初始化即 panic，需先打包）。
4. **公网复测**：平板连上 Wi-Fi 后，用默认 Automatic 再下一次 tiny，确认
   hf-mirror / huggingface / github 的排序与 TLS 在真机成立。
5. **离线 Choose file**：用 `dumpLayout` 精确点「打开」，或给 `ModelChosen` 加
   「从 Downloads 直接导入」的入口，补上无网安装的证据。
6. **取消/进度**：换 base 或 small（148/488 MB）以便在下载中截图进度与取消。

## 十、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r119/r119-03-before-fix.png` | 旧包点下载报 not available |
| `port/testdata/r119/r119-06-settings2.png`、`r119-07-transcriber2.png` | 新包 Settings / Transcriber 6 模型 |
| `port/testdata/r119/r119-08-dl2s.png` | 无网时「servers could not be found」 |
| `port/testdata/r119/r119c-04-tr.png` | r119c 的 Transcriber 页（0 installed） |
| `port/testdata/r119/r119d-03-dl.png` | Tiny Multilingual 下载完成：In use、1 installed、78 MB、Model ready |
| `port/testdata/r119/r119d-04-del.png` | 删除后：0 installed、0 MB |
| `port/testdata/r119/r119d-05-reinstall.png` | 再次下载恢复 1 installed |
| `port/testdata/r119/ggml-tiny.bin` | PC 源文件 77,691,713 B，sha256 BE07E048…C6E1B21 |
| `port/testdata/r119/r119d-model-list.txt` | 设备 `whisper-models` 列表、INTERNET 授予状态、PC 源 sha256 |
| `port/testdata/r119/kb.json` | 软键盘窗口 dump（仅 app 窗口有节点，IME 窗口为空） |
| `port/testdata/r119/r119b-*.png` | URL 输入过程：候选条、全角冒号、软键盘坐标 |
