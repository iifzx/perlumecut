//! Phase 0：验证 build script 走 NDK clang 交叉编译 C。
//! cc crate 会自动读取 .cargo/config.toml [env] 里的
//! CC_aarch64_unknown_linux_ohos / CFLAGS_aarch64_unknown_linux_ohos / AR_...。

fn main() {
    let mut build = cc::Build::new();
    build.file("src/glue.c");
    build.warnings(false);
    build.compile("ohos_glue");
}
