//! Links the NDK's native-media libraries. The sysroot's
//! `usr/lib/aarch64-linux-ohos/` carries them, so a plain `-l` resolves once
//! the ohos target's linker knows the sysroot - as it does from the NDK
//! layout cargo uses for this target (docs/04).

fn main() {
    // OH_AVFormat / OH_AVBuffer / error codes (native_avformat.h, native_avbuffer.h).
    println!("cargo:rustc-link-lib=dylib=native_media_core");
    // Capability query (native_avcapability.h).
    println!("cargo:rustc-link-lib=dylib=native_media_codecbase");
    // Video encoder (native_avcodec_videoencoder.h).
    println!("cargo:rustc-link-lib=dylib=native_media_venc");
    // The encoder's input surface: the buffer queue (external_window.h) and
    // the graphics buffer behind it (native_buffer.h), both reached only in
    // surface mode (docs/21 §八.1).
    println!("cargo:rustc-link-lib=dylib=native_window");
    println!("cargo:rustc-link-lib=dylib=native_buffer");
    // Video decoder (native_avcodec_videodecoder.h).
    println!("cargo:rustc-link-lib=dylib=native_media_vdec");
    // Audio codec, unified encoder/decoder with sync mode
    // (native_avcodec_audiocodec.h).
    println!("cargo:rustc-link-lib=dylib=native_media_acodec");
    // Device systems re-export these from /system/lib64; a HAP carrying our
    // cdylib needs no copy of them.
    println!("cargo:rustc-link-search=native={}/sysroot/usr/lib/aarch64-linux-ohos", std::env::var("OHOS_NDK_HOME").unwrap_or_else(|_| "D:/ohos-ndk".to_owned()));
}
