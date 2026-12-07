//! Phase 0 冒烟测试：静态可执行（验证 crt1/Scrt1 链接路径）。
//! 鸿蒙上服务类可执行需走 HAP 内 runtime；此 bin 主要用于交叉编译链路自检。

fn main() {
    println!("concat-harmony hello from aarch64-linux-ohos");
    println!("1 + 2 = {}", 1i64.wrapping_add(2));
}
