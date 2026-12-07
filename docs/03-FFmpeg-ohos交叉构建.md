# FFmpeg LGPL ohos 交叉构建（任务 03 留痕）

> **任务日期**：2026-11-22
> **目标**：为 aarch64-linux-ohos 构建静态 LGPL FFmpeg（上游 concat-media 的 FFMPEG_DIR 形态），专利规避策略落地
> **脚本**：`port/tools/ffmpeg-ohos.sh`（移植自上游 `src/scripts/ffmpeg-mobile.sh` 的 Android 分支）
> **状态**：构建中（本文档随构建完成更新）

---

## 一、构建策略（专利规避的具体落地）

上游 Android 构建的政策原文：**"a phone encodes with its silicon, and the GPL encoders the desktop bundles have no place there"**。鸿蒙版逐条对齐：

| 配置 | 值 | 理由 |
|---|---|---|
| FFmpeg 版本 | 8.1（FFMPEG_VERSION 可覆写） | 与上游 mobile 脚本一致 |
| 许可证 | LGPL（无 --enable-gpl/--enable-nonfree） | 无 GPL 依赖；H.264/HEVC 等专利编码器本来就不在 LGPL 集 |
| 编码器 | **全部禁用依赖平台**：编码走 OH_AVCodec（Phase 2 实现 `FrameSink`） | 专利暴露面归零，同上游 Android 政策 |
| 解码器 | 保留 LGPL 默认集（软解） | 与上游手机构建一致；冷门格式兜底，主力硬解走 OH_AVCodec |
| 保留组件 | avformat（容器）、avfilter（音频混音）、swscale、swresample | 均无编解码专利；Concat 引擎的直接依赖面 |
| 禁用组件 | avdevice、programs、doc、autodetect 外部库 | avdevice 是上游桌面款决策；autodetect 防止意外引入 zlib 之外的外部库 |
| 平台对齐 | `--target-os=linux`（musl）、`-D__MUSL__`、`-Wl,-z,max-page-size=16384` | ohos libc 是 musl；16KB 页对齐麒麟平台（上游 Android 同款） |
| 不带 | `--enable-jni/--enable-mediacodec`（Android 专属） | 鸿蒙的硬编解码对接在 Rust 层（OH_AVCodec），不经 FFmpeg |

## 二、本机构建环境修复史（Windows 特供坑）

1. **GNU make 缺失**：FFmpeg 用 autotools+make。NDK 只带 cmake/ninja 不带 make。
   解法：msys2 `make-4.4.1-3`（`tmp-tools/make-bin/{make.exe,msys-2.0.dll}`）。
   zst 解包用 Windows 自带 bsdtar 3.8.9（**内置 libzstd**），省去装 zstd 工具链。
2. **configure 首跑失败："Host compiler lacks C11 support"**：
   FFmpeg 8.1 强制要求本机 C11 编译器编宿主工具（`test_host_cc` 探针）。本机无 MSVC 无 gcc。
   目标编译器（NDK clang）探针其实全过了——只挂在 host cc。
   解法：[w64devkit](https://github.com/skeeto/w64devkit) v2.4.0（38MB 自解压，含 GCC 15.2.0 + binutils），
   传 `--host-cc=.../gcc.exe`，并把 w64devkit/bin **追加**到 PATH 末尾供 gcc 找 as.exe/ld.exe
   （追加而非前置——w64devkit 自带原生 make.exe 会盖过 msys2 make，破坏 FFmpeg 的 shell 依赖）。
3. **退出码被吞**：后台运行时 `bash script | tail` 的管道让失败也显示 exit 0。
   改为日志直接落盘 `> build.log 2>&1`，退出码真实可判。
4. **make -C 失败（双重 msys 命名空间）**：configure 全过（License: LGPL 输出正常），
   `make -C <posix-path>` 却报 "No such file or directory" 且目录显示被截断（'/tmp-tools'）。
   根因：msys2 的 make.exe 自带独立 msys-2.0.dll（独立挂载命名空间），与 Git Bash 的
   msys 运行时并存；外部传入的 POSIX 路径在它的命名空间里解析不了。
   解法：`cd "$build" && make -j install`——继承 cwd 绕开路径解析。
   续集：cd 进去后 make 又报 `ffmpeg-8.1/Makefile: No such file or directory`——
   **configure 生成的 Makefile/config.mak 内容里嵌着绝对路径**（`$source_path` 等），
   嵌的是什么风格取决于 configure 运行时的命名空间。参数修不了内容，
   根治：configure 必须在 Windows 风格路径下运行——`pwd -W` 让 workspace/build/prefix
   全部以 `D:/...` 形态写进 Makefile，msys2 make 与 Git Bash 两侧都能原生解析。
   （教训：**双重 msys 运行时共存时，所有跨 make 的持久化路径一律用 Windows 风格**。）
5. **PATH 里带 ".." 的段坑死原生 gcc**：hostcc 路径写成 `port/../tmp-tools/...` 后追加进
   PATH，原生 gcc.exe（CreateProcess 语义）搜 as.exe 不解析 ".." → `cannot execute 'as'`。
   解法：先把父目录 `cd + pwd -W` 归一化，再拼接完整路径，PATH 里永远不出现 ".."。
   （教训：**Windows 原生工具链的 PATH 条目必须全部归一化，MSYS 才会替非 MSYS 子进程兜底**。）
   实证补充（30 秒对照实验）：PATH 追加 `D:/...` 正斜杠条目 → gcc 仍报 cannot execute 'as'；
   追加 `cygpath -u` 转出的 POSIX 条目（MSYS 生成子进程时反转为归一化反斜杠）→ 通过。
   规则收敛为：**给原生 mingw 工具用的 PATH 项一律 POSIX 风格；给 Makefile 内嵌的路径一律
   Windows 风格（pwd -W）**——两种形态各管一边，不可混用。
6. **裸 msys2 make.exe 无 /bin/sh**：从 msys2 仓库只拷 make.exe+msys-2.0.dll 出来用，
   其独立命名空间没有挂载表——`/bin/sh`（make 硬编码默认 shell）、`/d/...` 路径全部
   解析失败。补丁摞补丁（sed 生成文件、PATH 换形态）都只是延缓暴露。
7. **最终正解：完整安装 msys2**（`msys2-x86_64-latest.exe install --root ... --confirm-command`
   + `pacman -S make`），构建全程在其 bash 单一命名空间里跑：bash/make/sh/coreutils
   同源，`/d/...`、`/bin/sh`、`/tmp` 全部自洽，原生 clang/gcc 由 MSYS2 运行时自动转换
   参数——Windows 上跑 autotools 交叉编译的标准姿势。
   **总教训：Git Bash / 便携 dll 拼凑只适合轻量探测；凡 autotools 构建，一律进完整 msys2。**

## 三、结果（✅ 全部通过）

- [x] configure 成功（msys2 命名空间，第 7 次构建）
- [x] make install 成功
- [x] 产物：`port/vendor/ffmpeg/aarch64-linux-ohos/{include,lib,pkgconfig}`，共 **32MB**
  - libavcodec.a 17MB / libavfilter.a 5.4MB / libavformat.a 4.9MB / libswscale.a 1.2MB
    / libavutil.a 988KB / libswresample.a 136KB
- [x] llvm-readelf 校验：全部成员 **ELF64 / AArch64**
- [x] 六库齐全（avcodec/avformat/avfilter/avutil/swscale/swresample），Concat 引擎所需组件完整
- [x] License: LGPL 2.1 or later；无 GPL 组件（configure 全程无 --enable-gpl）

**编码器姿态（专利红线备注）**：归档里含 FFmpeg 原生 LGPL 编码器集（aac/prores/png/mjpeg/pcm…，
与上游 Linux 桌面发行姿态一致）。鸿蒙上 concat 层的编码候选表（Phase 2）只接 **OH_AVCodec**，
不调用 FFmpeg 编码器；若要进一步收缩暴露面/体积，可加 `--disable-encoders` 按需重编
（预留选项，非必需）。H.264/HEVC/AV1 编解码全部走系统硬件，专利由设备侧覆盖。

## 四、复现命令

```bash
export PATH="/d/MyData/Mywork_Files/concutharmony/tmp-tools/make-bin:$PATH"
bash port/tools/ffmpeg-ohos.sh            # 输出到 port/vendor/ffmpeg/aarch64-linux-ohos
# 后续 cargo 构建：
export FFMPEG_DIR=/d/MyData/Mywork_Files/concutharmony/port/vendor/ffmpeg/aarch64-linux-ohos
```

## 五、真机情报（hdc，Phase 2 输入）

- 设备已连通：SN `45P0225805000443`，型号 **WEB-W00**（2025 款 MatePad Pro 13.2）
- 系统：**HarmonyOS 7.0.0.111**（SP12C00E111R6P4）
- hdc shell 为受限账号：`/vendor/lib64` 不可读 → Vulkan/GPU 驱动与 OH_AVCodec 能力枚举
  留到 Phase 2 在 App 进程内探测（`OH_AVCodec_GetCapability` 与 vulkan 驱动查询）

## 六、变更留痕

- 新增：`port/tools/ffmpeg-ohos.sh`
- 新增：`tmp-tools/make-bin/`（msys2 make 4.4.1）、`tmp-tools/w64devkit/`（host gcc 15.2.0，机器级依赖，重建见本文档第二节）
- 新增：`port/vendor/ffmpeg/`（源码 + 构建树 + 产物）
- 设备连接验证完成（hdc 3.2.0f）
