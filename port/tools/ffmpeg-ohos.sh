#!/usr/bin/env bash
# OHOS (HarmonyOS NEXT) FFmpeg 交叉构建 —— 移植自上游 Concat 的 scripts/ffmpeg-mobile.sh（Android 分支）。
#
#   tools/ffmpeg-ohos.sh [out-dir]
#
# 产出是一个 prefix（include/ + lib/），后续 concat-media 通过 FFMPEG_DIR 使用，
# 与上游在桌面/手机上的用法完全一致。默认输出到 port/vendor/ffmpeg/aarch64-linux-ohos。
#
# 与上游 Android 构建的差异（全部为专利规避与平台适配的刻意决策）：
#   * 仍是 LGPL FFmpeg（无 --enable-gpl/--enable-nonfree），默认解码器集保留，
#     与上游手机策略相同："编码用设备硅片" —— 鸿蒙上编码/硬解码走 OH_AVCodec，
#     FFmpeg 只承担容器(avformat)、音频混音(avfilter)、像素/重采样(swscale/swresample)
#     与系统编解码器覆盖不到的冷门格式软解码。
#   * 不带 --enable-jni/--enable-mediacodec（Android 专属），鸿蒙对接在 Rust 层完成。
#   * --disable-avdevice：桌面因 macOS dyld 崩溃禁用（上游 concat-media 同款决策），
#     移动端无设备枚举需求。
#   * -Wl,-z,max-page-size=16384：麒麟平台 16KB 页对齐（上游 Android 同款）。
#
# 依赖：Git Bash、D:/ohos-ndk junction（见 docs/02）、GNU make（tmp-tools/make-bin，
# 启动时把 make-bin 加进 PATH）。

set -euo pipefail

version=${FFMPEG_VERSION:-8.1}
target=aarch64-linux-ohos
ndk=${OHOS_NDK:-D:/ohos-ndk}
# 关键：workspace 必须是 Windows 风格路径（pwd -W，D:/...）。
# configure 会把源码目录/构建目录的绝对路径写进生成的 Makefile/config.mak；
# msys2 make.exe（自带独立 msys 命名空间）解析不了 Git Bash 的 /d/... 风格，
# 但能原生解析 D:/... 风格——双重命名空间下唯一两头通吃的写法。
workspace=$(cd "$(dirname "$0")/.." && pwd -W 2>/dev/null || pwd)
out=${1:-$workspace/vendor/ffmpeg/$target}
jobs=$(nproc 2>/dev/null || echo 8)

# 宿主编译器：FFmpeg 8.1 的 configure 强制要求一个能编 C11 的本机编译器（编宿主工具）。
# 本机无 MSVC，用 w64devkit 的 mingw gcc（见 docs/03）。gcc 需要在 PATH 里找到
# 自带的 as.exe/ld.exe —— 追加到 PATH 末尾，避免它的原生 make.exe 盖过 msys2 的 make。
# 注意路径里绝不能出现 ".." 段：原生 gcc 搜 PATH 时的 CreateProcess 不解析 ".."，
# 会报 cannot execute 'as'（先归一化 workspace 的父目录再拼）。
# PATH 追加项必须用 POSIX 风格（cygpath -u）：原生 mingw gcc 对正斜杠 "D:/..." 条目
# 的 CreateProcess 搜索同样失败，只有经 MSYS 反转的归一化反斜杠形式才能找到 as.exe。
# workspace 已是 D:/... 风格且无 ".."，直接剥掉最后一段得到项目根，避免任何路径歧义
wkroot=${workspace%/*}
hostcc=${FFMPEG_HOST_CC:-$wkroot/tmp-tools/w64devkit/bin/gcc.exe}
if [ -f "$hostcc" ]; then
  export PATH="$PATH:$(cygpath -u "$(dirname "$hostcc")")"
  hostcc_args=(--host-cc="$hostcc")
else
  echo "警告: 未找到宿主编译器 $hostcc (FFmpeg 8.1 需要), 可用 FFMPEG_HOST_CC 指定" >&2
  hostcc_args=()
fi

[ -d "$ndk/sysroot" ] || { echo "OHOS NDK sysroot 不存在: $ndk (见 docs/02 建 junction)" >&2; exit 1; }

work=$workspace/vendor/ffmpeg/src
src=$work/ffmpeg-$version
mkdir -p "$work"
if [ ! -f "$src/configure" ]; then
  echo "Fetching FFmpeg $version"
  curl -fsSL --retry 5 --retry-all-errors -o "$work/ffmpeg-$version.tar.xz" \
    "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz"
  if command -v xz >/dev/null 2>&1; then
    tar -xJf "$work/ffmpeg-$version.tar.xz" -C "$work"
  else
    /c/Windows/System32/tar.exe -xf "$work/ffmpeg-$version.tar.xz" -C "$(cygpath -w "$work")"
  fi
fi

build=$work/build-$target
rm -rf "$build"
mkdir -p "$build"

cc="$ndk/llvm/bin/clang.exe"
cxx="$ndk/llvm/bin/clang++.exe"
target_flags="--target=$target --sysroot=$ndk/sysroot -D__MUSL__"

echo "Building FFmpeg $version for $target with OHOS NDK at $ndk (jobs=$jobs)"
(cd "$build" && "$src/configure" \
  --prefix="$out" \
  --enable-cross-compile \
  --target-os=linux --arch=aarch64 --cpu=armv8-a \
  --enable-static --disable-shared --enable-pic \
  --disable-programs --disable-doc --disable-debug \
  --disable-avdevice \
  --disable-autodetect \
  --enable-zlib --disable-bzlib --disable-lzma \
  --disable-iconv --disable-sdl2 --disable-xlib --disable-libxcb \
  --disable-vulkan --disable-opencl --disable-vaapi --disable-vdpau \
  --cc="$cc $target_flags" \
  --cxx="$cxx $target_flags" \
  --ld="$cc $target_flags" \
  "${hostcc_args[@]}" \
  --ar="$ndk/llvm/bin/llvm-ar.exe" \
  --nm="$ndk/llvm/bin/llvm-nm.exe" \
  --ranlib="$ndk/llvm/bin/llvm-ranlib.exe" \
  --strip="$ndk/llvm/bin/llvm-strip.exe" \
  --extra-cflags="-fno-omit-frame-pointer" \
  --extra-ldflags="--target=$target --sysroot=$ndk/sysroot -Wl,-z,max-page-size=16384")

# configure 内部用普通 `pwd`（configure:4483）计算 source_path，会把 Makefile/config.mak
# 里的路径写回 /d/... POSIX 风格；msys2 make.exe（裸 dll，无挂载表）解析不了。
# configure 之后统一把生成文件里的项目路径归一化为 D:/ 风格——msys2 make 与 Git Bash
# 两边都原生可解析，无需挂载表。只处理本工作区前缀，避免误伤其他路径。
sed -i "s|/d/MyData/|D:/MyData/|g" "$build/Makefile" "$build/ffbuild/config.mak"

# 注意：不用 `make -C "$build"`。mksys2 make.exe 自带独立 msys 运行时（与 Git Bash
# 的 msys 运行时是两个挂载命名空间），从外部传入的 POSIX 路径 -C 会在其命名空间里
# 解析失败（曾报 "No such file or directory"，且目录显示被错误截断）。cd 进去继承
# cwd 则完全绕开该问题——configure 同理。
(cd "$build" && make -j"$jobs" install)
echo ""
echo "FFmpeg $version for $target is in $out"
echo "  后续 cargo 构建: export FFMPEG_DIR=$out"
