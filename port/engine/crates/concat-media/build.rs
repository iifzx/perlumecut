//! What FFmpeg's static archives need from a phone.
//!
//! On the desktop FFmpeg arrives as shared libraries that carry their own
//! dependencies. A phone links the archives that
//! `scripts/ffmpeg-mobile.sh` builds, and an archive brings nothing with
//! it: the platform libraries its code calls into - zlib, the hardware
//! codec bridges, and on Android the JNI shim - have to be named here.
//! The list is the `Libs:` line of the pkg-config files that build writes.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    // ohos 的 CARGO_CFG_TARGET_OS 也是 "linux"（target_os="linux", target_env="ohos"），
    // 必须按 TARGET_ENV 判别，"ohos" 分支才能触发（见 docs/04 坑 3）。
    let env = std::env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();
    if os == "linux" && env == "ohos" {
        ohos();
        return;
    }
    match os.as_str() {
        // MediaCodec through the NDK, the camera device, and the JNI it all
        // rides on. libatomic backs the lock-free counters FFmpeg uses on
        // AArch64.
        "android" => {
            for lib in ["z", "m", "atomic", "android", "mediandk", "camera2ndk"] {
                println!("cargo:rustc-link-lib={lib}");
            }
        }
        // VideoToolbox and AudioToolbox, the hardware codecs, the
        // frameworks they hand buffers through, and Security for the TLS
        // behind https.
        "ios" => {
            for lib in ["z", "m"] {
                println!("cargo:rustc-link-lib={lib}");
            }
            for framework in [
                "VideoToolbox",
                "AudioToolbox",
                "CoreMedia",
                "CoreVideo",
                "CoreFoundation",
                "Foundation",
                "Security",
            ] {
                println!("cargo:rustc-link-lib=framework={framework}");
            }
        }
        // ohos（HarmonyOS NEXT）：静态 FFmpeg 归档引用 zlib；musl libc 已并入
        // libm/libpthread（sysroot 的 libm.a/libpthread.a 是兼容 stub）。
        // 原子内建走 NDK clang_rt.builtins.a（clang driver 按 --target 自动链接），
        // 与 Android 的显式 libatomic 不同。硬编解码不经 FFmpeg——OH_AVCodec
        // 在 Rust 层对接（见 docs/01）。
        _ => {}
    }
}

fn ohos() {
    for lib in ["z", "m"] {
        println!("cargo:rustc-link-lib={lib}");
    }
}
