# Phase 5 · M5 · 字幕三修：默认 Base、繁→简、自定义词表（r122）

> 2026-12-03 · 设备 1000107 · 本轮**改代码**（Rust + Slint + 词表）。两次引擎构建：
> 16 m 27 s（Slint 全链）+ 12 m 15 s（只动 Rust 修断链）；HAP 各 11–12 s、安装 20 s。
> docs/110 §七 的三件小事一次做完：模型默认值、简体输出、专名词表。

## 一、结论

| 项 | 结果 |
| --- | --- |
| 繁→简（OpenCC `t2s`） | ✅ 同一夹具同一 Tiny：`你好,這是紅盟平板上的語音專寫測試。` → `你好,这是红盟平板上的语音专写课式`（繁体全变简体，错字保留） |
| Small 不回归 | ✅ `你好,这是鸿蒙平板上的语音转写测试。`（与 r121-43 逐字一致） |
| 默认模型改 Base | ✅ 代码改了（`base > small > tiny`，不写 prefs）· ⌛ 真机未验：prefs 里仍是显式 `small`，要删掉 Small 才能看回落 |
| 词表 UI | ✅ 字幕面板 Language 下多出 `Words` 行，占位符 `Names, jargon: 鸿蒙, Concat` |
| 词表落盘 | ✅ 真机输入 `鸿蒙，` → 点 Model 下拉失焦 → 仍在；面板重绘/换焦点不清空 |
| 词表到 whisper | ✅ 带词表跑 Tiny，输出与空词表**不同**（说明 `initial_prompt` 真的进了解码） |
| 词表纠错效果 | ❌ 单词式 prompt 让 Tiny **更差**：`平板→平凡`、`语音→鱼银`；`红盟` 没纠正 |
| 英文回归 | ✅ Tiny 8.53 s：两条全对，`Concat Harmony` 正确 |

一句话：**链路通了，配方不对**——词表怎么拼成 prompt 要再改（见 §八）。

## 二、繁→简

whisper 的汉语输出是繁体（docs/110 §五-6 记过），产品侧统一转简体，不给开关。

- 表来自 OpenCC 1.1.9 的 `t2s`：`TSCharacters.txt`（4,113 行）+ `TSPhrases.txt`（277 行），
  Apache-2.0，原样复制进 `crates/concat-speech/data/opencc/`（附 README 写明来源与「不改表」）。
- `concat-speech/src/t2s.rs`：`include_str!` 两表 → `OnceLock` 解析成 `HashMap`，按**最长匹配**转换
  （最长键 14 字符）。关键点：**`key == value` 的多字条目必须保留**（`乾隆`/`乾坤` 是 OpenCC
  用来挡住单字表的守卫），只有单字自映射才跳过。
- 接线：`transcribe.rs` 里片段文本取出后 `if language == "zh" { text = t2s::to_simplified(&text) }`；
  `yue`（粤语）不动。3 个单测（独立 `rustc` 跑通）+ 与 Python OpenCC 长样本对照 **完全一致**。

真机证据（同一 `speech-zh.wav`，Tiny）：

| 轮次 | 输出 |
| --- | --- |
| r121-29（改前） | `你好,這是紅盟平板上的語音專寫測試。` |
| r122-12（改后） | `你好,这是红盟平板上的语音专写课式` |

## 三、默认模型

`settings.rs::refresh()` 原来把「列表里第一个 installed」标成 active，等于谁先下谁默认。
现在：没有 active+installed 时，按 `["base","small","tiny"]` 挑第一个已安装的；都没有才取第一个
installed。**全程不写 `prefs.transcriber_model`**，所以后下载的 Base 会在「没人显式选过」时自动接管。

文案（`KNOWN_MODELS`）：Base = `Recommended. Solid captions, any language.`；
Small = `Best Chinese wording; slower than Base.`（docs/110 的三档结论）。

真机为什么没验：`prefs.transcriber_model` 里已经有显式的 `small`（前几轮点过），规则按设计不覆盖它。
要看到回落必须先把 Small 删掉——本轮把时间给了 §四 的断链，删模型/重下 488 MB 留到下一轮（§八-1）。

## 四、自定义词表

链路：`Words` 字段 → `prefs.caption_vocabulary` → `TranscribeRequest.prompt` →
`params.set_initial_prompt(prompt)`（whisper-rs 0.16，签名无 `Result`，内部 CString 每次调用泄漏一次，
可接受）。

**踩到的真 bug**：平板上的字幕面板挂在 dock 的 seat 里，回调走 `seat.slint → Editor` 这个 **Slint 全局**；
而 `lib.rs` 只给 `app.on_captions_*` 接了 Rust，**`editor.on_captions_vocabulary_edited` 根本没写**。
表现极具误导性：软键盘上打字时字段里有字（那是 IME 的组合串），一失焦/重绘字段就变回占位符、
prefs 里也永远是空——看起来像「中文输入法不进 Slint」，其实是回调半路断了。
补上 `editor.on_captions_vocabulary_edited → CaptionsMsg::VocabularyEdited` 后当场正常：

| 截图 | 看到什么 |
| --- | --- |
| `r122-33/34` | 修前：词表里有 `鸿蒙，转写`，键盘一收就空 |
| `r122-63` | 输入 `鸿蒙，`（拼音 hongmeng + 空格提交） |
| `r122-65` | 点开 Model 下拉（字段失焦、面板重绘）后 **`鸿蒙，` 还在** |

带词表跑一次 Tiny（`r122-66-saved.json`）：

```
空词表  ：你好,这是红盟平板上的语音专写课式
词表「鸿蒙，」：你好,这是红盟平凡上的鱼银专写课式
```

输出变了 → prompt 确实生效；但**变差**了：一个孤零零的「鸿蒙，」被 whisper 当成了「上一句的结尾」，
上下文反而被带偏。产品上要么把词表包成句子（`以下是普通话的句子。鸿蒙，转写。`），要么只在
Small/Base 上用（它们本来就更稳）。这条写进 §八。

## 五、代码改动

| 文件 | 改动 |
| --- | --- |
| `concat-speech/data/opencc/*` | 新增两张表 + README（来源、许可、不改表） |
| `concat-speech/src/t2s.rs` | 新增：最长匹配繁→简 + 3 个单测 |
| `concat-speech/src/lib.rs` | `pub mod t2s;` |
| `concat-speech/src/transcribe.rs` | `TranscribeRequest.prompt`（`serde(default)`）、`set_initial_prompt`、zh 落盘前转简、`KNOWN_MODELS` 文案、4 处测试补 `prompt: None` |
| `concat/src/prefs.rs` | `caption_vocabulary: String`（结构体已 `serde(default)`，旧文件兼容） |
| `concat/src/panes/captions.rs` | `VocabularyEdited` / `vocabulary` 字段 / 打开时读 prefs / 请求带 `prompt` |
| `concat/src/panes/settings.rs` | 删掉「下载完就写 prefs」；`refresh()` 改优先级回落、不写 prefs |
| `concat/src/lib.rs` | 补 `app.` 与 **`editor.`** 两处 `on_captions_vocabulary_edited` |
| `ui/dialogs/captions.slint` | `CaptionsSheetData.vocabulary`、`callback vocabulary-edited`、`Words` 行 + `Field` |
| `ui/workspace/media-pane.slint`、`seat.slint`、`editor.slint`、`app.slint` | 逐层透传 `captions-vocabulary-edited` |
| `locales/en.json`、`zh-Hans.json`、`zh-TW.json` | `captions.words` / `captions.wordsPlaceholder` |

产物：`libconcat_ohos.so` 237,188,680 B；HAP 427,400,902 B；安装成功（`install bundle successfully`）。

## 六、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r122/r122-engine-build.log` | 首轮引擎构建（16 m 27 s，含 Slint 全链） |
| `port/testdata/r122/r122b-engine-build.log` | 修断链后重编（12 m 15 s，只动 Rust） |
| `port/testdata/r122/r122-hap-build.log`、`r122b-hap-build.log` | HAP 11–12 s，`BUILD SUCCESSFUL` |
| `r122-01…06` | 字幕面板打开、voice 开关、Generate、运行中、完成 |
| `r122-08…12-tiny-saved.json` | 模型下拉三档；Tiny 简体错字 / Small 简体全对（繁→简证据） |
| `r122-33/34` | 修前：词表有字，键盘收起即空 |
| `r122-47/48` | 英文键盘打 `hongmeng`，同样丢（说明与中文输入法无关） |
| `r122-63` | 输入 `鸿蒙，` |
| `r122-64/65` | 修后：失焦 + 面板重绘后 `鸿蒙，` 仍在 |
| `r122-66-saved.json` | 带词表 Tiny 输出（`红盟平凡…鱼银…`，prompt 生效但带偏） |
| `r122-39…45-en-saved.json` | 英文 8.53 s 回归：两条全对 |

## 七、坑

1. **中文 IME 的候选行在物理 y≈1025**（不是 966，966 落在拼音串上）。点候选无效时先裁图量；
   空格键提交候选会顺手带一个全角「，」（`鸿蒙，`），不想要就点候选本身。
2. **`hdc shell uinput -K -d 1`（ESC）会把应用退到后台**，露出系统「设置/关于本机」页；恢复靠
   `aa start` 或重装。
3. `hdc file recv` 沙箱文件要写全路径 `/data/app/el2/100/base/com.…/haps/entry/files/picked/…`，
   用 `/data/storage/el2/...` 那个软链会 `permission denied`。
4. `uinput -M -m x y -u x y` 的 `-u` 不吃坐标（`invalid raise button command`），点按还是走
   `drive120.ps1` 的 `click:`。
5. 输入法右下「完成」只是收键盘、**不提交组合串**；提交必须点候选或空格。
6. 打开另一个工程后语音开关复位成「关」，按钮退化成 `Add captions`（docs/110 §五-1 依旧）。

## 八、下一步

1. **验默认 Base**：设置页删掉 Small（`3 installed` → `2 installed`）→ 重开字幕面板，Model 应自己
   落在 `Base (Multilingual)`；验完再从本地源重下 Small（488 MB）。
2. **词表拼 prompt**：现在是原样丢给 whisper，单词式会带偏解码。改成按语言包一层句子
   （中：`以下是普通话的句子。{words}`；英：`Names and terms: {words}.`），或至少在词与词之间补逗号。
3. **词表配 Small**：Small 本身中文全对，词表的价值在罕见专名；用它验一次「带词表写对生僻词」。
4. 多段 VAD 的时间戳随段偏移（docs/110 §七-4）仍未复验。

