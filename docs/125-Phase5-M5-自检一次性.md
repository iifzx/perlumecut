# Phase 5 · M5 · 自检改一次性：每次启动不再建 20 MB ORT Session

> 2026-12-04 22:06–22:12 · 包 `com.concutharmony.editor`（versionCode 1000110）
> 结论：`UiProbe.stageVoiceSelftest()` 原来每次冷启动都跑 `uiOrtSteps()`（建/毁一个 20 MB
> Session）和 `uiVoiceSelftest()`（真跑 4.8 s 分离）。改成 `selftest/.selftest-done` 标记后
> **只在首次启动跑一次**，之后秒过；模型种子逻辑保留（文件缺失才补）。

## 一、改了什么

`projects/entry/src/main/ets/pages/UiProbe.ets`：

```ts
const marker = `${dir}/.selftest-done`
if (!fs.accessSync(marker)) {
  concatOhos.uiOrtSteps()      // 11 步 FFI 探针，落 ort-steps.log
  concatOhos.uiVoiceSelftest() // 4.8 s 真分离
  // 写 'ok' 到 marker
}
```

- `names` / `seeds` 的 rawfile 拷贝与模型种子仍在标记之外：清数据或换包后模型会自动补，
  不会因为标记存在而缺模型。
- 标记在 `files/selftest/`，随应用数据走；卸载/清数据即重置。

## 二、验证

1. `hvigorw assembleHap`：**BUILD SUCCESSFUL in 22 s 132 ms**（17 executed / 16 up-to-date）。
2. `aa force-stop` → `hdc install -r` → `aa start`：12 s 后
   `selftest/.selftest-done` 出现（2 B，22:09），`ort-steps.log` mtime 22:09、末行 `== done ==`。
3. 再次 `force-stop` → 启动（22:10）：`ort-steps.log` mtime **仍是 22:09**——第二轮没有重跑；
   欢迎页正常（`42-relaunch.png`，r116fx / r130tts / r123rare 三张卡）。
4. 启动统计里 `EGL OpenHarmony / 1.4`、`Maleoon 920 / GL OpenGL ES 3.2`、`gl_binds=1` 正常，
   无新增 crash 报告（`reports=8` 是历史配额）。

## 三、意义

- 每次冷启动省掉一次 20 MB Session 的 create/release 和一次 4.8 s 推理，
  对真机日常打开是纯收益；也避免 ORT 在后台线程反复 init 带来的偶发 abort 风险。
- 自检能力没有丢：删 `files/selftest/.selftest-done` 再启动即可复跑，探针日志照旧落
  `files/ort-steps.log`。

## 四、证据

| 文件 | 说明 |
| --- | --- |
| `port/testdata/r133/42-relaunch.png` | 二次启动后的欢迎页（正常） |
| 设备 `files/selftest/.selftest-done` | 2 B，22:09 |
| 设备 `files/ort-steps.log` | mtime 22:09，`== done ==`，二次启动未变 |
| `projects/hap-r133b.log` 之后的构建 | 22 s 成功（本次增量） |
