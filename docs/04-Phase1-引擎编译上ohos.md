# Phase 1 留痕：Concat 引擎编译到 aarch64-linux-ohos（任务 04）

> **任务日期**：2026-11-22
> **目标**：concat 引擎闭包（concat-cli 的 15 crate 依赖图）交叉编译到鸿蒙 target，无 UI 引擎点亮的第一步
> **状态**：进行中（本文档随编译迭代更新）

---

## 一、fork 策略（上游只读，移植工作在 port/engine）

- **复制 15 个引擎 crate** 到 `port/engine/crates/`（跳过 UI 三件套 concat/concat-android/concat-mobile
  与 Phase 1 不需要的 speech/doc/corpus/mcp）
- 工作区根 `port/engine/Cargo.toml`：`[workspace.package]`/`[workspace.dependencies]`/`[workspace.lints]`
  /profiles 与上游对齐；concat-\* 条目指向本地副本；唯一内联 path 依赖
  （concat-export→concat-project）复制后相对路径天然成立
- 上游保持只读基线（AGPL 义务的源码干净性）

## 二、ohos 移植决策（本工作区与上游的差异，均有注释）

| 项 | 上游 | 本工作区 | 原因 |
|---|---|---|---|
| ort 特性 | download-binaries + 平台加速器（NNAPI/CoreML/DirectML） | **load-dynamic** + api-27 | pyke 不发布 ohos 预编译 ONNX Runtime，编译期即失败；load-dynamic 编译期不链接，Phase 5 再交叉编译 libonnxruntime.so 并接鸿蒙沙箱路径 |
| wgpu-hal | patch 30.0.1（Vulkan 内存门 #746） | 同款补丁，指向只读上游树 | ohos Vulkan 路径同样受益 |
| slint 系 patch | i-slint-renderer-skia 等 3 项 | 不带 | 本工作区无 Slint（UI 层走 ArkUI） |
| whisper-rs-sys patch | GGML 动态后端 | 不带 | speech crate 未进 Phase 1 闭包（host 不依赖它；转写属 Phase 5） |

## 三、编译迭代记录

1. **libloading 宿主侧 build script 失败**（`dlltool.exe: program not found`）：
   宿主是 windows-gnu（docs/02 决策），libloading（ffmpeg-sys 的 build 依赖）要 dlltool。
   解法：cargo 运行时把 `tmp-tools/w64devkit/bin` 挂进 PATH。
2. **w64devkit 污染宿主链接**（`cannot find -lgcc_eh`）：w64devkit/bin 无论前置还是
   **追加到尾部**都不行——它里面的 `x86_64-w64-mingw32-gcc.exe` 会被 rustc 的宿主链接器
   发现链捞到，整条链接走进外来 binutils，而 rust-mingw 自带库集合不同。
   解法：**单独拷一份只含 dlltool.exe 的目录**（`tmp-tools/dlltool-bin/`）进 PATH——
   libloading 拿到 dlltool，rustc 看不到外部 gcc，继续走 self-contained 自洽链接。
   规则：**宿主 rust-mingw 自洽时，外来 mingw 的任何可执行都不能出现在 PATH**
   （包括尾部），需要哪个就单拆哪个。
3. **alsa-sys 进了 ohos 构建**（cpal 0.16）：**ohos 的 rustc cfg 是
   `target_os="linux" + target_env="ohos"`**——所有 `cfg(target_os="linux")` 的依赖
   （alsa/wayland/jack…）都会误入鸿蒙构建。这是移植的结构性分水岭。
   解法：fork cpal（`patches/cpal`）：Cargo.toml 与 host/platform 的 linux cfg 全部加
   `not(target_env = "ohos")`，ohos 分支映射到 cpal 自带 **null host**
   （Phase 1 纯离线导出无需音频设备；**Phase 3 的 OH_Audio 后端就写在这个 fork 里**，
   对照上游 Android 的 aaudio host 模式）。
4. **ffmpeg-sys 需要 libclang**（feature 探测解析 FFmpeg 头文件）：
   `LIBCLANG_PATH=D:/ohos-ndk/llvm/bin`（NDK 自带 libclang.dll，clang 15 在 clang-sys
   支持范围内）。
5. **ffmpeg-sys 默认发 dylib= 链接指令**：我们的 FFmpeg 是静态 .a。
   解法：fork 的 concat-media manifest 给 ffmpeg-the-third 加 **`static` feature**
   （build.rs:698 `cargo_feature_enabled("static")`）。
6. **静态 FFmpeg 的 zlib 符号**：`build_zlib` 未在 ffmpeg-sys manifest 声明（永远 false，
   不发 `-lz`）。解法：fork 的 concat-media build.rs 增加 **"ohos" 分支**，链接 `z`/`m`
   （sysroot 提供 libz.so/libm.a；musl 已并入 libpthread；原子走 clang_rt.builtins.a
   自动链接，与 Android 的显式 libatomic 不同）。
7. **NDK libclang 找不到 stddef.h**（`Unable to generate bindings: ClangDiagnostic(...stddef.h...)`）：
   分发的 libclang.dll 不自动定位 resource dir（内建头在 llvm/lib/clang/15.0.4/include），
   而 ffmpeg-sys 的 parser 只透传 `-I` 参数，没有注入口。
   解法：**fork ffmpeg-sys-the-third**（`patches/ffmpeg-sys-the-third`）：build.rs 的
   include_args 追加 `FFMPEG_SYS_EXTRA_CLANG_ARGS` 环境变量注入；
   `[env]` 设 `-resource-dir D:/ohos-ndk/llvm/lib/clang/15.0.4`。
8. **bindgen 缺 libc 头**（stdlib.h → sysroot 的 musl stddef.h → bits/alltypes.h）：
   OHOS sysroot 是 Android NDK 式布局，arch 专属头在
   `usr/include/aarch64-linux-ohos/`，普通 `-isystem usr/include` 不够。
   解法：追加 `-isystem .../aarch64-linux-ohos`。
9. **⚠️ 最险的一坑（静默 ABI 错位）**：ffmpeg-sys 的 bindgen builder 不设 target——
   绑定会按**宿主**（x86_64 Windows）布局生成，设备上 aarch64 的结构体大小/对齐
   全错，编译照样通过，运行时才炸。解法：fork 的 builder 也消费
   `FFMPEG_SYS_EXTRA_CLANG_ARGS`，注入 `--target=aarch64-linux-ohos`。
   **规则：所有 bindgen 交叉生成必须显式传 --target，并抽查生成绑定的
   `size_of::<AVFrame>()` 类断言**（Phase 1 真机验证时核对）。
10. **build.rs 的 ohos 分支没触发**（链接期一堆 undefined inflate/deflate）：
    `CARGO_CFG_TARGET_OS` 对 ohos 的值是 **"linux"** 不是 "ohos"（同坑 3 的 cfg 语义），
    match "ohos" 永远不命中。解法：按
    `CARGO_CFG_TARGET_OS=linux && CARGO_CFG_TARGET_ENV=ohos` 双条件判别。
    **规则：所有平台分支代码，ohos 必须以 TARGET_ENV 判别，不能用 TARGET_OS。**

## 三、✅ 编译成功（2026-11-22 第 9 轮）

- `cargo build -p concat-cli --target aarch64-unknown-linux-ohos` **EXIT=0**
- 15 个引擎 crate + 静态 FFmpeg + wgpu 栈全部点亮 ohos target
- 产物：`port/engine/target/aarch64-unknown-linux-ohos/debug/concat-cli`
  - ELF64 / AArch64，debug 420MB（含调试信息；release 预计几十 MB）
  - NEEDED 仅 3 个设备自带系统库：`libz.so`、`libc++_shared.so`、`libc.so`
- ABI 校验：bindgen 已带 `--target=aarch64-linux-ohos`（坑 9 修复），
  结构体尺寸断言在真机渲染任务（docs/05）中实测核对

## 四、迭代轮次总览

| 轮 | 失败点 | 修复 |
|---|---|---|
| 1 | dlltool 缺失 | w64devkit 兜底 |
| 2 | -lgcc_eh（w64devkit 前置） | w64devkit 追加尾部 |
| 3 | -lgcc_eh（尾部也劫持） | dlltool 单拆目录 |
| 4 | alsa-sys（linux 家族误入） | fork cpal → null host |
| 5 | libclang 缺失 | LIBCLANG_PATH=NDK |
| 6 | stddef.h（resource dir） | fork ffmpeg-sys + EXTRA args |
| 7 | stdlib.h（libc 头） | -isystem sysroot/usr/include |
| 8 | bits/alltypes.h（arch 头） | -isystem .../aarch64-linux-ohos + **--target 注入 bindgen** |
| 9 | undefined zlib 符号 | build.rs 按 TARGET_ENV 判别 ohos → -lz -lm ✅ |
| 10（release） | dlltool 孤立后调不了 as | dlltool-bin 补 as.exe/ld.exe（dlltool 需 binutils 家族同伴） |

## 四、复现命令

```bash
export PATH="/c/Users/iifzx/.cargo/bin:/d/MyData/Mywork_Files/concutharmony/tmp-tools/w64devkit/bin:$PATH"
cd port/engine
cargo build -p concat-cli --target aarch64-unknown-linux-ohos
```
