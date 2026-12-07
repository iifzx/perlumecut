# Phase 5 · M3 · 关键帧钻石（r97）

> 2026-12-02 · 包 `com.concutharmony.editor` versionCode **1000107**（复用 r95 构建，未改代码）· 设备 `45P0225805000443`
> 结论：**钻石出现、可拖、点击开面板三项过**。拖动的判定是保存回读的 `at`，不是画面。

## 一、结论总表

| 交互 | 结果 | 判定依据 | 截图 |
| --- | --- | --- | --- |
| 选中片段后在标尺上出钻石 | ✅ | 三颗钻石 x=411 / 466 / 520，y=1361；夹具 `at` 0.25/0.5/0.75 | `r97-key-01-selected.png` |
| 拖钻石改时刻 | ✅ | 拖 40 px 后 `at` 0.75 → **0.8325991630554199**，另两键不动 | `r97-key-02-dragged.png` |
| 点钻石开 Keyframes 面板 | ✅ | 点中间那颗后右侧出现 **Keyframes** 页（Scale/Position/Rotation/Width/Height/Opacity 行 + 钻石列），键值不变（0.5） | `r97-key-03-pane.png` |

M3 未验证项减到：行高菜单、轨道删除、多时间线 tabs、转场、拖入素材。

## 二、夹具：`keys` 必须写在 `timelines[0].clips` 里

第一版夹具照 r95 的写法把 `keys` 加在**顶层** `clips`（`tmp-tools/r96kf/concat.json` 的第 1 个数组），
打开后保存回来 `keys` 全没了。原因不是解析器坏了，而是**读工程只读 `timelines[0].clips`**，
顶层那个 `clips` 是给旧读取器看的镜像。改成两处都写：

```
timelines[0].clips[c4].keys = [
  {"property":"opacity","at":0.25,"value":0.5},
  {"property":"opacity","at":0.5,"value":1.0},
  {"property":"opacity","at":0.75,"value":0.7}
]
```

离线校验用的是一支宿主侧样例（`port/engine/crates/concat-project/examples/probe_keys.rs`）：

```
cargo run -q -p concat-project --example probe_keys -- <concat.json>
clip c4 keys=3 [ClipKey { property: Opacity, at: 0.25, value: 0.5, ease: KeyEase([0.0,0.0,1.0,1.0]) }, ...]
```

**夹具造完先在宿主上跑一遍这支样例**，比上真机开工程快，也不会把"没解析"误判成"UI 没画"。

## 三、几何

| 量 | 值 | 怎么来的 |
| --- | --- | --- |
| 钻石 y | 1361 | 标尺底部绿像素行 1354…1369 |
| 钻石 x | 411 / 466 / 520 | 亮像素聚类；颜色 `rgb(203,245,63)` |
| 卡片左缘 | ≈356 | 520−411 = 109 px 对应 0.25 → 218 px / 6 s |
| 秒/像素 | ≈0.0275 | 与 r94/r95 一致 |

## 四、拖动手感

拖 40 px 只换到 +0.0826（≈18 px 的量），说明钻石拖动**按帧/吸附取整**而不是跟手 1:1；
这不影响"能改"，但做精确关键帧时要知道它会吸。判定阈值取 +0.05，落在 0.0826 上。
点击钻石不写文档（`click_at=0.5` 与拖前一致），只有拖动才写。

## 五、证据

`port/testdata/r97/`：`r97-probe-open.png`、`r97-probe-selected.png`、`r97-key-01-selected.png`、
`r97-key-02-dragged.png`、`r97-key-03-pane.png`、`crop-ruler.png`、`crop-tabs.png`、`r97-*.log`、
`r97-key-summary.txt`。

脚本：`port/tools/keyboard97.ps1`（`probe` / `key`），夹具 `tmp-tools/r96kf/`。

## 六、遗留

1. 钻石只验了拖与点；双击改名/删除、右键菜单、多属性同刻合并没验。
2. 拖动吸附粒度（一帧还是 UI 的 key 阈值）没量到精确值，只知 40 px → +0.0826。
3. 转场、行高菜单、轨道删除、多时间线 tabs、拖入素材。
