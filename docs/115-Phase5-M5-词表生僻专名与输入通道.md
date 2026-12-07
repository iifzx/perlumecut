# Phase 5 · M5 · 词表生僻专名与输入通道（r126）

> 2026-12-04 · 设备 1000107 · 本轮**不改代码、不编译**（只真机 + 脚本）。
> docs/114 §九-1 的「生僻专名 + Small」没做成：中文卡在 IME 敲不出「璃」，英文对照组跑到一半到点。
> 但拿到了两条硬证据：**中文生僻名在平板上根本输不进词表**；**英语里 Small 会把生僻名压成 `quorbx9` 这种串**。

## 一、结论

| 项 | 结果 |
| --- | --- |
| 直改沙箱 `settings.json` 写词表 | ❌ `-rw-------` 属 app uid，`hdc file recv/send`、`hdc shell` 全 `permission denied`（连读都读不到） |
| 自建工程目录 | ✅ 文件选择器「新建 → 文件夹」建出 `Documents/rare`，之后 `hdc file send` 可写 |
| `uitest uiInput inputText` 注入中文 | ❌ 字段无变化，且之后软键盘不再弹出（必须 force-stop 重启） |
| 软键盘拼音「爻」 | ✅ `yao` → ⌄ 展开候选 → 有「爻」，落进 Words |
| 软键盘拼音「璃」 | ❌ `li` 只有 25 字（词频/单字同表）、无翻页，没有「璃」 |
| 中文：Base + 词表 `鸿蒙《转写》` | `你好,这是谣历平板上的语音转写测试。` · 7.0 s |
| 中文：Small + 同一词表 | `你好,这是摇李平板上的语音转写测试。` · 27.8 s |
| 中文：Small + 词表补一个「爻」 | 仍 `摇李` · 27.5 s（半个词没用，不能当结论） |
| 英语 A：`This is the Zorvath tablet running the voice test.` | 空词表与带 `zorvath` **两种都全对** · 各 27.7 s → 这条素材不区分 |
| 英语 B：`The Quorbexnine protocol is ready to run.`（空词表） | `The quorbx9 protocol is ready to run.` · 27.8 s ← **生僻名被压成 `quorbx9`** |
| 英语 B：词表填错词（旧值 `zorvath`） | 仍 `quorbx9` · 27.8 s（错词不救，符合预期） |
| 英语 B：词表填 `quorbexnine` | ⬜ **没跑成**：Words 点开后软键盘不再弹，键入落空，字段仍是旧值 `zorvath` |
| 重复 Generate 替换（顺带复核） | ✅ 每次重跑 clips 恒 2、text 恒 1、轨 4，id c5→c6→c7→c8 |

一句话：**中文这一半是「输不进」，英文这一半已经证明「模型会把它听错」（`quorbx9`）——
只差把正确的词填进去跑最后一遍。**

## 二、为什么中文绕不开输入通道

1. **直改 prefs**：`files/app.concat.editor/settings.json` 是 `-rw------- 20020243`；
   同目录 `logs/`、`picked/` 是 777（所以以前日志、工程副本能拿），只有 prefs 拿不到。
2. **uinput / uiInput 注入**：`inputText 660 444 '，爻璃'` 字段无变化，且注入后 IME 被收走、
   软键盘不再弹；`uinput` 的 Backspace 也到不了已提交的 TextInput。
3. **系统剪贴板**：应用里的 clipboard 是 `studio.clipboard: Vec<Held>`（片段级，`studio.rs:1092`），
   不是系统 pasteboard；Slint TextInput 没有可用的平台剪贴板。
4. **软键盘拼音**：唯一可用通道，但华为 IME 候选只有高频 25 字、无翻页：
   「爻」在 `yao` 页、「璃」不在 `li` 页。

## 三、真机过程（中文）

工程 `tmp-tools/r123rare`（4.82 s，Huihui 念「你好，这是爻璃平板上的语音转写测试。」），
推 `Documents/rare`（`hdc shell mkdir` 被拒，目录由选择器新建）。

1. Text & Captions → Auto captions → 打开 `Transcribe this clip's voice`。
2. Base，Generate：7.0 s（18:14:01.872 → 18:14:08.829），`c5 0.10+4.03 …谣历…`。
3. Small，Generate：27.8 s，`c6 0.10+3.90 …摇李…`。
4. Words 补「爻」（`鸿蒙《转写》` → `…爻`），Generate：27.5 s，仍 `摇李`。
5. 补「璃」失败（§二-4），收工。

## 四、英语对照（同一天补做）

两条 SAPI Zira 素材，都 16 k 单声道，工程沿用 `Documents/rare`（换 `concat.json` + wav，
删掉 `picked/rare` 后重开；不删会读到旧的 picked 副本）。

| 素材 | 词表 | Small 输出 | 耗时 |
| --- | --- | --- | --- |
| A `…the Zorvath tablet…` | 空 | `This is the Zorvath tablet running the voice test.` | 27.7 s |
| A | `zorvath` | 同上，全对 | 27.7 s |
| B `The Quorbexnine protocol…` | 空 | `The quorbx9 protocol is ready to run.` | 27.8 s |
| B | `zorvath`（旧值，没改成） | 同上 `quorbx9` | 27.8 s |

- A 不区分：Zira 把 Zorvath 念得太规矩，Small 空词表也能拼对。
- B 区分：同一个词，Small 把 `/kwɔːrˈbɛksnaɪn/` 读成 `quorbx9`——**这就是词表该救的场景**。
- B 的正确词表没跑成：Words 字段点开后软键盘不再弹出（IME 已被前一次 `inputText` 弄死过一轮），
  键入的 11 个字母全落在时间线上，字段仍是旧值 `zorvath`。这一条留到下一轮，5 分钟能补。

## 五、旁证：r125 的替换逻辑仍成立

同一片段连跑四次（Base、Small、Small+爻、Small English），clips 恒 **2**、text 恒 **1**、轨恒 4，
起点恒 0.10，id c5→c6→c7→c8。换模型重跑也走 `stale_captions()`，没有叠轨、没有叠条。

## 六、证据

| 文件 | 说明 |
| --- | --- |
| `port/tools/drive126.ps1` | 本轮驱动：r125 runner + `type`/`dump`/两段式选择器；完成判定改读应用日志 |
| `r126-01-base-saved.json` | Base：`谣历`，7.0 s |
| `r126-02-small-nowords-saved.json` | Small：`摇李`，27.8 s |
| `r126-03-small-vocab-saved.json` | Small + 词表加「爻」：仍 `摇李` |
| `r126-05-en-vocab-saved.json` / `r126-06-en-empty-saved.json` | 英语 A：带词表 / 空词表都全对 |
| `r126-07-q-empty-saved.json` | 英语 B 空词表：`The quorbx9 protocol is ready to run.` |
| `r126-08-q-vocab-saved.json` | 英语 B 词表错值：仍 `quorbx9`（这一步不是正确词表） |
| `r126-31/32-*.png` | `yao` 候选条与展开面板，「爻」在列 |
| `r126-34/35/36-*.png` | `li` 三页候选均无「璃」 |
| `r126-37-vocab.png` / `r126-53-q-vocab.png` | 中文词表落成 `…爻`；英语 B 那一步字段仍是 `zorvath` |
| `tmp-tools/r126rare/` | 英语素材（`speech-en.wav` / `speech-q.wav` + concat.json） |

## 七、坑（本轮新增）

1. **prefs 是唯一读不到的沙箱文件**：`settings.json` 600 属 app uid；`logs/`、`picked/` 是 777。
   想从外部灌词表必须让应用自己写（UI 或新命令）。
2. **`hdc shell mkdir` 在 Documents 被拒，`hdc file send` 却可以**：新目录只能先用选择器「新建 → 文件夹」。
3. **选择器两段式**：先选文件夹按「选择/打开」进入，再选里面的 `concat.json` 按「打开」。
4. **完成判定只能读应用日志**：`hilog -x` 只有 uiProbe 的 `log_tail`（空格→下划线），
   `grep 'captions: finished'` 恒 0；正解 `cat logs/concat-*.log | grep -c 'captions   finished'`。
5. **`uiInput inputText` 会把 IME 打死**，之后点字段只出光标不出键盘；只能 force-stop 重启。
6. **`picked/<folder>` 是打开的真正的工程**：只换 `Documents/<folder>/concat.json` 不删 picked，会读到旧工程
   （本轮先开到 r123rare、后来才删 `picked/rare` 换成英语素材）。
7. **词表值会跨工程保留**（`zorvath` 带进了下一个工程）：它写在 prefs 里，删工程不会清。

## 八、下一步

1. **先把英语 B 补完**（5 min）：Words 填 `quorbexnine` → Generate，看能不能从 `quorbx9` 修成
   `Quorbexnine`。这是「词表救生僻专名」唯一还没拿到的那一格。
2. **Words 加「清空 + 从文件导入」**：清空是 Slint 一处（14–17 min 全链）；导入 `.txt` 绕开 IME，
   这才是中文生僻名的正解（系统剪贴板没接，先不做 Ctrl+V）。
3. **内置词表**：`assets/glossary/zh.txt` 随包发，面板勾选「品牌词 / 人名 / 术语」。
   ✅ r128 已完成（三组 39 词，勾选进 prompt、选择持久化）；见 docs/117。
4. **粤语**：Base 已证普通话化（docs/114 §五），文案不要写「支持粤语」；要做得换模型或加粤语词表，
   同样卡在词表输入。
