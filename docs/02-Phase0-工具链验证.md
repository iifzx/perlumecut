# Phase 0 留痕：鸿蒙 Rust 交叉编译工具链验证（任务 02）

> **任务日期**：2026-11-22
> **目标**：打通 Windows → aarch64-unknown-linux-ohos 的 Rust 交叉编译链路（cdylib + C 胶水），为 concat 引擎编译上真机铺路
> **结论**：✅ 全链路打通。debug + release 双 profile 通过，C↔Rust 混合链接验证通过

---

## 一、环境探测结果

| 组件 | 状态 | 位置 |
|---|---|---|
| DevEco Studio | ✅ 26.0.0 | `D:\Program Files\DevEco Studio` |
| OHOS SDK | ✅ default | `D:\Program Files\DevEco Studio\sdk\default`（hms + openharmony） |
| OHOS NDK (native) | ✅ | `...\sdk\default\openharmony\native`（llvm/ sysroot/ build-tools/） |
| NDK clang | ✅ 15.0.4 OHOS 版 | `native/llvm/bin/clang.exe`（含 aarch64-unknown-linux-ohos 包装脚本） |
| NDK llvm 工具 | ✅ | llvm-ar/ranlib/readelf/nm/objdump 齐全 |
| sysroot | ✅ | musl libc，crt1/Scrt1/crti/crtn 齐全；**已带 libEGL/libGLESv2/libGLESv3**（后续 wgpu GLES 路径利好） |
| Rust | ❌→✅ 新装 1.100.0 stable | `%USERPROFILE%\.cargo\bin` |
| ohos target | ✅ | `rustup target add aarch64-unknown-linux-ohos`（Tier 2 with std） |
| hdc | ❌ 未在 PATH | SDK 的 toolchains 目录里有，后续真机阶段再接 |
| MSVC | ❌ 无 | 见下方"踩坑 1"，改用 windows-gnu 宿主规避 |

**SDK 目录结构备注**：`sdk/default/openharmony/{ets,js,native,previewer,toolchains}`——native 即 NDK。

## 二、关键配置（全部落盘，可复现）

### 2.1 宿主工具链：windows-gnu（绕开 MSVC）

build script 在**宿主机**编译执行，Windows MSVC host 需要 VS Build Tools 的 link.exe（未装）。改用 rustup 自带 mingw 组件的 GNU 宿主：

```
rustup toolchain install stable-x86_64-pc-windows-gnu
rustup default stable-x86_64-pc-windows-gnu
rustup target add aarch64-unknown-linux-ohos   # target std 是按工具链存的，切换后要重加
```

### 2.2 NDK 无空格 junction（踩坑 2 的解法）

`D:\Program Files\DevEco Studio\...` 路径含空格。cc-rs 对 `CFLAGS` 环境变量**按空格分词**，`--sysroot=D:/Program Files/...` 被拆碎导致 C 编译失败。用目录 junction 一劳永逸（cmake/pkg-config 等后续工具同样受益）：

```powershell
New-Item -ItemType Junction -Path 'D:\ohos-ndk' -Target 'D:\Program Files\DevEco Studio\sdk\default\openharmony\native'
```

### 2.3 cargo 交叉编译配置（`port/native/.cargo/config.toml`）

- linker：`D:/ohos-ndk/llvm/bin/clang.exe` + rustflags 注入 `--target=aarch64-linux-ohos` 和 `--sysroot=D:/ohos-ndk/sysroot`（等价复刻 NDK 的 aarch64-unknown-linux-ohos-clang 包装脚本，脚本内容仅 `clang -target aarch64-linux-ohos --sysroot=<ndk>/sysroot -D__MUSL__`）
- cc 系环境：CC/CXX/AR/RANLIB/CFLAGS/CXXFLAGS 按 `CC_aarch64_unknown_linux_ohos` 命名规则写入 `[env]`；注意 **cc-rs 会自动追加 `--target`，CFLAGS 里不要再写 target**

## 三、验证矩阵（全部通过）

| 验证项 | 结果 |
|---|---|
| cdylib（HAP 内加载形态） | ✅ `libhello_ohos.so`，ELF64/AArch64，NEEDED 仅 `libc.so`（ohos musl） |
| bin + crt1 链路 | ✅ `hello-ohos-bin`（PIE/ET_DYN，NEEDED 仅 libc.so） |
| 依赖拉取（registry 对 ohos target） | ✅ cc crate 正常下载编译 |
| **build script C 交叉编译**（FFmpeg 胶水层前置） | ✅ `src/glue.c` 经 cc + NDK clang → `libohos_glue.a` → 链入 .so |
| C↔Rust 符号融合 | ✅ `concat_harmony_mul`（Rust 导出）→ `ohos_glue_mul`（C 实现）都在动态符号表 |
| release profile（opt-level=3 + thin LTO + panic=abort + strip） | ✅ 产物 297KB，链接正常 |
| 导出符号不被 GC | ✅ 关键做法：Rust 侧必须引用 C 符号（function-sections + 无引用会被裁），hello-ohos/src/lib.rs 的 extern 调用链即为此设计 |

**最终产物**：`port/native/target/aarch64-unknown-linux-ohos/release/libhello_ohos.so`（297KB）

## 四、踩坑记录（供后续复用）

1. **Windows MSVC host 缺 link.exe** → build script 编译失败。解法：宿主切 `stable-x86_64-pc-windows-gnu`（rust-mingw 自带链接器，免装 VS Build Tools，省 2~4GB）
2. **含空格路径 × cc-rs CFLAGS 分词** → `--sysroot` 参数碎裂。解法：junction `D:\ohos-ndk`
3. **Git Bash 调 `mklink`** 斜杠转义混乱 → 用 PowerShell `New-Item -ItemType Junction`
4. **cargo/linker 路径带空格**理论可行，但 cc-rs 等第三方工具未必——统一无空格路径最稳
5. rustup 切换默认工具链后，**每个工具链的 target std 独立**，需重跑 `rustup target add`
6. NDK 里的 target 名是 `aarch64-linux-ohos`（clang target 三元组），Rust 是 `aarch64-unknown-linux-ohos`——两者都合法，配置时注意区分

## 五、Phase 0 遗留（转下一任务）

- [ ] **FFmpeg LGPL ohos 交叉构建脚本**（`port/tools/ffmpeg-ohos.sh`）：`--disable-gpl`，禁全部专利编码器，仅保 avformat/avfilter/swscale/swresample + 免费解码器集 —— 这是 Phase 1/2 的地基
- [ ] hdc 接入真机（MatePad Pro 13.2），确认设备连通与沙箱目录布局
- [ ] `.so` 真机加载验证（随第一个 HAP 一起做）

## 六、变更留痕

- 新增：`port/native/`（Cargo workspace + hello-ohos + .cargo/config.toml）
- 新增：junction `D:\ohos-ndk` → DevEco NDK（机器级，重建机器时按 2.2 重做）
- 新增：本文档 docs/02
- 环境变更：安装 rustup + stable-x86_64-pc-windows-gnu 1.100.0 + ohos target；系统默认工具链已切 gnu
- 上游 `concat-upstream/` 未动

## 七、真机输入注入与读数（r93 补）

跑 `uitest` 的几条口径，都是踩过之后定的：

1. **坐标是物理像素**。`uitest uiInput click/drag/swipe` 的 x,y 以 `uitest screenCap` 的图为准
   （本机 2880×1920）；Read 工具显示的 1590×1059 是缩小后的视图，直接拿上面的读数当坐标会
   差 1.816 倍——r92 的「坐标不再命中」就是这么来的。Slint 侧收到的是逻辑坐标 = 物理 / `uiScale`
   （1.816），窗口全屏、原点 (0,0)，没有状态栏偏移。
2. **`drag` 会静止**。`uitest uiInput drag x1 y1 x2 y2 800` 在起点停留约 480 ms，正好撞上
   `concat-ohos/src/input.rs` 的长按判定（`HOLD_MS=480`、`HOLD_SLOP=20`），触层把它改写成
   鼠标右键：落在片段上就是右键菜单，而不是裁剪/移动。需要“按住即动”的手势一律用
   `uitest uiInput swipe x1 y1 x2 y2 400`；滚动面板这类可以慢一点的拖动仍可用 `drag`。
3. **HUD 的计数只在 HUD 亮着时写**。`uiProbe: input …` 不常驻 hilog；要读
   `input_received/down/move/up/cancel/input_dropped_down/active_touch_id`，先点左下热区
   `(22,1843)` 唤出 HUD，再用 `uitest dumpLayout` 从无障碍树里取 `running=true` 开头的那条 Text。
   `probe …` 那行（copy_calls/late_open_done…）是常驻的，随时可读。
4. **截图判定要裁边**。HUD 顶部日志每秒都在变，整图哈希永远“有变化”；比较前后一律裁到目标
   矩形，并把物理 y<340 的 HUD 带排除。
