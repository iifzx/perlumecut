#!/usr/bin/env bash
# 交叉编译 whisper.cpp（ggml CPU 后端）为 OHOS arm64 静态库，产物进 port/vendor/whisper/lib/ohos-arm64/。
# 依赖：cmake + ninja（可用 `python -m pip install cmake ninja`），NDK junction D:/ohos-ndk。
# Rust 构建不再跑 cmake：patches/whisper-rs-sys 直接链这里的 .a（宿主 GNU 工具链缺 dlltool，
# cmake crate 作为 build-dep 编不过，见 docs/109）。
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"          # port/
src="$root/vendor/whisper/whisper.cpp"
build="$root/vendor/whisper/build"
out="$root/vendor/whisper/lib/ohos-arm64"
export PATH="$(python -c 'import sysconfig,os;print(os.path.dirname(sysconfig.get_path("scripts")))'):$PATH"

cmake -S "$src" -B "$build" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/tools/ohos-toolchain.cmake" \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_ALL_WARNINGS=OFF -DWHISPER_ALL_WARNINGS_3RD_PARTY=OFF \
  -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build "$build" -j "$(nproc 2>/dev/null || echo 8)"

mkdir -p "$out"
cp "$build/ggml/src/libggml-base.a" "$build/ggml/src/libggml-cpu.a" \
   "$build/ggml/src/libggml.a" "$build/src/libwhisper.a" "$out/"
ls -l "$out"
