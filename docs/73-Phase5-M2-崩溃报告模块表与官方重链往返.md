# 第七十七轮：崩溃报告模块表、picked 配额与官方重链往返（r84）

日期：2026-12-01
上一轮：`72-Phase5-M2-应用内崩溃兜底与失败回退GC删除.md`（r83）
验收条件：官方 `app.slint` 前端原样运行；官方 `ui/`、`locales/`、`cards/`、`text-presets/` 资产零改写；证据落盘。本轮接 docs/72 §五的 ⑪–⑬：崩溃报告摘要化（maps 模块表）+ `picked` 总量配额、官方重链往返、真实 1080p Mali 崩溃样本复跑。

## 一、结论先说

1. **崩溃报告从 589 KB 压到 100 KB，且仍能落到 Mali。** `crash.rs` 在信号处理器里流式解析 `/proc/self/maps`，只输出 `.so` 连续段的 `module start=… end=… span=… segs=… <path>` 模块表；真机受控 SIGSEGV 报告 **100,151 B / 885 模块**（r83 为 589,393 B / 4,824 行 maps，**-83%**）。二次启动摘要 `maps_lines=0 modules=885 mali=[module start=0x5a7b200000 … libmaleoon_v200.so]`，100 KB 的摘要照样能定位 r79 的 Mali 栈。
2. **完整 maps 变成手动开关。** `<filesDir>/crash/full-maps.flag` + NAPI `uiCrashFullMaps` + HUD“全 maps 开/关”；打开后报告 **684,917 B**、`maps=full`、`maps_lines=4816`，模块表仍在文件里，调试和日常两种形态都可用。
3. **`picked` 总量配额落地。** GC 第二段按目录 mtime 最久优先淘汰，直到总量 ≤ 4 GiB；`recents.json` 引用的工程副本永不参与。真机 4×1 MiB 夹具、quota=total−2 MiB：`picked gc scanned=5 removed=2 kept=3 failed=0 freed=2097152 legacy=0 quota=12592797 total_before=14689949 evicted=2 total_after=12592797`，最旧两份被删，`r78proj` 与后两份保留。
4. **官方重链往返首次点通。** 缺素材工程 `assets=4 copied=3` 打开后弹出官方 `Missing Media`；`Locate…` → 系统文件选择器 → 选 `d6.mp4` → `files picked=1 copied=1 bytes=46572`；工程自动保存为 `m4.path=…/files/imported/<ts>/d6.mp4`，对话框消失、Media 4 / Clips 4；Ctrl+W 重开后 d6 缩略图与时间线恢复渐变画面。
5. **1080p 样本 3 次复跑均未崩溃。** hd1/hd2/hd3 三次干净首开都是 `assets=1 copied=1 bytes=105907551`、13 条进度、`late_open_done=1`、进程存活；加上 r82 的 1 次，累计 4 次未复现 `onAbilityDied`。
6. 官方资产 260 文件零 diff；`ui-regress.ps1 -Suite keyboard84` PASS（`r84-all` 三场景 + 资产零 diff）。

## 二、实现

### 2.1 崩溃报告模块表（⑪a）

信号处理器仍只做 `open/read/write/close`：

```
/proc/self/maps
  → 8 KB 读缓冲，按 '\n' 切行，行缓冲 512 B（栈上，零分配）
  → 解析 start-end / perms / offset / dev / inode / path
  → 只留 .so / .so.N：地址升序、同一路径连续段合并
  → module start=0x… end=0x… span=… segs=… <path>
  → maps-summary modules=885 anon=128 special=791 other=640 other_span=139198464 lines=5047
```

- `.so` 过滤是体积的关键：r83 的 4,824 行里有 640 条 `/dev/*`、ashmem、参数段等非库映射，只计数不进表；平台 SDK 与 chipset 库仍全保留（`/system/lib64/platformsdk` 343 条、`/system/lib64` 265 条），native 栈不会因为过滤而失去落点。
- `scan()` 新增 `modules=`（`module ` 行计数）与 `mali=[…]`（第一行含 `maleoon` 的模块记录）；`head` 跳过 `module`/`maps-summary` 行，摘要重新回到 signal/pid/status。
- panic 路径用同一套规则（`summarize_maps`），不再贴整份 maps；完整 maps 只在 `FULL_MAPS` 打开时追加（panic 报告里带 `maps:` 段，信号报告直接续在模块表后）。
- 完整 maps 开关：install 时读 `<crash>/full-maps.flag` → `AtomicBool`；`uiCrashFullMaps(bool)` 写/删 flag 并返回状态；HUD 新增“全 maps 开/关”按钮。
- `uiTestCrash('segv')` 路径不变；写完报告复位信号再返回，真实故障仍由系统 cppcrash 接管。

### 2.2 picked 总量配额（⑪b）

`gcPickedCopies(quota = 4 GiB)` 分两段，顺序固定：

1. **旧命名迁移（r83 起）**：`picked/<name>-<≥10 位数字>` 且不在 `recents.json` → 删；失败只记 `picked gc keep`。
2. **总量配额（r84）**：其余目录算递归字节数（`treeBytes`），recents 引用目录加入保护集；候选按 `mtime` 升序（同 mtime 按名字）淘汰，直到 `total ≤ quota`。保护目录即使单独超配额也不删，只打 `over quota` 警告。

日志保留旧字段顺序（`scanned= removed= kept= failed= freed=`），追加 `legacy= quota= total_before= evicted= total_after=`；`removed` 是两段总删除数，`legacy` 只算旧命名。

HUD 新增“配额夹具”：造 4 个 1 MiB 目录 `r84q{a..d}-<ts>-x`（不以数字结尾，不会误入旧命名分支），用 `quota = 当前总量 − 2 MiB` 调一次 GC，验证“只淘汰最久的两份”。

### 2.3 官方重链往返（⑫）

不改代码：r78 装的 `FILES_PICKER` 已覆盖官方 `relink.rs` 的 `Locate`（`pick_files_then`）。流程：

```
缺素材工程打开 → 官方 RelinkPane open（Missing Media）
→ Locate… → platform_ohos::pick_files 阻塞等 ArkTS
→ 系统 DocumentViewPicker(FILE，多选) → 复制到 files/imported/<ts>/<name>
→ relink_in / located → UpdateMediaPath → 工程自动保存 → 对话框关闭
```

立即刷新时媒体库缩略图仍是旧图（官方 art 缓存按 media 缓存，路径变更不主动失效）；Ctrl+W 重开工程即恢复。属于官方缓存行为，不影响播放与保存。

### 2.4 改哪些文件

| 文件 | 改动 |
|---|---|
| `port/engine/crates/concat-ohos/src/crash.rs` | 新增 `MapGroup` / `write_maps_digest` / `summarize_maps` / `full-maps.flag`；信号与 panic 报告只写模块表；`scan` 加 `modules=`、`mali=` |
| `port/engine/crates/concat-ohos/src/lib.rs` | 新增 `ui_crash_full_maps` NAPI |
| `projects/entry/src/main/cpp/types/libconcat_ohos/Index.d.ts` | `uiCrashFullMaps` 声明 |
| `projects/entry/src/main/ets/pages/UiProbe.ets` | `gcPickedCopies(quota)` 第二段、`treeBytes`、`PickedCandidate`；`makeQuotaFixture`；“配额夹具”“全 maps”按钮 |
| `port/tools/keyboard84.ps1` | 新建：`-Mode all\|crash\|quota\|relink`，三场景各自 clean 起步；crash 断言报告体积/模块表/Mali/二次启动；quota 断言淘汰顺序与总量；relink 走官方对话框并断言保存路径 |
| `projects/AppScope/app.json5` | `versionCode 1000098` |

## 三、真机结果（r84，版本 1000098）

| # | 动作 | 观测 | 判定 |
|---|---|---|---|
| 1 | 干净启动 | `crash guard handlers=segv,abrt,bus,ill,fpe maps=summary`、`reports=0` | 基线干净 |
| 2 | HUD“崩溃测试” | `1796110332-sig11.txt` **100,151 B / 885 模块**（r83 589,393 B），进程退出 | **摘要化落地** |
| 3 | 二次启动 | `reports=2 unclean=true previous_pid=39429 latest=…-sig11.txt size=100151 maps_lines=0 modules=885 mali=[module start=0x5a7b200000 … libmaleoon_v200.so]` | **下次启动仍能落 Mali** |
| 4 | “全 maps 开”再来一次 | `full maps: on` → `1796110039-sig11.txt` **684,917 B**、`maps=full`、`maps_lines=4816`、模块表同在 | **诊断开关可用** |
| 5 | 配额夹具 | `scanned=5 removed=2 kept=3 failed=0 freed=2097152 legacy=0 quota=12592797 total_before=14689949 evicted=2 total_after=12592797`；剩 `r78proj` + `r84qc` / `r84qd`，`r84qa` / `r84qb` 已删 | **LRU 到配额线** |
| 6 | 重链往返 | `copied=3` + `failed: missing.mp4` → `Missing Media` → `Locate…` → `files picked=1 copied=1` → `m4.path=…/files/imported/1796110442866/d6.mp4` → 重开 d6 画面恢复 | **官方重链通过** |
| 7 | 1080p 3 次 | hd1 `ms=168 wall=179`、hd2 `ms=162 wall=169`、hd3 `ms=116 wall=125`；均 `bytes=105907551`、`late_open_done=1`、无进程死亡 | **3/3 未复现** |

## 四、证据

- `port/testdata/ui-regress/20261201-153158/`
  - `r84-all-keyboard-summary.txt`、`r84-all.log`、`steps-all.txt`、`ui-regress.txt`
  - `r84-crash-crash.txt`（沙箱拉回的 `1796110332-sig11.txt`，**100,151 B**）、`r84-crash-summary.txt`
  - `r84-crash-01-after-crash.png` / `r84-crash-02-second-start.png`
  - `r84-quota-01-project-opened.png` / `r84-quota-02-after-quota.png`、`r84-quota-summary.txt`
  - `r84-relink-01-relink-dialog.png` / `r84-relink-02-relinked.png` / `r84-relink-03-reopened.png`、`r84-relink-summary.txt`
- `port/testdata/r84/r84-fullmaps-crash.txt`（684,917 B，`maps=full` 现场）
- `port/testdata/r84/hd1` / `hd2` / `hd3`：三次 1080p 首开的 summary、13 条进度、界面截图
- 官方资产：`official-assets.ps1` → `TOTAL fork_files=260 diff_entries=0`
- 构建：SO `573B7093A439…` / 234,432,808 B；HAP `2CA1513534EB…` / 422,356,701 B / `versionCode=1000098`

## 五、边界与下一轮

- **摘要仍有 100 KB。** 885 个系统库每个一行（平均 46 字符路径 + 40 字符格式）就是主要体积；下一轮可按目录分组（`dir /system/lib64/platformsdk` + 仅 basename）压到约 35 KB，或只保留“可执行段 + 被引用的库”。本轮优先保证地址→模块的完整性。
- **完整 maps 与摘要同时存在。** 684 KB 的报告只在 HUD/设置页手动打开；完整模式下 `scan` 的 `head` 会带匿名 maps 行（signal/pid 仍在 head 开头），不影响 `modules/mali`。
- **重链只点了 `Locate…`。** `Search a folder…`（官方 `pick_folder`）还没验；若走现有的文件夹选择器会被当成“打开工程”导入，下一轮要么加 relink 语境标识，要么在 ArkTS 里按 `start == ""` 分流。
- **立即刷新 art 是旧图。** `UpdateMediaPath` 后媒体库缩略图不失效，重开工程才重取；属官方缓存行为，暂不修。
- **配额用目录 mtime，不是 recents 打开时间。** 最久未用近似为“最久未写入”；recents 引用的目录永不淘汰，可能长期超配额（只告警）。
- **1080p 仍无真实崩溃样本。** 4 次干净首开未复现，崩溃兜底与 Mali 模块表已就位；真实故障复现要等新 faultlog/cppcrash 样本。
- **HUD 多两个调试按钮。** 仍是诊断层；产品入口留待设置页。

下一轮建议：⑭ 重链 `Search a folder…` 与 relink 语境分流；⑮ 模块表按目录分组再压 + 设置页 full maps 开关；⑯ 1080p soak（≥10 次）或等真实 Mali 崩溃样本复跑；⑰ `picked` 配额改按 recents 顺序 LRU。
