# Phase 5 · M3：坐标、滚动与边缘（r93）

> 2026-12-02 · WEB-W00（45P0225805000443，2880×1920，Maleoon 920 / Mali-G920）
> 包：`com.concutharmony.editor` versionCode **1000104** · HAP `EB260A74AF2F1E34…` · SO `AA2D3C0E…`（未变）
> 构建：只改 `AppScope/app.json5`，无 Rust / `.slint` 改动 → `hvigorw assembleHap` **17.3 s** · `hdc install -r` **21.2 s**
> 上一轮：docs/81（r92 `Theme.touch` 四处改动，未验收）

## 一、结论

| # | 事项 | 结果 | 证据 |
|---|---|---|---|
| 1 | r92「坐标不再命中」的定性 | **测量错误，不是输入路径回归**：`uitest` 坐标就是 2880×1920 截图的物理像素，逻辑 = 物理 / 1.816，原点 (0,0) 无状态栏偏移 | §二 |
| 2 | 片段点选 | 过：物理 `(450,1775)` 点中片段，`Ctrl+C` 读回 `copy_calls 0→1`、`clipboard_len=1`、`selection_count=1` | `r93-ui-02/03` |
| 3 | 手指滚动面板 | **检查器过**：选定片段后在字段右侧空白上拖，检查器整栏上移（区域哈希变化）；**设置页未验成**（结构性，见 §3.2） | `r93-ui-04` |
| 4 | 16px 边缘裁剪 | 过：右缘内侧 **20 物理 px（11 逻辑 px）** 起手 → 时长 6.0 → 3.301763、start 不变；片体 160 px 拖动 → start 0 → 4.350222、时长不变（鼠标 6px=11 物理，够不着这个落点） | `r93-trim-03/04` |
| 5 | 工具链 | `uitest uiInput drag` 在起点静止 ≈480 ms，被触层判成长按 → 右键；片段手势改用 `uitest uiInput swipe … 400` 才成 | docs/02 §七 |
| 6 | 出包 | versionCode 升 **1000104**，装上之后同一套判定再跑一遍 PASS——验收的就是机器上的这只包 | §五 |

## 二、坐标：r92 的四个「矛盾」逐个对上

`uitest screenCap` 给的是 **2880×1920 物理像素**；Read 工具显示的 1590×1059 是缩小后的视图，
r92 把那张视图上的读数当成了注入坐标。折算 `uiScale=1.816` 后：

| r92 的点击 | 物理 → 逻辑 | 实际落在哪 |
|---|---|---|
| `(450,1775)`（r90 用它选中片段） | 247.8, 977.4 | 时间线第三轨的片段体 ✔ |
| `(315,1149)` | 173.4, 633.1 | 预览画面中心，不是时间线 |
| `(2839,24)` | 1563.4, 13.2 | 标题条上沿；设置面板的 × 中心在 `(2839,49)`，差 25 px |
| `(517,254)` | 284.7, 139.9 | 欢迎页左栏空白——`bm clean -d` 之后本来就没有「最近工程」 |
| `(167,149)` | 92.0, 82.0 | 「新建工程」按钮 ✔（所以它“反而点开了”） |

这条规则固定下来：**`uitest` 的点击/拖动坐标 = 截图的物理像素（2880×1920）**，不是阅读视图的
1590×1059；逻辑坐标 = 物理 / 1.816；窗口全屏，左上角就是 (0,0)。

本轮正面读数（同一进程）：

```
tap 450,1775   → log: phase=Started/Ended x=450.00 y=1775.00 fingers 1→0
Ctrl+C         → copy_calls 0→1  clipboard_len=1  selection_count=1  clip_count=1
HUD            → input_dropped_down=0  active_touch_id=-1
```

## 三、手指滚动

### 3.1 检查器：过

选定片段后检查器是 Video 的 Basic / Transform / Canvas / Blend / Stabilize / Remove background…
八节，内容比窗口高。在字段右侧的**空白**（物理 `2700,1750`）按下，上拖 800 px 到 `2700,950`：

- 区域 `(2240,350)-(2840,1900)` 的 SHA256 前 12 位 `9D101FFC4332` → `6FFC1F7BD24B`；
- 截图可见：拖动前最后一节停在 `Chroma key` 的标题，拖动后 `Remove background / Auto removal /
  Subject` 进入视野——整栏内容上移，不是某一行的状态变化。

用的就是 `PaneScroll` 的默认 `finger: Theme.touch`，也就是 r92 那处改动本身。

### 3.2 设置页：未验成，原因是结构

`Ctrl+,` 打开设置 → 点 Shortcuts（物理 `600,288`）。这页是 30 个键位动作 + `Reset all`，
正好比一屏多一点，是设置里唯一溢出的长页。但：

- **行就是按钮**：从「Settings」行（y=380）按下上拖，行直接进入改键捕获（`Press a key…`，
  `r93-ui-07`），手势被行拿走；节头 `DialogSection.head` 也是 TouchArea，按钮同理。
- **滚动条不给响应**：拖滚动条（`2408,400→1000`）、点轨道（`2410,1800`）之后，页面逐像素不变
  （三张截图同一区域哈希一致）。

所以这页**没有惰性落点**可起手。它是上游布局性质，不是 `Theme.touch` 的问题；要验得先决定：
接受「拖滚动条」（本轮未见生效，还需确认是没溢出还是命中区不对），或给节与节之间留一条
不可交互的带（会改官方布局，须登记 §7.1）。→ 遗留 1。

## 四、16px 边缘：过

片段的右缘在物理 x≈575。起手点 `556`，在缘内侧 **20 物理 px ≈ 11 逻辑 px**：
鼠标路径的 6px（≈11 物理）够不着，触摸窗的 16px（≈29 物理）在窗内。

```
baseline            start 0        duration 6
swipe 556→456       start 0        duration 3.301763     ← 右缘被裁，起点没动
swipe 419→579       start 4.350222 duration 3.301763     ← 片体被移动，时长没动
```

第二刀是关键对照：落点离两缘各 58 px，同一条手路线只改 `start`、不改 `duration`，
说明「近缘 = 裁剪、片体 = 移动」的分界确实按 16px 在走。

手势坑：`uitest uiInput drag … 800` 会在起点静止约 480 ms，触层把它判成桌面的右键
（`concat-ohos/src/input.rs` 的 `HOLD_MS=480`、`HOLD_SLOP=20`）——首跑弹出的是片段右键菜单，
时长仍是 6.0。改用 `uitest uiInput swipe … 400` 后两刀都成。已记入 docs/02 §七。

## 五、真机

```
hap:     17.3 s → 422,424,509 B (EB260A74AF2F1E34…)
install: 21.2 s → bm dump versionCode 1000104
open:    late_open_calls=1 late_open_done=1 late_open_fails=0 clip_count=1
tap:     selection_count=1 clipboard_len=1 copy_calls=1
scroll:  inspector crop 9D101FFC4332 → 6FFC1F7BD24B
save:    clips=1 start=0.0 duration=6.0（files/picked/r78proj/concat.json）
alive:   pid 28889；input_dropped_down=0 active_touch_id=-1
```

顺序是：升 versionCode → 构建 → 安装 → **在装好的 1000104 上再跑一遍** `keyboard93.ps1 -Mode ui`，
PASS 的就是机器上这只包，不是构建目录里的临时产物。

## 六、构建

| 产物 | 大小 | SHA256 |
|---|---|---|
| `libconcat_ohos.so`（未重编） | 234,473,416 B | `AA2D3C0EC64A8B8FD837458A165B1FC8D20DCA90444858F059FEDB327F14EDF9` |
| `entry-default-signed.hap` | 422,424,509 B | `EB260A74AF2F1E3461459DE8619F283297C54BE3EA51E1E9E41DEAB6897441F2` |

只改 `app.json5`：hvigor 24 个任务里 9 个 up-to-date，17.3 s；没有触发 cargo，也没有触发
Slint 代码生成。上一轮 17m09s 的代价来自 `.slint`，这次没有。

## 七、遗留（按优先级）

1. **设置/导出面板的手指滚动**：唯一的溢出页没有惰性落点；先加 `PaneScroll.overflow` 与
   滚动条命中的探针，分清「本来就没溢出」还是「手够不着」，再决定要不要留一条非交互带（需登记）。
2. 截图判定一律裁掉 HUD（物理 y<340）；整图哈希在 r92 骗过一次，本轮改成指定矩形并已生效。
3. `Theme.touch` 在 OHOS PC（有鼠标）上也恒 true——docs/81 遗留 4，未变。
4. M3 还剩：吸附/磁性/联动、band 选择、淡入淡出、音量线、转场、关键帧钻石、VU、轨道头、
   多时间线 tabs、缩放/滚动、拖入素材、右键/长按菜单已过、复制粘贴已过、撤销重做。

## 八、脚本与证据

`port/tools/keyboard93.ps1`（UTF-8 BOM）：

| 模式 | 做什么 | 判定 |
|---|---|---|
| `ui` | 清数据 → Ctrl+O 开工程 → 点片段 → Ctrl+C → 检查器拖动 → Ctrl+, 进 Shortcuts → × 关闭 → Ctrl+S 读回 | `clipboard_len=1`、检查器区域哈希变化、`clips=1 start=0 duration=6`、无掉指/丢事件 |
| `trim` | 清数据 → 开工程 → 点片段 → 右缘 swipe → Ctrl+S → 片体 swipe → Ctrl+S | `duration` 变小而 `start` 不变，随后 `start` 变大而 `duration` 不变 |

证据：`port/testdata/r93/`（`r93-ui-0{1..8}`、`r93-trim-0{1..4}`、`r93-ui-summary.txt`、
`r93-trim-summary.txt`、两份 transcript；`r93-now.png` 与 `crop-*` 是排查坐标/按钮位置用的临时图）。
