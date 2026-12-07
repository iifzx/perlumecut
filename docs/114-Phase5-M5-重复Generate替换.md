# Phase 5・M5・重复 Generate 替换旧字幕 + 长语音 / 粤语复核（r125）

> 2026-12-04・设备 1000107・本轮只动 Rust（
>
> `captions.rs`
>
> ）。两次引擎构建 9 m 12 s / 10 m 05 s，
> HAP 13 s 5 / 13 s 7，装两次。docs/113 § 八 的四件事收了三件：重复 Generate 替换、长语音耗时复核、
> 粤语抽检；生僻专名 + Small 仍卡在 Words 输入，留到下一轮。

## 一、结论



| 项                 | 结果                                                                           |
| ----------------- | ---------------------------------------------------------------------------- |
| 重复 Generate 替换旧字幕 | ✅ 同一片段连点四次，片段恒 **5**、轨恒 **4**；旧字幕整批消失，新 4 条仍落 **T2**，id 每次 +4                |
| 第二版（起点判定）回归       | ✅ 新 HAP 冷启、空工程连点两次：首跑 c5–c8，重跑 `taking back 4` → c9–c12；片段仍 **5**、轨仍 **4**   |
| 长字幕重跑             | ✅ 92.9 s 素材 12 条，第二次 `taking back 12`，片段仍 **13**、轨仍 **4**（c17–c28）           |
| 长语音耗时             | ✅ 92.9 s 一次 **34.6 s**、重跑 **34.8 s**（≈2.7× 实时）；r121 同素材 29.3 s（3.1×），慢约 16%  |
| 逐片段在长语音上是否触发      | ⚠️ 92.5 s 语音判成 **1 piece**（停顿短于阈值），走 3 个 30 s 窗口，逐片段没参与                      |
| 粤语抽检              | ⚠️ 13.8 s 粤语：语言判 `zh 0.998`，落盘被转成普通话且多处错（`旧气`/`反到家`），**1 条整段字幕**；当前 Base 不可用 |
| 生僻专名 + Small      | ⬜ 仍卡 Words 清空与 `爻璃` 的 IME 输入（docs/112 § 八 - 3）                               |

一句话：**再点 Generate 现在是替换，不是叠一条轨、再叠一份同样的字。**

## 二、改法：按源片段清理，再在原轨落新条

`captions.rs` 的 `Finished` 在构造新字幕前先找「已经在这个片段上的字」：



```
/// 起点落在片段区间内的 text 片段，就是这个片段上一次生成的字幕。
/// 尾巴允许略微超出（短句至少撑 0.2 s，慢放会把字拉长），所以不看终点。
fn stale_captions(studio: &Studio, subject: &Subject) -> Vec<(String, String)> {
    let start = subject.start - 0.005;
    let end = subject.start + subject.duration;
    studio.timeline().clips.iter()
        .filter(|clip| clip.kind == ClipKind::Text)
        .filter(|clip| clip.start >= start && clip.start < end + 0.005)
        .map(|clip| (clip.id.clone(), clip.track_id.clone()))
        .collect()
}
```



* `Subject` 新增 `clip`（源片段 id，留给下一轮做精确标记）和 `duration`（片段在时间线上的长度）。

* 旧字幕先 `RemoveClips`，新字幕用**旧字幕的轨**（`caption_clip` 新增 `track: Option<&str>`），

  一次 `Command::Batch` 落盘，撤销是一步。

* 只装过旧字幕、没有别的片段的轨道，顺手 `RemoveTrack`，避免 r124 留下的空 T3/T4 越积越多。

  r123vad 的 T3/T4 在 r124 就已经是空的，本轮不动它们（没有旧字幕落在上面）。

* 识别出 0 条也照样清旧：静音片段重跑不会把上一次的字留在时间线上。

代价说清楚：**起点落在片段内的 text 片段一律视为该片段的字幕**，包括用户自己压在这个片段里的标题。

这是「Generate 就是重做这个片段的字幕」的直接语义；如果以后标题冲突变多，再在 `Clip.extra` 里写

`captionOf` 做精确标记（本轮没动 schema）。

## 三、真机：r123vad 连点四次

起点是 r124 留下的 5 片段 / 4 轨、4 条字幕全在 T2（c5–c12）。Base、词表 `鸿蒙《转写》`、Auto。



| 次数 | 时长（日志起–止）                 | clips / tracks | 字幕 id   | 日志                                            |
| -- | ------------------------- | -------------- | ------- | --------------------------------------------- |
| 1  | 18.9 s（17:19:49–17:20:08） | 5 / 4          | c13–c16 | `taking back 4` → `placed 4` → `finished · 4` |
| 2  | 18.5 s（17:21:21–17:21:39） | 5 / 4          | c17–c20 | 同上                                            |
| 3  | 18.9 s（17:24:16–17:24:35） | 5 / 4          | c21–c24 | 同上                                            |
| 4  | 19.0 s（17:25:16–17:25:35） | —              | —       | 又一条 `taking back 4`（未再落盘）                     |

三条落盘 JSON（`r125-01/02/03-replaced-saved.json`）的 text 都是 **4 条、全在 T2**，起点

1.09 / 14.69 / 28.48 / 42.05 与 r124 完全一致，文本也一字不差 —— 替换是**原位**的，不是删了重排。

HUD 的 `log_tail` 同一条（`r125-hud2.json`）：



```
captions: placed 4 captions from 0.00 s | captions: taking back 4 captions already over the clip |
captions: finished · 4 captions
```

> 顺序看起来像「先 placed 再 taking back」：
>
> `captions: finished`
>
>  是 
>
> `activity()`
>
>  在 pane 处理前打的，
> `taking back`
>
>  / 
>
> `placed`
>
>  是 pane 里打的，
>
> `log_tail`
>
>  又是倒序，别按字面读。

### 第二版：起点判定（最终版）

把 `stale_captions` 改成「起点在片段内」后重新构建安装（引擎 10 m 05 s、HAP 13 s 715 ms）。为避免旧数据

掩盖问题，先把 r118fx 换回原始 r123vad 夹具（1 片段 / 4 轨、无字幕），冷启后从零跑：



| 次数 | 时长（日志起–止）                         | clips / tracks | 字幕 id  | 日志                                            |
| -- | --------------------------------- | -------------- | ------ | --------------------------------------------- |
| 1  | 18.9 s（17:51:43.211–17:52:02.079） | 5 / 4          | c5–c8  | `placed 4` → `finished · 4`（无 `taking back`）  |
| 2  | 18.7 s（17:52:29.096–17:52:47.776） | 5 / 4          | c9–c12 | `taking back 4` → `placed 4` → `finished · 4` |

落盘 `r125-07-final-first.json` / `r125-08-final-replaced.json`：都是 4 条 text、全在 T2，起点

1.09 / 14.69 / 28.48 / 42.05，文本与第一版一字不差。

再补一个第二版专属的边界：把 c12 的 `duration` 从 3.2 改成 8（落盘 end 50.05 s，超出片段 46.93 s），

存为 `r125-09-tail-overflow.json` 重新打开。Generate 仍然 `taking back 4`，落盘

`r125-10-tail-replaced.json` 为 c13–c16、5 片段 / 4 轨 —— 起点判定没有因为尾巴超出而漏掉最后一条。

**顺带修正 docs/113 的 11 s**：r124 自己的日志（`concat-20261203-164335.log`）是

16:49:32.357 → 16:49:51.071，**18.7 s**，不是 11 s。r124 报告里的「≈1.8× 实时」是按 19.4 s 语音 / 10.8 s

算的，但 10.8 s 没有日志依据；本轮所有 4 条 46.9 s 素材都在 18.5–19.0 s，和 r124 同量级，**没有回归**。

## 四、长语音：92.9 s，12 条，34.6 s

`r121long`（92.9338 s，英文连续语音，句间只有短停顿），Base：



```
transcribe: 92.5 s of speech in 1 piece(s), of 92.9 s of sound
captions: placed 12 captions from 0.00 s
captions: finished · 12 captions
```



* 第一次 34.6 s（17:30:25.564–17:31:00.124），第二次 34.8 s（17:31:44.652–17:32:19.438），

  ≈ **2.7× 实时**；r121 同一素材是 29.3 s（3.2×），慢约 16%。

* **没有切成 4 段**：VAD 把 92.5 s 判成一整段（停顿都短于阈值），whisper 内部仍按 30 s 窗口跑 3 次。

  docs/113 § 八 - 3 设想的「4 段 = 4 次前向」在这条素材上不成立；逐片段的开销只在大段静音时才省。

* 12 条落盘 0.10–91.90 s，首尾相接、无空条；第二次重跑 `taking back 12`，clips 13 /tracks 4 不变，

  id c5–c16 → c17–c28。

## 五、粤语抽检：Base 不可用

素材：edge-tts `zh-HK-HiuGaaiNeural` 合成 13.8 s、四句（今日天氣好好…／行到半路落起雨…／

下晝返到屋企…），16 kHz 单声道 wav，工程 `r125yue`。



```
transcribe: 13.6 s of speech in 1 piece(s), of 13.8 s of sound
transcribe heard zh (p = 0.998) over 1 stretch(es) of speech; then en (0.001), nn (0.000)
captions: finished · 1 captions
```

落盘（`r125-06-yue-saved.json`）：1 条 0.13–13.09，文本



```
今天天气很好,我们一起去公园散步。行到半路落起雨,唯有去喝茶。下午反到家,看了一套旧气。
```



* 语言判成 `zh` 而不是 `yue`；whisper Base 把粤语**普通话化**：`今日天氣好好`→`今天天气很好`、

  `飲茶`→`喝茶`、`返到屋企`→`反到家`、`舊戲`→`旧气`。

* 四句只出 **1 条**字幕（一个 13.6 s 段），句读没有被切开；也没有出现 docs/113 担心的

  「片段边界标点重复」—— 因为根本没分段。

* 结论：**Base 不能宣称支持粤语**；要产品化得换粤语 / 更大模型，或至少加粤语词表。本轮只记录，不改代码。

## 六、代码改动与产物



| 文件                             | 改动                                                                                                                                                      |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `concat/src/panes/captions.rs` | `Subject` 加 `clip` / `duration`；新增 `stale_captions()`、`track_holds_only()`；`Finished` 先 `RemoveClips` 旧字幕、复用旧轨、清空轨；0 条也清旧；`caption_clip()` 接受显式 `track` |

没有改 JSON schema、没有新命令、没有动 Slint。产物：



* `libconcat_ohos.so` **237,182,040 B**（第一版）/ **237,181,744 B**（第二版）

* HAP **427,411,908 B**（第一版）/ **427,411,925 B**（第二版）

* 两次 `install bundle successfully`

## 七、证据



| 文件                                                                                     | 说明                                                     |
| -------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| `port/testdata/r125/r125-engine-build.log`                                             | 9 m 12 s，第一版（整段包含判定）                                   |
| `port/testdata/r125/r125-engine-build2.log`                                            | 10 m 05 s，第二版（起点判定）                                    |
| `port/testdata/r125/r125-hap-build.log`                                                | `BUILD SUCCESSFUL in 13 s 521 ms`                      |
| `port/testdata/r125/r125-hap-build2.log`                                               | `BUILD SUCCESSFUL in 13 s 715 ms`                      |
| `r125-01/02/03-replaced-saved.json`                                                    | r123vad 三次替换：5 clips / 4 tracks / 4 条全在 T2，id c13–c24  |
| `r125-07-final-first.json` / `r125-08-final-replaced.json`                             | 第二版空工程首跑 c5–c8、重跑 c9–c12，5 clips / 4 tracks            |
| `r125-09-tail-overflow.json` / `r125-10-tail-replaced.json`                            | c12 人为拉长到 8 s（end 50.05）后重跑，c13–c16，5 / 4 不变           |
| `r125-04-long-saved.json`                                                              | 92.9 s 首跑 12 条（c5–c16）                                 |
| `r125-05-long-replaced.json`                                                           | 92.9 s 重跑 12 条（c17–c28），13 clips / 4 tracks            |
| `r125-06-yue-saved.json`                                                               | 粤语 1 条，普通话化文本                                          |
| `r125-08/10/12-after-replace*.png`                                                     | 时间线四条字幕卡、toast `Added 4 captions`                      |
| `r125-32-final-first.png` / `r125-33-final-replaced.png` / `r125-44-tail-replaced.png` | 第二版：首跑、替换后、尾巴超出夹具替换后，Details 均 5 Clips / 4 Tracks      |
| `r125-21-long-done.png`                                                                | 12 条字幕、toast `Added 12 captions`                       |
| `r125-27-yue-done.png`                                                                 | 粤语 1 条整段字幕、toast `Added 1 captions`                    |
| `r125-hud2.json` / `r125-hud3.json`                                                    | HUD 的 `log_tail`：`taking back` / `placed` / `finished` |
| `r125-app-session.log`、`r124-app-session.log`                                          | 带时间戳的应用日志；本轮耗时与 r124 对照都从这里读                           |
| `r125-final-session.log` / `r125-tail-session.log`                                     | 第二版两连点、尾巴夹具重跑的应用日志（含毫秒时间戳）                             |
| `r125-long-run.log`                                                                    | 长语音两次跑的 `captions/transcribe` 行                        |

## 八、坑



1. **install -r 时不要留着旧进程**：第一版 HAP 装上去时旧进程 48882 还在跑（还停在同名的 .so 上），

   下一次 Generate 到 48% 就死了，新进程 7250 才加载新库。以后 `aa force-stop` 再 install，否则

   测到的是旧引擎，还会收获一次「unclean」。

2. **应用日志在文件里，不只在 HUD**：`files/app.concat.editor/logs/concat-*.log` 带毫秒时间戳，

   `captions started/finished` 直接算耗时；HUD 的 `log_tail` 只有最近 6 行且 15 s 后隐藏。

   docs/113 的 11 s 就是没看这个文件。

3. `hilog`**&#x20;的&#x20;**`uiProbe: probe`**&#x20;行不包含&#x20;**`log_tail`：它只截 `copy_calls=` 到 `frames=` 一段；

   要 `log_tail` 得点左下角 44×44 热区（物理 22,1865）把 HUD 叫出来，再 `dumpLayout`。

4. **文件选择器的行序会随最近修改时间变**：固定 y 坐标会开错工程（本轮先开了 r118fx 又开了 r117audio）。

   要么按 `dumpLayout` 的文本找行，要么开完先看 Details 的 Project Name。

5. **VAD 的「1 piece」不等于素材只有一句**：92.9 s 的 r121long 也只判 1 piece；whisper 内部仍分 30 s 窗口。

   逐片段的收益只在「大段静音」时出现，长语音排期不要按 4 段估。

6. `captions: finished`**&#x20;先于&#x20;**`taking back/placed`**&#x20;落日志**（activity 先于 pane 处理），`log_tail` 又是倒序，

   顺序看起来反了是正常的。

## 九、下一步



1. **生僻专名 + Small**：先给 Words 加清空按钮（Slint 一改就 14–17 min 全链），或在 prefs 里直接写，

   再跑 `r123rare`；这是 M5 最后一条未验项。

2. **粤语**：Base 已证不可用；要么明确「不支持粤语」，要么接一个粤语模型 / 词表，不要在产品文案里

   把「多语言」写成「粤语可用」。

3. **替换的边界**：现在是「起点在片段内的 text 全算字幕」。如果以后用户标题经常压在片段里，

   在 `Clip.extra` 写 `captionOf` 做精确标记，把 `stale_captions` 收窄到带标记的条目。

   尾巴超出片段的情况已用 `r125-09/10` 验过，不会被漏掉。

4. **长语音性能**：92.9 s 34.6 s（2.7×）可接受；若要继续压，先看 whisper 线程数与 30 s 窗口的并行，

   不要先动 VAD 阈值。