// whisper-rs-sys · Concat 鸿蒙移植分支
//
// 与上游 0.15.0 的差别只有构建方式：
//
// * whisper.cpp 源码不再打进 crate，改由工作区 `port/vendor/whisper/whisper.cpp` 提供
//   （13 MB，上游 crate 每次解包一份没有意义）。
// * 不再用 `cmake` crate 现编。宿主工具链是 x86_64-pc-windows-gnu，缺 `dlltool.exe`，
//   `cmake` crate 作为 build-dependency 编不过（docs/109）。改为消费预先交叉编译好的
//   静态库：`port/vendor/whisper/lib/<platform>/`，由
//   `port/tools/build-whisper-ohos.sh` 用 NDK clang 生成。
// * 鸿蒙没有 libstdc++，C++ 运行库静态链 NDK 的 libc++.a / libc++abi.a。
//
// bindgen 仍在上游逻辑里（头文件来自 vendor），可用 `WHISPER_DONT_GENERATE_BINDINGS=1`
// 退回 crate 自带的 src/bindings.rs。

use std::env;
use std::path::PathBuf;

fn main() {
    let target = env::var("TARGET").unwrap();
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    // port/engine/patches/whisper-rs-sys → port/vendor/whisper
    let vendor = manifest.join("../../../vendor/whisper");
    let whisper_src = env::var("WHISPER_CPP_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| vendor.join("whisper.cpp"));
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());

    println!("cargo:rerun-if-changed=wrapper.h");
    println!("cargo:rerun-if-env-changed=WHISPER_LIB_DIR");
    println!("cargo:rerun-if-env-changed=WHISPER_CPP_DIR");

    // ---- bindings -------------------------------------------------------
    if env::var("WHISPER_DONT_GENERATE_BINDINGS").is_ok() {
        std::fs::copy("src/bindings.rs", out.join("bindings.rs"))
            .expect("Failed to copy bindings.rs");
    } else {
        // 交叉编译时 clang 必须知道目标三元组与 sysroot：由 .cargo/config.toml 的
        // BINDGEN_EXTRA_CLANG_ARGS 给出（ffmpeg-sys 同一条路）。
        let bindings = bindgen::Builder::default()
            .rust_edition(bindgen::RustEdition::Edition2021)
            .rust_target(bindgen::RustTarget::stable(88, 0).unwrap())
            .header("wrapper.h")
            .clang_arg(format!("-I{}", whisper_src.display()))
            .clang_arg(format!("-I{}", whisper_src.join("include").display()))
            .clang_arg(format!("-I{}", whisper_src.join("ggml/include").display()))
            .parse_callbacks(Box::new(bindgen::CargoCallbacks::new()))
            .generate()
            .unwrap_or_else(|error| panic!("bindgen could not read whisper.h: {error}"));
        bindings
            .write_to_file(out.join("bindings.rs"))
            .expect("Couldn't write bindings!");
    }

    // ---- static libraries ----------------------------------------------
    let platform = if target.contains("ohos") {
        "ohos-arm64"
    } else {
        panic!(
            "whisper-rs-sys（Concat 移植分支）只为鸿蒙准备了预编译库；\
             当前 target 是 {target}，桌面平台请去掉 Cargo.toml 的 [patch.crates-io] whisper-rs-sys"
        );
    };
    let lib_dir = env::var("WHISPER_LIB_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| vendor.join("lib").join(platform));
    if !lib_dir.join("libwhisper.a").is_file() {
        panic!(
            "{} 里没有 libwhisper.a——先跑 port/tools/build-whisper-ohos.sh",
            lib_dir.display()
        );
    }
    println!("cargo:rustc-link-search=native={}", lib_dir.display());
    for lib in ["whisper", "ggml", "ggml-base", "ggml-cpu"] {
        println!("cargo:rustc-link-lib=static={lib}");
    }

    // 鸿蒙 NDK 只带静态 libc++/libc++abi（没有 libstdc++，也没有 libc++.so）。
    let llvm_lib = env::var("OHOS_LLVM_LIB").unwrap_or_else(|_| "D:/ohos-ndk/llvm/lib".to_owned());
    println!("cargo:rustc-link-search=native={llvm_lib}");
    println!("cargo:rerun-if-env-changed=OHOS_LLVM_LIB");
    println!("cargo:rustc-link-lib=static=c++");
    println!("cargo:rustc-link-lib=static=c++abi");

    // whisper-rs（包装层）的 build.rs 从 links 元数据读上游版本号，
    // 少了它直接 panic：DEP_WHISPER_WHISPER_CPP_VERSION。
    println!("cargo:WHISPER_CPP_VERSION={}", whisper_cpp_version(&whisper_src));
}

/// `project("whisper.cpp" VERSION 1.8.3)` 里的 `1.8.3`。
fn whisper_cpp_version(src: &std::path::Path) -> String {
    let cmake = src.join("CMakeLists.txt");
    if let Ok(text) = std::fs::read_to_string(&cmake) {
        for line in text.lines() {
            let line = line.trim();
            if let Some(rest) = line.strip_prefix("project(\"whisper.cpp\" VERSION ") {
                return rest.trim_end_matches(')').trim().to_owned();
            }
        }
    }
    panic!("{} 里找不到 whisper.cpp 版本号", cmake.display());
}
