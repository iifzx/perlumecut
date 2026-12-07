# 第七十八轮：官方文件夹重链跑通与崩溃模块表压缩（r85）

日期：2026-12-01
上一轮：`73-Phase5-M2-崩溃报告模块表与官方重链往返.md`（r84）
验收条件：官方 Slint 前端与 `ui/`、`locales/` 资产零改写；真机证据落盘；每轮文档 + memory。

## 一、结论先说

1. **官方 “Search a folder…” 文件夹重链首次端到端跑通。** 缺素材工程打开（`assets=4 copied=3`）→ Missing Media → `Search a folder…` → 文件夹选择器选 `Download/测试` → `relink copy src=…/测试/missing.mp4`、`d6.mp4` 两文件拷入 `files/relinked/1796116180082/`（93,144 B）→ `pick_result_calls=1`、官方 1/1 匹配、对话框关闭、Media 4 / Clips 4；自动保存的 `concat.json` 里 `m4.path=/data/storage/el2/base/haps/entry/files/relinked/1796116180082/missing.mp4`。
2. **崩溃模块表压缩真机达标。** `crash.rs` 用“D 目录表 + M 模块行”替换长路径：报告 **41,207 B / 885 模块 / 32 目录**（r84 为 100,151 B），二次启动扫描日志仍能给出 `mali=[module start=0x5a7b200000 end=0x5a7bc9a000 span=11116544 /vendor/lib64/passthrough/libmaleoon_v200.so]`，地址→模块映射未丢。
3. **“Open project” 与 “Search a folder…” 都是 pick_folder，靠标题分流。** Welcome 时 `start` 也是空串，改判 `start === '' && isRelinkFolderTitle(title)`；重链标题 `Select folder containing media files` / `选择包含媒体文件的文件夹`，打开工程标题 `Open a project` 仍走 `importAndOpen`。
4. **文件夹选择的三个坑已定位并修复。** ①`fs.listFileSync(file://…%E6%B5%8B%E8%AF%95)` 必报 `No such file or directory`，必须先去 `file://docs` 前缀再 `decodeURIComponent` 用真实路径；②`listFileSync(realPath, {recursion:true})` 的返回项是**相对所选目录**的路径且带前导 `/`（`/d6.mp4` 不是根目录），拼 `base + rel` 前必须去掉前导斜杠；③官方按 **`path` 的 basename** 匹配，不是显示名（m4 显示 `d6.mp4`、path 为 `missing.mp4`，所以搜索文件夹里必须有 `missing.mp4`）。
5. **1080p 十次 soak 完成，第 10 次复现真崩溃（⑯）。** `hd05–hd14` 十次干净首开，前 9 次全部 `assets=1 copied=1 bytes=105907551`、13 条进度、`late_open_done=1`、进程存活；`hd14` 连续两次 SIGSEGV（pid 51409 启动期、pid 51561 导入期），故障地址 `0xffffffff00000ff8`，栈顶两帧在 `libmaleoon_v200.so`，随后是 `wgpu_hal::vulkan::Device::create_bind_group_layout` ← `wgpu_core::Device::new` ← `Adapter::request_device` ← `WgpuCompositor::on_rung`。说明是 Mali 驱动在 wgpu 建 device/建 bind group layout 时随机崩，不是素材解码。⑰ picked 配额按 recents LRU 仍未做。

## 二、实现细节

### 2.1 语境分流（⑭a）

`UiProbe.ets` `pickFolder()` 里：

```
if (start === '' && this.isRelinkFolderTitle(title)) → pickRelinkFolder(title)
else → importAndOpen(uri)
```

`isRelinkFolderTitle` 同时匹配英文与简体中文官方文案。之前只看 `start === ''` 会把官方 “Open project” 误判成重链，导致打开工程后不导入素材。

### 2.2 文件夹枚举与相对项（⑭b）

```
file://docs/storage/Users/currentUser/Download/测试
  → decodePath() 去前缀 + decodeURIComponent
  → /storage/Users/currentUser/Download/测试
  → fs.listFileSync(path, { recursion: true }) → ['/测试文件-中文.md', '/d6.mp4', '/missing.mp4', …]
  → rel = trimSlash(entry).replace(/^\/+/, '')
  → src = `${trimSlash(folderUri)}/${rel}`
```

`copyRelinkAsset` 用 `fs.openSync(src)` 读、`fs.copyFileSync` 写到 `relinked/<ts>/<basename>`；URI 打不开时再 decode 真实路径兜底。日志保留 `relink list failed path=…` / `relink list ok path=… entries=N` / `relink copy src=… dst=…` / `relink folder picked -> mode=… copied=… skipped=… bytes=…`。

### 2.3 崩溃模块表（⑮）

`crash.rs` 信号处理器零分配：栈上 `DirTable`（64 × 176 B）登记目录，先写 `D<id> <dir>`，模块行写 `M <start> <span> <dir-id> <basename>`；`scan()` 解析 D/M 行重建 `mali=[module start=0x… end=0x… span=… <dir>/<name>]`；panic 路径 `compact_module` 同格式。真机受控 SIGSEGV 报告 41,207 B，`modules=885 dirs=32`。

## 三、真机验证

| 项 | 证据 |
| --- | --- |
| 重链对话框 | `port/testdata/ui-regress/20261201-171500/r85-01-missing-media-dialog.png` |
| 选中 `Download/测试` | `…/r85-02-relink-folder-picked.png` |
| 重链完成 4/4 | `…/r85-03-relink-done-media-4of4.png`、`concat-after-relink.json` |
| 崩溃报告 | `…/r85-crash-41337.txt`（41,337 B，16:51:07 SIGSEGV，未复现） |
| 1080p soak | `port/testdata/r85/soak/hd05…hd14/`（每轮 summary + 截图 + 进度） |
| 第 10 次崩溃 | `…/soak/hd14/1796117807-sig11.txt`、`1796117811-sig11.txt`、`1796117847-sig11.txt`（各 41,293–41,336 B） |

1080p soak 汇总（`keyboard85.ps1 -Mode hd`，每次 `bm clean` + 重新导入 105,907,551 B）：

| 轮次 | 结果 | manifest |
| --- | --- | --- |
| hd05–hd13 | PASS（9/9） | `assets=1 copied=1 bytes=105907551 ms=167–190` |
| hd14 | **FAIL（SIGSEGV ×2）** | 51409 启动期崩；51561 选完 r78proj 后、manifest 前崩 |

崩溃栈（`llvm-symbolizer` 对 `projects/prebuilt/libconcat_ohos.so`）：

```
#00/#01  /vendor/lib64/passthrough/libmaleoon_v200.so
#02  <wgpu_hal::vulkan::Device as wgpu_hal::Device>::create_bind_group_layout
#03  <wgpu_core::device::resource::Device>::new
#04  Adapter::create_device_and_queue_from_hal
#05  Adapter::create_device_and_queue
#07  Global::adapter_request_device
#08  wgpu::api::adapter::Adapter::request_device
#09  concat_render::gpu::WgpuCompositor::on_rung
#10  concat_render::ladder::Ladder::climb
```

头两帧落在 Mali 驱动、地址 `0xffffffff00000ff8`（`SEGV_MAPERR`），且崩溃发生在 `request_device` 的 bind group layout 创建阶段；与素材大小/解码路径无关，属于驱动侧随机失败。后续可在 `request_device` 外包 `catch_unwind` + 重试一次 device，或把首个 `create_bind_group_layout` 推迟到首帧渲染并重试。

关键日志：

```
relink list failed path=file://docs/.../测试: No such file or directory
relink list ok path=/storage/Users/currentUser/Download/测试 entries=8
relink copy src=file://docs/.../%E6%B5%8B%E8%AF%95/d6.mp4 dst=.../relinked/1796116180082/d6.mp4
relink copy src=file://docs/.../%E6%B5%8B%E8%AF%95/missing.mp4 dst=.../relinked/1796116180082/missing.mp4
relink folder picked -> mode=folder copied=2 skipped=6 bytes=93144 wall=2 dest=.../relinked/1796116180082
pick_result_calls=1 pick_cancel_calls=3 last_pick_path=.../relinked/1796116180082
```

## 四、操作经验（真机坐标 2880×1920）

- `uitest uiInput` 只认 **physical 像素**；截图 2880×1920 缩到 1592×1086 显示，换算约 ×1.81。
- 文件夹选择器进入子目录必须用 **`uitest uiInput doubleClick`**（`dblclick` 不是合法子命令，会被静默忽略）；单击只勾选复选框。
- `Download/测试` 是已有目录，可直接用 hdc 写入夹具；`Download` 根不能新建目录（SELinux）。
- 打开工程用左侧 “Open project” 按钮（physical ≈ 242,216），不是 Ctrl+O；选择器支持搜索框（`uitest uiInput inputText`，中文/ASCII 混输可能触发 IME 组合，建议用纯数字或英文关键词）。

## 五、遗留与下一轮建议

1. **⑯ 后续**：soak 已到 10 次并复现 1 次崩溃；下一步把 `request_device` 加 `catch_unwind` 重试，或延迟首个 bind group layout，再跑 20 次验证崩溃率。
2. **⑰ picked 配额按 recents LRU**：`recents.json` 已有 `path/name/openedAt`，可按 `openedAt` 升序淘汰、保护最新一条；当前仍是 mtime 策略。
3. **16:51 SIGSEGV 与 17:37 SIGSEGV 同签名**：均为 Mali `libmaleoon_v200.so` + `create_bind_group_layout`，可合并为一条驱动兼容性缺陷跟踪。
4. **设置页 full maps 开关**：目前只有 HUD “全 maps 开/关”，产品化可补。
5. **官方资产 diff**：r85 未改 `concat-upstream`，下一轮跑一次 260 文件零 diff 复验。
