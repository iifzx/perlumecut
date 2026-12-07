# 第五十四轮：M0 第一门 —— Slint 1.18.1 在鸿蒙上出图（v70）

> 日期：2026-11-27 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000067`（HAP `F807488F…`）· 既有引擎 15 crate 零改动 · 证据：`port/testdata/r54/`
> 起因：docs/50 的 M0 第一门「Slint ohos 后端窗口/事件不通」——先证明同一份 Slint
> 在 ohos 上编得过、画得出、字正常，再谈官方前端原样挂载。

## 一、本轮结论

- **编译门过了**：`slint 1.18.1`（与官方同版本，`renderer-software` + `shared-fontique`）
  在 `aarch64-unknown-linux-ohos` 上完整编译；没有给 Slint 打补丁，只给 fontique 加了
  ohos 系统字体分支。
- **呈现门也过了**：自建 `i-slint-backend-ohos` 用 `MinimalSoftwareWindow` + OHNativeWindow
  CPU 缓冲（RequestBuffer → Map → render_by_line → Unmap → FlushBuffer），
  真机全屏 **2880×1920 @1.816（1586×1057vp）**，**62.0 fps / 8.6 ms 每帧**，
  连续 246 帧 **present_fails=0**。
- **字门也过了**：官方 Hanken Grotesk 5 个字重注册成功（`register 5 faces`），设备系统字体
  扫出 **195 个家族**（`HarmonyOS Sans SC=true`），中文标题、正文全部是字形而不是豆腐块。
- 像素校验：`#0E0E10`（launch page）、`#161619`（launch panel）、`#CBF53F`（lime accent）
  与官方 `dark.slint` 令牌逐值一致；中文标题区 568 个亮像素。
- 本轮**不是**官方页面：用的是官方主题令牌、官方字体、官方同版本 Slint 做的探针页；
  官方 `concat` crate 原样挂载是 M1 第一件，下一轮做。

## 二、三条平台腿

### 2.1 `i-slint-backend-ohos`

`port/engine/crates/i-slint-backend-ohos/`：

| 文件 | 职责 |
|---|---|
| `src/lib.rs` | `init(w,h,scale)`：`set_platform` + `MinimalSoftwareWindow(NewBuffer)` + `ScaleFactorChanged` + `set_size`；`run`：`update_timers_and_animations` → `draw_if_needed` → 16ms pacing；`render_rgba` 离屏证据；`render_to_strided` 带行距直写原生缓冲 |
| `src/native_window.rs` | dlopen `libnative_window.so` / `libnative_buffer.so`；`CreateNativeWindowFromSurfaceId`；`SET_BUFFER_GEOMETRY=0`、`SET_FORMAT=3 / RGBA_8888=12`；Request → FromWindowBuffer → Map → 逐行画 → Unmap → Flush |

要点：

- **不直链图形库**：NDK 的 `.so` 是链接桩，直接 `-lnative_window` 会让 HAP 在部分版本加载失败；
  与预览通路同一做法，全部 `dlopen` + 函数指针（docs/07）。
- **行距**：原生 graphic buffer 的 `stride` 与宽度不等，`render_by_line` 逐行 `render_fn`
  后按 `stride` 拷贝，不做整帧中转，省掉 22MB 中间缓冲。
- **重绘策略**：`RepaintBufferType::NewBuffer`，每帧整窗重画；先把正确性封口，脏矩形优化
  留到 M2 的 R0/R1 性能轮。
- 事件循环按 `duration_until_next_timer_update` 睡，上限 16ms；`RequestBuffer` 阻塞由
  合成器节奏自然节流。

### 2.2 `concat-ohos` 入口壳（探针）

`port/engine/crates/concat-ohos/`：

- NAPI：`uiProbe(dir,w,h,scale)`（离屏一帧 PNG）、`uiOpen(surfaceId,w,h,scale)`（起线程）、
  `uiClose`、`uiStats`、`uiClearError`。
- `uiOpen` 在**独立线程**里 `init` → 建组件 → `show` → 建 `NativeSurface` → 起 16ms 进度
  Timer + 500ms 时钟/统计 Timer → `Backend::run`。NAPI 立即返回，ArkTS 不卡。
- 官方 Hanken 5 个字重用 `include_bytes!` 从
  `concat-upstream/src/crates/concat-text/fonts/` 原样带进来，运行时注册到
  `slint::fontique_011::shared_collection()`——M1 直接复用这条注册路径。
- `ui/probe.slint`：1586×1057vp 的探针页，官方令牌色、官方 Hanken、中文、四比例 chip、
  进度条 + 时钟（证明连续帧）；页脚实时显示 `fps · ms/frame`。

### 2.3 HAP 接线

- `projects/entry/src/main/ets/pages/UiProbe.ets`：XComponent `SURFACE` + `onLoad` 短轮询
  `surfaceId/rect` → 先 `uiProbe` 出 PNG，再 `uiOpen` 上屏；HUD 6 秒自动隐藏。
- `EntryAbility`：入口临时切 `pages/UiProbe`；`setWindowLayoutFullScreen(true)` +
  `setWindowSystemBarEnable([])` 拿到完整 2880×1920。
- `libs/arm64/libconcat_ohos.so` + `cpp/types/libconcat_ohos`（Index.d.ts / package.json /
  oh-package.json5）+ `oh-package.json5` 依赖 + CMake `copy_ui_so` 构建期拷贝。
- `AppScope/app.json5` versionCode → `1000067`。

## 三、fontique 的 ohos 分支（必须 fork，不是加 feature）

`fontique 0.11.1` 在 `target_os = "linux"` 上默认走 **fontconfig**：

- 鸿蒙设备 `/system/lib64` 没有 `libfontconfig.*`，NDK sysroot 也没有；
- `fontconfig-dlopen` feature 只是把链接错误推迟成运行期找不到库，不能解决；
- 因此 `port/engine/patches/fontique` 做最小 fork：
  - `Cargo.toml`：`yeslogic-fontconfig-sys` 只给 `not(target_env = "ohos")`；
  - `src/backend/mod.rs`：`target_env = "ohos"` 时用新 `backend/ohos.rs`；
  - `backend/ohos.rs`：扫 `/system/fonts`（`OHOS_ROOT` 可覆盖），通用家族取
    `HarmonyOS Sans / SC / TC`，文字系统回退 `Hani→SC`、`Hant→TC`、`Arab→Naskh`、
    `Zsye→HMOSColorEmoji`，locale 回退 `zh-Hans/zh-Hant`。
- 真机结果：`195 families; HarmonyOS Sans SC=true`。

> 这条腿是 M1「官方 26 语言 UI 原样」的底座：官方 UI 只要写 `font-family`，缺字自动落到
> 设备系统字体，不依赖 fontconfig。

## 四、真机数字（v70）

| 项 | 值 |
|---|---|
| HAP | `1000067` · 201,949,254 B · `F807488FFDE8D4F48F17598EB17BBD75CCAB6F71CADD73A8E2225793AA8AE103` |
| 构建 | hvigor `BUILD SUCCESSFUL in 23 s 145 ms`（34 tasks executed） |
| 窗口 | 2880×1920 px @1.816 → 1586×1057 vp（全屏） |
| 离屏首帧 | `render_ms=22.3` / `total_ms=27.1`，RGBA 22,118,400 B，PNG 323,613 B |
| 连续上屏 | `frames=246 fps=64.0 frame_ms=8.6 present_fails=0 last_error=none` |
| 页脚实时 | `62.0 fps · 8.6 ms/frame` |
| 字体 | `register 5 faces; 195 families; SC=true` |
| 像素 | `#FF0E0E10` page / `#FF161619` panel / `#FFCBF53F` accent（alpha 全 FF） |
| 中文 | 标题区（70..380,168..226）568 个亮像素 |
| 动画 | 相隔 3 s 两帧，底部区 130 个采样点变化 |

## 五、踩坑

1. **host 工具链是 windows-gnu**：`slint-build` 会拉 `windows-core`，其 build script 要
   `dlltool.exe`。不把 `tmp-tools/dlltool-bin` 加进 PATH 就是 `error calling dlltool`。
   （`cargo build` 的 host 侧与 target 侧是两件事，之前 Phase 1–3 没遇到是因为没有这棵依赖。）
2. **Slint 1.18 字符串插值是 `\{expr}`**，不是 Dart/Kotlin 的 `\(expr)`；写成 `\(` 会报
   `Unknown escape sequence`。另外 `HorizontalLayout` 没有 `vertical-alignment`，
   Text 在布局里默认垂直居中，删掉即可。
3. **ArkTS 严格模式**：NAPI `.d.ts` 即使声明了返回 `string`，跨模块推断仍可能落到 `any`；
   `const opened = concatOhos.uiOpen(...)` 报 `arkts-no-any-unknown`，改成
   `const opened: string = …` 即过。
4. **XComponent 只给 2880×1786**：页面默认避开状态栏。要官方 1586×1057vp 必须
   `setWindowLayoutFullScreen(true)` + `setWindowSystemBarEnable([])`，否则高度少 73vp。
5. **UI scale ≠ 屏幕 density**：设备 `densityPixels=2.0`，但官方设计是
   2880×1920 / 1586×1057 = **1.816**。第一版直接传 density，字号与间距整体偏大；
   Slint 的 `scale_factor` 要按设计密度传，输入映射也用它。
6. **fontique 不能靠 dlopen 糊过去**：鸿蒙既没有 `.pc` 也没有 `.so`，必须在 Cargo 目标
   cfg 上断开 fontconfig 依赖，另写系统字体后端，否则编/跑总有一头炸。
7. **HUD 遮住顶栏**：诊断信息一开始常驻左上，截图不能当产品视角；改成 6 秒自动隐藏，
   另留 `r54-hud.jpeg` 作诊断证据。

## 六、复现命令

```powershell
# 1) 引擎 / 探针 .so
$env:PATH = "D:\MyData\Mywork_Files\concutharmony\tmp-tools\dlltool-bin;" +
            "D:\Program Files\DevEco Studio\jbr\bin;" + $env:PATH
Set-Location D:\MyData\Mywork_Files\concutharmony\port\engine
cargo build --profile quick -p concat-ohos --target aarch64-unknown-linux-ohos
Copy-Item target\aarch64-unknown-linux-ohos\quick\libconcat_ohos.so `
  D:\MyData\Mywork_Files\concutharmony\projects\prebuilt\libconcat_ohos.so -Force

# 2) HAP（铁律：先全清）
Set-Location D:\MyData\Mywork_Files\concutharmony\projects
Remove-Item -Recurse -Force entry\build,.hvigor -ErrorAction SilentlyContinue
$env:DEVECO_SDK_HOME = "D:\Program Files\DevEco Studio\sdk"
$env:PATH = "D:\Program Files\DevEco Studio\tools\node;D:\Program Files\DevEco Studio\jbr\bin;" + $env:PATH
& "D:\Program Files\DevEco Studio\tools\node\node.exe" `
  "D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.js" `
  --mode module -p product=default assembleHap

# 3) 真机
$hdc = "D:\ohos-sdk\toolchains\hdc.exe"
& $hdc shell "bm uninstall -n com.concutharmony.editor"
& $hdc install entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell "aa start -a EntryAbility -b com.concutharmony.editor"
Start-Sleep 7
& $hdc shell "snapshot_display -f /data/local/tmp/r54.jpeg"
& $hdc file recv /data/local/tmp/r54.jpeg port\testdata\r54\r54-final.jpeg

# 4) 拉离屏 PNG（像素证据）
& $hdc file recv "/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/slint-probe-2880x1920.png" `
  port\testdata\r54\r54-probe-2880x1920.png
```

## 七、下一轮（M0 第二轮）

1. **官方 `concat` crate 原样挂载**：把 `concat-upstream/src/crates/concat` 加进 engine
   workspace，`slint-build` 用官方 `ui/` + 资产 + 26 语言，跑 `concat::run()`；第一屏先
   `start.slint`，官方文件一行不改（只可能在 `Cargo.toml` 加 ohos target 依赖）。
2. **输入**：OH_NativeXComponent 触摸回调 → `slint::platform::WindowEvent::PointerPressed/
   Moved/Released/Wheel`；先做单击与滚动，双指/长按随后。
3. **窗口生命周期**：surface 变化/销毁 → `request_quit` + 重建；NAPI 侧状态机。
4. **IME**：TextInput 聚焦时验证 `InputMethodRequest` 时机，先打日志，再接 ArkUI
   `inputMethod.attach`。
5. **性能基线**：现在只有均值 8.6ms；补 p50/p95/p99 与 jank 比例（M0 门槛 p95≤16.7ms）。

## 八、改动清单

```
port/engine/Cargo.toml                                   + fontique patch
port/engine/patches/fontique/                            + ohos 系统字体分支（fork）
port/engine/crates/i-slint-backend-ohos/                 + 新 crate（平台腿）
port/engine/crates/concat-ohos/                          + 新 crate（NAPI 探针）
projects/entry/src/main/ets/pages/UiProbe.ets            + 探针页
projects/entry/src/main/ets/entryability/EntryAbility.ets 入口临时切 UiProbe + 全屏
projects/entry/src/main/resources/base/profile/main_pages.json  + pages/UiProbe
projects/entry/src/main/cpp/types/libconcat_ohos/        + NAPI 类型声明
projects/entry/src/main/cpp/CMakeLists.txt               + copy_ui_so
projects/entry/oh-package.json5                          + libconcat_ohos.so 依赖
projects/prebuilt/libconcat_ohos.so                     + 10,075,104 B（quick profile，CMake 构建期复制）
projects/AppScope/app.json5                              versionCode 1000067
```

## 九、证据清单

`port/testdata/r54/`：

- `r54-final.jpeg` — 全屏干净画面（HUD 已隐藏）
- `r54-hud.jpeg` — 诊断 HUD（frames=246 / fps=64.0 / frame_ms=8.6 / present_fails=0）
- `r54-probe-2880x1920.png` — 离屏一帧 PNG（像素校验用）
- `r54-probe-2880x1786.png`、`r54-probe-screen.jpeg` — 未全屏、scale=2.0 的第一次上屏对照
- `r54-probe-screen2.jpeg` — 全屏但无 fps 页脚的中间版
- `r54-probe-2880x1920-a.jpeg` / `-b.jpeg` — 相隔 3 s 的动画对照
- `r54-build-hap.txt` — v70 完整构建日志
- `r54-check.txt` — 全部数字、像素样本与 SHA256

