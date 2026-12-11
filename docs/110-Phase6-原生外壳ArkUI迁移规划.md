# Phase 6：原生外壳迁 ArkUI 规划（HarmonyOS 7 / API 26）

> 状态（2026-12-09）：M0 已验；M1 首版、M1-b 四页原生、M2-a 原生首页、M2-b 原生顶栏已落；
> M3 进行中（b 44vp/焦点、b2 侧栏焦点、c 字号层级与 200%、深色复验已收，见 docs/146、docs/147）。
> `surface.setFrame` 经 r162 定案**不做**（顶栏固定 48vp，SURFACE 满屏 + Slint 静态预留已稳）。  
> **M0 已验（2026-12-09，见 `docs/140`）**：层级/点击/焦点/IME/系统材质均通过；`CustomDialog` 子窗
> 打开约 360–383 ms，同内容页面内 overlay 打开 15–17 ms，`backdropBlur` 也能取到 XComponent。
> M1 主壳的设置/文档/报告/导出按 `docs/140` §四改用**页面内 overlay**，`CustomDialog` 只留给
> 确认/警告类小框。  
> **M1 首版（`docs/141`）**：原生设置/文档/报告 + `shellMode=hybrid` 已真机跑通；设置里的
> 通用/外观/版本/关于为原生，快捷键/语音识别/语音/自动化暂时一键回退 Slint 同页。  
> **M1-b（`docs/142`）**：快捷键/语音识别/语音/自动化四页原生，内嵌取色器、卡片 `Thin` 材质、
> 进出场动画；设备上仍 7 页（`SPEECH_UI=false` 去掉语音）。  
> **M2-a（`docs/143`）**：原生首页 + 最近工程网格 + 搜索/排序 + 新建表单 + 卡片菜单 +
> 工程打开/关闭过渡；Slint 启动页与标题条由 `native-home` 门控。  
> **M2-b（`docs/144`）**：原生编辑器顶栏（工程名/保存状态、File/Edit/View、添加面板、设置、导出入口），
> 菜单模型由 Rust `menu_rows/menu_action` 一次下发，enabled/checked 与 Slint 一致；Slint 浮层
> `blocked` 阻断顶栏；桌面「退出」不进平板菜单。`surface.setFrame` 未按字面做，改为 SURFACE 满屏、
> Slint 内静态预留 48vp（`native-chrome-height` + 11 处 inset）；普通状态下系统返回键仍缩窗，留 M3。  
> 日期：2026-12-08  
> 目标：把 **home、应用级菜单/标题栏、设置/文档/报告外壳** 迁到 ArkTS + ArkUI；编辑器工作区继续由 XComponent 承载 Slint，不重写时间线、媒体库、检查器等编辑器内部 UI。  
> 约束：只做规划，本文件不改任何源码、不触发构建。

---

## 1. 结论先行

这条路可行，而且比“继续在 Slint 里补圆角”更彻底：原生壳能拿到系统级材质、原生控件状态、无障碍、键盘/焦点和更干净的合成。但它不是“把 Slint 换掉”，而是**双栈外壳**：

- **ArkUI 原生壳**：home、应用级标题栏与菜单、设置/文档/报告浮层、新建工程表单、全局 Toast/确认框。
- **XComponent + Slint**：编辑器工作区原样保留，包含画布、时间线、媒体库、检查器、编辑器内部右键菜单。
- **Rust 仍是唯一状态源**：工程、偏好、设置、菜单命令、i18n、主题都由 Rust 持有；ArkTS 只做呈现和意图回传。
- **一个常驻 XComponent** 优先：原生 home 覆盖在它上面，进入工程时揭开；被浮层盖住时暂停 Slint 渲染，避免后台空转。
- **特性开关**：`slint` / `hybrid` / `native` 三档，native 出问题可随时回退，不做大爆炸替换。

**最大的不确定性**不是 ArkUI 会不会更好看，而是 **沉浸光感材质能不能采样到 XComponent 的 SURFACE 层**。这一点必须在 M0 用一天级样机验证；验证不过就退回“半透明压暗 + 不透明卡片”，不影响整体迁移。

---

## 2. 范围与边界

### 2.1 本规划纳入

| 模块 | 现状 | 迁移后 |
|---|---|---|
| Home | `start.slint`，`StartData` / `RecentProjectData` | 原生 ArkUI 首页：最近工程网格、搜索/排序、新建/打开、推广卡、文档/报告/GitHub 入口 |
| 应用级标题栏 | `title-bar.slint`，32px，自绘 | 原生顶栏：工程名、保存状态、File/Edit/View 菜单、Export、设置入口 |
| 应用级菜单 | Slint `MenuRow` / `ContextMenu` 的顶层菜单 | ArkUI `Menu` / `Navigation.menus`，菜单模型由 Rust 下发 |
| 设置 | `dialogs/settings.slint`，82KB，7 页、20 个分区 | 原生设置浮层：左侧页栏 + 右侧分组卡片；schema 驱动 |
| 文档 / 报告问题 | `dialogs/info.slint` | 原生浮层：章节选择、阅读卡、GitHub/邮箱卡、复制/打开链接 |
| 新建工程 | `dialogs/project.slint` / `start.slint` 内表单 | 原生表单浮层或 sheet |
| 全局弹层 | Slint `ToastLayer` / `ConfirmDialog` | 原生 Toast / 确认框（可分批） |

### 2.2 本规划不纳入（重要）

- **编辑器内部 UI 不迁**：时间线、媒体库、检查器、画布、拖拽、关键帧、编辑器内部右键菜单仍由 Slint 渲染。
- **“菜单”在本规划中定义为应用级菜单**（File/Edit/View 与全局命令），不是时间线/片段/媒体库的上下文菜单。若“菜单”指全部编辑器菜单，见附录 B，代价是另一个量级的工程，不建议与本期并行。
- **不重写 Rust 引擎**：解码、合成、导出、字幕、语音、模型下载等保持原样。
- **不把 3DGS、空间音频、Agent/A2A 纳入本期**；这些可作为后续独立特性评估。
- **不追求把 Slint 编辑器变成无障碍完整可读**：XComponent 内的自绘控件仍不具备原生语义；原生壳只改善外壳。

### 2.3 为什么不是“只把这三页原生化”

只迁三页也能做，但会出现：

- home/标题栏还是 Slint，原生浮层的字体、材质、按压反馈与外壳不一致；
- 菜单还在 Slint，原生设置里的“打开文档/报告”入口与顶层菜单两套；
- 原生浮层盖在 XComponent 上，但 Slint 顶栏仍露在下面，层级和焦点会打架。

所以本规划把 **home + 应用级菜单 + 设置外壳** 作为一个整体迁移，编辑器工作区保持 Slint。这是“壳原生化、芯不重写”的最小闭环。

---

## 3. 现状与约束

### 3.1 已有基础

- `projects/build-profile.json5`：`targetSdkVersion` / `compatibleSdkVersion` 均为 **26.0.0**，已经是 HarmonyOS 7（API 26）基线；本规划不需要先升 SDK。
- `projects/entry/src/main/module.json5`：`deviceTypes: ["tablet"]`，Stage 模型，EntryAbility，已有最近工程服务卡片 `RecentProjectsFormAbility`。
- `UiProbe.ets`：`Stack` + `XComponentType.SURFACE`，上面已经叠过导入进度、HUD、隐藏 IME 输入框——**原生叠层这条路已被现网代码验证过**，不是从零试。
- `concatOhos` NAPI 已有 picker、链接打开、分享、IME、导出、TTS 等回调；设置/文档的数据在 Rust，Slint 通过 `SettingsDialog` / `InfoDialog` 的属性与回调消费。
- `app.slint` 已列出设置的全部回调（语言、日志、主题、强调色、播放头、缩放、代理、布局记忆、GPU、磁性、下载源、服务器、检查更新、版本安装/取消、模型激活/下载/导入/取消/移除/打开链接/选文件等），这些就是原生设置的动作清单。
- `title-bar.slint` 是 32px 自绘条，带 File/Edit/View 菜单、面板选择、Export、设置入口；原生顶栏要接住这些命令，而不是复制一套编辑器工具栏。

### 3.2 关键约束

1. **XComponent 是 SURFACE**：它不在 ArkUI 的普通组件树里。原生浮层可以盖住它（已有先例），但系统材质/背景模糊能否采样到它，需要 M0 验证。
2. **软件渲染器**：当前 Slint 走 `SoftwareRenderer`（CPU 光栅化），这正是圆角方底、半高半径异常的来源；原生壳走系统合成，能绕开这些坑，但编辑器内部仍受原渲染器限制。
3. **双状态源风险**：设置/主题/语言如果 ArkTS 和 Rust 各存一份，必然漂移。必须 Rust 单一状态源，ArkTS 只做 view state。
4. **焦点与 IME**：Slint 现在靠一个隐藏的 ArkUI `TextInput` 承接输入法；原生浮层打开时必须把焦点从 XComponent 拿走，关闭后还回去，否则输入会落到后面的编辑器。
5. **渲染不能空转**：原生 home/设置盖住 XComponent 时，Slint 仍在出帧会白烧 CPU/电。需要 `surface.setVisible(false)` / `pause` 一类接口。
6. **字体**：Slint 侧打包 Hanken Grotesk 静态字重；原生壳若用系统 HarmonyOS Sans，会和编辑器内字体不同。需要一次字体决策（见 6.3）。
7. **单进程、双 UI 栈**：ArkTS 主线程 + Rust/Slint 线程模型要明确；NAPI 回调必须回主线程，不能从渲染线程直接碰 ArkUI。

---

## 4. 目标架构

```
┌──────────────────────────────────────────────────────────────┐
│ ArkUI Shell (V2 状态管理)                                     │
│  ├─ HomeLayer（原生，覆盖全屏；可暂停下面的编辑器）           │
│  ├─ EditorChrome（原生顶栏 + 应用级菜单 + Export/设置入口）   │
│  ├─ Overlays（设置 / 文档 / 报告 / 新建工程，原生 CustomDialog）│
│  └─ Toast / Confirm / 进度                                    │
│                                                              │
│  ┌────────────────────────────────────────────────────────┐  │
│  │ XComponent (SURFACE) → libconcat_ohos.so → Slint 编辑器 │  │
│  │ 画布 / 时间线 / 媒体库 / 检查器 / 编辑器内部菜单          │  │
│  └────────────────────────────────────────────────────────┘  │
└───────────────────────────┬──────────────────────────────────┘
                            │ ShellBridge (NAPI)
┌───────────────────────────▼──────────────────────────────────┐
│ Rust：ShellService + EditorService                            │
│  - Preferences / Settings 单一状态源                          │
│  - ShellSnapshot（home/editor/menus/settings/docs 的 JSON）    │
│  - CommandRegistry（应用级菜单/动作，enabled/checked）         │
│  - i18n / 主题 token / 系统信息                                │
│  - 工程打开/关闭、导出、模型下载等既有服务                     │
└──────────────────────────────────────────────────────────────┘
```

### 4.1 进程与线程

- ArkTS 主线程：ArkUI 页面、浮层、动画、原生控件。
- Rust `ShellService`：尽量不依赖 Slint，负责 prefs/settings、菜单模型、home 数据、i18n；可在主线程同步返回小快照。
- Rust `EditorService`：现有 Slint/引擎，XComponent 创建后启动；重活继续在既有工作线程。
- NAPI 规则：
  - ArkTS → Rust：短调用 + `Promise`；不要在 UI 线程做长任务。
  - Rust → ArkTS：统一 `onShellEvent` 回调，内部用 UI 任务派发器切回主线程；禁止在 Slint 渲染线程直接调 ArkTS。
- 所有事件带 `seq`，ArkTS 丢弃过期 patch；动作幂等，重复点击不重复执行。

### 4.2 一个 XComponent 还是两个

推荐 **一个常驻 XComponent**：

- App 启动时先出原生 home；XComponent 延迟创建（首帧后再预热，或首次打开工程时创建）。
- 打开工程：Rust 加载工程，原生 home 淡出，原生 EditorChrome 出现；XComponent 在顶栏下方，按 `x/y/w/h` 排版。
- 关闭工程：Rust 保存并卸载工程，原生 home 回来；XComponent 可保留空白 surface 或销毁。保留可让下次打开更快，但占内存；M0 量一下再定。
- 浮层打开：`surface.setVisible(false)` 暂停渲染；关闭后恢复，并 `surface.setFocus(true)`。
- 好处：不破坏现有 Slint 窗口生命周期；不因页面路由反复重建 EGL/surface；设置浮层随时可开。

**备选**：home/editor 用 `Navigation` 两个 destination，进入编辑器才创建 XComponent。更“原生页面”，但每次关闭工程要销毁 surface，引擎/工程状态要重新装载；不作为首选，M0 若发现常驻 surface 的内存不可接受再切换。

### 4.3 状态归属

| 状态 | 归属 | 说明 |
|---|---|---|
| 工程、时间线、素材、导出 | Rust | 不变 |
| 设置/偏好/主题/语言 | Rust `Preferences` | 原生与 Slint 共用；原生改动 → Rust → 回推 Slint |
| 菜单可用/勾选 | Rust `CommandRegistry` | 由工程状态计算，原生只渲染 |
| home 最近工程 | ArkTS `RecentProjects` 缓存 + Rust 校正 | 冷启动先读 `recents.json`，Rust 起来后 patch；海报路径由 Rust 提供 |
| 当前页、滚动、输入草稿 | ArkTS `@Local` | 临时 view state，不回写 Rust 除非提交 |
| 浮层开关 | ArkTS `@Local` | 由原生命令/事件控制；关闭时通知 Rust |

**原则：Rust 是唯一事实源；ArkTS 不持久化设置，不自己推导菜单 enabled。**

---

## 5. 页面与组件设计

### 5.1 Home

- 全屏原生页面，顶部品牌/标题 + 最近工程搜索/排序；下面 `WaterFlow` 或响应式 `Grid`：
  - 工程卡：16px 圆角、封面图/胶片占位、名称、`1920 × 1080`、`2 小时前`、时长胶囊、缺失素材角标。
  - 卡右键/长按：打开、在文件管理器显示、从列表移除。
  - 空状态：新建/打开两个主按钮。
- 新建工程：原生 `CustomDialog` 或半模态；名称、位置（系统 picker）、画幅/尺寸/帧率分段、Custom 宽高帧率、画布色、创建中/错误。数据映射 `StartData`。
- 打开工程：复用既有 picker 回调；成功后 `project.open(path)`。
- 推广卡/文档/报告/GitHub：原生卡与链接；不再走 Slint 的 `Links.desk`。
- 海报：Rust 生成/缓存到 `posterPath`，原生 `Image` 读文件；没有就胶片占位。不要在 ArkTS 里重新解码视频。
- 拖入文件：原生 `onDrop` 接住，转成 `dropped` 列表交给 Rust；与现有拖放语义对齐。

### 5.2 应用级标题栏与菜单

- 原生顶栏 48vp（触屏），内容：工程名、保存状态、File/Edit/View、Export、设置。
- 菜单用 ArkUI `Menu`（`bindMenu`）或 `Navigation.menus`；菜单项由 Rust `MenuModel` 下发：
  - `id`、`label`（Rust i18n）、`shortcut`、`enabled`、`checked`、`separator`、`children`。
  - 点击只回传 `menu.dispatch(id)`；Rust 执行命令并回推新菜单模型。
- 原生菜单可吃 `menuSystemMaterial`（Select/菜单类支持沉浸光感）；顶栏本身是否能用材质取决于它是否放在 `Navigation`/`NavDestination` 标题栏，见 6.1。
- 快捷键：原生 `onKeyEvent` 捕获应用级快捷键；编辑器内部快捷键仍由 Slint 处理。两边用同一份 `CommandRegistry` 的 shortcut 字符串，避免冲突；原生只拦截有焦点的壳层菜单。
- Export：原生按钮触发既有导出流程；导出进度可先留在 Slint，后续可接闪控窗。
- 窗口控制/2in1：当前 tablet 全屏，不做窗口按钮；后续 PC/2in1 再评估 `WindowStage` 装饰。

### 5.3 设置

- 原生浮层：全屏 scrim + 居中卡片；宽 `min(980, 92%)`，高 `min(760, 88%)`，26px 圆角；左侧页栏（7 项）+ 右侧滚动内容。
- 页栏用 `List` + `@Local selected`；选中项绿色胶囊（accent-soft），图标 34px；窄宽时切换为“列表页 → 详情页”的 `Navigation` 结构。
- 内容 **schema 驱动**：Rust 下发 `pages[].sections[]`，ArkTS 按 `kind` 映射原生组件。

建议的 `kind`：

| kind | 用途 | 原生组件 |
|---|---|---|
| `switch` | 磁性时间线、代理、记住布局、GPU | `Toggle` + 44×26 |
| `select` | 语言、日志、缩放、版本 | `Select` + 胶囊 trigger，`menuSystemMaterial` |
| `segmented` | 主题（深/浅/系统） | `SegmentButton` 或自定义胶囊 |
| `button` | 检查更新、安装、取消、复制日志 | `Button`（primary/ghost/danger） |
| `download` | 下载源、地址、模型下载 | 自定义行 + `TextInput` + 进度 |
| `server` | 自动化服务器 host/port/token | 自定义表单 |
| `shortcuts` | 快捷键表 | 原生 `List` + 捕获弹层 |
| `models` | 语音/转写模型 | 列表卡 + 下载/导入/移除 |
| `system-facts` | 关于页系统信息 | 两列 `Text` + 复制 |
| `about-log` | 日志、版本、报告 | 滚动文本 + 复制/分享 |

- 动作：`settings.dispatch(actionId, payloadJson)`，Rust 执行后回 `settings.patch`。开关可乐观更新，失败回滚；文本输入在 `onSubmit`/失焦提交，不逐字往返。
- 复杂页（快捷键捕获、模型下载、服务器 token、版本安装）必须有 parity 清单；不能只迁“通用/外观”就宣布完成。
- 主题/语言变更：Rust 回推 `theme`/`locale` patch；原生壳与 Slint 同时更新，不重启。
- 版本页：Select + 安装按钮保持窄宽，不横向拉满；进度条原生 `Progress`。
- 设置从 home 或 editor 都能打开；数据来自 Rust `ShellService`，不要求编辑器已加载。

### 5.4 文档 / 报告

- 原生 `CustomDialog`：980×760（文档）/ 980×440（报告），26px 圆角，24px 标题，右上 36px 圆形关闭。
- 文档：章节 `Select` + 版本胶囊 + 阅读卡；正文来自 Rust `InfoData`；滚动用原生 `Scroll`，不要每段一个组件。
- 报告：GitHub/邮箱卡；复制用 `pasteboard`，打开链接用既有 `LinkOpener` 回调；不再有 Slint 软件渲染器的方底。
- 章节切换只回传 `docs.chapter(index)`；正文由 Rust 重新下发或本地缓存。
- 报告页的版本号、邮箱、仓库地址全部来自 Rust，不在 ArkTS 硬编码。

### 5.5 浮层通用行为

- 遮罩：半透明 scrim；**材质/模糊**按 M0 结果决定（见 6.1）。不支持时就是压暗，不硬上。
- 动画：进场 240ms 淡入 + 上浮 8px；退场 180ms；使用系统曲线/弹簧，尊重“减少动效”设置。
- 关闭：右上 X、点遮罩、系统返回；Esc/键盘返回。
- 焦点：打开时保存当前焦点，`focusControl` 到卡片首个可聚焦控件；关闭后还给 XComponent 或顶栏。
- IME：浮层内有输入时，原生 `TextInput` 自己接管；关闭时隐藏键盘并恢复 Slint 的隐藏输入框焦点。
- 尺寸：横屏 2880×1920 / 2560×1600 用居中窗；竖屏或窄宽用全宽/半模态；不写死像素。

---

## 6. HarmonyOS 7（API 26）特性适配

### 6.1 沉浸光感 / UIMaterial（必做，但按官方生效范围）

官方能力（API 26）：

- 应用级：`module.json5` 的 `metadata` 配 `ohos.arkui.UIMaterial.state`，值 `default` / `enable` / `disable`；仅 entry 模块生效。
- 组件级：通用属性 `systemMaterial`；弹窗 options 的 `systemMaterial`；Select 下拉的 `menuSystemMaterial`。
- 设备能力查询：`uiMaterial.isImmersiveMaterialSupported()`、`uiMaterial.getGlobalMaterialLevel()`；不支持时用普通背景/边框/阴影兜底。
- **生效范围很关键**：官方明确，除弹窗类（CustomDialog/AlertDialog/ActionSheet/菜单/Popup/半模态等）、`Slider`、`Toggle`、`Select` 外，其他普通组件只有在 `Navigation`/`NavDestination` 标题栏或底部 `TabBar`（`BarPosition.End`）里才生效。**不要给任意首页卡片/Column 直接加 `systemMaterial` 期待玻璃效果**。
- 沉浸光感耗 GPU；低算力设备/系统关闭时要降级，不要大面积铺。

本项目的用法：

| 位置 | 是否用材质 | 说明 |
|---|---|---|
| 设置/文档/报告 `CustomDialog` | 是 | 弹窗类支持；options 里设 `systemMaterial`，配 26px 圆角 |
| 应用级菜单 / Select 下拉 | 是 | `menuSystemMaterial`；菜单项用原生 `Menu` |
| Toggle / Slider | 是 | 开关、进度条可吃材质 |
| 顶栏 | 条件 | 只有当顶栏放在 `Navigation`/`NavDestination` 标题栏时才保证生效；否则用纯色/半透明，不硬上 |
| Home 卡片 | 否（默认） | 普通组件不在生效范围；用实色/渐变/细边框，保持图四的“白卡”而不是假玻璃 |
| XComponent 后面的编辑器 | 待验证 | SURFACE 是否被材质采样，M0 实测；不行就压暗或快照模糊 |

**M0 必测**：在 XComponent 上开一个带 `systemMaterial` 的 `CustomDialog`，确认：
1. 材质是否透出后面的编辑器；
2. 低算力/关闭系统材质时是否自动降级；
3. 打开浮层时 GPU/帧率/功耗；
4. 不支持时 `backgroundColor` 兜底是否正常。

### 6.2 V2 状态管理（必做）

- 新原生壳统一用 `@ComponentV2` / `@Local` / `@Param` / `@Event`；跨页共享用 `@ObservedV2` + `@Trace` 的 `ShellStore`。
- 现有 `UiProbe.ets` 是 V1 `@State`，不要在同一组件里混 V1/V2；把原生壳拆成独立 V2 组件，XComponent 宿主保持 V1 或单独桥接。
- `ShellStore` 持有：route、shellMode、theme、locale、project、menus、settings snapshot、overlay；网络/下载进度用 `@Trace` 字段。
- 避免大对象整树刷新：设置按 page/section patch，菜单按 id patch。

### 6.3 可变字体（必做，先验证系统字体）

- API 26 新增 `fontVariations([{ axis: 'wght', value: ... }])`，优先级高于 `fontWeight`；适合标题/选中态连续字重。
- 先验证 HarmonyOS Sans 是否支持 `wght` 轴；不支持就退回静态 `fontWeight`，不强行上。
- 字体决策：
  - **推荐**：原生壳用系统 HarmonyOS Sans，获得系统感和可变字重；品牌字 Hanken 只保留在 Logo/启动页。
  - 备选：注册 Hanken Grotesk 可变字体给原生壳，保证与 Slint 编辑器一致；但系统感弱，且要确认授权文件。
- 用法克制：标题 24 用 600–650；选中页签/大标题可 650；不要做逐帧字重动画，避免布局抖动。
- 中文字重轴要测；英文/数字可先享受，中文不支持就统一 `fontWeight`。

### 6.4 其他 HarmonyOS 7 能力

| 能力 | 本期 | 说明 |
|---|---|---|
| 应用快启 | 目标 | home 原生先出，编辑器引擎延迟加载；量冷启动首帧 |
| 互动卡片 | 可选 M4 | 最近工程卡已存在，可升级为可交互卡片（需 Form Kit 能力评估） |
| 闪控窗 | 可选 M4 | 导出进度/渲染状态常驻悬浮；需评估标准悬浮窗权限与用户体验 |
| 应用内分屏 / EasyGo | 可选 M4 | 平板多窗；当前单 XComponent 不适合拆内部面板，先不做 |
| 空间音频 | 否 | 属于音频能力，不是外壳迁移；另立需求 |
| Agent / A2A | 可选 M4 | 让小艺“打开最近工程/导出”是产品级能力，不是壳迁移 |
| 3DGS / 空间化 | 否 | 与本项目剪辑工作流无直接关系 |

### 6.5 响应式与设备

- 当前 `deviceTypes` 只有 tablet；本期先保 2880×1920、2560×1600 横屏。
- 用 `GridRow/GridCol` + 断点（sm/md/lg）做首页卡片列数、设置页栏宽度、浮层宽度。
- 窄宽（竖屏/分屏）设置改为“页列表 → 页详情”；文档浮层全宽；报告卡纵向堆叠。
- 2in1/PC 作为后续：再评估窗口装饰、鼠标 hover、右键菜单、键盘快捷键。

---

## 7. NAPI 契约（ShellBridge）

建议新增一个独立 NAPI 模块/命名空间，避免把现有 `concatOhos` 的编辑器接口继续膨胀。

### 7.1 方法

| 方法 | 方向 | 参数 | 返回 | 说明 |
|---|---|---|---|---|
| `shell.init()` | ArkTS → Rust | 无 | `ShellSnapshot` | App 启动调用；初始化 prefs/i18n/菜单；不加载编辑器 |
| `shell.getSnapshot(scope)` | ArkTS → Rust | `home/editor/settings/docs/report/menus` | JSON | 按需拉取；设置打开时拉 settings |
| `shell.dispatch(action, payloadJson)` | ArkTS → Rust | 动作 id + JSON | `Promise<ActionResult>` | 统一动作入口；幂等 |
| `shell.onEvent(cb)` | Rust → ArkTS | `ShellEvent { seq, type, patch }` | 取消函数 | 设置 patch、菜单 patch、工程状态、进度 |
| `surface.setFrame(x,y,w,h)` | ArkTS → Rust | vp 矩形 | void | 原生顶栏/安全区变化时同步给 Slint |
| `surface.setVisible(bool)` | ArkTS → Rust | bool | void | 浮层/home 盖住时暂停渲染 |
| `surface.setFocus(bool)` | ArkTS → Rust | bool | void | 浮层关闭后还焦点 |
| `project.open(path)` | ArkTS → Rust | 工程路径 | Promise | 打开并加载编辑器 |
| `project.close()` | ArkTS → Rust | 无 | Promise | 保存/关闭，回 home |
| `home.getRecents()` | ArkTS → Rust | 无 | `RecentProject[]` | 可选；ArkTS 也可先读 recents.json |
| `settings.getSnapshot()` | ArkTS → Rust | 无 | `SettingsSnapshot` | 设置专用，带 schemaVersion |
| `settings.dispatch(action, payload)` | ArkTS → Rust | 动作 | patch | 可由 `shell.dispatch` 统一 |
| `info.getSnapshot(page)` | ArkTS → Rust | 0/1 | `InfoSnapshot` | 文档/报告 |

现有 picker / link / share / IME / TTS / 导出回调继续复用，不重复造。

### 7.2 事件

```json
{
  "seq": 42,
  "type": "settings.patch",
  "patch": {
    "page": "general",
    "sections": [
      { "id": "magnetic", "value": true },
      { "id": "language", "value": 1 }
    ]
  }
}
```

事件类型建议：`project.opened` / `project.closed` / `project.saved`、`settings.patch`、`menus.patch`、`theme.patch`、`locale.patch`、`download.progress`、`install.progress`、`toast`、`error`。

### 7.3 规则

- `schemaVersion` 必须带；ArkTS 忽略未知字段，Rust 不假设 ArkTS 一定支持新 kind。
- 动作返回 `{ ok, error?: { code, message } }`；ArkTS 用原生 Toast 展示，不崩溃。
- 所有 Rust → ArkTS 回调切主线程；NAPI 调用不允许阻塞 UI 超过 16ms。
- 文本类动作（下载地址、服务器 host/port/token、工程名）由 ArkTS 本地维护草稿，提交时一次性回传；Rust 回 patch 时不要覆盖正在编辑的字段（带 `editingId` 忽略）。
- 失败回滚：开关乐观更新，`ActionResult` 失败时回到旧值并 Toast。

---

## 8. 实施阶段

### M0：可行性样机（1 周）

目标：只验证风险，不写产品代码。

- 在现有 XComponent 上叠一个原生 `CustomDialog`：scrim + 26px 卡片 + 关闭 + 一个 Toggle + 一个 Select。
- 验证：
  1. 层级：浮层完全盖住 XComponent，点击不穿透；
  2. 焦点：打开时 XComponent 失焦，IME 不落到编辑器；关闭后恢复；
  3. 渲染：打开时 `surface.setVisible(false)`，Slint 暂停；关闭恢复；
  4. 材质：`systemMaterial` 能否透出 XComponent；不支持时兜底；
  5. 性能：浮层打开/关闭帧率、GPU、内存；
  6. 尺寸：2880×1920 / 2560×1600 / 竖屏 3 组。
- 产出：一份《M0 结论 + 是否继续》记录；决定“一个常驻 surface”还是“路由重建”。
- **Go/No-Go**：只要叠层、焦点、暂停三条过，就可继续；材质不通过只影响视觉方案，不阻塞。

### M1：原生浮层三件套（2 周）

目标：先把设置/文档/报告换成原生，Slint home/editor 暂不动。

- `ShellService` 初始化 + `settings/docs/report` snapshot + dispatch。
- 原生 SettingsDialog（先通用/外观/版本，再快捷键/语音/自动化/关于）。
- 原生 DocsDialog / ReportDialog，复制/打开链接走系统能力。
- Slint 侧入口改为调用原生浮层；旧 `SettingsDialog`/`InfoDialog` 在 native 模式下不挂载。
- 特性开关：`shellMode = hybrid`。
- 验收：设置全部现有回调可用；主题/语言变更即时生效；文档章节/版本/复制/链接正确；IME/焦点无泄漏。

### M2：home + 顶栏 + 菜单 + 工程生命周期（3 周）

> **M2-a 已完成（2026-12-09，`docs/143`）**：原生首页（最近工程/搜索/排序/新建/打开/推广/链接/
> 海报）、新建工程表单、卡片菜单、工程 open/close 过渡、`native-home` 门控。
> **M2-b 已完成（2026-12-09，`docs/144`）**：原生顶栏（工程名/保存状态/File/Edit/View/添加面板/
> 设置/导出）、`menu_rows`+`menu_action` 菜单模型、`chrome.open/snapshot/close`、Slint 浮层
> `blocked`、菜单开时吞键。偏离：未做 `surface.setFrame`，改 Slint 内静态 48vp 预留；平板 File
> 菜单滤掉「退出」；普通状态返回键仍缩窗（M3）。

- 原生 HomeLayer：最近工程、搜索/排序、新建/打开、推广/链接；海报缓存。
- 原生顶栏：工程名/保存状态、File/Edit/View 菜单、Export、设置；`MenuModel` 由 Rust 下发。
- Slint 侧隐藏自绘标题栏/home（或置于 native 层下），XComponent 按顶栏下方排版；`surface.setFrame`。
- 工程 open/close：native home ↔ editor 的过渡；工程状态事件。
- XComponent 暂停/恢复、焦点归还、窗口尺寸变化。
- 特性开关：`shellMode = native`。
- 验收：home 所有入口可用；菜单 enabled/checked 与工程状态一致；关闭工程不丢保存；编辑器快捷键不被原生菜单抢走。

### M3：HarmonyOS 7 打磨与验收（2 周）

- `ohos.arkui.UIMaterial.state` 应用级开启；`CustomDialog`/菜单/Select/Toggle 材质；不支持设备兜底。
- V2 状态管理收口；可变字体（先验证 HarmonyOS Sans wght）。
- 深/浅色、字体缩放 1.0–2.0、中文/英文、2880×1920 / 2560×1600 / 竖屏。
- 无障碍：44×44 命中、焦点顺序、朗读文本、对比度。
- 性能：home 首帧、浮层打开、暂停渲染 CPU、内存；对比 Slint 基线。
- 回归：导出、保存、IME、键盘、拖放、最近工程卡片、服务卡片。
- 内部 dogfood + 回退演练。

### M4：可选系统能力（1–2 周，按优先级）

- 闪控窗：导出进度/渲染状态常驻；标准悬浮窗权限与交互评估。
- 互动卡片：最近工程卡升级；Form Kit 能力与刷新频率。
- 应用内分屏 / EasyGo：平板多窗场景。
- Agent/A2A：小艺打开最近工程/导出；Skill 定义与权限。
- 2in1/PC 适配：窗口装饰、鼠标 hover、右键菜单。

### 总量

- M0–M3：约 **8 周**（1 ArkTS + 1 Rust/NAPI + 0.5 设计/QA；含 1–2 周缓冲则 9–10 周）。
- 只做设置/文档/报告（不做 home/顶栏）：约 **4–5 周**。
- 编辑器内部 UI 也原生（附录 B）：再加 **10–14 周**，不建议同期。

---

## 9. 验收标准

### 9.1 功能 parity

- 设置：`app.slint` 里 SettingsDialog 的全部回调都有原生动作与验收用例；不能只覆盖通用/外观。
- 菜单：File/Edit/View 的菜单项、快捷键、enabled/checked 与 Slint 现状一致。
- Home：新建、打开、最近工程、搜索、排序、缺失标记、移除、文档/报告/GitHub 链接全部可用。
- 文档/报告：章节、版本、复制、打开链接、关闭、返回。
- 工程：打开/关闭/保存/导出/IME/键盘/拖放不回归。

### 9.2 视觉

- 浮层 26px 圆角、居中、scrim、36px 圆形关闭；设置左栏选中胶囊；卡片 16px；开关 44×26；Select 38px 胶囊。
- 没有软件渲染器的方底/方角；材质设备上有沉浸光感，无材质设备上实色兜底也完整。
- 深/浅色、中文/英文、200% 字体不截断、不重叠。

### 9.3 性能

- 原生 home 首帧 P90 < 800ms（引擎未加载）。
- 浮层打开 < 200ms；关闭 < 180ms；动画 60fps。
- 浮层/home 盖住时 Slint 暂停，空转 CPU < 5%（相对基线）。
- 内存增量 < 50MB；无 ANR/冻屏。

### 9.4 可访问性与输入

- 所有原生控件可聚焦、可朗读、有 44×44 命中区；键盘 Tab 顺序合理。
- 打开浮层时 IME 不落到 XComponent；关闭后焦点回到编辑器。
- 系统返回/ Esc 关闭浮层；不误关工程。

### 9.5 回退

- `shellMode=slint` 可完整回到当前 Slint 外壳；native 崩溃/材质异常时可一键回退。
- 回退不影响工程数据与设置。

---

## 10. 风险与对策

| 风险 | 概率/影响 | 对策 |
|---|---|---|
| 材质采样不到 XComponent | 高/中 | M0 实测；不行就压暗或快照模糊；不阻塞 |
| ArkTS/Rust 双状态漂移 | 高/高 | Rust 单一状态源；schema + patch；契约测试 |
| XComponent 焦点/IME 泄漏 | 高/高 | `surface.setFocus`；浮层开关统一封装；自动化用例 |
| 浮层盖住仍渲染，耗电 | 中/高 | `surface.setVisible` 暂停；M0 量 CPU |
| 海报/封面路径与权限 | 中/中 | Rust 输出 posterPath；原生 `Image` 读沙箱文件；缺失占位 |
| 设置 20 分区工作量大 | 高/高 | schema 驱动 + 分页迁移；先通用/外观/版本，再复杂页 |
| 菜单与编辑器快捷键冲突 | 中/高 | 同一 CommandRegistry；原生只拦壳层焦点；Slint 保留编辑器键 |
| 两套 UI 维护成本 | 中/中 | 特性开关 + parity 矩阵；M3 后删旧壳前先稳定 |
| 字体不一致 | 中/低 | 先 HarmonyOS Sans；品牌字只做 Logo；可变字体先验证 |
| 低端设备材质功耗 | 中/中 | `isImmersiveMaterialSupported` + `getGlobalMaterialLevel`；组件级关闭 |
| 构建/签名/CI 复杂 | 中/中 | 现有 hvigor 链路不变；新增 ArkTS 页面不改 Rust 构建；分阶段合入 |
| 无障碍只覆盖壳层 | 低/中 | 明确范围；编辑器内部后续再评估原生面板 |
| AGPL/上游分叉 | 低/低 | 原生壳放 `projects/entry`，Rust 修改加 SPDX；记录差异 |

---

## 11. 交付物

1. 本规划文档（本文件）。
2. M0 样机与结论记录（材质/焦点/暂停/性能）。
3. `ShellBridge` NAPI 契约与 schema 校验。
4. 原生 Home / EditorChrome / Settings / Docs / Report 页面。
5. Parity 矩阵（设置动作、菜单项、home 入口）。
6. 性能与无障碍测试报告。
7. 回退开关与发布说明。

---

## 12. 待确认问题

1. “菜单”是否只指应用级 File/Edit/View？若要把时间线/媒体库/检查器内部菜单也原生，需另立 Phase 7（附录 B）。
2. Home 封面图是否必须真实首帧？若必须，需要 Rust 海报缓存管线；若可接受胶片占位，M2 可更快。
3. 字体：原生壳用 HarmonyOS Sans（更系统）还是 Hanken Grotesk（更品牌一致）？
4. 材质不可采样 XComponent 时，是否接受“压暗 + 不透明卡片”，还是要求快照模糊（多一次截屏与性能成本）？
5. 是否要在本期做闪控窗/互动卡片，还是 M4 再说？
6. 是否保留 Slint home 作为长期 fallback，还是 M3 后删除？

---

## 附录 A：设置动作对照（分组）

| 分组 | 原生动作示例 | 现有 Rust/Slint 回调 |
|---|---|---|
| 通用 | 语言、日志级别、下载源/地址、磁性、播放头停止点、代理、记住布局、GPU | `settings-language-changed` / `log-level-changed` / `download-source-changed` / `download-base-edited` / `magnetic-changed` / `playhead-stops-changed` / `proxies-changed` / `remember-layout-changed` / `gpu-changed` |
| 外观 | 缩放、主题、强调色、强调色自定义、播放头颜色、播放头选色 | `scale-changed` / `theme-changed` / `accent-changed` / `accent-custom-changed` / `playhead-changed` / `playhead-chosen` |
| 快捷键 | 捕获、单项重置、全部重置 | `shortcut-capture` / `shortcut-reset` / `shortcut-reset-all` |
| 语音/模型 | 激活、下载、导入、取消、移除、打开链接、选文件 | `model-activated` / `model-download` / `model-imported` / `model-cancel` / `model-remove` / `model-open-link` / `model-choose-file` |
| 自动化 | 服务器开关、host、port、token、生成 token | `server-enabled-changed` / `server-host-edited` / `server-port-edited` / `server-token-edited` / `server-token-generated` |
| 版本 | 检查更新、选择版本、安装、取消 | `check-updates` / `version-chosen` / `install-version` / `install-cancel` |
| 关于 | 日志、系统信息、复制/分享 | `show-log` / `system-facts` / `system-report` |

> 原生实现时以 `app.slint` 的 SettingsDialog 回调为唯一清单，逐项打勾；不要凭印象补。

---

## 附录 B：如果编辑器内部 UI 也要原生

代价与边界：

- XComponent 会缩小为“预览画布”，时间线、媒体库、检查器、关键帧、拖拽、上下文菜单全部要在 ArkUI 重建。
- 需要新的时间线模型（轨道/片段/关键帧/转场/特效参数）、拖拽命中、虚拟化列表、波形、缩略图、剪贴板、键盘快捷键。
- 估算 10–14 周（不含本期壳），且会与 Slint 版长期双维护；不建议与 M0–M3 并行。
- 若只是“顶栏菜单原生、编辑器内部菜单仍 Slint”，就是本规划的范围，不需要附录 B。

---

## 参考

- HarmonyOS 7 新能力一览：https://developer.huawei.com/consumer/cn/features/
- 开启沉浸光感（生效范围、module.json5 配置）：https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/arkts-immersive-light-sense-enable
- @ohos.arkui.uiMaterial（API 26，能力查询/兜底）：https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-uimaterial/
- 沉浸光感变更说明（组件生效范围）：https://developer.huawei.com/consumer/cn/doc/harmonyos-releases/changelogs-for-all-apps-7003
- 可变字体 `fontVariations`（API 26）：https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/ts-basic-components-span
- HDS 与 uiMaterial 两条接入路线：https://developer.huawei.com/consumer/cn/blog/topic/03223943490543311
- 本地代码：`port/engine/crates/concat/ui/app.slint`、`start.slint`、`title-bar.slint`、`dialogs/settings.slint`、`dialogs/info.slint`、`port/engine/crates/i-slint-backend-ohos/src/lib.rs`、`projects/entry/src/main/ets/pages/UiProbe.ets`、`projects/build-profile.json5`、`projects/entry/src/main/module.json5`。
