# Phase 5 · M3：手指驱动桌面壳（r92，未验收）

> 2026-12-02 · WEB-W00（45P0225805000443，2880×1920，Maleoon 920 / Mali-G920）
> 包：`com.concutharmony.editor` versionCode **1000103**（未递增）· HAP `6F7C0459…` · SO `AA2D3C0E…`
> 构建：`cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos` **17m09s**（改了 `.slint`，全链重编）· `hvigorw assembleHap` 15.5s · `hdc install -r` 20.4s
> 上一轮：docs/80（r90/r91 单 GL 设备、多点触摸、长按 = 右键）

## 一、结论

| # | 事项 | 结果 | 证据 |
|---|---|---|---|
| 1 | 桌面壳认“手指” | `Theme.touch` 由 `platform` 侧置位（OHOS 恒 true），`PaneScroll` 与 `Lanes.edge-grab` 读它 | §2.1–§2.3 |
| 2 | 手指滚动面板 | **未验收**：本包上测量用的点击坐标失效（同一坐标 r90 能选中片段，本包不生效），Settings 只有 5 行不溢出也没得滚 | §五 遗留 1–2 |
| 3 | 主流程未被改坏 | 冷启动 → Ctrl+O 打开单片段工程 → Ctrl+S 保存 → 读回 `clips=1 start=0.0 duration=6.0`，进程存活 | §三 |
| 4 | 官方资产 | 4 个 `.slint` 有 5 处改动，**首次打破零改写**，已在 §7.1 登记（#7） | §2.4 |
| 5 | 构建代价 | 改 `.slint` 触发 Slint 代码生成 + 全部 crate 重编：17m09s（平时增量 13–17s） | §四 |

**这一轮没有拿到“手指滚动”的正面证据，按付先生 2026-12-01 的口径，本项记为“已上机、待验收”，不算通过。**

## 二、改动

### 2.1 一个“这是手指窗口”的开关

桌面壳此前把“手指”写死在手机壳里：`ui/phone/editor.slint` 给 `Lanes` 传 `finger: true`，
而桌面路径一根手指都不认——`PaneScroll.finger` 默认 false、`Lanes.edge-grab` 只有 6px。
平板上没有滚轮，媒体库/检查器/设置页因此**完全滚不动**；片段边缘 6px 的手指也够不着。

新增一个主题级开关（`ui/theme/theme.slint`，与 `ok-first` 同一处、同一写法）：

```slint
/// The window is driven by a finger, not a pointer: a tablet, or a
/// HarmonyOS PC with a touchscreen. …
in-out property <bool> touch: false;
```

`concat/src/lib.rs` 在 `set_ok_first` 旁边置位：

```rust
app.global::<Theme>().set_touch(cfg!(concat_ohos));
```

“手指”从此是**输入的性质**，不是版式的性质：`App.phone` 仍是 false，窄窗口仍走桌面壳。

### 2.2 面板用手指拖

`ui/workspace/pane.slint`（`PaneScroll`，媒体库/检查器/视图切换器/设置/导出都用它）：

```slint
in property <bool> finger: Theme.touch;   // 原：in property <bool> finger;
```

`ui/dialogs/settings.slint`、`ui/dialogs/export.slint` 原来显式写 `finger: root.phone`（OHOS 恒 false），
改成 `finger: root.phone || Theme.touch;`。

### 2.3 片段边缘给手指留位置

`ui/timeline/lanes.slint`：

```slint
in property <length> edge-grab: Theme.touch ? 16px : 6px;   // 原：6px
```

16px 逻辑 ≈ 29 物理像素，是手指能稳定命中的最小宽度；鼠标路径仍是 6px，两端手感不变。

### 2.4 与“官方零改写”的关系

前 45 轮官方 `ui/` 一直 260 文件零 diff。这一轮必然要动 UI：上游把“手指”这件事只长在手机壳里，
桌面壳没有对应的钩子，Rust 侧无法把 `finger` 传进不导出的内部组件。按 docs/50 §七 第 1 条的
“§7.1 登记的必要偏差用最小补丁”，已登记为 **#7**：

| # | 偏差 | 原因 | 回归方式 |
|---|---|---|---|
| 7 | `Theme.touch`（4 文件 5 处）：`PaneScroll.finger` 默认值、设置/导出面板的 `finger`、`Lanes.edge-grab` 16px | 平板没有滚轮；上游只在手机壳里认手指 | 本文件 §三 + `keyboard92.ps1`，截图与鼠标路径对照 |

上游升级时按 `patches/ohos/` 的顺序重放；如果上游自己给桌面壳加了同类开关（`Theme.touch` 或等价物），
这 5 处直接退回默认值即可。

## 三、真机

```
verify: cargo 17m09s → SO 234,473,416 B (AA2D3C0E…)
hap:    15.5s → 422,424,508 B (6F7C0459…)
install: 20.4s
open:   late_open_calls=1 late_open_done=1 late_open_fails=0 clip_count=1
save:   clips=1 start=0.0 duration=6.0（`files/picked/r78proj/concat.json`）
alive:  pid 59020，无崩溃报告
```

冷启动 → Ctrl+O（系统选择器选 `r78proj`）→ 工程打开（1 片段 / 6 s / 1280×720）→ Ctrl+S → 读回清单，
值未变。`Theme.touch=true` 后这条主流程没有出现新的输入错误（`input_errors=0`、`active_touch_id=-1`）。

## 四、构建

| 产物 | 大小 | SHA256 |
|---|---|---|
| `libconcat_ohos.so` | 234,473,416 B | `AA2D3C0EC64A8B8FD837458A165B1FC8D20DCA90444858F059FEDB327F14EDF9` |
| `entry-default-signed.hap` | 422,424,508 B | `6F7C0459B53644A776F9FB9EAD6E05DDE4A6CCB530E46119FECA9598B1EBD9AF` |

> 两个哈希都是实测（`sha256sum`），复验命令：`sha256sum projects/prebuilt/libconcat_ohos.so projects/entry/build/default/outputs/default/entry-default-signed.hap`。

改 `.slint` 的代价要记住：`quick` profile 下 Slint 编译器重跑，`concat`/`concat-host`/`concat-ohos`
全部重编，17m09s；只改 Rust 时仍是 13–17s 增量。以后凡是“能只在 Rust 做”的事，不要动 UI。

## 五、遗留（按优先级）

1. **输入坐标映射要重定**：本包上 `uitest uiInput` 的物理坐标不再命中——
   片段中心 `(315,1149)` 点不选中（r90 同工程 `(450,1775)` 能选中）、设置面板的 × `(2839,24)`
   点不关、欢迎页最近工程卡 `(517,254)` 点不开，而 `(167,149)` 却点开了“新建工程”。
   三个现象互相矛盾，说明**不是简单缩放**，要先读回 HUD 的 `input_*` 与 `dx/dy` 逐点校准，
   把物理→逻辑的换算（含状态栏/左上原点偏移）固定下来再谈验收。**下一轮第一件事。**
2. 手指滚动本身未取证：Settings 打开的 General 页只有 5 行，本来就不溢出；
   要验滚动必须选长页（Media / Recording）或“选中片段后的检查器”。
3. 片段边缘 16px 未验：同上，被坐标问题挡住。
4. `Theme.touch` 在 OHOS PC（有鼠标）上也是 true，鼠标在标签上拖动会滚面板。
   真机只有平板，暂按“PC 也触摸优先”处理；若要区分，需要在 ArkUI 侧按事件源动态置位。
5. `versionCode` 没递增（仍 1000103）：本轮没有功能验收通过，等坐标修好、触摸滚动过一遍再出 1000104。

## 六、脚本

`port/tools/keyboard92.ps1`（UTF-8 BOM）：

| 模式 | 做什么 | 判定 |
|---|---|---|
| `probe` | 清数据 → Ctrl+O 开工程 → 截图 | 工程打开、进程存活 |
| `scroll` | 选片段 → Ctrl+S 读回 → 检查器拖动 → Ctrl+, 设置拖动 | 读回 `clips=1`、两张前后截图不同、进程存活 |

`ShotDiff` 用 SHA256 比较前后截图——**这次它骗了我们**：HUD 顶部那段滚动日志每秒都在变，
哈希必然不同，`inspector_changed=True` / `settings_changed=True` 实际什么都没证明。
下一轮改成比较**指定矩形区域**（裁掉 HUD），或直接读 `PaneScroll` 的偏移量探针。

证据：`port/testdata/r92/`（`r92-scroll-0{1..5}`、`r92-probe-0{1,2}`、summary、log；排查坐标的临时全分辨率截图已删，只留结论在 §五 遗留 1）。
