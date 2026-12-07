fn main() {
    napi_build_ohos::setup();
    slint_build::compile("ui/probe.slint").expect("编译 ui/probe.slint");
}
