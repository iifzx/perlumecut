# r137 — M6 第二轮：设置八页与重启保留

> 2026-12-07 · 包 `com.concutharmony.editor` versionCode **1000111**（未改代码，不重打包）
> 设备 45P0225805000443 · 2880×1920 · 证据 `port/testdata/r137/`

## 一、结论

File → Settings 打开后左栏 **8 页全部逐页截图**：General / Appearance / Shortcuts / Transcriber /
Speech / Automation / Version / About。三处改动（Theme→Light、Playhead 开关→开、Downloads→Concat's mirror）
**杀进程重启后逐像素一致**（截图 16 与 13、17 与 09 的 MD5 相同），设置项保留成立；收尾已改回默认，
General 页与首次截图（01）再次 MD5 相同。

本轮不改代码、不重打包，`versionCode` 仍为 1000111。

## 二、八页逐页结果

| 页 | 内容（真机所见） | 证据 |
| --- | --- | --- |
| General | Language=English、Log level=Normal、Downloads=Automatic、Magnetic timeline 关、Playhead 关、Proxies 关、Remember layout 开、Draw on the GPU 开 | `01-general` |
| Appearance | Scale=System、Theme 分段（Dark/Light）、Accent 六色（Lime 选中）、Playhead 六色（Lime `#cbf53f`） | `02-appearance` |
| Shortcuts | 快捷键行表（Save=Ctrl+S、Import media=Ctrl+I、Export=Ctrl+E、Undo=Ctrl+Z …），行尾键帽，无搜索框，列表可滚 | `03-shortcuts` |
| Transcriber | 6 张模型卡：Tiny (English)/Tiny (Multilingual) 78 MB、Base (English)/Base (Multilingual) 148 MB、Small (English)/Small (Multilingual) 488 MB；全部 Download（沙箱模型被 r136 卸载清空）；底部 `1 installed · 0 MB on disk` | `04-transcriber` |
| Speech | Studio voice 1124 MB（Download）、Phone voice `In use` 0 MB（系统 TTS） | `05-speech` |
| Automation | Scripts and apps 关（`Off`）；Address `127.0.0.1:7420`；Token 空；New token 按钮 | `06-automation` |
| Version | `Concat 0.2.12`；Check for updates 失败（`api.github.com` DNS 不可达，平板无网）；Switch version 下拉 `No release from 0.2.5 is out yet.` + Install | `07-version` |
| About | `Concat 0.2.12`；System information：release / aarch64-unknown-linux-ohos / FemtoVG / OpenGL ES、Mali 920 `OpenGL ES 3.2 b312`、concat-engine + FFmpeg 8.1、Linux、8 threads、rustc 1.100.0；右上复制按钮 | `08-about` |

## 三、重启保留（唯一验收点）

1. Appearance → Theme 点 **Light**：整表立即变浅色，Playhead 色值标签 `#cbf53f → #4d7c0f`（`09-light`）。
2. General → **Playhead 开关打开**（`11-playhead-on`）；Downloads 下拉选 **Concat's mirror**（`13-downloads-hf`）。
3. `aa force-stop` → `aa start`：欢迎页即为浅色（`14-restart` 带 15 s HUD、`15-welcome-light` 干净），
   打开工程再进 Settings：General 与 Appearance 两页与重启前**逐字节相同**（16≡13、17≡09）。
4. 收尾恢复默认：Downloads→Automatic、Playhead→关、Theme→Dark；General 页与首图 01 **逐字节相同**
   （`22-general-restored`）。

## 四、Geometry（1000111 · 2880×1920）

设置面板左栏（x≈560 可点，行高 48 px 物理、58–59 px 间距）：

| 页 | y |
| --- | --- |
| General | 159 |
| Appearance | 218 |
| Shortcuts | 274 |
| Transcriber | 333 |
| Speech | 391 |
| Automation | 449 |
| Version | 507 |
| About | 566 |

右栏控件：分段按钮 Theme Light 中心 `(2061,288)`、Dark `(1237,288)`；开关 x=2371；
General 行 y：Magnetic 357 / Playhead 421 / Proxies 485 / Remember 547 / GPU 611；
Downloads 下拉 `(2291,288)`，弹层行高 **47 px 物理**（26 px 逻辑），首行中心 y≈356。
关闭 X `(2845,43)`。File 菜单 `(37,51)`，Settings 行 `(120,486)`。

## 五、发现（遗留，均未改代码）

1. **Downloads 下拉选项被截断**：弹层宽度只按「选项文字 + 59 px」算，没算 `details` 第二列，
   于是 `Concat's …`、`hf…`、`…` 三行认不出（`12-downloads-open`）。根因在
   `ui/primitives/select.slint` 的 `list-w`（`measure.preferred-width + 59px`）不含 details 宽度。
   属上游控件缺陷，桌面同样存在；修它要动 `.slint`（全链重编 ≈15 min），本轮不修。
2. **Transcriber 计数与磁盘不符**：`1 installed · 0 MB on disk`，六张卡全是 Download。
   r136 的 `bm uninstall` 清了 `whisper-models/`，但 `settings.json` 里的 installed 标记没跟着清。
3. **Version 页 Install 常亮**：下拉写着「没有可切换的版本」，右侧 Install 仍是强调色可点。
4. **Automation 打开可用**：开关后状态变 `Listening on 127.0.0.1:7420 · 0 connected`，
   地址与 Token 变为可编辑；New token 落日志 `settings Token new`（`18`、`19`）。
5. **截图工具**：`uitest screenCap -p` 本轮直接失败（`ScreenCap failed`，远端不落文件），
   改用 `snapshot_display -f /data/local/tmp/x.jpeg` 正常。以后一律用后者。
6. **HUD 15 s**：`UiProbe` 的调试 HUD 启动后 15 s 自动隐藏（`hudTimer`），期间截图会带绿字统计，
   等 15 s 再截即为干净产品视角。

## 六、证据

`port/testdata/r137/`：`00-state` 起始编辑器、`01-general` 起八页、`09-light`、`10-general-light`、
`11-playhead-on`、`12-downloads-open`、`13-downloads-hf`、`14-restart`（带 HUD）、`15-welcome-light`、
`16/17` 重启后两页、`18/19` Automation、`20` 下拉复开、`21` 回深色、`22-general-restored`。
