# OHOS (HarmonyOS) 交叉编译工具链 · whisper.cpp / ggml
# 用法： cmake -S <src> -B <build> -DCMAKE_TOOLCHAIN_FILE=port/tools/ohos-toolchain.cmake -G Ninja
# NDK 经 junction 访问（含空格的 DevEco 路径会碎参数），见 docs/02。

set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)

set(OHOS_NDK "D:/ohos-ndk")
set(CMAKE_SYSROOT "${OHOS_NDK}/sysroot")

set(CMAKE_C_COMPILER "${OHOS_NDK}/llvm/bin/clang.exe")
set(CMAKE_CXX_COMPILER "${OHOS_NDK}/llvm/bin/clang++.exe")
set(CMAKE_AR "${OHOS_NDK}/llvm/bin/llvm-ar.exe")
set(CMAKE_RANLIB "${OHOS_NDK}/llvm/bin/llvm-ranlib.exe")
set(CMAKE_STRIP "${OHOS_NDK}/llvm/bin/llvm-strip.exe")

set(OHOS_TRIPLE aarch64-linux-ohos)
set(CMAKE_C_FLAGS_INIT "--target=${OHOS_TRIPLE} --sysroot=${CMAKE_SYSROOT} -D__MUSL__ -fPIC")
set(CMAKE_CXX_FLAGS_INIT "--target=${OHOS_TRIPLE} --sysroot=${CMAKE_SYSROOT} -D__MUSL__ -fPIC")

# 只做静态库，不跑 try_run（无设备可执行）
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(CMAKE_FIND_ROOT_PATH "${CMAKE_SYSROOT}")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
