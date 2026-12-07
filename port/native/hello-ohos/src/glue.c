// Phase 0: 验证 cc crate 用 NDK clang 交叉编译 C 的链路（FFmpeg 胶水层的前置证明）。
int ohos_glue_mul(int a, int b) {
    return a * b;
}

int ohos_glue_sysinfo(void) {
    // musl/ohos 环境自检：能编译并链接 sysroot 头文件即可
    return 42;
}
