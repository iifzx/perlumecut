# r136 — M6 第一轮：File / Edit / View 菜单全项

> 2026-12-07 · 包 `com.concutharmony.editor` versionCode **1000111** · 引擎 `237,768,048 B`，HAP `335,498,467 B`
> 构建：引擎 31.4 s、HAP 28.4 s（全清）+ 13.7 s（改版本号）；`hdc install -r` 两次失败改 `bm uninstall` 后重装成功（副作用见 §六）。

## 一、结论

三个菜单共 **27 行**全部点过：File 11/11、Edit 7/7、View 9/9，每行都有可观察反馈。
唯一功能缺陷是 **Quit（以及标题栏关闭）只停了 Slint 事件循环，Ability 留在最后一帧**——已修：
新增 `uiQuitRequested()`，ArkTS 每秒轮询到后 `terminateSelf()`。修后点 Quit 直接回桌面、
`pidof` 为空，hilog 见 `quit requested: terminateSelf` 与 `TerminateSelf: EntryAbility`。

## 二、逐项结果

| 菜单 | 行 | 反馈（证据） |
| --- | --- | --- |
| File | Add selected to timeline | 选中 d6a.mp4 后点行，日志 `Add to timeline 1 clip at 0.00 s (menu)`，轨 2 出现片段（`17`） |
| File | Open project… | 起系统文件夹选择器；进入 r116fx2 后打开，日志 `project opened r116fx2 … 4 tracks, 8 clips`（`11–13`） |
| File | Import media… | 起系统图库「选择文件」页，取消返回（`18`） |
| File | Save | 日志 `project saved r116fx2 in 19 ms`，标题保持 `saved`（`16`） |
| File | Export… | 导出 sheet：Preview/Output/Summary（1280×720 30 fps H.264，0:32，9 clips，≈21 MB）（`19`） |
| File | Save as template… | toast「Saved template “r116fx2 template”」（`20`） |
| File | Text to speech… | 语音 sheet：Script / Phone voice / Default / 1× / Generate（`21`） |
| File | Clear project cache | toast「Cleared 8 cache files」（`22`） |
| File | Settings… | 设置 sheet 打开，左栏 8 页：General/Appearance/Shortcuts/Transcriber/Speech/Automation/Version/About（`23`） |
| File | Close project | 回欢迎页，日志 `project closed r116fx2`，r116fx2 标「just now」（`53`） |
| File | Quit | **修前**：日志 `close by Close Window` 后画面停在最后一帧、pid 仍在（`56`）；**修后**：回桌面、pid 空（`67`） |
| Edit | Undo | 撤掉刚投放的片段（轨 2 清空），Redo 再放回（`25/26/28`） |
| Edit | Redo | 同上，日志 `Redo (menu)` |
| Edit | Split at playhead | 播放头 6.09 s 在片段内，日志 `Split at 6.09 s (menu)`，片段一分为二（`40`） |
| Edit | Delete clip | 选中片段后日志 `Delete 1 clip (menu)`，片段消失（`31`） |
| Edit | Snap to edges | 勾选状态切换（`41` 取消 → `42` 恢复） |
| Edit | Magnetic timeline | 未选 → 勾选（`42`），再点回未选 |
| Edit | Linkage | 勾选 → 取消 → 再勾，日志 `Linkage off/on (menu)` |
| View | Zoom in | 标尺从 10 s 格回到 5 s 格、片段变宽（`46`→`47`） |
| View | Zoom out | 标尺 5 s 格变 10 s 格、片段变窄（`44`/`46`） |
| View | Sort by: Added | 勾选项切换回 Added（`49`） |
| View | Sort by: Name | 勾选 Name（`49`） |
| View | Sort by: Type | 勾选 Type（`69`） |
| View | Go to start | 播放头回 `00:00:00:00`（`51` 前） |
| View | Go to end | 播放头到 `00:00:32:00`，画面右侧（`50`） |
| View | Go to previous cut | 4.00 s → 0（`52`） |
| View | Go to next cut | 0 → 4.00 s（`51`） |

## 三、Quit 缺陷与修复

**现象**：点 File→Quit（或标题栏 X）后，日志只写 `close by Close Window` 与 `project closed`，
Slint 渲染循环退出，但 OHOS Ability 没结束——屏幕定格在退出前那一帧（还带着打开的 File 菜单），
进程仍活，用户只能从最近任务划掉。

**根因**：官方 `quit_event_loop` 在 OHOS 后端只是置 `QUIT` 原子量、让渲染循环 `break`；
`i-slint-backend-ohos` 没有权利结束 Ability，ArkTS 侧也不知道循环已经退出。

**修法**（只动 Rust + ArkTS，Slint UI 零改动）：

1. `i-slint-backend-ohos/src/lib.rs`：`pub fn quit_requested() -> bool { QUIT.load(...) }`
2. `concat-ohos/src/lib.rs`：napi `ui_quit_requested() -> bool`
3. `UiProbe.ets`：`statsTimer`（1 s）里轮询；首次为真时置 `quitHandled` 并
   `(getContext(this) as common.UIAbilityContext).terminateSelf()`，失败写 hilog。
4. `types/libconcat_ohos/Index.d.ts`：补 `uiQuitRequested: () => boolean`。
5. `AppScope/app.json5`：1000110 → **1000111**。

**验证**：点 Quit 后 hilog：

```
I A00000/com.concutharmony.editor/uiProbe: quit requested: terminateSelf
I C01331/com.concutharmony.editor/Context: [ability_context_impl.cpp754]scb call, TerminateSelf: EntryAbility
```

`pidof com.concutharmony.editor` 为空，屏幕回桌面（`67`）。标题栏 X 走同一 `close-window` 路径，同样收口。

## 四、几何（1000111 · 2880×1920）

菜单面板横向位置各不相同，**x 不能统一用 120**——View 菜单在 x 161–543，x=120 落在面板外，
点下去只是「关菜单」，会被误判成功能没反应（本轮踩过）。

| 菜单 | 面板 x | 点击 x | 行中心 y（自上而下） |
| --- | --- | --- | --- |
| File | 14–411 | 120 | 94 / 142 / 190 / 238 / 286 / 333 / 381 / 429 / 486 / 550 / 600 |
| Edit | 85–486 | 120 | 94 / 142 / 205 / 255 / 314 / 361 / 410 |
| View | 161–543 | 300 | 92 / 142 / 203 / 251 / 302 / 361 / 409 / 458 / 504 |

行距 48 px，分隔线额外占 ~17 px（Edit 的 Split 205 与 Delete 255 之间隔着一条）。
禁用的行点下去菜单不关、也无日志（Split 在播放头下无片段、Delete 无选中）——这是正常态，不是掉事件。
菜单打开时点画布任意处即可关；不要指望再点一次菜单标题（会先关再开，节奏错一拍）。

**读数坑**：截图 2880×1920，Read 缩到 1590×1000 后纵向不是 1.811 比例；纵坐标按 1.92 估布局、
横坐标按 1.811，但**命中以像素扫描出的文字行为准**（本轮 File 的 Quit 在 y=600，按 1.92 会点 634）。
扫描脚本：`System.Drawing` 逐行统计 x=60–480 的亮像素（`R+G+B>240`）即可得到全部行中心。

## 五、构建与安装

```
port/engine> cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos   # 31.4 s
projects>    hvigorw --mode module -p product=default -p buildMode=debug assembleHap --no-daemon
             # 全清 28.4 s；改版本号后 13.7 s
```

日志：`port/testdata/r136/build.log`、`hap.log`、`hap2.log`。
新 SO 覆盖 `projects/prebuilt/libconcat_ohos.so`（CMake 的 `copy_if_different` 会在构建期带进 HAP）。

## 六、安装副作用（要记住）

按 `docs/62` 的老流程先 `bm uninstall` 再 `install`，**把应用沙箱里的工程库和模型一起删了**：
欢迎页从 5 个工程变「No projects yet」；`whisper-models/` 只剩空目录（Tiny/Base/Small 约 2.6 GiB 全没），
`cutout-models` 里的增强模型与 speech 词表文件同样清空。`files/selftest`、`logs` 等残留只是卸载没扫到的边角。

**以后的规矩**：升级一律 `hdc install -r <hap>`，不 `bm uninstall`；只有换签名/坏包才卸载，
卸载前先把 `files/Desktop/Concat`、`files/app.concat.editor/{whisper-models,cutout-models,tts-models}`
`hdc file recv` 到 PC 备份。本轮之后需要重下模型才能复跑转写/人声分离。

## 七、证据

`port/testdata/r136/`：`00–02` 状态与唤醒、`10–16` File 前六项、`17–23` 投放/导入/导出/模板/TTS/缓存/设置、
`24–42` Edit 七项与勾选、`43–52` View 九项、`53` 关工程、`56` 修前 Quit 定格、`60–67` 新包与修后 Quit、
`68–70` 新包复查与 Sort by Type、`build.log`、`hap*.log`。

## 八、下一步（M6 余 3 轮）

1. **r137 设置 8 页**：General/Appearance/Shortcuts/Transcriber/Speech/Automation/Version/About
   逐页截图；General 的下载源、Appearance 主题、Remember layout 等改一项 → 杀进程重开验证保留。
2. **r138 五视图停靠**：Media/Audio/Text & Captions/Stickers/Transitions 拖拽、分割、记忆。
3. **r139 关键帧面板 / 窗口尺寸 / 分屏 / 关于**收口，M6 结束。
