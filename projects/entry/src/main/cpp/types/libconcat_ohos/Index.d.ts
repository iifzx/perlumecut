// concat-ohos NAPI 类型声明（M0 探针）：与 port/engine/crates/concat-ohos 的
// #[napi] 导出一一对应。

/**
 * 离屏渲染一帧探针 UI 到 PNG。
 * @param dir 落盘目录（空串用沙箱 files 目录）
 * @returns 尺寸/耗时/字体统计/PNG 路径的文本
 */
export const uiProbe: (dir: string, width: number, height: number, scale: number) => string

/**
 * 把探针 UI 挂到 XComponent surface 上并启动渲染线程。
 * @param surfaceId XComponentController.getXComponentSurfaceId()
 * @returns 启动结果文本
 */
export const uiOpen: (surfaceId: string, width: number, height: number, scale: number) => string

/** 启动官方 concat Slint 前端（R1-GL：femtovg + EGL 直接画到 surface）。 */
export const uiOpenOfficialGl: (surfaceId: string, width: number, height: number, scale: number) => string

/** 启动官方 concat Slint 前端。 */
export const uiOpenOfficial: (surfaceId: string, width: number, height: number, scale: number) => string

/** 注册当前模块 XComponent 的原生触摸、鼠标、滚轮和键盘回调。 */
export const uiAttachInput: () => string

/** ArkTS 根节点键盘回退；与原生 XComponent 回调按时间戳去重。 */
export const uiKeyEvent: (eventType: number, keyCode: number, timestampNs: number) => void

export type ImeRequestCallback = (
  enabled: boolean,
  text: string,
  cursor: number,
  anchor: number,
  preedit: string,
  left: number,
  top: number,
  width: number,
  height: number,
  inputType: number,
) => void

/** 注册 Slint 输入法请求回调；坐标与光标均为 UTF-16/物理像素。 */
export const uiAttachIme: (callback: ImeRequestCallback) => string

/** 注销 Slint 输入法请求回调。 */
export const uiDetachIme: () => string

/** 向 Slint 发送 IME 事件：0 提交、1 组合、2/3 删除、4 移动、5 回车、6 选择。 */
export const uiImeEvent: (action: number, text: string, start: number, end: number) => void

export type PickerRequestCallback = (title: string, start: string) => void

/** 注册 ArkTS 系统文件夹选择器；Rust 的 pick_folder 会同步等回信。 */
export const uiAttachPicker: (callback: PickerRequestCallback) => string

/** 选择器回信：沙箱目录路径，空串表示取消。 */
export const uiPickerResult: (path: string) => string

export type FilesPickerRequestCallback = (requestId: number, title: string, suffixesCsv: string) => void

/** 注册 ArkTS 文件选择器；媒体库 Import 走这里，回信见 uiFilesResult。 */
export const uiAttachFilesPicker: (callback: FilesPickerRequestCallback) => string

/** 文件选择器回信：请求 id 与沙箱里的素材副本；空数组表示取消。 */
export const uiFilesResult: (requestId: number, paths: string[]) => string

/** 拷贝完成后打开工程：官方 pick_folder 已回空时的独立入口。 */
export const uiOpenProjectAt: (path: string) => string

/**
 * 崩溃兜底（r83）：安装信号处理器、扫描上次未正常退出的现场、写本次会话标记。
 * @param dir 崩溃目录（ArkTS 传 `<filesDir>/crash`）
 */
export const uiCrashBoot: (dir: string) => string

/** 自测：触发一次受控崩溃（segv/abort），验证信号处理器落盘。 */
export const uiTestCrash: (kind: string) => string

/** 双指捏合夹具：把两根手指直接喂进输入队列（uitest 注不进多点）。坐标是物理像素。 */
export const uiTestPinch: (x1: number, y1: number, x2: number, y2: number, steps: number) => string

/** 崩溃报告诊断开关：true 时报告附整份 maps；默认只写模块表（r84）。 */
export const uiCrashFullMaps: (enabled: boolean) => string

export type ExportFinishedCallback = (path: string) => void

/** 注册导出落盘器：成片写完后由 ArkTS 拷到导出页选的目录。 */
export const uiAttachExportPublisher: (callback: ExportFinishedCallback) => string

/** 导出页 Browse 选中外部目录后，把发布器置为待命。 */
export const uiSetExportTarget: (armed: boolean) => string

/** ArkTS 拷完成片后回信：ok 与最终位置/原因。 */
export const uiPublishResult: (ok: boolean, message: string) => string

export type TtsRequestCallback = (requestId: number, text: string, path: string, speed: number) => void

/** 注册系统 TTS；官方 speech 引擎的「手机声音」会同步等回信。 */
export const uiAttachTts: (callback: TtsRequestCallback) => string

/** 系统 TTS 写完 WAV（或失败）后回信。 */
export const uiTtsResult: (requestId: number, ok: boolean, message: string) => string

export type AudioRequestCallback = (requestId: number, op: string, path: string, value: number) => void

/** 注册麦克风；官方 record 的旁白录制会同步等回信（open/begin/end）。 */
export const uiAttachAudio: (callback: AudioRequestCallback) => string

/** 麦克风开好（或失败）后回信；rate 是采样率。 */
export const uiAudioOpened: (id: number, ok: boolean, message: string, rate: number) => string

/** 一条 take 的文件建好后回信。 */
export const uiAudioBegin: (id: number, ok: boolean, message: string) => string

/** take 写完 WAV 后回信；seconds 是暂停剪掉后的时长。 */
export const uiAudioFinished: (id: number, ok: boolean, message: string, seconds: number) => string

/** 每个采样块的电平/已录秒数。 */
export const uiAudioLevel: (id: number, peak: number, rms: number, clipped: boolean, seconds: number, heard: boolean) => string

/** 采集中途出错。 */
export const uiAudioError: (id: number, message: string) => string

/** 系统主题：开窗前与每次系统配置变化时调用；未手选主题时窗口跟随系统（r144）。 */
export const uiSystemDark: (dark: boolean) => string

/** 系统语言：Configuration.locale，开窗前调用；首次打开界面跟随设备语言（r150）。 */
export const uiSystemLocale: (locale: string) => string

/** 测试钩子：忘掉设置里手选的主题，回到跟随系统（r144）。 */
export const uiThemeFollowTest: () => string

/** 系统字体缩放：Configuration.fontSizeScale，启动与配置变化时调用，手选百分比优先（r145）。 */
export const uiSystemFontScale: (scale: number) => string

/** 媒体会话状态（r148）：`{opened,title,playing,positionMs,durationMs}` 的 JSON。 */
export const uiMediaState: () => string

/** 媒体会话命令（r148）：play/pause/toggle/stop，seek 的 value 是毫秒。 */
export const uiMediaCommand: (action: string, value: number) => string

export type LogShareCallback = (paths: string[]) => void

/** 注册日志分享：Settings 的 Share the log 把本轮/上轮日志交给 Share Kit（r144）。 */
export const uiAttachLogSharer: (callback: LogShareCallback) => string

export type ExportShareCallback = (path: string) => void

/** 注册成片分享：导出完成页的 Share 把成片交给 Share Kit（r146）。 */
export const uiAttachExportSharer: (callback: ExportShareCallback) => string

export type GallerySaveCallback = (path: string) => void

/** 注册图库保存：导出完成页的 Save to gallery 用系统授权弹窗写入图库（r147）。 */
export const uiAttachGallerySaver: (callback: GallerySaveCallback) => string

/** Phase 6 原生壳事件：Rust 以 JSON 字符串推来打开/关闭/快照（r156）。 */
export type ShellEventCallback = (event: string) => void

/** 注册原生壳事件回调；注册前壳不接管设置/文档/报告浮层。 */
export const uiAttachShell: (callback: ShellEventCallback) => string

/** 原生壳模式：`hybrid`（Slint 编辑器 + 原生浮层）或 `slint`（全部用 Slint）。 */
export const uiShellSetMode: (mode: string) => string

/** 原生壳动作：转成 SettingsMsg/InfoMsg，在 Slint 线程上应用。 */
export const uiShellDispatch: (action: string, payload: string) => string

/** 从原生壳侧打开浮层（HUD 自测用）：kind = settings/docs/report。 */
export const uiShellOpen: (kind: string, page: number) => string

/**
 * 原生壳的快捷键捕获（r157）：keyCode 与修饰键状态交给 Rust，
 * 按编辑器同一张键表绑定到正在监听的 Shortcuts 行。
 */
export const uiShellKey: (code: number, shift: boolean, alt: boolean, control: boolean,
  meta: boolean) => string

/** surface 首次就绪（XComponent onSurfaceCreated）。 */
export const uiSurfaceReady: (surfaceId: string, width: number, height: number) => string

/** surface 尺寸变化（XComponent onSurfaceChanged）。 */
export const uiSurfaceChanged: (surfaceId: string, width: number, height: number) => string

/** surface 销毁（XComponent onSurfaceDestroyed）；上屏停止，等下次 created 重建。 */
export const uiSurfaceDestroyed: (surfaceId: string) => string

/** 设置 surface 的物理/逻辑比例（真实 density）。 */
export const uiSetSurfaceScale: (scale: number) => string

/** 窗口避让区（刘海/挖孔、状态栏），单位物理像素；开窗前送入，Slint 根组件按它让位。 */
export const uiSetSafeInsets: (top: number, right: number, bottom: number, left: number) => string

/**
 * 挖孔在窗口顶边的位置与宽度，单位逻辑像素（r152）。
 * 标题栏只把项目名挪到挖孔左边或右边，界面本身不再往下让。
 */
export const uiSetNotch: (left: number, width: number) => string

export type LinkOpenerCallback = (url: string) => void

/** 注册浏览器桥：GitHub 卡片与报告页的「在浏览器打开」都交给 ArkTS（r152）。 */
export const uiAttachLinkOpener: (callback: LinkOpenerCallback) => string

/** 切后台：停止出帧。 */
export const uiPause: () => string

/** 事件循环已因 Quit/关闭窗口结束：ArkTS 侧据此 terminateSelf（r136）。 */
export const uiQuitRequested: () => boolean

/** 人声分离自检：素材进沙箱后跑一次真实的 Spleeter（r131）。 */
export const uiVoiceSelftest: () => string

/** ONNX Runtime 库探针：只加载并查符号，不建 Session（r131）。 */
export const uiOrtProbe: () => string

/** ORT 分步探针：C API 逐调用落盘 files/ort-steps.log（r132）。 */
export const uiOrtSteps: () => string

/** 回前台：恢复出帧。 */
export const uiResume: () => string

/** 请求渲染线程退出。 */
export const uiClose: () => string

/** 运行时计数与最近一次错误。 */
export const uiStats: () => string

/** 清空输入/帧时间直方图与计数。 */
export const uiResetMetrics: () => string

/** 清空运行时错误。 */
export const uiClearError: () => string

declare const concatOhos: {
  uiProbe: typeof uiProbe
  uiOpen: typeof uiOpen
  uiOpenOfficial: typeof uiOpenOfficial
  uiOpenOfficialGl: typeof uiOpenOfficialGl
  uiAttachInput: typeof uiAttachInput
  uiKeyEvent: typeof uiKeyEvent
  uiAttachIme: typeof uiAttachIme
  uiDetachIme: typeof uiDetachIme
  uiImeEvent: typeof uiImeEvent
  uiAttachPicker: typeof uiAttachPicker
  uiPickerResult: typeof uiPickerResult
  uiAttachFilesPicker: typeof uiAttachFilesPicker
  uiFilesResult: typeof uiFilesResult
  uiOpenProjectAt: typeof uiOpenProjectAt
  uiCrashBoot: typeof uiCrashBoot
  uiTestCrash: typeof uiTestCrash
  uiTestPinch: typeof uiTestPinch
  uiCrashFullMaps: typeof uiCrashFullMaps
  uiAttachExportPublisher: typeof uiAttachExportPublisher
  uiSetExportTarget: typeof uiSetExportTarget
  uiPublishResult: typeof uiPublishResult
  uiAttachTts: typeof uiAttachTts
  uiTtsResult: typeof uiTtsResult
  uiAttachAudio: typeof uiAttachAudio
  uiAudioOpened: typeof uiAudioOpened
  uiAudioBegin: typeof uiAudioBegin
  uiAudioFinished: typeof uiAudioFinished
  uiAudioLevel: typeof uiAudioLevel
  uiAudioError: typeof uiAudioError
  uiSystemDark: typeof uiSystemDark
  uiSystemLocale: typeof uiSystemLocale
  uiThemeFollowTest: typeof uiThemeFollowTest
  uiSystemFontScale: typeof uiSystemFontScale
  uiMediaState: typeof uiMediaState
  uiMediaCommand: typeof uiMediaCommand
  uiAttachLogSharer: typeof uiAttachLogSharer
  uiAttachExportSharer: typeof uiAttachExportSharer
  uiAttachGallerySaver: typeof uiAttachGallerySaver
  uiAttachShell: typeof uiAttachShell
  uiShellSetMode: typeof uiShellSetMode
  uiShellDispatch: typeof uiShellDispatch
  uiShellOpen: typeof uiShellOpen
  uiShellKey: typeof uiShellKey
  uiSurfaceReady: typeof uiSurfaceReady
  uiSurfaceChanged: typeof uiSurfaceChanged
  uiSurfaceDestroyed: typeof uiSurfaceDestroyed
  uiSetSurfaceScale: typeof uiSetSurfaceScale
  uiSetSafeInsets: typeof uiSetSafeInsets
  uiSetNotch: typeof uiSetNotch
  uiAttachLinkOpener: typeof uiAttachLinkOpener
  uiPause: typeof uiPause
  uiQuitRequested: typeof uiQuitRequested
  uiVoiceSelftest: typeof uiVoiceSelftest
  uiOrtProbe: typeof uiOrtProbe
  uiOrtSteps: typeof uiOrtSteps
  uiResume: typeof uiResume
  uiClose: typeof uiClose
  uiStats: typeof uiStats
  uiResetMetrics: typeof uiResetMetrics
  uiClearError: typeof uiClearError
}

export default concatOhos
