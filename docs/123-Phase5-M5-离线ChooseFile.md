# Phase 5 · M5 · 离线 Choose file 收口：Tiny (English) 从 Downloads 装进本地模型库

> 2026-12-04 21:36–21:47 · 包 `com.concutharmony.editor`（versionCode 1000110，无 Wi-Fi）
> 结论：无网时点 Download 立刻失败，「Choose file」按 `dumpLayout` 的 bounds 精确点
> **可把 `Download/ggml-tiny.en.bin` 离线装进 Transcriber**；装完 5 个模型 / 791 MB，
> Tiny (English) 行变垃圾桶。错文件（多语 tiny）被 sha256 拒收，提示
> 「That file is not this model」——**选择器与校验都成立**。docs/108 §六-3 撤回。

## 一、失败态怎么来

Transcriber 页 Tiny (English) 点 Download（2294,243），约 3 s 后下载器报
「The download servers could not be found. The connection may be down, or the network blocks them.」，
该行下出现两个按钮：`Download in browser`、**`Choose file`（约 1315,345）**。
`Choose file` 只在「有问题 + 未下载 + 未安装 + manual」时出现，正是无网场景。

## 二、选择器怎么点

1. `Choose file` 打开系统「选择文件」窗口，起始目录是上一次/工程目录（这次是 `文档/rare`）。
2. 左上汉堡（约 1018,241）打开抽屉 → 快速访问 **下载**（607,635）。
   抽屉会盖住列表，点右侧空白（1700,1200）收起。
3. 行首单选圈在 **x≈545**；点文件名中间（800,453）不会选中，必须点圈。
   `已选 (0/100)` → `已选 (1/100)` 是唯一可靠的选中判据。
4. 「打开」按钮 `dumpLayout` bounds `[2128,1569][2368,1649]`，点中心 **(2248,1609)**。
   之前 docs/108 记的「108 px 纵向偏移」是没有按窗口实际 bounds 点，不是控件 bug。

## 三、两次选择的结果

| 选的文件 | 目标模型 | 结果 |
| --- | --- | --- |
| `Download/ggml-tiny.bin`（77,691,713 B，多语 tiny，sha `be07e0…`） | Tiny (English)（77,704,715 B，sha `921e4c…`） | 拒绝：toast「That file is not this model. Download it again with the link.」 |
| `Download/ggml-tiny.en.bin`（77,704,715 B，sha `921e4c…`） | Tiny (English) | **安装成功**：行变垃圾桶，页脚 `5 installed · 791 MB on disk` |

第一次不是选择器的问题，是拿多语 tiny 顶 English tiny，摘要本就不同——正好当负例。
`ggml-tiny.en.bin` 由 PC 从 `hf-mirror.com/ggerganov/whisper.cpp` 拉取，
`Get-FileHash` 得 `921E4CF8686FDD993DCD081A5DA5B6C365BFDE1162E72B08D75AC75289920B1F`，
与 `transcribe.rs` 的 `KNOWN_MODELS["tiny.en"].sha256` 一致，再由 `hdc file send` 放进
`/storage/media/100/local/files/Docs/Download/`。

落盘位置（设备）：

```
files/app.concat.editor/whisper-models/ggml-tiny.en.bin   77,704,715 B
files/imported/1796391999077/ggml-tiny.en.bin             77,704,715 B   （选择器沙箱副本）
```

## 四、坑

- 选择器窗口是独立窗口，截图缩略图坐标要 ×1.811（x）/×1.744（y）才接近物理坐标；
  真正的准绳是 `dumpLayout` 的 bounds，别按缩略图估。
- 抽屉开着时点列表会落在抽屉里，必须先收起（点右侧空白）。
- 单选是「点圈」不是「点行」；`已选 (n/100)` 是唯一判据。
- `Choose file` 只在下载失败后出现；网络恢复后该入口会消失，要复测得再断网。
- 选错模型不会污染模型库：`supply` 走 `.part` + sha256，失败只留提示与问题文案。

## 五、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r133/10-download.png` | 无网下载失败，出现 Download in browser / Choose file |
| `port/testdata/r133/15-selected.png`、`17-list.png` | 抽屉/列表、单选圈位置 |
| `port/testdata/r133/20-after-open.png` | 错文件被拒：「That file is not this model」 |
| `port/testdata/r133/21-picker2.png` | Downloads 里的 ggml-tiny.en.bin（今天 21:46） |
| `port/testdata/r133/22-tinyen.png` | 安装成功：Tiny (English) 垃圾桶、5 installed / 791 MB |
| `tmp-tools/r133model/ggml-tiny.en.bin` | PC 侧源文件，sha256 与模型表一致 |

## 六、M5 剩余

- 公网模型源复测（平板仍无 Wi-Fi；PC 侧 hf-mirror/huggingface 均 200，真机直连未证）。
- 粤语（Base 仍普通话化）。
- 系统 TTS 原生英文音色（本机缺 en-US 离线包）/ 试听 / 取消。
- 人声分离的导出混音与试听取证；`press:` 取证日志与 `uiOrtSteps` 启动调用待收口删除。
