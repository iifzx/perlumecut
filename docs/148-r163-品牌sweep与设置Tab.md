# r163 — 品牌 sweep 与设置次要按钮 Tab 走查

日期：2026-12-09　前置：docs/147（r162 M3-b2/M3-c）
范围：Rust 品牌常量 + `projects/entry` 文案；`surface`/Slint 布局未动。

## 一、目标

收 docs/147 §六 的前两项：

1. 品牌 sweep：关于页「应用程序 Concat 0.2.12」、新建项目默认目录 `Desktop/Concat`、
   启动失败对话框与窗口标题统一到 PerlumeCut；
2. 设置次要按钮逐页 Tab 走查（模型 / 自动化 / 版本）。

## 二、改动

### 1. Rust

| 位置 | 改动 |
| --- | --- |
| `crates/concat/src/sysinfo.rs:87` | `format!("Concat {}", …)` → `format!("PerlumeCut {}", …)` |
| `crates/concat/src/panes/start.rs` | 新增 `const PROJECT_FOLDER: &str = "PerlumeCut"`；`location_on()` 的 android / ios / desk / `Desktop` 四条分支全部改用它（原来是散落的 `"Concat"` 字面量），单测期望同步 |
| `crates/concat/src/studio.rs:3800` | 默认目录单测 `Desktop/Concat` → `Desktop/PerlumeCut` |
| `crates/concat/src/platform.rs` | 启动失败对话框标题与正文 `Concat could not start` → `PerlumeCut …` |

`concat-engine`（引擎行）、A2A agent 名（`concat-host/route.rs`）、MCP `title`（`concat-mcp/protocol.rs`）
**故意不改**：前两者是引擎/协议标识，第三方脚本与客户端按名字对接，改了反而破坏兼容。

### 2. ArkTS

- `common/Recorder.ets:116`：麦克风权限提示「允许 Concat 使用麦克风」→「允许 PerlumeCut 使用麦克风」；
- `pages/UiProbe.ets:1171`：后台转码通知「点按回到 Concat / 打开 Concat 查看原因」→ PerlumeCut；
- `pages/Index.ets`、`pages/Player.ets` 的「engine = jub0t/Concat 移植」保留（AGPL 归属声明）。

### 3. 引擎与包

`cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos` → **8 min 24 s**
（`.workbuddy/rust-r163.log`，23 条既有 warning，无 error）；SO 232,703,552 B →
`projects/prebuilt/libconcat_ohos.so`；HAP 重建 21.2 s（`.workbuddy/hap-r163a.log`）。

## 三、真机验证（`port/testdata/r162/`，设备 WEB-W00 2880×1920）

| 项 | 结果 |
| --- | --- |
| 关于页品牌 | `brand-about.jpeg`：系统信息「应用程序 **PerlumeCut 0.2.12**」 |
| SO 字面量 | `libconcat_ohos.so` 内 `Desktop/Concat` 出现 **0** 次（旧版是单一字面量），`PerlumeCut` 951 次 |
| 模型页次要按钮 | `m-10..m-12` 逐帧差异框沿「导入」按钮列下移（第 4/5/6 张卡片），6 个按钮全部可 Tab |
| 版本页按钮 | r162 `v-tab10.jpeg` 已验：Select → 「检查更新」，禁用的「安装」被跳过 |
| 页签 | 8 次 Tab 走完 7 个页签（`v-tab8.jpeg` 落「关于」） |
| 自动化页 | `repro-auto.jpeg`：开关 / host / port / token / 「显示令牌 / 复制令牌 / 生成新令牌」；字段为 `TextInput`，Tab 后弹软键盘（与首页搜索一致） |

**表单位置仍显示 `…/files/Desktop/Concat`** —— 这是 `prefs.last_project_location`
（`start.rs:452`）记住了上次用过的目录（test1 就在 Concat 下），不是漏改。全新安装、或在
「位置」里重选一次后即落到 `Desktop/PerlumeCut`。

## 四、观察项：一次整窗空白

- 现象：设置 → 自动化页连续 Tab 后，窗口变成纯灰底，只剩 Slint 的
  `audio output unavailable…` toast（`snap1.jpeg`）；`aa force-stop` 后重启恢复（`rec1.jpeg`）。
- 排查：日志显示那一刻发生了一次**进程重启**（新 session `native home opened` 0.8 s 后正常）；
  用同样步骤（设置 → 自动化 → Tab×10）复现**失败**（`repro-auto.jpeg` 正常）。
- 结论：暂记观察项，怀疑点击落在「进程重启中」的窗口上（ArkUI 页面未挂载完 → 只剩 SURFACE）。
  另外 `files/crash/` 是 app 私有目录（`hdc shell` denied），hilog 只能看到
  `…-unclean.txt` 的数量；**`aa force-stop` 同样会留下 unclean 标记**，不能当作崩溃证据。

## 五、性能（顺带取的真机数）

- 冷启动到「窗口起来了 + 原生首页已铺」：**847 ms**（`start done in 847 ms · the window is up`，
  含 Slint/GL 初始化；docs/110 §9.3 的 800 ms 口径是「引擎未加载」，本项目走常驻 surface，
  时间已含引擎）。
- 浮层打开：**15–17 ms**（页面内 overlay，docs/140 实测；CustomDialog 同内容 360–383 ms）。

## 六、遗留

- 深色 `fgDim` 说明文字对比度：颜色来自 Slint `Theme` 全局（`shell.rs:837` 只做转发），
  要改 `.slint` → 全链重编 14–17 min，单开一轮做。
- 设置「语音识别」页有 6 张模型卡，Tab 顺序按卡片自上而下；卡片本身不可获焦，只有「导入」按钮可获焦。
- A2A agent 名 / MCP title 仍是 `Concat`（见上，按兼容保留）。

## 七、下一步

1. 深色 `fgDim` + 说明文字对比度（`.slint`，一次全链编）；
2. M3 收尾：无障碍朗读文本（`accessibilityText` 覆盖面）、回退演练（`shellMode=slint`）；
3. 空白窗口的观察项：若再出现，先看 `files/crash/` 是否有真报告（需在 App 内加「导出崩溃报告」）。
