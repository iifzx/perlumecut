# Phase 5 · M5 · 多段 VAD 断句与词表只给 Base/Small（r124）

> 2026-12-03 · 设备 1000107 · 本轮只动 Rust（`transcribe.rs` + `captions.rs`）。三次引擎构建
> 12 m 54 s / 12 m 39 s / 8 m 44 s，HAP 11.8 s，安装一次。docs/112 §八 的四件事做了两件：
> 词表只给 Base/Small、多段 VAD 按片段边界断句；生僻专名与重复 Generate 留到下一轮。

## 一、结论

| 项 | 结果 |
| --- | --- |
| 词表只给 Base/Small | ✅ `takes_vocabulary()` 判定，Tiny 不传 prompt，日志明说「不接收词表」 |
| Tiny 复核 | ✅ 同一 `speech-zh.wav`、词表仍为 `鸿蒙《转写》`，输出回到空词表版 `红盟平板…专写课式`（不再 `红盟平凡`） |
| 多段 VAD 断句 | ✅ 一个片段一次 `whisper_full`，4 段出 **4 条**字幕，起点 1.09 / 14.69 / 28.48 / 42.05 与真值对齐 |
| 字幕时长 | ✅ 夹到片段长度后 2.81 / 3.04 / 2.81 / 3.20 s，**全部落在各自语音段内**，不再盖住 10 s 静音 |
| token 时间戳按片段拆行 | ❌ 试过并废弃：切点晚一个词，`silence.` 仍漂到 10 s 外，`window.` 还会丢 |
| 重复 Generate 叠字幕 | ⬜ 未动（docs/112 §八-4） |
| 生僻专名 + Small | ⬜ 未验（docs/112 §八-3，仍卡 Words 清空与 IME） |

一句话：**字幕的「一句话」边界现在跟 VAD 片段一致；Tiny 不再被词表带偏。**

## 二、词表按模型下发

`captions.rs` 构造 `TranscribeRequest` 时按模型名判：

```rust
fn takes_vocabulary(model: &str) -> bool {
    !model.starts_with("tiny")
}
```

- 词表非空、模型不收词表 → 不传 `prompt`，并打一行：
  `captions: the words are not handed to {model}; it does not take a vocabulary`
- 空词表照旧不传。
- 单测 `the_words_are_handed_only_to_the_models_that_can_hold_them` 覆盖 `base/base.en/small/small.en` 与
  `tiny/tiny.en`。host 上 `cargo test -p concat-speech` 仍跑不了（gnu 工具链缺 g++/dlltool），
  与 r121 一致，只能交叉编译 + 真机验。

真机（第二版 HAP，Model 下拉选 Tiny，词表仍是 `鸿蒙《转写》`）：

```
captions: the words are not handed to tiny; it does not take a vocabulary
```

落盘：`0.10 – 4.06  你好,这是红盟平板上的语音专写课式`——正是 r122 空词表那条的输出，
而不是 r123 带句子式词表的 `红盟平凡…专写课式`。Tiny 这条支线到此为止；`红盟/专写` 是 Tiny 的
声学上限，产品上靠默认 Base 解决（docs/112 §二），不再指望 prompt。

## 三、多段 VAD：先试 token 时间戳，失败

思路：仍一次 `full` 喂整条 reel，取 token 级时间戳，按 reel 片段边界把跨段的长行拆开。

实测（`r124-vad-saved.json`）出 5 条：

```
c5  1.09 – 3.84   This line is the first stretch of speech in the recording      ← 第一句完整
c6 14.69 – 17.63  ". The second line comes after 10 seconds of"                  ← 句首多一个句点
c7 27.18 – 27.54  silence.                                                        ← 距本句 10 s，漂到第三段前
c8 28.48 – 31.29  The third line is still inside the first whisper              ← 丢 "window."
c9 42.05 – 45.25  window. The fourth line closes the recording after another silence.  ← "window." 跑到第四段
```

whisper 的 token 时间戳在跨片段的长行上整体晚一个词：切点落在「前一个词的末尾」，
于是 `silence.` 被留在上一段，`window.` 被推到下一段。这不是调参能救的，
`tokens_by_piece` / `split_by_piece` / `piece_at` 及对应单测已全部删除。

## 四、多段 VAD：一个片段一次 full

### 4.1 改法

`transcribe.rs` 的 `transcribe` 不再把整条 reel 送进 `state.full`，而是：

```rust
for (index, piece) in reel.pieces.iter().enumerate() {
    let mut params = FullParams::new(strategy.clone());
    // 采样参数、语言、阈值（与单窗口时一致）
    let heard = &reel.samples[piece.at..piece.at + piece.len];
    let run = state.full(params, heard);
    // 时间戳（百分之一秒）先夹到 [0, 片段秒数]，再加 piece.at 映射
}
```

- 一个片段一段连续语音，whisper 没有机会把两段拼成一句，行边界天然等于 VAD 边界。
- 进度按片段份额汇报：第 `i` 段占 `[i/n, (i+1)/n]`，回调里换算，界面进度条不再走两步退一步。
- 每段重建 `FullParams`：`strategy.clone()`、`set_initial_prompt` 都按段设，避免上一段的状态漏进来。
- whisper.cpp 的 `prompt_past1` 默认会跨 `whisper_full` 调用携带（未设 `no_context`）。这与它内置 VAD
  的行为一致，实测文本未受损，先保留；若以后出现跨段串词再关。

### 4.2 结束时间超片长 → 夹取

第一版逐片段（`r124-vad2-saved.json`）文本与起点全对，但时长被拉长：

```
c5  1.09 – 15.79  dur 14.70   ← 片段只有 3.58 s，结束盖住第二段开头
c6 14.69 – 28.94  dur 14.25
c7 28.48 – 42.74  dur 14.26
c8 42.05 – 45.25  dur 3.20    ← 最后一段恰好没超
```

原因：短片段被 whisper 补到 30 s 窗口，末段的 `end_timestamp` 给到了片段之外 2–11 s。
修法是在映射前夹到「它听到的长度」：

```rust
let heard_seconds = piece.len as f64 / rate;
let start = piece_start + (segment.start_timestamp() as f64 / 100.0).clamp(0.0, heard_seconds);
let end   = piece_start + (segment.end_timestamp()   as f64 / 100.0).clamp(0.0, heard_seconds);
```

只夹 whisper 给的时间，不动 `on_speech` 的对齐（对静音的对齐仍在映射后做）。

### 4.3 最终真机结果

第三版（含 clamp）装好后重跑 `r123vad`（46.9 s，四段语音，段间 10 s 全零），Base，词表空：

```
transcribe: 19.4 s of speech in 4 piece(s), of 46.9 s of sound
captions: placed 4 captions from 0.00 s
captions: finished · 4 captions
```

| 字幕 | 起–止 | 时长 | 真语音段 | 文本 |
| --- | --- | --- | --- | --- |
| c5 | 1.09 – 3.90 | 2.81 | 1.00 – 4.58 | This line is the first stretch of speech in the recording. |
| c6 | 14.69 – 17.73 | 3.04 | 14.58 – 18.38 | The second line comes after 10 seconds of silence. |
| c7 | 28.48 – 31.29 | 2.81 | 28.39 – 31.95 | The third line is still inside the first whisper window. |
| c8 | 42.05 – 45.25 | 3.20 | 41.95 – 45.93 | The fourth line closes the recording after another silence. |

四句完整、无跨段、无重复；时长全部 ≤ 各自语音段，终点比真值早 0.7 s 左右（whisper 的句尾保守），
比之前盖住 10 s 静音是质变。整轮 4 片段约 11 s（19.4 s 语音，≈1.8× 实时），与 r121 单窗口同量级。

## 五、代码改动

| 文件 | 改动 |
| --- | --- |
| `concat-speech/src/transcribe.rs` | `transcribe` 改为逐片段 `state.full`；进度按片段份额；`FullParams` 每段重建；时间戳夹到片长；删除 `tokens_by_piece` / `split_by_piece` / `piece_at` 及单测；模块注释记录 r123 的跨段问题 |
| `concat/src/panes/captions.rs` | 新增 `takes_vocabulary()`；`TranscribeRequest.prompt` 仅在模型收词表时填；日志 `the words are not handed to …`；新增 1 个单测 |

产物：`libconcat_ohos.so` 237,199,816 B；HAP 427,419,070 B；`install bundle successfully`。

## 六、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r124/r124-engine-build.log` | 12 m 54 s，第一版（token 拆分） |
| `port/testdata/r124/r124-engine-build2.log` | 12 m 39 s，逐片段未 clamp |
| `port/testdata/r124/r124-engine-build3.log` | 8 m 44 s，逐片段 + clamp（最终版） |
| `port/testdata/r124/r124-hap-build3.log` | `BUILD SUCCESSFUL in 11 s 847 ms` |
| `r124-vad-saved.json` | token 拆分 5 条，跨段/丢词证据 |
| `r124-vad2-saved.json` | 逐片段未 clamp，时长 14.70/14.25/14.26/3.20 |
| `r124-vad3-saved.json` | **最终 4 条，2.81/3.04/2.81/3.20，全在语音段内** |
| `r124-54-captions.png` | 时间线四条字幕卡与四段波形对齐 |
| `r124-tiny-saved.json`、`r124-43-tiny.png` | Tiny 不传词表，输出回到 `红盟平板…专写课式` |

## 七、坑

1. **构建时长波动**：同一份 Rust 三次 12 m 54 s / 12 m 39 s / 8 m 44 s，第三版只加了几行 clamp 却快 4 分钟，
   应是增量缓存命中差异，排期按 13 min 留。
2. **欢迎页顶部的 uiProbe HUD 会吃掉第一击**：`Open project` 物理坐标约 (245,222)，要先点一次收掉 HUD，
   再点 1–2 次才真正开选择器；本轮出现过第二击无效、第三击才开。
3. **字幕面板坐标再校正**：Audio y≈262、Model y≈328、Language y≈393、Words y≈444。
   早前把 473 当 Model，实际点到 Words 并弹软键盘；点 Words 后可用 `uitest uiInput keyEvent 2` 收键盘。
4. **PowerShell `Set-Content` 删函数后全文变 CRLF**：Rust 编译无碍，但 `git diff` 会整文件变动
   （`port/engine` 也不是 git 仓库），以后大段删改用编辑器/脚本按行处理。
5. **hilog 里 `log_tail` 把空格写成下划线**，按空格匹配 `captions: finished · N captions` 会一直匹配不到；
   查时长要么解析 `log_tail` 的下划线形式，要么直接看落盘 JSON。

## 八、下一步

1. **重复 Generate 叠字幕**（docs/112 §八-4）：同一 `mediaId` 重新生成时先清掉旧字幕，再落新条；
   现在每点一次 Generate 就多一条轨、多一份同位置字幕。
2. **生僻专名 + Small**（docs/112 §八-3）：仍卡在 Words 清空与 `爻璃` 这类字的 IME 输入；
   先给 Words 加清空按钮（或在 prefs 里直接写），再跑 `r123rare`。
3. 逐片段方案在**长语音**上的开销复核：r121 的 92.9 s 素材切成 4 段后是 4 次模型前向，
   需确认总耗时没有从 3.2× 实时掉太多（本轮 46.9 s 素材约 11 s，尚可）。
4. 多语言/粤语回归：逐片段后每段都带 `initial_prompt`，句首句尾的标点可能重复，抽一条粤语素材看一眼。
