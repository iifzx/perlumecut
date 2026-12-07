# Phase 5 · M5 · 默认 Base 与词表句子式（r123）

> 2026-12-03 · 设备 1000107 · 本轮**只动 Rust**（`transcribe.rs` + `settings.rs`）。两次引擎构建
> 8 m 05 s / 8 m 11 s，HAP 11.5 s，安装一次。docs/111 §八 的四件事做了三件半：
> 默认 Base 真机复核、重下 Small、词表句子式；多段 VAD 时间戳复验并发现新问题。

## 一、结论

| 项 | 结果 |
| --- | --- |
| 默认 Base（删 Small） | ✅ 3 installed · 713 MB → **2 installed · 226 MB**，`Base (Multilingual)` 变 **In use**；重开字幕面板 Model 落 Base（`r123-06/09`） |
| 重下 Small 不抢占 | ✅ 488 MB 走本地源重下完，**3 installed · 713 MB**，In use **仍是 Base**（`r123-29`） |
| 删除即撤销选择 | ✅ 删掉的模型会清掉 `prefs.transcriber_model/tts_model`，不会因重下而复活成 active |
| 词表句子式（Base） | ✅ 空词表 `红盟平板…语音专写测试` → 词表 `鸿蒙《转写》` 后 **`鸿蒙平板上的语音转写测试`**（两个词全对，`r123-22`） |
| 词表句子式（Small） | ✅ `你好,这是鸿蒙平板上的语音转写测试。`，与 r121 逐字一致，不回归（`r123-38`） |
| 词表句子式（Tiny） | ❌ 仍被带偏：`红盟平凡…语音专写课式`（空词表是 `红盟平板…语音专写`，句子式反而更差）→ 句子救不了 Tiny |
| 多段 VAD 时间戳 | ✅ 映射正确：4 段真语音（1.0 / 14.58 / 28.39 / 41.95 s）→ 字幕起点 1.09 / 28.48，终点误差 <0.7 s，**不是 reel 时间**（`r123-35`） |
| 多段 VAD 断句 | ⚠ 新问题：一条字幕横跨 10 s 静音（1.09–17.73 含前两句；28.48–45.25 含后两句）——两段语音在 reel 里被拼成连续语音，whisper 当一句 |

一句话：**默认模型和词表配方这轮收口；Tiny 不在词表受益范围内，多段 VAD 要按片段边界断句。**

## 二、默认 Base（真机）

上一轮只改了 `refresh()`（`base > small > tiny`，不写 prefs），但 prefs 里还有显式 `small`，
看不到回落。这轮按 docs/111 §八-1 真机验：

| 步骤 | 看到什么 | 证据 |
| --- | --- | --- |
| 删 `Small (Multilingual)`（设置页垃圾桶，2374,795） | `3 installed · 713 MB` → **`2 installed · 226 MB`**；`Small` 行回到 Download；**Base In use** | `r123-06-small-deleted.png` |
| 重开字幕面板 | Model = **Base (Multilingual)**（不是列表第一的 Tiny） | `r123-09-voice-on.png` |
| 本地源重下 Small（`localhost:1111`，rport） | 488 MB 下完，`3 installed · 713 MB`；**Base 仍 In use，Small 没接管** | `r123-29-small-ready.png` |

日志两行（`r123-06` 同一次操作）：

```
settings   the chosen model small was removed; the default takes over
settings   the captions run on base by default
```

代码补的一环：`ModelRemove` 删除成功后，如果删的正是 prefs 里选中的那个，就把它清成 `None` 并落盘。
不补的话，删 Small 只是让当前列表回落到 Base，prefs 仍是 `small`——重下 Small 会立刻「复活」成
active，与「删掉＝不要了」的意图相反。

## 三、词表句子式

`transcribe.rs` 新增 `initial_prompt(language, words)`：把词表包成该语言的句子再
`set_initial_prompt`，不再把裸列表丢给 whisper。

- `zh`：`以下是普通话的句子。{words}。`（whisper 官方示例句，顺带把输出推向简体）
- `yue`：`以下是廣東話的句子。{words}。`
- `en`：`The following is a transcript. Some names and terms it uses: {words}.`
- 其他语言：原样（英文句子会把别的语言往英文带）
- 多行词表按语言用 `，` / `, ` 连成一行；句尾自带的 `。，、；` 先削掉，避免双标点
- 单测 `the_words_expected_are_read_as_a_sentence_of_the_sounds_language` 覆盖中/英/多行/其他语言

真机（同一 `speech-zh.wav`，4.77 s，词表 `鸿蒙《转写》`——中文输入法把「转写」带成了书名号，
正好也测了标点混入）：

| 模型 | 空词表 | 句子式词表 |
| --- | --- | --- |
| Base | `你好,这是红盟平板上的语音专写测试。` | **`你好,这是鸿蒙平板上的语音转写测试。`** |
| Tiny | `你好,这是红盟平板上的语音专写课式`（r122） | `你好,这是红盟平凡上的语音专写课式。` |
| Small | `你好,这是鸿蒙平板上的语音转写测试。`（r121） | **`你好,这是鸿蒙平板上的语音转写测试。`** |

结论：Base 从「红盟/专写」修到全对；Small 不回归；Tiny 仍然被 prompt 带偏（`平板→平凡`），
而且比空词表更差。Tiny 的 39 M 参数撑不住跨语言的 initial prompt，产品上应**只给 Base/Small 传词表**，
或在 UI 上对 Tiny 灰掉 Words。

## 四、多段 VAD 时间戳

夹具 `r123vad`：四句英文，句间 10 s 全零静音，1 s 起手（Zira，16 kHz）：

| 真语音起点 | 句长 | 内容 |
| --- | --- | --- |
| 1.00 s | 3.58 s | This line is the first stretch of speech in the recording. |
| 14.58 s | 3.80 s | The second line comes after ten seconds of silence. |
| 28.39 s | 3.56 s | The third line is still inside the first whisper window. |
| 41.95 s | 3.98 s | The fourth line closes the recording after another silence. |

Silero 切出 4 段，reel 只有 ~15 s。Base 出 2 条字幕：

```
c5  1.09 – 17.73   This line is ... recording. The second line ... silence.
c6 28.48 – 45.25   The third line ... window. The fourth line ... silence.
```

起点 1.09 / 28.48 对真值 1.00 / 28.39，终点 17.73 / 45.25 对真值 18.38 / 45.93——**映射回原片时间正确**，
不是 reel 时间（reel 时间会是 0 / 3.6 / 7.2 / 10.8）。docs/110 §七-4 的疑问可以销掉。

但暴露了新的产品问题：两段语音在 reel 里首尾相接，whisper 把「第一句+第二句」当成一句，
字幕就被拉成 16.6 s、把中间 10 s 静音也盖住。修法（下一轮）：reel 片段之间保留 ≤0.5 s 静音让
whisper 断句，或在映射后按 reel 片段边界把跨段字幕拆开。

## 五、代码改动

| 文件 | 改动 |
| --- | --- |
| `concat-speech/src/transcribe.rs` | 新增 `initial_prompt()`（中/粤/英包句、多行合并、句尾标点去重）；调用点改用它；新增 1 个单测 |
| `concat/src/panes/settings.rs` | `ModelRemove` 成功后清掉同名 `prefs.transcriber_model` / `prefs.tts_model` 并落盘；日志 `the chosen model … was removed; the default takes over` |

产物：`libconcat_ohos.so` 237,198,240 B；HAP 427,419,725 B；`install bundle successfully`。

## 六、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r123/r123-engine-build.log`、`r123b-engine-build.log` | 8 m 05 s / 8 m 11 s，`Finished quick profile` |
| `port/testdata/r123/r123-hap-build.log` | `BUILD SUCCESSFUL in 11 s 500 ms` |
| `r123-06-small-deleted.png` | 删 Small 后 2 installed · 226 MB，Base In use |
| `r123-09-voice-on.png` | 重开字幕面板 Model = Base (Multilingual) |
| `r123-29-small-ready.png` | 重下 Small 后 3 installed · 713 MB，In use 仍是 Base |
| `r123-22-base-vocab.png`、`r123-base-vocab-picked.json` | Base + 句子式词表，输出 `鸿蒙…转写…` |
| `r123-24-tiny-vocab.png`、`r123-tiny-vocab-picked.json` | Tiny + 句子式词表，仍 `红盟平凡…专写课式` |
| `r123-38-small-vocab.png`、`r123-small-vocab-picked.json` | Small + 句子式词表，全对 |
| `r123-35-vad-done.png`、`r123-vad-picked.json` | 多段 VAD 两条字幕的起止 |
| `tmp-tools/r123/make_fixtures.py`、`tmp-tools/r123vad/`、`tmp-tools/r123rare/` | 夹具生成脚本与两条素材（SAPI + ffmpeg 重采样 16 k） |

## 七、坑

1. **截图位置 ≠ 命中位置**：Generate 按钮在截图里 y≈841，真实命中 **y=911**（差 70 px）。同一轮里
   `460,841` 点了三次都没反应，`462,911` 立刻 `captions started`。以后以文档坐标表的命中值为准。
2. **Ctrl+O 重开同一个目录会用 Documents 的旧 `concat.json` 覆盖 `picked/` 工作副本**：本轮在
   `r118fx` 攒的 5 条字幕实验（c5–c7）被一次重开冲成 1 条。`drive120` 的 `dump` 也优先读
   Documents（stale），要看结果直接 `hdc file recv …/picked/<folder>/concat.json`。
3. **uinput 注入过后软键盘不再弹出**；已提交文本的 `TextInput` 收不到 uinput 的 Backspace
   （只有 IME 组合串能收到）。清空 Words 只能点软键盘的 ⌫，本轮后期点不出来 → 词表一直停在
   `鸿蒙《转写》`。下一轮要么给字段加「清空」，要么让 prefs 可写。
4. `hdc file send` 写 `picked/download-base.txt` 现在 `permission denied`（docs/108 的「picked 可写」
   已过期）。好在 prefs 里的 `custom` 源还在，下载照走 `localhost:1111`。
5. 重挂端口转发前先 `hdc fport rm tcp:1111 tcp:1111`，否则 `rport` 报
   `TCP Port listen failed at 1111`（上一轮留下的 forward 还占着）。
6. **同一片段重复 Generate 会在新轨再叠一层字幕**（c5/c6/c7 同一时间位置三份），目前不替换旧字幕。
7. 字幕面板的 Model 下拉只改本次运行，不改全局 active——用它测 Small 是安全的，不会动默认。

## 八、下一步

1. **词表只给 Base/Small**：Tiny 带句子式仍更差（`红盟平凡…专写课式`）。在 `captions.rs` 里按模型
   决定是否传 prompt，或在 Words 行对 Tiny 显示「Tiny 不支持词表」。
2. **多段 VAD 断句**：reel 片段之间留 ≤0.5 s 静音，或映射后按片段边界拆字幕，别让一条字幕横跨静音。
3. **生僻专名 + Small**（docs/111 §八-3）仍未验：本轮卡在「清空/输入生僻字」的 IME 限制
   （`爻璃` 的拼音候选不可控）。先解决 Words 的清空与生僻字输入，再跑 `r123rare`。
4. **重复 Generate 叠加字幕**改成替换同源字幕（按 mediaId + 旧字幕 id 前缀清理）。
