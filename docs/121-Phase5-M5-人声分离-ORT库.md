# Phase 5 · M5 · 人声分离（一）：ORT 能装进进程，Session 建不起来

> 2026-12-04 19:20–19:46 · 包 `com.concutharmony.editor`
> 结论：把 ohpm `@ohos/onnxruntime` 里的 `liblibrary.so` 改名 `libonnxruntime.so` 打进 HAP 后，
> 真机能 `dlopen`、能解析 `OrtGetApiBase`，**版本 1.23.2、API 17/20/21/22/23 全部可用（24 为 null）**，
> 与 `ort` crate 的 `api-23` feature 完全对得上——**版本不匹配这条已排除**；但一旦走
> `ort::init_from` + Session 路径，进程 `SIGABRT`。自检开关暂关，App 保持可启动。

## 一、为什么是这条路

人声分离（Spleeter 2stems）与后续抠像、增强都卡在同一个前提：进程里得有一个能跑 ONNX 的
推理运行时。OHOS 侧的现实是：

- 官方 ORT 没有 OHOS 预编译包，GitHub 全链路（网页/API/raw/codeload/git）在本机均 404，
  常见代理同样不可用；
- `csukuangfj/onnxruntime-libs` 只有 `onnxruntime-ohos-arm64-v8a-1.16.3.zip`，API 16，
  低于 `ort` crate 的最低要求 `api-17`，不可用；
- ohpm 上 `@ohos/onnxruntime` 包存在，但**不提供独立的 `libonnxruntime.so`**。

因此改用「napi 模块当动态库」：`onnxruntime-1.0.0.har`（实为 gzip，需 `tar -xzf`）里只有
`libs/arm64-v8a/liblibrary.so`（32 MB，静态链入 ORT 1.23.2）与 `libc++_shared.so`。
`llvm-readelf --dyn-syms` 确认它**导出了 `OrtGetApiBase`**，NEEDED 含
`libace_napi.z.so`、`libaki_jsbind.so`、`libhilog_ndk.z.so`、`libuv.so`、`libc++_shared.so`。
补上 `@ohos/aki` 里的 `libaki_jsbind.so`（224 KB）后，依赖闭环。

三个文件落到 `projects/prebuilt/ort/`，`CMakeLists.txt` 用 `add_custom_target` 拷进
`libs/arm64/`，`prepare_onnx()` 把 `ORT_DYLIB_PATH` 指向
`/data/storage/el1/bundle/libs/arm64/libonnxruntime.so` 再 `ort::init_from`。

## 二、真机探针：库与 API 表都对

增强版 `ui_ort_probe()` 在 App 启动时跑（19:45:44）：

```
ort probe: loaded version=1.23.2 apis[17:ok 20:ok 21:ok 22:ok 23:ok 24:null ] env=-
```

读法：

- `loaded` + `version=1.23.2`：`dlopen` 成功，`OrtGetApiBase` 解析成功，版本与预期一致；
- `apis[...]`：`GetApi(17..23)` 全部返回非空表，24 为 null——说明这个库**最高支持 API 23**，
  正是 `port/engine/Cargo.toml` 里把 `ort` 从 `api-27` 降到 `api-23` 的依据；
- `env=-`：`prepare_onnx()` 尚未在这一刻跑过（探针在 ArkTS 启动早期调用，引擎线程还没有起）。

**这条结果的价值**：把「API 表对不上」和「库装不进进程」两个假设同时否掉了。继续降 feature
不会解决问题。

## 三、崩溃现象与已排除项

同一份包，把 `stageVoiceSelftest()` 里的 `uiVoiceSelftest()` 调用打开，应用启动后
`ps` 里进程消失，hilog 只剩探针那一行，随后 `SIGABRT`（`SI_TKILL`）。逐版对照：

| 版本 | prepare_onnx | 自检 | 结果 |
| --- | --- | --- | --- |
| 1 | 自动加载 | 开 | SIGABRT，栈顶在 `stageVoiceSelftest` |
| 2 | 关 | 只 probe | 探针打印成功，1 秒后 SIGABRT |
| 3 | 硬编码路径 | 关 | 存活，`env=-`（当时的 `is_file()` 判断提前 return） |
| 4 | 硬编码路径 | 开 | SIGABRT 复现 |
| 5 | 硬编码路径 | 关 + 增强探针 | 存活，`version=1.23.2 apis[...]` |

已排除：库缺失、依赖缺失（`libaki_jsbind` / `libc++_shared` 都在包内）、API 版本不匹配、
`ORT_DYLIB_PATH` 未设置（第 5 版已改成不检查直接设）。

剩余嫌疑集中在 ORT 运行时初始化本身：`CreateEnv` 的线程池/日志器在 OHOS 上初始化，
或 `liblibrary.so` 作为 napi 模块的静态构造在非 ArkTS 上下文里被触发。

## 四、为自检铺好的链路（都已就位）

- 模型：`spleeter-vocals.onnx`（19,681,017 B）与 `spleeter-accompaniment.onnx`（19,681,024 B）
  放进 `rawfile/selftest/`，sha256 与 `concat-vision/src/models.rs` 的 spec 逐字节一致；
- 素材：`speech-rare.wav`（4.82 s）同目录；
- ArkTS：`stageVoiceSelftest()` 用 `resourceManager.getRawFileContent` 读 rawfile，写到
  `files/selftest/`（沙箱 shell 不可读、rawfile 不落盘，这是唯一可行通道）；
- Rust：`voice_selftest()` 构造 `vocals::Networks` 与 `isolate::Stems { voice, rest }`，
  调 `concat_speech::vocals::separate(..., 2, &cancel, ...)`，成功写 `files/voice-selftest.done`，
  状态写 `LAST_ERROR`；NAPI 出口 `ui_voice_selftest()` 已在 `Index.d.ts` 声明。

也就是说，**只差 ORT 能把 Session 建起来**这一步。

## 五、下一步（按代价从低到高）

1. **手写 FFI 分步定位**：绕过 `ort` crate，直接拿 API 表逐调用
   `CreateEnv` → `CreateSessionOptions` → `CreateSession`，每步前打日志，看具体死在哪一个。
   这是最快的判定，约半小时。
2. **自编 ORT 1.23.2 shared lib**：gitcode 的 `CPF-ApplicationTPC/tpc_c_cplusplus`
   （sparse checkout `thirdparty/onnxruntime`）带 OHOS 适配（`HPKBUILD` +
   `onnxruntime-oh-pkg.patch`，支持 `--ohos --build_shared_lib`），产出的
   `libonnxruntime.so` 是干净的 C++ 库，不带 napi 静态构造。代价是依赖清单里的
   GitHub 地址要逐个替换成 gitcode/hf 镜像。
3. **换推理后端**：现有 OHOS 预编译只有 ORT 1.16.3（API 16），暂不可用；除非能找到更高版本。

## 六、遗留

- 时间线片段点击选不中（`selection_count` 恒为 0，r130 起）：`uitest uiInput click` 的
  `input_received/dispatched` 都递增，但 Slint 侧不切 clip inspector；同一套坐标点媒体面板
  分组头能生效，说明触摸链路通，问题在片段命中或 `lanes.slint` 的 `finger`/`pressed` 分支。
  这也挡住了产品路径（UI 里 Voice → Song）触发人声分离，目前只能走自检。
- M5 其余项：公网模型源复测、离线 Choose file、粤语、系统 TTS 原生英文音色/试听。
