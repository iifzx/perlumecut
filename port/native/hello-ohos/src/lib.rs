//! Phase 0 冒烟测试：确认 Rust 引擎能编译为鸿蒙 aarch64 动态库。
//! 未来这个 crate 的位置就是 NAPI 桥的起点（对照上游 concat-mobile 的窄控制面）。

/// 导出给 ArkTS/NAPI 侧验证的版本号。
#[unsafe(no_mangle)]
pub extern "C" fn concat_harmony_version() -> i32 {
    1
}

/// 简单算术，防止整个库被链接器裁空。
#[unsafe(no_mangle)]
pub extern "C" fn concat_harmony_add(a: i64, b: i64) -> i64 {
    a.wrapping_add(b)
}

// 调用 build script 交叉编译的 C 函数（glue.c），
// 证明 C 静态库能被链接进 .so 且不被 GC——FFmpeg 胶水层的链路预演。
unsafe extern "C" {
    fn ohos_glue_mul(a: i32, b: i32) -> i32;
}

#[unsafe(no_mangle)]
pub extern "C" fn concat_harmony_mul(a: i32, b: i32) -> i32 {
    unsafe { ohos_glue_mul(a, b) }
}
