# 第四十八轮：工程视频导出到文件与相册、授权弹窗实名（v65）

> 日期：2026-11-27 · 设备 `45P0225805000443`（WEB-W00，MatePad Pro 13.2）· HarmonyOS 7.0.0.111
> 构建：`1000065` · **引擎零改动**（SO 仍 `efa62b92…`）· 证据：`port/testdata/r48/`
> 承接 `docs/44` §19.4：导出文件只在应用沙箱，下一步补“导出到文件”与相册保存

## 一、结论

- 工程视频现在有两条**用户可直接取用**的出口：
  - **视频到文件**：`DocumentViewPicker.save`，默认名 `concutharmony-project.mp4`，视频类型过滤，
    用户自选目录；应用只拿 URI，不申请全盘文件权限。
  - **保存至图库**：`SaveButton` 安全控件 + `photoAccessHelper.createAsset`，首次点击由系统弹
    “安全保存图片和视频”授权，之后复用授权。
- 两条出口都**逐字节一致**：15,278,086B / `d6c3b065…`，文件落在
  `/storage/media/100/local/files/Docs/concutharmony-project.mp4`，相册资产
  `file://media/Photo/42460/VID_1795766819_026/工程视频-20261127-160519.mp4`。
- **不需要声明 `ohos.permission.WRITE_IMAGEVIDEO`**：SaveButton 的临时授权已足够；构建只报
  ArkTS 权限提示，真机未出现 201。
- 首次授权弹窗原来显示 **“label”**（`EntryAbility_label` 的字面值）；本轮改为
  `ConcutHarmony`，全新安装后弹窗实测实名，与桌面图标一致。
- **videoReady 门禁**：没有工程视频时，“视频到文件”和“保存到相册”都不可点；导出成功后立即可用，
  强停重启后按沙箱文件存在性恢复。
- 拷贝改为**异步 `fs.copyFile`**：15MB 不再占用 UI 线程，为后续 4K/长片留出空间。
- 带音时间线也通过：300 帧 / 14.7MB / 4.2s / AAC 2ch 48kHz；相册资产与沙箱逐字节一致，
  `ffprobe` 复核 10.000s、1920×1080 H.264 + AAC LC 2ch 48kHz。

## 二、实现

### 2.1 两个入口（`Player.ets`）

- 工程操作区第二行：`导出视频` / `视频到文件` / `SaveButton(保存至图库)` / “视频已就绪”状态。
- `videoReady` 在 `aboutToAppear` 用 `fs.accessSync(projectVideoPath())` 初始化；导出成功后置
  `true`。无视频时 SaveButton 不挂载，用普通禁用按钮占位，避免无效授权。
- **视频到文件**：
  - `DocumentViewPicker.save({ newFileNames: ['concutharmony-project.mp4'], fileSuffixChoices: ['视频|.mp4'] })`
  - 空 URI 视为取消；`fs.openSync(uri, READ_WRITE | TRUNC)` 后 `await fs.copyFile(sandbox, dest.fd)`。
- **保存至图库**：
  - `SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY })`
  - 回调 `result === SaveButtonOnClickResult.SUCCESS` 后，
    `photoAccessHelper.getPhotoAccessHelper(context).createAsset(PhotoType.VIDEO, 'mp4', { title })`
  - 拿到 media URI 后同样 `await fs.copyFile`。
- 取消：文件页关闭返回码 `139000042` 或空 URI，统一提示“已取消保存”。

### 2.2 授权与命名

- **不声明 WRITE_IMAGEVIDEO**：API 文档明确“无权限时可用安全组件或授权弹窗创建媒体资产”，
  本轮按此路径落地，真机通过。
- **授权弹窗实名**：弹窗读取 `EntryAbility_label`。原 `string.json` 是 `label`，现改为
  `ConcutHarmony`（与 `app_name` 一致）。
- **相册标题**：改为本地时间 `工程视频-YYYYMMDD-HHMMSS`，不含扩展名与非法字符；
  同一秒重复保存才会撞名。
- SaveButton 样式只设宽高与字号，不遮挡、不裁剪，符合安全控件约束；未出现授权失败。

## 三、真机结果

| # | 用例 | 结果 |
|---|---|---|
| 1 | 全新安装（无工程、无视频） | “尚无导出视频”；`视频到文件`/`保存到相册` 均为禁用占位 |
| 2 | 单片段静音导出 | 300 帧 / 14.6MB / 3.6s / 静音；“视频已就绪” |
| 3 | 视频到文件 | 系统“选择路径”、默认名与视频类型正确；落 Docs，15,278,086B / `d6c3b065…` == 沙箱 |
| 4 | 同名文件再次保存 | 弹“文件已存在，要替换它？”；替换后哈希不变 |
| 5 | 关闭保存页 | “已取消保存”，源文件与目标文件均不变 |
| 6 | 首次保存到相册 | 弹“仅允许“ConcutHarmony”在您点击此按钮时保存图片和视频至图库。”；允许后成功 |
| 7 | 连续再次保存到相册 | 不再弹窗，新增资产；字节仍一致 |
| 8 | 强停重启 | “视频已就绪”保留；重新导出与两条保存均复测通过 |
| 9 | 有声时间线 | 300 帧 / 14.7MB / 4.2s / AAC 2ch 48kHz；相册资产 15,383,092B / `93f38529…` |
| 10 | 最终构建（异步拷贝 + 可读标题） | 文件与相册均为 `d6c3b065…`；相册标题 `工程视频-20261127-160519` |

- 相册资产用 `mediatool query` 查到 URI，再 `mediatool recv` 拉回沙箱外校验 SHA256：
  四次保存（v64 导出、v65 首版、异步版、最终版）都与**同一次会话的沙箱文件**逐字节相同。
- `mediatool` 报告的物理路径在 `/storage/cloud/100/files/Photo/...`，URI 是
  `file://media/Photo/...`；以内容哈希为准。
- 文件保存在 `Docs` 根目录；系统保存页的默认位置由系统记忆，应用不参与。

## 四、导出稳定性的旁证

| 轮次 | 导出 | 字节 |
|---|---|---|
| v64 | 单片段静音 | 15,278,083B / `8820592d…` |
| v65 首版 | 单片段静音 | 15,278,091B / `18a46236…` |
| v65 最终 | 单片段静音 | 15,278,086B / `d6c3b065…` |
| v65 最终 | 有声演示 | 15,383,092B / `93f38529…` |

- 保存链路本身不改一个字节；三次静音导出的差异仍在编码器变体范围内（`docs/44` §19.2 的
  10/300 帧、54.58dB 同型），不是保存引入。

## 五、构建与设备

| 项 | 值 |
|---|---|
| 最终 HAP | 185,326,204B，sha256 `08fdbc5e…`，versionCode `1000065` |
| 中间 HAP | `23be4372…`（首版）、`48c3fff9…`（改 label）、`761a777c…`（异步拷贝） |
| 引擎 SO | `efa62b92…`，35,369,856B（与 v64 相同，未重编） |
| 构建 | hvigor 26.0s（最终）；四轮打包均 `BUILD SUCCESSFUL` |
| 设备 | uptime 18h09（15:47–16:07 测试窗），load 11.82 / 12.45 / 12.56 |
| 温度 | 电池 26.0 / 充电口 25.681 / 射频 24.238 / 外壳三面 28.0 / system_h 26.285°C |

## 六、边界与下一步

1. **相册是追加资产**：同一片子多次保存会产生多条带时间戳的记录，没有“覆盖最近一条”或去重。
   若产品要求“只保留最新”，需要 `MediaAssetChangeRequest` 删除旧资产或按工程 ID 复用标题。
2. **拒绝授权分支**只在代码里处理（提示“保存到相册未获授权”），本轮未实测拒绝路径。
3. **文件保存位置由系统决定**；应用拿到的是 URI，卸载后用户文件仍在 `Docs`，不受沙箱清理影响。
4. **4K / 长片未开放**：当前固定 1080p。异步拷贝解决了 UI 阻塞，但媒体库临时授权在 API 20+
   只有 1 分钟，4K 长片写入时限需单独真机复核。
5. **工程 JSON 仍不打包媒体**：跨设备迁移仍缺媒体清单与素材复制，当前 JSON 不是完整迁移包。
6. **工程导出码控固定 VBR**：Saver/CQ 与码率选项还没接到 `renderProjectWithAudio`；
   若要产品化多档，先做同一时间线的参数矩阵回归，再暴露 UI。

## 七、证据清单

`port/testdata/r48/`：

- `results.txt`、`sha256.txt`、`thermal-v65.txt`、`thermal-v65-final.txt`、`device-v65.txt`
- `r48-start.jpeg`、`r48-picker.jpeg`、`r48-gallery-dialog2.jpeg`（修名前“label”）、
  `r48-gallery-dialog3.jpeg`（实名 ConcutHarmony）、`r48-gallery-after.jpeg`、`r48-final.jpeg`、
  `r48-final2.jpeg`
- `live-start.json`、`live-after-file-save.json`、`picker-texts.txt`
- `r48-gallery-audio.mp4`（从媒体库拉回的带音资产）
- `r48-build-v65.txt`、`r48-build-v65b.txt`、`r48-build-v65c.txt`、`r48-build-v65d.txt`

## 八、下一轮建议

- 优先做 **工程导出参数化**（1080p/4K、CBR/VBR/Saver）并在同一时间线上回归，
  通过后再暴露 4K 与码控选项；相册追加与去重策略可一并定。
- 媒体清单/素材复制作为跨设备迁移的独立一轮，不与码控混做。
