# Phase 5 · M5 · 内置中文词表：勾选品牌词 / 人名 / 术语（r128）

> 随包的 `assets/glossary/zh.txt` 进 HAP，Captions 面板在 Words 下多一行三个 chip；
> 勾「术语」后同一段中文的「专写」修成「转写」，取消勾选又回到「专写」。
> 词表选择写进 prefs，`force-stop` 重启、`install -r` 重装后都还在。
> 新增的一行没有复现 r127 的 Generate 热区错位。

## 一、结论

| 项 | 结果 | 证据 |
|---|---|---|
| 随包词表 | ✅ `assets/glossary/zh.txt`，三组 39 词（品牌 16 / 人名 10 / 术语 13），`include_str!` 编进 `.so` | `port/assets/glossary/zh.txt`、`src/glossary.rs` |
| 面板勾选 | ✅ Words 下一行 `Glossary / 中文词表`，三个 chip；选中填亮色，日志 `the built-in words are now 0b100` | `r128-05-jargon.png`、`r128-14-glossary-label.png` |
| 中文 A/B（Base，Auto，4.8 s） | 勾「术语」：`你好,这是遥历平板上的语音转写测试。`；取消：`你好,这是谣例平板上的语音专写测试。` | `r128-07-jargon-saved.json`、`r128-09-baseline-saved.json` |
| 选择持久化 | ✅ 勾 Jargon → `aa force-stop` → 重开工程，chip 仍亮；`install -r` 重装后仍亮 | `r128-12-restart-panel.png`、`r128-14-glossary-label.png` |
| 布局 | ✅ 新增一行后 Generate 画在 (459,968)，点同一位置两次都正常起跑，未复现 r127 的错位 | `r128-14`、`r128-15` |

## 二、实现

### 2.1 数据文件

`port/assets/glossary/zh.txt`，格式是 `[组名]` + 一行一个词，`#` 注释：

- `[品牌词]`：鸿蒙、HarmonyOS、华为、仓颉、方舟、星闪、麒麟、昇腾、盘古、小艺、花瓣、MatePad、MateBook、Pura 等 16 词。
- `[人名]`：张伟、王芳、李娜、刘洋、陈静、杨帆、赵磊、黄敏、周杰、吴桐 10 个通用示例。
- `[术语]`：转写、字幕、时间线、关键帧、蒙版、抠像、调色、滤镜、转场、音画同步、画中画、旁白、配音 13 词。

读法：组顺序就是界面顺序，也是 mask 的 bit 0/1/2。文件编译期读入，手机上不用找资源路径；
组内 trim、去空行、去重。`glossary::COUNT = 3`，第四组要加 chip 和文案才读。

### 2.2 prompt 组装

在 `CaptionsPane::begin` 里，prompt 不再只取 Words：

1. `takes_vocabulary(model)`（非 Tiny）且这一跑是中文（不是 English-only 模型，语言为
   `Auto` / `zh` / `yue`）时，先放勾选组的所有词；
2. 再放 `Words` 里自己输入 / 导入的词，中间换行；
3. 两者都空 → `None`，与旧行为完全一致；
4. 总量超过 400 字按**整行**截断（r127 是按字符截，可能截出半个名字）；单行超长才按字符。

内置词表和 Words 走同一个 `prompt` 字段，不合并进输入框：字段仍是「你自己的词」，
勾选是「随包的词」，两者在 Rust 里相加，界面上不互相污染。

### 2.3 界面

`ui/dialogs/captions.slint`：

- Words 行下新增一个标准 `DialogRow`，label 用 `captions.glossary`；
- 三个 `GlossaryChip`（本文件内组件）：28 px 高、等宽拉伸、选中填 `Theme.accent`，
  未选 `Theme.field` + 1 px 边；`TouchArea` 直接上报；
- mask 的位判断用 `Math.mod`（Slint 没有 `%` 运算符，第一版就是这里解析失败）。

`CaptionsSheetData` 新增 `glossary: int`；回调链 `glossary-toggled(group, on)` 从
`CaptionsForm`/`CaptionsDialog` 经 `media-pane`、`seat`、`Editor` 到 `lib.rs` 两套窗口
（desk / 编辑窗口），与 r127 的 vocab 回调同路。

### 2.4 偏好

`Preferences::caption_glossary: i32`，bit 0 品牌、bit 1 人名、bit 2 术语，`0` 为无。
`Preferences` 本身 `#[serde(default)]`，旧 prefs 没有这个字段时读 0，不会清空别的设置。
每次勾选/取消写入 prefs；`open_on` 时 `& 0b111` 兜底。

### 2.5 文案

`locales/en|zh-Hans|zh-TW.json` 四个 key：`captions.glossary` / `glossaryBrand` /
`glossaryPeople` / `glossaryTerms`。英文 label 最初写 `Chinese words`，在 78 px 的
DialogRow label 里被截成 `Chinese wor…`；改成 `Glossary` 后完整（`r128-04` vs `r128-14`）。
中文是「中文词表 / 品牌词 / 人名 / 术语」。

## 三、真机验证

工程：`Documents/rare`，即 r123rare 的中文夹具 `speech-rare.wav`（4.8229 s，
“你好，这是爻璃平板上的语音转写测试。”），Base + Auto。

### 3.1 A/B

| 勾选 | 输出 | 用时 | 证据 |
|---|---|---|---|
| 术语（mask `0b100`） | `你好,这是遥历平板上的语音转写测试。` | 7.10 s（09:08:19.005→09:08:26.101，c5） | `r128-07-jargon-saved.json` |
| 无（mask `0b000`） | `你好,这是谣例平板上的语音专写测试。` | 6.64 s（09:09:11.694→09:09:18.338，c6） | `r128-09-baseline-saved.json` |
| 术语（重装后复测） | `你好,这是遥历平板上的语音转写测试。` | 7.31 s（09:28:37.403→09:28:44.714，c5） | `r128-16-final-saved.json` |

读法：

- `转写` 是「术语」组里的词，勾上就对、取消就回 `专写`，双向可复现：**内置词表确实进了
  prompt**，不是 UI 假象。
- 三组一起 39 词约 145 字，单勾「术语」43 字，离 400 字上限很远；prompt 没有把
  Tiny 拉进来（Tiny 仍不接词表）。
- `爻` 仍写成 `遥`/`姚`：人名组是通用示例，不含这个名字；就算 r127 把 `爻璃` 整词放进
  prompt，Base 也把 `爻` 写成 `姚`。内置词表不改变这个模型边界。

### 3.2 持久化

09:10:00 日志 `the built-in words are now 0b100`；随后 `aa force-stop`、清 recents、
重新从欢迎页打开 `rare`，`r128-12` 里 Jargon 仍亮。再 `install -r` 装第二版 HAP、
重开工程，`r128-14` 仍亮：选择在 prefs 里，跨进程、跨重装都在。

### 3.3 布局：这次没有踩 r127 的坑

r127 把两个图标按钮放到 Words 下一行（裸 `HorizontalLayout` + `padding-left: 88px`），
Generate 画在 y≈917、热区却在 955–975。这次新增的是标准 `DialogRow`（和其它行同构造、
28 px、参与 sheet 的高度计算），Generate 画在 (459,968)，点 (459,968) 两次都起跑；
Style / Placement / Size 行位置与 r127 一致（截图）。

判断：r127 更像**那一行裸布局没参与 sheet 高度计算**，不是「任何新增行都会坏」；
但只有这一条新增行的样本，下一行再加控件时仍需先点一次 Generate 验证。

## 四、改动与构建

| 文件 | 改动 |
|---|---|
| `port/assets/glossary/zh.txt` | 新增：三组 39 词 |
| `crates/concat/src/glossary.rs` | 新增：编译期读表、mask → 按行词表 |
| `crates/concat/src/panes/captions.rs` | `GlossaryToggled`、`glossary` 状态、`data.glossary`、prompt 组装、`cut_prompt` 按行截断 |
| `crates/concat/ui/dialogs/captions.slint` | `CaptionsSheetData.glossary`、两个组件的回调、`GlossaryChip`、Glossary 行 |
| `ui/workspace/media-pane.slint`、`seat.slint`、`ui/editor.slint`、`ui/app.slint`、`src/lib.rs` | `glossary-toggled` 回调链（desk / 编辑窗口两套） |
| `crates/concat/src/prefs.rs` | `caption_glossary: i32` |
| `locales/en|zh-Hans|zh-TW.json` | 四个 key |

构建：

- `.slint` 改动后的全量：16:45→17:02，约 **17m15s**；HAP 6 s。
- 只改文案 + Rust 的第二版：17:12→17:24，约 **12m17s**；HAP 6.5 s。
- 第一版在 Slint 解析就失败：`%` 不是取模，Slint 要 `Math.mod(x, y)`；改完才进 Rust。

## 五、证据与遗留

`port/testdata/r128/`：

- `r128-05-jargon.png`（Jargon 选中）、`r128-06-run.png`（勾选后跑完）、`r128-07-jargon-saved.json`；
- `r128-08-baseline.png`（取消勾选）、`r128-09-baseline-saved.json`；
- `r128-12-restart-panel.png`（force-stop 重开后仍选中）；
- `r128-14-glossary-label.png`（英文 label 修正 + 重装后仍选中）、`r128-15-final-run.png`、`r128-16-final-saved.json`。

遗留：

1. `爻` 仍不可得；内置组是随包示例，不是个人词典。任意生僻名仍走 Words / 导入文件；
   `Small + 完整词表` 还没试。
2. 人名组 10 个通用名字只是让 chip 有内容，不覆盖真实用户的人名；真实人名用导入。
3. chip 选中后看不到这一组到底有哪些词（没有 hover，触屏无 Tip）；后续可加一个只读预览。
4. 粤语、系统 TTS、旁白录制、人声分离（缺 `libonnxruntime.so`）、公网模型源复测、
   离线 Choose file 未动。
