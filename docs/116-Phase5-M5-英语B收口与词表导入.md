# Phase 5 · M5 · 英语 B 收口与词表清空/导入（r127）

> 英语生僻专名用「正确词表 + Small」复测通过；Words 新增**清空 / 从文件导入**，
> 中文词表第一次由文件进入 prompt 并实测（`爻`→`姚`，`璃`、`转写`改对）；
> 顺带摸清两条输入通道的脾气，并踩到一个「多加一行就把下半面板点死」的布局坑。

## 一、结论

| 项 | 结果 | 证据 |
|---|---|---|
| 英语 B（Small + 词表 `quorbexnine`） | ✅ `The quorbexnine protocol is ready to run.`，两次一致（26.7 s / 25.6 s）；空词表时是 `The quorbx9 protocol…` | `r127-25-caption.png`、`r127-01/02-*.json` |
| 词表「清空」 | ✅ 字段清空、prefs 清空、日志 `the words are cleared`；空词表跑回旧错值 | `r127-56`、`r127-06-*.json` |
| 词表「从文件导入」 | ✅ `words.txt`（两行：`爻璃` / `鸿蒙、转写`）→ 字段 `爻璃 鸿蒙、转写`，日志 `8 characters` | `r127-63`、`r127-62` |
| 中文 A/B（Base，同一段 4.8 s） | 有词表 `你好,这是姚璃平板上的语音转写测试。`；清空后 `你好,这是谣例平板上的语音专写测试。` | `r127-05/06-*.json` |
| 输入通道 | `uitest uiInput inputText` + `uinput ENTER(2054)` 可把 ASCII 原样提交进 TextInput | 见 §三 |

## 二、英语 B：正确词表收口（Small）

r126 空词表下 Small 把生僻专名写成 `quorbx9`，当时判断「词表机制本身没验证」。
这次把 `Words` 填成 `quorbexnine`（与音频同音的正确拼写）再跑：

- 第一次：`c7`，0.10 s + 2.40 s，`The quorbexnine protocol is ready to run.`，26.7 s
- 重复一次：`c8`，同文同时长，25.6 s（日志 06:46:14.367 → 06:46:40.015）
- 对照 r126：空词表 `The quorbx9 protocol is ready to run.`

结论：**英语词表机制成立**——不是模型听不出，而是没有词表时它会按音猜。
英语侧 M5 的词表验收到此闭合。

## 三、输入通道：inputText + Enter，和分体键盘的错位

在英语 B 收口时试出一条比软键盘更稳的路：

1. `uitest uiInput inputText <x> <y> <text>` 并不直接写进 Slint 的 TextInput，
   而是把文字送进 IME 的**组合区**（顶部候选条出现 `quorbexnine` 和九宫格候选）。
2. 再 `uinput -K -d 2054`（ENTER）会把组合区里的原始拉丁串**整串提交**进字段。
   `quorbexnine` 一次成功，是 ASCII 词表的可靠通道。

同时确认分体软键盘（中/英并排那套）**右半区第 2、3 行触点整体下移一行**：

- 点 `b` 出 `h`、点 `x` 出 `d`、点 `n` 出 `j`；左半区和第一行正常。
- 之前「11 个字母全落在时间线上」是另一回事（IME 失效时键盘不弹）。

结论：ASCII 一律 `inputText` + Enter；中文仍只能走候选或文件导入。

## 四、Words 的「清空 / 从文件导入」

### 4.1 交互

`Words` 一行：字段 + 两个方形图标按钮（`Glyph.import` 导入、`Glyph.close` 清空），
提示文字（Tip）复用 `captions.importWords` / `captions.clearWords`。

- **导入**：文件选择器按 `txt` 过滤，默认落在工程目录；读入后按行 trim、空行丢弃、
  以空格连接（whisper 把整段当「声音前的那句话」），超过 400 字截断，写回 prefs。
- **清空**：字段、`Preferences::caption_vocabulary` 一起清空。

### 4.2 两个坑

1. **多加一行会把下半面板点死**。最初把两个按钮放在词表下一行
   （`HorizontalLayout` + `padding-left: 88px`），结果：
   - `Clear/Import`（y≈508）正常；
   - `Generate` 画在 (460,917)，实际热区在 ≈(460,955–975)；
   - `Style` 下拉（y≈660）正常，切换标签页、收起键盘都不复位；
   - 换回「同行图标按钮」、去掉那一行后，`Generate` 在绘制位置 (460,909) 一击即中。
   判断是 ScrollView 里内容高度变化后 **paint 与 hit-test 脱节**（旧内容少算了一行），
   属 Slint/OHOS 侧的布局-命中不同步；产品上先以「词表行不加高」规避。
2. **Field 有焦点时不会因 `value` 变化重新播种**（防打字被拽光标）。导入/清空是
   「外部改值」，所以给 `Field` 加了 `reseed: int`，pane 里 `vocabulary_token` 自增，
   `changed reseed` 时强制 `seed()`。

### 4.3 改动

| 文件 | 改动 |
|---|---|
| `crates/concat/src/panes/captions.rs` | `VocabularyCleared` / `ImportWords` / `ImportWordsFrom`；`import_words()`；`vocabulary_token` |
| `ui/dialogs/captions.slint` | 两个回调、`CaptionsSheetData.vocabulary-token`、词表行两个方形按钮 |
| `ui/primitives/modal.slint` | `Field.reseed` |
| `ui/workspace/media-pane.slint`、`seat.slint`、`ui/editor.slint`、`ui/app.slint`、`src/lib.rs` | 回调链（desk / 编辑窗口两套） |
| `locales/en|zh-Hans|zh-TW.json` | `captions.clearWords` / `importWords` / `textFiles` / `couldNotReadWords` |

构建：`.slint` 改动 → 全量 `cargo build --profile quick --target aarch64-unknown-linux-ohos -p concat-ohos`
15m55s，HAP 6 s；三次迭代分别 16m41s / 16m02s / 15m55s。

## 五、中文 A/B（Base，4.8 s 语音）

同一段 `speech-rare.wav`（“你好，这是爻璃平板上的语音转写测试。”），Base + Auto：

| 词表 | 输出 | 用时 |
|---|---|---|
| 导入 `爻璃 / 鸿蒙、转写` | `你好,这是姚璃平板上的语音转写测试。` | 6.8 s（c6） |
| 清空 | `你好,这是谣例平板上的语音专写测试。` | 6.6–6.8 s（c7） |

读法：

- 导入确实进了 prompt：`璃` 对、`转写` 对（空词表是 `谣例`、`专写`）。
- `爻` 仍被写成同音 `姚`——生僻字声学置信度太低，与 r123「词表只保它能听出的词」一致。
- 清空双向可复现，说明导入/清空都真实作用到 prefs 和 prompt，不是 UI 假象。

## 六、证据与遗留

`port/testdata/r127/`：`r127-25-caption.png`（英语 B 字幕）、`r127-61/62/63/64`（图标行、
文件选择器、导入后的字段、中文基线字幕）、`r127-0{1..6}-*.json`（六次工程）。

遗留：

1. `爻` 仍不可得；可再用 Small + 同一词表试一次，或等「内置词表」直接写进 prompt。
2. docs/115 §八-3（内置词表）、§八-4（粤语）未做。
3. 系统 TTS、旁白录制、人声分离（缺 `libonnxruntime.so`）、公网模型源复测、离线 Choose file 未动。
4. 词表行的图标按钮在触屏上没有 hover，提示不可见；后续可在首次导入后给一条 toast 说明。
