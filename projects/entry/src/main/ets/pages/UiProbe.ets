// 官方 Slint 前端验证页：XComponent surface → libconcat_ohos.so → 原生缓冲上屏。
// AGPL-3.0-or-later。M0 期间保留诊断 HUD，后续由 ArkTS 平台服务页替代。

import concatOhos, { AudioRequestCallback, ExportFinishedCallback, ExportShareCallback, FilesPickerRequestCallback, GallerySaveCallback, ImeRequestCallback, LinkOpenerCallback, LogShareCallback, PickerRequestCallback, TtsRequestCallback } from 'libconcat_ohos.so'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { inputMethod } from '@kit.IMEKit'
import { fileIo as fs, picker, fileUri } from '@kit.CoreFileKit'
import { common, ConfigurationConstant, wantAgent, WantAgent } from '@kit.AbilityKit'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { notificationManager } from '@kit.NotificationKit'
import { systemShare } from '@kit.ShareKit'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { i18n } from '@kit.LocalizationKit'
import { uniformTypeDescriptor as utd } from '@kit.ArkData'
import { BusinessError } from '@kit.BasicServicesKit'
import { taskpool, util } from '@kit.ArkTS'
import { copyPickedFiles, copyProjectAssets } from '../common/CopyTask'
import { CopyJob, CopyProgress, CopyResult, PickedFilesJob } from '../common/CopyIo'
import { SystemTts } from '../common/Tts'
import { SystemRecorder } from '../common/Recorder'
import { SystemMediaSession } from '../common/MediaSession'
import { refreshRecentProjectForms } from '../common/RecentProjects'
import { writePrivacyAccepted } from '../common/Privacy'
import { M0ProbeDialog } from './M0ProbeDialog'
import { ShellOverlay } from './ShellOverlay'
import { HomeLayer } from './HomeLayer'
import { EditorChrome } from './EditorChrome'
import { uiMaterial, window } from '@kit.ArkUI'
import BuildProfile from 'BuildProfile'

// Phase 6 M1：Rust 推来的原生壳事件（字段不全会按需取）。
interface ShellChromeLite {
  blocked?: boolean
}

interface ShellEventLite {
  type: string
  overlay?: string
  theme?: Object
  chrome?: ShellChromeLite
}

/// 只取 theme 里的一位数（r166 状态栏字色跟明暗走）。
interface ShellThemeLite {
  dark: boolean
}

interface ProjectManifest {
  name?: string
}

// picked 配额淘汰的候选目录（r84 ⑪；r86 加最近打开时间）。
interface PickedCandidate {
  name: string
  dir: string
  bytes: number
  mtime: number
  // recents.json 的 openedAt；不在 recents 里为 -1（先淘汰）。
  openedAt: number
}

// recents.json 的一行（只取配额要用的两个字段）。
interface RecentEntry {
  path?: string
  openedAt?: number
}

// LRU 夹具写进 recents.json 的一条完整工程记录（官方 ProjectInfo 形状）。
interface RecentProject {
  path: string
  name: string
  width: number
  height: number
  rateNum: number
  rateDen: number
  canvas: number[]
  openedAt: number
}

// 目录枚举结果：entries 是 listFile 返回的相对项（带前导 /）。
interface FolderListing {
  base: string
  entries: string[]
}

// XComponent surface 的三个生命周期回调只能通过继承 XComponentController 拿到；
// 拿到后立刻转发给 Rust，presenter 按代际重建原生窗口（docs/55）。
class SlintSurfaceController extends XComponentController {
  onCreated: (surfaceId: string, width: number, height: number) => void = () => {}
  onChanged: (surfaceId: string, width: number, height: number) => void = () => {}
  onDestroyedEvent: (surfaceId: string) => void = () => {}

  onSurfaceCreated(surfaceId: string): void {
    const rect = this.getXComponentSurfaceRect()
    this.onCreated(surfaceId, rect.surfaceWidth, rect.surfaceHeight)
  }

  onSurfaceChanged(surfaceId: string, _rect: SurfaceRect): void {
    // onSurfaceChanged 的 rect 字段随 API 版本不同，统一以 controller 的实际矩形为准。
    const current = this.getXComponentSurfaceRect()
    this.onChanged(surfaceId, current.surfaceWidth, current.surfaceHeight)
  }

  onSurfaceDestroyed(surfaceId: string): void {
    this.onDestroyedEvent(surfaceId)
  }
}

@Entry
@Component
struct UiProbe {
  @State statusText: string = '等待 XComponent 表面…'
  @State statsText: string = ''
  private lastInputStats: string = ''
  @State probeText: string = ''
  @State surfaceText: string = ''
  @State hudVisible: boolean = BuildProfile.DEBUG
  // 上架合规：首次启动的隐私政策同意（EntryAbility 用 PersistentStorage 落盘）。
  @StorageLink('privacyAccepted') privacyAccepted: string = 'false'
  // 系统深浅色（r144）：EntryAbility 写 AppStorage；未手选主题时窗口跟随。
  @StorageLink('systemDark') @Watch('onSystemDarkChanged') systemDark: boolean = false
  // 系统字体缩放（r145）：未在设置里手选界面缩放时，窗口跟随这个倍数。
  @StorageLink('systemFontScale') @Watch('onSystemFontScaleChanged') systemFontScale: number = 1.0
  // 自动化夹具开关（r144）：aa start --ps themeFollowTest 1。
  @StorageLink('themeFollowTest') themeFollowTest: boolean = false
  // 字体缩放夹具（r145）：aa start --ps fontScaleTest 1.75。
  @StorageLink('fontScaleTest') fontScaleTest: number = 0
  // 最近工程卡片（r149）：卡片点了某条工程时 EntryAbility 写这里，
  // Slint 跑起来后交给 Rust 的 open_project_later。
  @StorageLink('pendingProjectPath') @Watch('onPendingProjectChanged') pendingProject: string = ''
  // 桌面卡片刷新用：recents.json 的 mtime+size 变了才推一次。
  private recentFormsStamp: string = ''
  // 工程导入进度：只在导入时出现，完成后 2 秒收起（诊断层，不是产品 UI）。
  @State private importBusy: boolean = false
  @State private importPercent: number = 0
  @State private importLabel: string = ''
  @State private imeText: string = ''
  @State private imeCursor: number = 0
  @State private imeAnchor: number = -1
  @State private imeInputType: InputType = InputType.Normal
  @State private imeCursorRect: inputMethod.CursorInfo = { left: 0, top: 0, width: 1, height: 1 }
  // 自测开关：compact 改 surface 尺寸，验证 surface changed → 窗口重排。
  @State private compact: boolean = false
  private controller: SlintSurfaceController = new SlintSurfaceController()
  // Phase 6 M0：三种原生浮层变体共用一份内容，控制器在 aboutToAppear 里建。
  // m0Active 记录当前打开的是哪一只；空串表示没有浮层。
  private m0Material: CustomDialogController | null = null
  private m0Plain: CustomDialogController | null = null
  private m0Custom: CustomDialogController | null = null
  private m0Active: string = ''
  private m0StatsAtOpen: string = ''
  private m0Requested: string = ''
  private m0AppearedAt: number = 0
  private m0CloseAt: number = 0
  private m0RequestAt: number = 0
  // P1 附加探针：页面内 overlay（不建子窗口），验证 backdropBlur 能否吃 XComponent。
  @State private m0PageVisible: boolean = false
  private m0PageShownAt: number = 0
  // Phase 6 M1：原生设置/文档/报告浮层（Rust 是唯一数据源）。
  @State private shellVisible: boolean = false
  @State private shellKind: string = 'settings'
  @State private shellSnapshot: string = ''
  @State private shellThemeJson: string = ''
  /// 上一次写给系统状态栏的字色档位（'dark' 界面用白字）。
  private statusBarTone: string = ''
  @State private shellHybrid: boolean = true
  private shellPaused: boolean = false
  private shellAttached: boolean = false
  // Phase 6 M2-a：原生首页（r158）。Rust 在启动页（没有工程）时推
  // `shell.home.open` / `shell.home.snapshot`，工程打开后推 close。
  @State private homeVisible: boolean = false
  @State private homeSnapshot: string = ''
  @State private homeHasSheet: boolean = false
  // Phase 6 M2-b：原生编辑器顶栏（r159）。工程打开时 Rust 推
  // `shell.chrome.open` / `snapshot`，Slint 侧同时把标题条收起并预留 48vp。
  @State private chromeVisible: boolean = false
  @State private chromeSnapshot: string = ''
  @State private chromeThemeJson: string = ''
  @State private chromeHasMenu: boolean = false
  @State private chromeCloseMenuToken: number = 0
  // 顶栏快照里的 blocked：Slint 的导出/信息等模态浮层开着。此时返回键
  // 不能关工程（浮层盖着编辑器），吞掉即可（r160）。
  @State private chromeBlocked: boolean = false
  // 返回键连按保护：key-down 与 onBackPress 可能各来一次。
  private lastBackAt: number = 0
  // IME 收键盘与 onBackPress 之间留 400 ms 窗口，防同一次 Back 连关工程（M3-b）。
  private imeBackAt: number = 0
  private imeTextController: TextInputController = new TextInputController()
  private imeService: inputMethod.InputMethodController | null = null
  private imeAttached: boolean = false
  // attach 连续失败次数：给 2in1 上偶发的「输入框还没焦点」一点重试余量（r151）。
  private imeAttachFailures: number = 0
  private imeListenersReady: boolean = false
  @State private imeActive: boolean = false
  private previewText: string = ''
  private previewStart: number = -1
  private opened: boolean = false
  private statsTimer: number = -1
  // 菜单 Quit / 关闭窗口后，Rust 的事件循环已退出；这里只结束 Ability 一次。
  private quitHandled: boolean = false
  private surfaceTimer: number = -1
  private hudTimer: number = -1
  private pickerAttached: boolean = false
  private linkAttached: boolean = false
  // 旧副本迁移只跑一次（冷启动 800 ms 后，等 recents.json 落盘）。
  private pickedGcDone: boolean = false
  // r84 崩溃报告诊断开关：默认只写模块表；打开后额外附整份 /proc/self/maps。
  private crashFullMaps: boolean = false
  private filesPickerAttached: boolean = false
  private exportPublisherAttached: boolean = false
  // 系统 TTS：官方 speech 引擎的「手机声音」，合成到 WAV 后回信（r129）。
  private ttsAttached: boolean = false
  private systemTts: SystemTts = new SystemTts()
  // 旁白录制：官方 record 的麦克风走 AudioCapturer（r130）。
  private audioAttached: boolean = false
  private systemRecorder: SystemRecorder = new SystemRecorder()
  // 导出页 Browse 选中的“保存到”文件 URI；成片写完由发布器拷过去（docs/70）。
  private exportTargetUri: string = ''
  private exportTargetLabel: string = ''
  // 后台导出（r144）：uiStats 的 export_running/export_progress 驱动
  // BackgroundTaskManager 与通知；上一次的完成/失败计数用来分辨结束原因。
  private exportRunning: boolean = false
  private exportDoneSeen: number = 0
  private exportFailsSeen: number = 0
  private exportPercent: number = -1
  private exportTaskActive: boolean = false
  private exportAgent: WantAgent | null = null
  private exportNotifyId: number = 4201
  // 通知授权（r144）：首次导出时问一次；系统开关关闭时不反复 publish 刷错误。
  private notificationEnabled: boolean = false
  private notificationAsked: boolean = false
  // 日志分享（r144）：Settings 的 Share the log 拉起 Share Kit。
  private logSharerAttached: boolean = false
  // 成片分享（r146）：导出完成页的 Share 拉起 Share Kit。
  private exportSharerAttached: boolean = false
  // 图库保存（r147）：导出完成页的 Save to gallery 走系统授权弹窗。
  private gallerySaverAttached: boolean = false
  // 系统播控（r148）：工程名/播放头写进 AVSession，播控中心/锁屏/耳机命令回来走 transport。
  private mediaSession: SystemMediaSession = new SystemMediaSession()
  // 主题跟随夹具：files/theme-follow-test.flag 存在时忘掉手选主题一次。
  private themeFollowTestDone: boolean = false
  private fontScaleTestDone: boolean = false
  private projectLabel: string = 'concat-export'
  private currentSurfaceId: string = ''
  private currentWidth: number = 0
  private currentHeight: number = 0
  // 刘海安全区（r151）：EntryAbility 把窗口避让区（px）放进 AppStorage，
  // 开窗前送进 Slint；Slint 根组件用 safe-area-insets 给标题栏让位。
  // r152：顶边上的挖孔另外给一份横向位置与宽度（已换成逻辑 px），标题栏
  // 靠它把项目名挪到挖孔左边或右边，界面本身不再往下让。
  @StorageLink('safeAreaTopPx') @Watch('onSafeAreaTopChanged') private safeAreaTopPx: number = 0
  @StorageLink('safeAreaNotchLeftPx') @Watch('onSafeAreaTopChanged') private safeAreaNotchLeftPx: number = 0
  @StorageLink('safeAreaNotchWidthPx') @Watch('onSafeAreaTopChanged') private safeAreaNotchWidthPx: number = 0
  private lastImeStats: string = ''
  private lastProbeStats: string = ''
  // 崩溃兜底的上次启动摘要：跟随 10 s 心跳重播，避免被渲染日志挤出 hilog 缓冲。
  private crashReport: string = ''
  // 探针行只在变化时写 hilog，长矩阵跑久了会被其它日志挤出缓冲区；
  // 每 10 个 tick（约 10 s）补一条心跳，脚本随时都能读到最新值。
  private probeHeartbeat: number = 0
  // 文本框聚焦（IME 生效）时，ArkUI 在 JS 之前吃掉 Backspace 的 key-down，只送 key-up。
  // 记下是否见过 down；若只收到 up，就用它合成一次按下，并截断这个孤儿 up。
  private imeBackspaceSeen: boolean = false
  // 这次按压里已经到过 key-down 的键码；抬起时还不在集合里，说明按下被平台吞了。
  private pendingDown: Set<number> = new Set()
  // 最近一次抬起（键码 + 时间戳），用来丢掉两个组件各送一次的同一个抬起。
  private lastUpCode: number = -1
  private lastUpTs: number = -1
  // 官方设计密度：1586×1057 vp 对 2880×1920 px，UI 缩放独立于屏幕 density。
  private uiScale: number = 1.816
  // 内部光栅化比例：<1 时 Slint 以更小物理尺寸渲染，合成器放大到 surface。
  // 默认 1.0（画质优先）；0.75 实测 p95 12.5–16.7ms、jank 0–3%，见 docs/55 §九。
  // 运行期从 files/render-scale.txt 读，便于同一包内切换档位做曲线。
  private renderScale: number = 1.0
  private scaleOptions: number[] = [1.0, 0.85, 0.75, 0.5]
  // 渲染后端：gl（femtovg + EGL，默认）/ cpu（软件光栅 + 后备缓冲，回退）。重启生效。
  private renderMode: string = 'gl'

  private scaleFile(): string {
    return `${getContext(this).filesDir}/render-scale.txt`
  }

  private modeFile(): string {
    return `${getContext(this).filesDir}/render-mode.txt`
  }

  private loadRenderMode(): void {
    try {
      if (fs.accessSync(this.modeFile())) {
        const text = fs.readTextSync(this.modeFile()).trim()
        if (text === 'gl' || text === 'cpu') {
          this.renderMode = text
        }
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `render mode read failed: ${String(err)}`)
    }
  }

  private toggleRenderMode(): void {
    const next = this.renderMode === 'gl' ? 'cpu' : 'gl'
    this.renderMode = next
    try {
      const file = fs.openSync(this.modeFile(), fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, next)
      fs.closeSync(file)
      this.surfaceText = `render ${next} 已写入，重启生效`
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `render mode write failed: ${String(err)}`)
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', `render mode -> ${next} (restart to apply)`)
  }

  private loadRenderScale(): void {
    try {
      if (fs.accessSync(this.scaleFile())) {
        const text = fs.readTextSync(this.scaleFile()).trim()
        const value = Number.parseFloat(text)
        if (!Number.isNaN(value) && value >= 0.5 && value <= 1.0) {
          this.renderScale = value
        }
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `render scale read failed: ${String(err)}`)
    }
  }

  private cycleRenderScale(): void {
    const index = this.scaleOptions.indexOf(this.renderScale)
    const next = this.scaleOptions[(index + 1) % this.scaleOptions.length]
    this.renderScale = next
    try {
      const file = fs.openSync(this.scaleFile(), fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${next}`)
      fs.closeSync(file)
      this.surfaceText = `raster ${next} 已写入，重启生效`
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `render scale write failed: ${String(err)}`)
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', `render scale -> ${next} (restart to apply)`)
  }

  // ── 平台选择器桥（docs/67、docs/70）─────────────────────────────────────
  // Rust 的 platform_ohos::pick_folder 在 Slint 事件循环里同步等这条回信。
  // r81 起：选中目录先回空串，放行官方 open 的同步等待；素材在 taskpool
  // 里分块拷进沙箱、按 N/M 与字节上报进度；拷完才用 uiOpenProjectAt
  // 打开工程。这样大工程不会把 Slint 事件循环和 ArkUI 线程一起冻住。
  private attachPicker(): void {
    if (this.pickerAttached) {
      return
    }
    try {
      const callback: PickerRequestCallback = (title: string, start: string) => {
        this.showFolderPicker(title, start)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachPicker(callback))
      this.pickerAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `picker attach failed: ${String(err)}`)
    }
  }

  // 媒体库 Import：官方 pick_files_async 的 ArkTS 端。选多文件 → 拷进
  // files/imported/<ts>/ → 把沙箱路径按请求 id 回信（docs/70）。
  private attachFilesPicker(): void {
    if (this.filesPickerAttached) {
      return
    }
    try {
      const callback: FilesPickerRequestCallback = (requestId: number, title: string, suffixesCsv: string) => {
        this.showFilesPicker(requestId, title, suffixesCsv)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachFilesPicker(callback))
      this.filesPickerAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `files picker attach failed: ${String(err)}`)
    }
  }

  // 浏览器桥（r152）：启动页的 GitHub 卡片、报告页的「在浏览器打开」都
  // 走 platform::open_link；ArkTS 收到地址就起一个 viewData 的 want，
  // 由系统挑一个浏览器/应用打开。没有浏览器时回一个错误日志即可，不挡界面。
  private attachLinkOpener(): void {
    if (this.linkAttached) {
      return
    }
    try {
      const callback: LinkOpenerCallback = (url: string) => {
        const context = getContext(this) as common.UIAbilityContext
        context.startAbility({
          action: 'ohos.want.action.viewData',
          uri: url,
          entities: ['entity.system.browsable'],
        }).then(() => {
          hilog.info(0x0000, 'uiProbe', '%{public}s', `link opened: ${url}`)
        }).catch((err: BusinessError) => {
          hilog.error(0x0000, 'uiProbe', '%{public}s', `link failed: ${url} ${String(err)}`)
        })
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachLinkOpener(callback))
      this.linkAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `link opener attach failed: ${String(err)}`)
    }
  }

  // 导出发布器：官方 publish_export 的 ArkTS 端。成片写完后把沙盒路径
  // 拷到导出页 Browse 选的目录，再 uiPublishResult 回信（docs/70）。
  private attachExportPublisher(): void {
    if (this.exportPublisherAttached) {
      return
    }
    try {
      const callback: ExportFinishedCallback = (path: string) => {
        this.onExportFinished(path)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachExportPublisher(callback))
      this.exportPublisherAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `export publisher attach failed: ${String(err)}`)
    }
  }

  // 日志分享（r144）：设置页的 Share the log 把本轮与上一轮的日志交给
  // Share Kit；Rust 立即返回，面板由系统拉起。
  private attachLogSharer(): void {
    if (this.logSharerAttached) {
      return
    }
    try {
      const callback: LogShareCallback = (paths: string[]) => {
        this.shareLogFiles(paths)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachLogSharer(callback))
      this.logSharerAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `log sharer attach failed: ${String(err)}`)
    }
  }

  private async shareLogFiles(paths: string[]): Promise<void> {    try {
      const records: systemShare.SharedRecord[] = []
      for (const path of paths) {
        if (path.length === 0) {
          continue
        }
        records.push({
          utd: utd.UniformDataType.TEXT,
          uri: fileUri.getUriFromPath(path),
          title: path.substring(path.lastIndexOf('/') + 1)
        })
      }
      if (records.length === 0) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', 'share log: no log file on disk')
        return
      }
      const data: systemShare.SharedData = new systemShare.SharedData(records[0])
      for (let i = 1; i < records.length; i++) {
        data.addRecord(records[i])
      }
      const controller: systemShare.ShareController = new systemShare.ShareController(data)
      const context = getContext(this) as common.UIAbilityContext
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      })
      hilog.info(0x0000, 'uiProbe', '%{public}s', `share log: panel shown for ${records.length} file(s)`)
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `share log failed: code=${error.code} message=${error.message}`)
    }
  }

  // 成片分享（r146）：导出完成页的 Share 把沙箱里的成片交给 Share Kit；
  // 与日志分享同一条通道，只是类型是视频、只发一条。
  private attachExportSharer(): void {
    if (this.exportSharerAttached) {
      return
    }
    try {
      const callback: ExportShareCallback = (path: string) => {
        this.shareExportFile(path)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachExportSharer(callback))
      this.exportSharerAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `export sharer attach failed: ${String(err)}`)
    }
  }

  private async shareExportFile(path: string): Promise<void> {
    try {
      if (path.length === 0) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', 'share export: no file path')
        return
      }
      const record: systemShare.SharedRecord = {
        utd: utd.UniformDataType.VIDEO,
        uri: fileUri.getUriFromPath(path),
        title: path.substring(path.lastIndexOf('/') + 1)
      }
      const data: systemShare.SharedData = new systemShare.SharedData(record)
      const controller: systemShare.ShareController = new systemShare.ShareController(data)
      const context = getContext(this) as common.UIAbilityContext
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      })
      hilog.info(0x0000, 'uiProbe', '%{public}s', `share export: panel shown for ${path}`)
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `share export failed: code=${error.code} message=${error.message} path=${path}`)
    }
  }

  // 图库保存（r147）：导出完成页的 Save to gallery 走 PhotoAccessHelper
  // 的系统授权弹窗（免 WRITE_IMAGEVIDEO 权限）；用户确认后把沙箱成片写进图库。
  private attachGallerySaver(): void {
    if (this.gallerySaverAttached) {
      return
    }
    try {
      const callback: GallerySaveCallback = (path: string) => {
        this.saveExportToGallery(path)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachGallerySaver(callback))
      this.gallerySaverAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `gallery saver attach failed: ${String(err)}`)
    }
  }

  // Phase 6 M1：注册原生壳事件；默认 hybrid（Slint 编辑器 + 原生浮层）。
  // 先设模式再附回调，Rust 的 active() 两者都要看到。
  private attachShell(): void {
    if (this.shellAttached) {
      return
    }
    try {
      const callback = (event: string): void => {
        this.onShellEvent(event)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachShell(callback))
      hilog.info(0x0000, 'uiProbe', '%{public}s', `shell mode ${concatOhos.uiShellSetMode('hybrid')}`)
      this.shellAttached = true
      this.shellHybrid = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `shell attach failed: ${String(err)}`)
    }
  }

  /// 状态栏字色（r166）：Rust 的 theme 是唯一明暗来源，这里把 `dark` 转成
  /// 系统状态栏的前景色。只在真正变化时写一次，避免每 150 ms 的快照都调系统接口。
  private syncStatusBar(dark: boolean): void {
    const tone = dark ? 'dark' : 'light'
    if (tone === this.statusBarTone) {
      return
    }
    this.statusBarTone = tone
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      try {
        win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          statusBarContentColor: dark ? '#FFFFFFFF' : '#FF1A1A1C',
          navigationBarColor: '#00000000',
          navigationBarContentColor: dark ? '#FFFFFFFF' : '#FF1A1A1C'
        })
        hilog.info(0x0000, 'uiProbe', '%{public}s', `status bar tone ${tone}`)
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `status bar tone failed: ${String(err)}`)
      }
    }).catch((err: BusinessError) => {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `status bar window failed: ${err.message}`)
    })
  }

  private onShellEvent(event: string): void {
    try {
      const parsed: ShellEventLite = JSON.parse(event) as ShellEventLite
      if (parsed.theme !== undefined) {
        this.syncStatusBar((parsed.theme as ShellThemeLite).dark === true)
      }
      if (parsed.type === 'shell.close') {
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'shell close from Rust')
        this.hideShell(false)
        return
      }
      if (parsed.type === 'shell.chrome.close') {
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'native chrome close from Rust')
        this.hideChrome()
        return
      }
      if (parsed.type === 'shell.chrome.open' || parsed.type === 'shell.chrome.snapshot') {
        this.chromeSnapshot = event
        this.chromeBlocked = parsed.chrome !== undefined && parsed.chrome.blocked === true
        if (parsed.theme !== undefined) {
          this.chromeThemeJson = JSON.stringify(parsed.theme)
        }
        if (parsed.type === 'shell.chrome.open' || !this.chromeVisible) {
          this.showChrome()
        }
        return
      }
      if (parsed.type === 'shell.home.close') {
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'native home close from Rust')
        this.hideHome()
        return
      }
      if (parsed.type === 'shell.home.open' || parsed.type === 'shell.home.snapshot') {
        this.homeSnapshot = event
        if (parsed.theme !== undefined) {
          this.shellThemeJson = JSON.stringify(parsed.theme)
        }
        if (parsed.type === 'shell.home.open') {
          this.showHome()
        } else if (!this.homeVisible) {
          // A snapshot can arrive just before the open event on a slow start;
          // it carries the same page, so showing it now loses nothing.
          this.showHome()
        }
        return
      }
      this.shellSnapshot = event
      if (parsed.theme !== undefined) {
        this.shellThemeJson = JSON.stringify(parsed.theme)
      }
      if (parsed.type === 'shell.open') {
        this.shellKind = parsed.overlay === undefined ? 'settings' : parsed.overlay
        this.showShell()
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `shell event parse failed: ${String(err)}`)
    }
  }

  private showHome(): void {
    this.homeVisible = true
    // 诊断 HUD 压不到原生首页上；首页自己的齿轮才是产品入口。
    this.hudVisible = false
    // 工程关闭时 Rust 另发 chrome.close；这里先收，免得上一条顶栏
    // 在首页上多留一帧。
    this.hideChrome()
    // 首页是原生层：焦点从隐藏输入框交还给 home-layer，Tab 才能按
    // 树序在齿轮/侧栏/工程卡之间走（M3-b）。
    setTimeout(() => {
      if (!this.homeVisible) {
        return
      }
      try {
        this.getUIContext().getFocusController().requestFocus('home-settings')
      } catch (err) {
        hilog.debug(0x0000, 'uiProbe', '%{public}s', `home focus failed: ${String(err)}`)
      }
    }, 30)
  }

  private hideHome(): void {
    if (!this.homeVisible) {
      return
    }
    this.homeVisible = false
    this.homeSnapshot = ''
    this.homeHasSheet = false
    try {
      this.getUIContext().getFocusController().clearFocus()
    } catch (err) {
      hilog.debug(0x0000, 'uiProbe', '%{public}s', `home clear focus: ${String(err)}`)
    }
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('slint-ime-input')
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `home focus return failed: ${String(err)}`)
      }
    }, 30)
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'native home hidden')
  }

  private homeDispatch(action: string, payload: string): void {
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `home action ${action} ${payload} -> ${concatOhos.uiShellDispatch(action, payload)}`)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `home dispatch failed: ${String(err)}`)
    }
  }

  private showChrome(): void {
    if (this.chromeVisible) {
      return
    }
    this.chromeVisible = true
    // 顶栏是产品的一部分；诊断 HUD 不该压在它上面。
    this.hudVisible = false
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'native chrome shown')
  }

  private hideChrome(): void {
    if (!this.chromeVisible) {
      this.chromeHasMenu = false
      this.chromeBlocked = false
      return
    }
    this.chromeVisible = false
    this.chromeSnapshot = ''
    this.chromeHasMenu = false
    this.chromeBlocked = false
    this.chromeCloseMenuToken += 1
    if (!this.homeVisible) {
      setTimeout(() => {
        try {
          this.getUIContext().getFocusController().requestFocus('slint-ime-input')
        } catch (err) {
          hilog.debug(0x0000, 'uiProbe', '%{public}s', `chrome focus return: ${String(err)}`)
        }
      }, 30)
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'native chrome hidden')
  }

  private chromeDispatch(action: string, payload: string): void {
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `chrome action ${action} ${payload} -> ${concatOhos.uiShellDispatch(action, payload)}`)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `chrome dispatch failed: ${String(err)}`)
    }
  }

  private showShell(): void {
    this.shellVisible = true
    // 诊断 HUD 只是对稿入口；浮层一开就让位，别压在原生卡片上抢点击。
    this.hudVisible = false
    // 原生浮层盖住顶栏，菜单先收；关浮层后顶栏原样回来。
    if (this.chromeHasMenu) {
      this.chromeHasMenu = false
      this.chromeCloseMenuToken += 1
    }
    if (this.imeActive) {
      this.imeActive = false
      if (this.imeService !== null && this.imeAttached) {
        this.imeService.hideTextInput().catch(() => undefined)
      }
      try {
        this.imeTextController.stopEditing()
        this.getUIContext().getFocusController().clearFocus()
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `shell ime dismiss failed: ${String(err)}`)
      }
    }
    if (!this.shellPaused) {
      this.shellPaused = true
      hilog.info(0x0000, 'uiProbe', '%{public}s', `shell pause -> ${concatOhos.uiPause()}`)
    }
    setTimeout(() => {
      try {
        // 直接落到关闭键：ShellOverlay 根容器获焦时 ArkUI 会先停在
        // 没有可聚焦子节点的 Column 上，键盘第一下 Tab 只会把整窗压暗（r161）。
        this.getUIContext().getFocusController().requestFocus('shell-close')
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `shell focus failed: ${String(err)}`)
      }
    }, 30)
  }

  private hideShell(fromRust: boolean): void {
    if (!this.shellVisible && !this.shellPaused) {
      return
    }
    this.shellVisible = false
    if (this.shellPaused) {
      this.shellPaused = false
      hilog.info(0x0000, 'uiProbe', '%{public}s', `shell resume -> ${concatOhos.uiResume()}`)
      setTimeout(() => {
        try {
          this.getUIContext().getFocusController().requestFocus('slint-ime-input')
        } catch (err) {
          hilog.error(0x0000, 'uiProbe', '%{public}s', `shell focus return failed: ${String(err)}`)
        }
      }, 30)
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', `shell hidden (rust=${fromRust})`)
  }

  private closeShell(): void {
    if (!this.shellVisible) {
      return
    }
    const action = this.shellKind === 'settings' ? 'settings.close' : 'info.close'
    this.shellDispatch(action, 'null')
    this.hideShell(false)
  }

  private shellDispatch(action: string, payload: string): void {
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `shell action ${action} ${payload} -> ${concatOhos.uiShellDispatch(action, payload)}`)
      if (action === 'settings.openLegacy') {
        this.hideShell(false)
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `shell dispatch failed: ${String(err)}`)
    }
  }

  private chineseUi(): boolean {
    try {
      return i18n.System.getSystemLanguage().toLowerCase().startsWith('zh')
    } catch (err) {
      return false
    }
  }

  private async saveExportToGallery(path: string): Promise<void> {
    try {
      if (path.length === 0) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', 'save to gallery: no file path')
        return
      }
      const name = path.substring(path.lastIndexOf('/') + 1)
      const dot = name.lastIndexOf('.')
      const title = dot > 0 ? name.substring(0, dot) : name
      let extension = dot > 0 ? name.substring(dot + 1).toLowerCase() : 'mp4'
      if (extension.length === 0) {
        extension = 'mp4'
      }
      const context = getContext(this) as common.UIAbilityContext
      const helper = photoAccessHelper.getPhotoAccessHelper(context)
      const config: photoAccessHelper.PhotoCreationConfig = {
        title: title,
        fileNameExtension: extension,
        photoType: photoAccessHelper.PhotoType.VIDEO
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `save to gallery: asking for ${title}.${extension} · ${path}`)
      const targets = await helper.showAssetsCreationDialog([fileUri.getUriFromPath(path)], [config])
      if (targets.length === 0) {
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'save to gallery: declined in the dialog')
        return
      }
      const src = fs.openSync(path, fs.OpenMode.READ_ONLY)
      try {
        const dst = fs.openSync(targets[0], fs.OpenMode.READ_WRITE)
        try {
          fs.copyFileSync(src.fd, dst.fd)
        } finally {
          fs.closeSync(dst)
        }
      } finally {
        fs.closeSync(src)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', `save to gallery: wrote ${targets[0]}`)
      this.toast(this.chineseUi() ? '已保存至图库' : 'Saved to gallery')
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `save to gallery failed: code=${error.code} message=${error.message} path=${path}`)
      this.toast(this.chineseUi() ? `保存失败：${error.message}` : `Could not save: ${error.message}`)
    }
  }

  // 系统深浅色（r144）：只在未手选主题时生效；Rust 自己判断 prefs。
  private onSystemDarkChanged(): void {
    if (!this.opened) {
      return
    }
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        concatOhos.uiSystemDark(this.systemDark))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system theme failed: ${String(err)}`)
    }
  }

  private syncSystemDark(): void {
    let dark = this.systemDark
    try {
      const config = (getContext(this) as common.UIAbilityContext).config
      dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
      this.systemDark = dark
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system theme read failed: ${String(err)}`)
    }
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiSystemDark(dark))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system theme send failed: ${String(err)}`)
    }
  }

  // 系统语言（r150）：与深浅色同一条链路，开窗前送一次；首次打开界面就用
  // 设备的语言，设置里手选的语言此后优先。
  private syncSystemLocale(): void {
    let locale = ''
    try {
      locale = i18n.System.getSystemLocaleInstance().toString()
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system locale read failed: ${String(err)}`)
    }
    if (locale.length === 0) {
      try {
        const configLocale = (getContext(this) as common.UIAbilityContext).config.locale
        locale = configLocale === undefined ? '' : configLocale.toString()
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `config locale read failed: ${String(err)}`)
      }
    }
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiSystemLocale(locale))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system locale send failed: ${String(err)}`)
    }
  }

  // 系统字体缩放（r145）：与深浅色同一套链路，开窗前送一次，前台配置变化实时送。
  private onSystemFontScaleChanged(): void {
    if (!this.opened) {
      return
    }
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        concatOhos.uiSystemFontScale(this.systemFontScale))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system font scale failed: ${String(err)}`)
    }
  }

  private syncSystemFontScale(): void {
    let scale = this.systemFontScale
    try {
      const config = (getContext(this) as common.UIAbilityContext).config
      const value = config.fontSizeScale
      if (typeof value === 'number' && value > 0) {
        scale = value
        this.systemFontScale = value
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system font scale read failed: ${String(err)}`)
    }
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiSystemFontScale(scale))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `system font scale send failed: ${String(err)}`)
    }
  }

  // 主题跟随夹具：rd 侧读 files/theme-follow-test.flag；存在时忘掉设置里
  // 手选的主题一次，让窗口回到跟随系统（r144 验证用）。
  private maybeForgetThemeChoice(): void {
    if (this.themeFollowTestDone) {
      return
    }
    this.themeFollowTestDone = true
    if (this.themeFollowTest) {
      this.themeFollowTest = false
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiThemeFollowTest())
      return
    }
    try {
      const flag = `${getContext(this).filesDir}/theme-follow-test.flag`
      if (fs.accessSync(flag)) {
        hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiThemeFollowTest())
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `theme fixture failed: ${String(err)}`)
    }
  }

  // 字体缩放夹具（r145）：开窗后主动送一个超过系统档位上限的比例，
  // 验证 `platform_ohos` 的 0.5–1.5 限幅。
  private maybeApplyFontScaleTest(): void {
    if (this.fontScaleTestDone) {
      return
    }
    this.fontScaleTestDone = true
    if (this.fontScaleTest > 0) {
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        concatOhos.uiSystemFontScale(this.fontScaleTest))
    }
  }

  // 系统 TTS：官方 speech 引擎把「手机声音」的合成请求投过来，ArkTS 用
  // Core Speech Kit 离线合成到指定 WAV，完成后 uiTtsResult 回信（r129）。
  private attachTts(): void {
    if (this.ttsAttached) {
      return
    }
    try {
      const callback: TtsRequestCallback = (requestId: number, text: string, path: string, speed: number) => {
        this.systemTts.speak(text, path, speed)
          .then(() => {
            concatOhos.uiTtsResult(requestId, true, '')
          })
          .catch((err: Error) => {
            hilog.error(0x0000, 'uiProbe', '%{public}s', `tts failed: ${err.message}`)
            concatOhos.uiTtsResult(requestId, false, err.message)
          })
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachTts(callback))
      this.ttsAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `tts attach failed: ${String(err)}`)
    }
  }

  // 旁白录制：官方 record 的 open/begin/end 投过来，ArkTS AudioCapturer 写 WAV，
  // 电平与完成由 uiAudio* 回信（r130）。
  private attachAudio(): void {
    if (this.audioAttached) {
      return
    }
    try {
      this.systemRecorder.setContext(getContext(this) as common.UIAbilityContext)
      const callback: AudioRequestCallback = (requestId: number, op: string, path: string, value: number) => {
        this.systemRecorder.handle(requestId, op, path, value)
          .catch((err: Error) => {
            hilog.error(0x0000, 'uiProbe', '%{public}s', `audio ${op} failed: ${err.message}`)
            concatOhos.uiAudioError(requestId, err.message)
          })
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiAttachAudio(callback))
      this.audioAttached = true
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `audio attach failed: ${String(err)}`)
    }
  }

  // 后台导出（r144）：Rust 的 uiStats 每秒给出 export_running/progress；
  // 导出期间向系统要一个 dataTransfer 长任务，并发布进度通知；结束/取消
  // 时收掉长任务，成功或失败各留一条完成通知。
  private statValue(stats: string, key: string): number {
    const token = `${key}=`
    const at = stats.indexOf(token)
    if (at < 0) {
      return -1
    }
    const start = at + token.length
    let end = start
    while (end < stats.length && stats.charCodeAt(end) >= 48 && stats.charCodeAt(end) <= 57) {
      end++
    }
    if (end === start) {
      return -1
    }
    return parseInt(stats.substring(start, end), 10)
  }

  private trackExport(stats: string): void {
    const running = this.statValue(stats, 'export_running') === 1
    const done = this.statValue(stats, 'export_done')
    const fails = this.statValue(stats, 'export_fails')
    const percent = this.statValue(stats, 'export_progress')
    if (running && !this.exportRunning) {
      this.exportRunning = true
      this.exportPercent = -1
      this.beginExportTask()
    }
    if (running) {
      if (percent >= 0 && (this.exportPercent < 0 || percent === 100 ||
        percent - this.exportPercent >= 5)) {
        this.exportPercent = percent
        this.publishExportProgress(percent)
      }
      return
    }
    if (this.exportRunning) {
      this.exportRunning = false
      const succeeded = done > this.exportDoneSeen
      const failed = fails > this.exportFailsSeen
      this.exportDoneSeen = Math.max(this.exportDoneSeen, done)
      this.exportFailsSeen = Math.max(this.exportFailsSeen, fails)
      this.finishExportTask(succeeded, failed)
    } else {
      this.exportDoneSeen = Math.max(this.exportDoneSeen, done)
      this.exportFailsSeen = Math.max(this.exportFailsSeen, fails)
    }
  }

  private exportWantAgentInfo(): wantAgent.WantAgentInfo {
    return {
      wants: [{
        bundleName: 'com.perlumecut.editor',
        abilityName: 'EntryAbility'
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    }
  }

  private async ensureExportNotifications(context: common.UIAbilityContext): Promise<boolean> {
    try {
      this.notificationEnabled = await notificationManager.isNotificationEnabled()
    } catch (err) {
      const error = err as BusinessError
      this.notificationEnabled = false
      hilog.warn(0x0000, 'uiProbe', '%{public}s',
        `notification state failed: code=${error.code} message=${error.message}`)
    }
    if (this.notificationEnabled) {
      return true
    }
    // 只问一次；用户拒绝后本次会话不再弹。导出本身不受影响，只是没有通知。
    if (!this.notificationAsked) {
      this.notificationAsked = true
      try {
        await notificationManager.requestEnableNotification(context)
      } catch (err) {
        const error = err as BusinessError
        hilog.warn(0x0000, 'uiProbe', '%{public}s',
          `notification request failed: code=${error.code} message=${error.message}`)
      }
      try {
        this.notificationEnabled = await notificationManager.isNotificationEnabled()
      } catch (err) {
        this.notificationEnabled = false
      }
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `export notifications: enabled=${this.notificationEnabled}`)
    return this.notificationEnabled
  }

  private async beginExportTask(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext
      const agent = await wantAgent.getWantAgent(this.exportWantAgentInfo())
      this.exportAgent = agent
      await backgroundTaskManager.startBackgroundRunning(
        context,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER,
        agent
      )
      this.exportTaskActive = true
      hilog.info(0x0000, 'uiProbe', '%{public}s', 'export background task started')
      if (!this.exportRunning) {
        // 导出在任务起来之前就结束了：不要留下一条空的长任务。
        await backgroundTaskManager.stopBackgroundRunning(context)
        this.exportTaskActive = false
        return
      }
      if (await this.ensureExportNotifications(context)) {
        this.publishExportProgress(0)
      }
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `export background task failed: code=${error.code} message=${error.message}`)
    }
  }

  private async publishExportProgress(percent: number): Promise<void> {
    if (!this.notificationEnabled) {
      return
    }
    try {
      const request: notificationManager.NotificationRequest = {
        id: this.exportNotifyId,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: '正在导出视频',
            text: `${percent}%`,
            additionalText: '切到后台也会继续'
          }
        },
        tapDismissed: false,
        // r168：这套 SDK 没有 LiveViewKit（实况窗）也没有 NotificationRequest.progress，
        // 退而求其次做"长任务常驻"：不可划掉 + 状态栏悬浮图标 + 只在首帧提示一次。
        // 视觉上就是一条跟手不走的进度胶囊，点它回到前台看导出面板。
        isOngoing: true,
        isUnremovable: true,
        extraInfo: {
          isFloatingIcon: true,
          isAlertOnce: true
        }
      }
      if (this.exportAgent !== null) {
        request.wantAgent = this.exportAgent
      }
      await notificationManager.publish(request)
      if (percent === 0 || percent === 100) {
        hilog.info(0x0000, 'uiProbe', '%{public}s', `export progress notification: ${percent}%`)
      }
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `export notification failed: code=${error.code} message=${error.message}`)
    }
  }

  private async finishExportTask(succeeded: boolean, failed: boolean): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext
      if (this.exportTaskActive) {
        await backgroundTaskManager.stopBackgroundRunning(context)
        this.exportTaskActive = false
      }
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `export background stop failed: code=${error.code} message=${error.message}`)
    }
    try {
      let agent: WantAgent | null = this.exportAgent
      if (agent === null) {
        agent = await wantAgent.getWantAgent(this.exportWantAgentInfo())
        this.exportAgent = agent
      }
      if ((succeeded || failed) && this.notificationEnabled) {
        const request: notificationManager.NotificationRequest = {
          id: this.exportNotifyId,
          content: {
            notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: {
              title: succeeded ? '视频导出完成' : '视频导出失败',
              text: succeeded ? '点按回到 PerlumeCut' : '打开 PerlumeCut 查看原因'
            }
          },
          tapDismissed: true
        }
        request.wantAgent = agent
        await notificationManager.publish(request)
      } else {
        await notificationManager.cancel(this.exportNotifyId)
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `export finished: ok=${succeeded} fail=${failed}`)
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, 'uiProbe', '%{public}s',
        `export finish notification failed: code=${error.code} message=${error.message}`)
    }
  }

  private async showFolderPicker(title: string, start: string): Promise<void> {
    // 导出页的 Browse：官方只想改 Destination，不是要打开工程。
    // 选择器立刻回空放行，外部目录另存，成片写完由发布器拷过去。
    if (this.isExportDestination(start)) {
      concatOhos.uiPickerResult('')
      await this.pickExportFile(title)
      return
    }
    // 官方重链对话框的 “Search a folder…”：start 为空串，但开始页的
    // “Open project” 在还没有最近目录时 start 也是空串（docs/74），
    // 所以再认一次官方标题，避免把重链当成打开工程。
    if (start === '' && this.isRelinkFolderTitle(title)) {
      await this.pickRelinkFolder(title)
      return
    }
    const folderUri = await this.selectViaPicker(picker.DocumentSelectMode.FOLDER, [], title)
    if (folderUri === '') {
      concatOhos.uiPickerResult('')
      return
    }
    // 先回空串：官方 after_dialog 收到 None 即结束，事件循环立刻解开；
    // 真正的打开在拷贝完成后由 uiOpenProjectAt 触发。
    concatOhos.uiPickerResult('')
    hilog.info(0x0000, 'uiProbe', '%{public}s', `picker folder released -> ${folderUri} (start=${start})`)
    await this.importAndOpen(folderUri, '', title)
  }

  // 重链的“选一个包含媒体的文件夹”：官方 relink_in(folder) 只认普通文件系统
  // 路径。OHOS 的目录类 fileIo 只收沙箱路径（docs/67 §四），所以先把文件夹里
  // 的媒体拷进 files/relinked/<ts>，再把沙箱目录回给官方；官方按 basename 匹配
  // 缺素材，UpdateMediaPath 后工程自动保存（r84 的 Locate… 已证这条链）。
  private async pickRelinkFolder(title: string): Promise<void> {
    const filesDir = getContext(this).filesDir
    const dest = `${filesDir}/relinked/${Date.now()}`
    const folderUri = await this.selectViaPicker(picker.DocumentSelectMode.FOLDER, [], title)
    if (folderUri === '') {
      concatOhos.uiPickerResult('')
      return
    }
    const started = Date.now()
    let copied = 0
    let bytes = 0
    let skipped = 0
    let mode = 'folder'
    try {
      fs.mkdirSync(dest, true)
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `relink dest mkdir failed: ${String(err)}`)
    }
    const listing = this.listFolder(folderUri)
    const entries = listing.entries
    if (entries.length > 0) {
      mode = 'folder'
      hilog.info(0x0000, 'uiProbe', '%{public}s', `relink entries head=${entries.slice(0, 3).join('|')} base=${listing.base}`)
      const base = this.trimSlash(folderUri)
      for (const entry of entries) {
        const rel = this.trimSlash(entry).replace(/^\/+/, '')
        if (!this.isMediaName(rel)) {
          skipped++
          continue
        }
        const src = `${base}/${rel}`
        hilog.info(0x0000, 'uiProbe', '%{public}s', `relink copy src=${src} dst=${dest}/${this.fileNameOf(src)}`)
        const copy = this.copyRelinkAsset(src, `${dest}/${this.fileNameOf(src)}`)
        if (copy >= 0) {
          copied++
          bytes += copy
        } else {
          skipped++
        }
      }
    } else {
      // 目录枚举被 API 挡住（docs/67）：退化成多选文件，仍然一次重链多行。
      mode = 'files'
      this.toast('系统不允许读取整个文件夹，请选择其中的媒体文件')
      const uris = await this.selectManyViaPicker(this.relinkSuffixes(), title)
      for (const uri of uris) {
        const name = this.fileNameOf(uri)
        const copy = this.copyRelinkAsset(uri, `${dest}/${name}`)
        if (copy >= 0) {
          copied++
          bytes += copy
        } else {
          skipped++
        }
      }
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `relink folder picked -> mode=${mode} folder=${folderUri} copied=${copied} skipped=${skipped} bytes=${bytes} wall=${Date.now() - started} dest=${dest}`)
    if (copied === 0) {
      try {
        if (fs.accessSync(dest)) {
          fs.rmdirSync(dest)
        }
      } catch (err) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `relink empty cleanup failed: ${String(err)}`)
      }
      concatOhos.uiPickerResult('')
      this.toast('没有可用的媒体文件')
      return
    }
    this.toast(`已找到 ${copied} 个媒体文件，正在重链`)
    concatOhos.uiPickerResult(dest)
  }

  private relinkSuffixes(): string[] {
    return ['mp4', 'mov', 'm4v', 'mkv', 'webm', 'avi', 'wav', 'mp3', 'm4a',
      'aac', 'flac', 'ogg', 'png', 'jpg', 'jpeg', 'webp', 'gif', 'heic', 'tif', 'tiff']
  }

  private isMediaName(name: string): boolean {
    const dot = name.lastIndexOf('.')
    if (dot < 0) {
      return false
    }
    const extension = name.substring(dot + 1).toLowerCase()
    return this.relinkSuffixes().indexOf(extension) >= 0
  }

  // listFile(recursion) 返回的是“/子路径”形式的相对项（r85 实测：/d6.mp4
  // 指 测试/d6.mp4，不是根目录），这里统一去前导 slash 再拼回所选目录。
  private listFolder(folderUri: string): FolderListing {
    const tries: string[] = [this.trimSlash(folderUri)]
    const stripped = this.decodePath(this.trimSlash(folderUri).replace(/^file:\/\/[^/]+/, ''))
    if (stripped !== '' && stripped !== tries[0]) {
      tries.push(stripped)
    }
    for (const path of tries) {
      try {
        const listed = fs.listFileSync(path, { recursion: true, listNum: 2000 })
        hilog.info(0x0000, 'uiProbe', '%{public}s', `relink list ok path=${path} entries=${listed.length}`)
        if (listed.length > 0) {
          return { base: path, entries: listed }
        }
      } catch (err) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `relink list failed path=${path}: ${String(err)}`)
      }
    }
    return { base: '', entries: [] }
  }

  // 官方 relink 的标题是这两条 i18n 串（en / zh-Hans）。标题是平台钩子
  // 唯一能拿到的语境信号；其它语言下退化成“打开工程”，不影响已有链。
  private isRelinkFolderTitle(title: string): boolean {
    return title === 'Select folder containing media files'
      || title === '选择包含媒体文件的文件夹'
  }

  private decodePath(value: string): string {
    try {
      return decodeURIComponent(value)
    } catch (err) {
      return value
    }
  }

  private copyRelinkAsset(src: string, dst: string): number {
    const first = this.copyUri(src, dst)
    if (first >= 0) {
      return first
    }
    // 目录列表来自真实路径时，单个文件仍先按 URI 打开；URI 也失败再退回路径。
    const stripped = this.decodePath(src.replace(/^file:\/\/[^/]+/, ''))
    if (stripped !== src) {
      return this.copyUri(stripped, dst)
    }
    return -1
  }

  private isExportDestination(start: string): boolean {
    let value = start
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1)
    }
    return value.endsWith('/files/Movies')
  }

  private async pickExportFile(title: string): Promise<void> {
    // 文件夹 URI 的授权是只读的（r81 实测 openSync(folderUri/name, CREATE)
    // 报 ENOENT），所以导出位置改走系统“保存到”单文件 URI：官方要求
    // 手机把成片搬到画廊所在的位置，写权限由 save() 授予（docs/70）。
    const defaultName = `${this.projectLabel}.mp4`
    const savedUri = await this.saveFileAs(defaultName)
    if (savedUri === '') {
      this.toast('已取消选择导出位置')
      return
    }
    this.exportTargetUri = savedUri
    this.exportTargetLabel = this.fileNameOf(savedUri)
    concatOhos.uiSetExportTarget(true)
    hilog.info(0x0000, 'uiProbe', '%{public}s', `export target armed -> ${savedUri} (${this.exportTargetLabel})`)
    this.toast(`导出位置：${this.exportTargetLabel}`)
  }

  private async importAndOpen(folderUri: string, manifestUri: string, title: string): Promise<void> {
    if (this.importBusy) {
      this.toast('已有导入正在进行')
      return
    }
    this.importBusy = true
    this.importPercent = 0
    this.importLabel = '正在读取工程清单…'
    const started = Date.now()
    try {
      let base = this.trimSlash(folderUri)
      let manifest = manifestUri
      if (manifest === '') {
        // 第一段目录如果本身能读到 concat.json，说明这次授权覆盖目录内容，
        // 素材也按同一 URI 前缀读（docs/69）。读不到才退第二段选清单。
        const candidate = `${base}/concat.json`
        try {
          this.readTextUri(candidate)
          manifest = candidate
          hilog.info(0x0000, 'uiProbe', '%{public}s', `folder manifest readable: ${candidate}`)
        } catch (err) {
          hilog.info(0x0000, 'uiProbe', '%{public}s', `folder manifest unreadable: ${String(err)}`)
        }
      }
      if (manifest === '') {
        this.importLabel = '请选择工程清单…'
        const fileUri = await this.selectViaPicker(picker.DocumentSelectMode.FILE, ['concat.json'], title)
        if (fileUri === '') {
          this.toast('已取消导入')
          return
        }
        manifest = fileUri
        base = this.parentOf(fileUri)
      }
      const text = this.readTextUri(manifest)
      try {
        const manifestJson = JSON.parse(text) as ProjectManifest
        if (manifestJson.name !== undefined && manifestJson.name.length > 0) {
          this.projectLabel = manifestJson.name
        }
      } catch (err) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `manifest name unreadable: ${String(err)}`)
      }
      const assets = this.mediaPaths(text)
      const name = this.projectName(base)
      const root = `${getContext(this).filesDir}/picked`
      const dest = `${root}/${name}`
      if (!fs.accessSync(root)) {
        fs.mkdirSync(root, true)
      }
      // 同名工程固定一个目录，永远复用、不清空：冷启动自动恢复的工程
      // 可能正指着这个目录，删掉会把当前会话的素材抽走。
      if (!fs.accessSync(dest)) {
        fs.mkdirSync(dest, true)
      }
      let result: CopyResult = { copied: 0, bytes: 0, failed: [], dest: dest, ms: 0 }
      if (assets.length > 0) {
        result = await this.copyProject({ base: base, dest: dest, assets: assets })
      }
      this.importLabel = '正在打开工程…'
      this.writeText(`${dest}/concat.json`, this.rewritePaths(text, dest, assets))
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `manifest assets=${assets.length} copied=${result.copied} bytes=${result.bytes} ms=${result.ms} wall=${Date.now() - started} dest=${dest}`)
      if (result.failed.length > 0) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `manifest copy failed: ${result.failed.join(',')}`)
      }
      this.toast(result.copied === assets.length
        ? `工程已导入：${assets.length} 个素材`
        : `素材导入 ${result.copied}/${assets.length}，缺少的会在编辑器里提示重链`)
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiOpenProjectAt(dest))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `manifest copy failed: ${String(err)}`)
      this.toast('工程导入失败：清单或素材读不了')
    } finally {
      setTimeout(() => {
        this.importBusy = false
        this.importLabel = ''
      }, 1800)
    }
  }

  // 媒体库 Import：多选 → 拷进沙箱 → 回信。官方只认普通文件系统路径，
  // picker URI 必须先落地（docs/70）。
  private async showFilesPicker(requestId: number, title: string, suffixesCsv: string): Promise<void> {
    const suffixes = suffixesCsv.length > 0 ? suffixesCsv.split(',') : []
    const uris = await this.selectManyViaPicker(suffixes, title)
    if (uris.length === 0) {
      concatOhos.uiFilesResult(requestId, [])
      return
    }
    this.importBusy = true
    this.importPercent = 0
    this.importLabel = `正在导入素材 0/${uris.length}`
    const started = Date.now()
    try {
      const root = `${getContext(this).filesDir}/imported/${started}`
      if (!fs.accessSync(root)) {
        fs.mkdirSync(root, true)
      }
      const names: string[] = []
      for (const uri of uris) {
        names.push(this.uniqueName(root, this.fileNameOf(uri)))
      }
      const job: PickedFilesJob = { sources: uris, dest: root, names: names }
      const result = await this.copyPicked(job)
      const paths: string[] = []
      for (const name of names) {
        if (!result.failed.includes(name)) {
          paths.push(`${root}/${name}`)
        }
      }
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `files picked=${uris.length} copied=${result.copied} bytes=${result.bytes} ms=${result.ms} dest=${root}`)
      if (result.failed.length > 0) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `files import failed: ${result.failed.join(',')}`)
      }
      concatOhos.uiFilesResult(requestId, paths)
      if (result.failed.length > 0) {
        this.toast(`素材导入 ${result.copied}/${uris.length}，缺少的会在编辑器里提示重链`)
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `files import failed: ${String(err)}`)
      this.toast('素材导入失败')
      concatOhos.uiFilesResult(requestId, [])
    } finally {
      setTimeout(() => {
        this.importBusy = false
        this.importLabel = ''
      }, 1800)
    }
  }

  // 成片写完：拷到导出页“保存到”选的文件 URI（写权限由 save() 授予）。
  private async onExportFinished(path: string): Promise<void> {
    if (this.exportTargetUri === '') {
      concatOhos.uiPublishResult(false, `导出已写入沙盒：${path}`)
      return
    }
    let ok = false
    let message = ''
    try {
      this.copyFileToUri(path, this.exportTargetUri)
      ok = true
      message = this.exportTargetLabel
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `export write to target failed: ${String(err)}`)
      message = `导出已写入沙盒：${path}`
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', `export publish ok=${ok} message=${message} target=${this.exportTargetUri} source=${path}`)
    this.toast(ok ? `已导出到 ${message}` : message)
    this.exportTargetUri = ''
    this.exportTargetLabel = ''
    concatOhos.uiSetExportTarget(false)
    concatOhos.uiPublishResult(ok, message)
  }

  // 按 8 MB 分块写进 picker URI；源是沙箱里的成片路径。
  private copyFileToUri(src: string, dst: string): void {
    const from = fs.openSync(src, fs.OpenMode.READ_ONLY)
    try {
      const size = fs.statSync(from.fd).size
      const to = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      try {
        let offset = 0
        while (offset < size) {
          const length = Math.min(8 * 1024 * 1024, size - offset)
          const buffer = new ArrayBuffer(length)
          fs.readSync(from.fd, buffer, { offset: offset, length: length })
          fs.writeSync(to.fd, buffer, { offset: offset, length: length })
          offset += length
        }
      } finally {
        fs.closeSync(to)
      }
    } finally {
      fs.closeSync(from)
    }
  }

  private async saveFileAs(name: string): Promise<string> {
    const options = new picker.DocumentSaveOptions()
    options.newFileNames = [name]
    const context = getContext(this) as common.UIAbilityContext
    const viewPicker = new picker.DocumentViewPicker(context)
    const saved = await viewPicker.save(options)
    hilog.info(0x0000, 'uiProbe', '%{public}s', `save-as chose ${saved.join(',')}`)
    return saved.length > 0 ? saved[0] : ''
  }

  // taskpool 拷工程素材；任务线程里按 8 MB 分块，每块回一次进度。
  private async copyProject(job: CopyJob): Promise<CopyResult> {
    try {
      const task = new taskpool.Task(copyProjectAssets, JSON.stringify(job))
      this.watchCopyProgress(task)
      const raw = await taskpool.execute(task) as string
      return JSON.parse(raw) as CopyResult
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s',
        `taskpool project copy failed: ${String(err)}; falling back to the UI thread`)
      return await this.copyProjectOnUi(job)
    }
  }

  private async copyPicked(job: PickedFilesJob): Promise<CopyResult> {
    try {
      const task = new taskpool.Task(copyPickedFiles, JSON.stringify(job))
      this.watchCopyProgress(task)
      const raw = await taskpool.execute(task) as string
      return JSON.parse(raw) as CopyResult
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s',
        `taskpool files copy failed: ${String(err)}; falling back to the UI thread`)
      return await this.copyPickedOnUi(job)
    }
  }

  private watchCopyProgress(task: taskpool.Task): void {
    task.onReceiveData((data: Object) => {
      const progress = data as CopyProgress
      this.importPercent = Math.max(0, Math.min(100, progress.fraction * 100))
      this.importLabel = `正在导入 ${progress.done}/${progress.total} · ${this.megabytes(progress.bytes)}`
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `import progress ${progress.done}/${progress.total} bytes=${progress.bytes} copied=${progress.copied} failed=${progress.failed} pct=${this.importPercent.toFixed(1)}`)
    })
  }

  // 兜底：taskpool 起不来的环境（或 URI 在任务线程里不可读）按文件同步拷，
  // 每个文件之间让一次事件循环，至少保证 N/M 与界面存活。
  private async copyProjectOnUi(job: CopyJob): Promise<CopyResult> {
    const started = Date.now()
    let copied = 0
    let bytes = 0
    const failed: string[] = []
    for (let index = 0; index < job.assets.length; index++) {
      const rel = job.assets[index]
      const size = this.copyUri(`${job.base}/${rel}`, `${job.dest}/${rel}`)
      if (size >= 0) {
        copied++
        bytes += size
      } else {
        failed.push(rel)
      }
      this.importPercent = (index + 1) / Math.max(1, job.assets.length) * 100
      this.importLabel = `正在导入 ${index + 1}/${job.assets.length} · ${this.megabytes(bytes)}`
      await this.sleep(0)
    }
    return { copied: copied, bytes: bytes, failed: failed, dest: job.dest, ms: Date.now() - started }
  }

  private async copyPickedOnUi(job: PickedFilesJob): Promise<CopyResult> {
    const started = Date.now()
    let copied = 0
    let bytes = 0
    const failed: string[] = []
    for (let index = 0; index < job.sources.length; index++) {
      const name = job.names[index]
      const size = this.copyUri(job.sources[index], `${job.dest}/${name}`)
      if (size >= 0) {
        copied++
        bytes += size
      } else {
        failed.push(name)
      }
      this.importPercent = (index + 1) / Math.max(1, job.sources.length) * 100
      this.importLabel = `正在导入 ${index + 1}/${job.sources.length} · ${this.megabytes(bytes)}`
      await this.sleep(0)
    }
    return { copied: copied, bytes: bytes, failed: failed, dest: job.dest, ms: Date.now() - started }
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(() => resolve(), ms)
    })
  }

  private megabytes(bytes: number): string {
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`
  }

  private trimSlash(uri: string): string {
    let value = uri
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1)
    }
    return value
  }

  private parentOf(uri: string): string {
    const cut = uri.lastIndexOf('/')
    return cut > 0 ? uri.substring(0, cut) : uri
  }

  private suffixOptions(suffixes: string[]): string[] {
    const options: string[] = []
    for (const suffix of suffixes) {
      const value = suffix.trim()
      if (value.length === 0) {
        continue
      }
      options.push(value.includes('.') ? value : `.${value}`)
    }
    return options
  }

  private async selectManyViaPicker(suffixes: string[], title: string): Promise<string[]> {
    return await this.selectUris(picker.DocumentSelectMode.FILE, suffixes, title, true)
  }

  private async selectViaPicker(mode: picker.DocumentSelectMode, suffixes: string[], title: string): Promise<string> {
    const picked = await this.selectUris(mode, suffixes, title, false)
    return picked.length > 0 ? picked[0] : ''
  }

  private async selectUris(
    mode: picker.DocumentSelectMode,
    suffixes: string[],
    title: string,
    multiple: boolean,
  ): Promise<string[]> {
    try {
      const options = new picker.DocumentSelectOptions()
      options.selectMode = mode
      options.maxSelectNumber = multiple ? 100 : 1
      const filters = this.suffixOptions(suffixes)
      if (filters.length > 0 && filters.length <= 100) {
        options.fileSuffixFilters = filters
      }
      const context = getContext(this) as common.UIAbilityContext
      const viewPicker = new picker.DocumentViewPicker(context)
      const picked = await viewPicker.select(options)
      hilog.info(0x0000, 'uiProbe', '%{public}s', `picker chose ${picked.join(',')} (mode=${mode}, title=${title})`)
      return picked
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `picker failed: ${String(err)}`)
      return []
    }
  }

  private fileNameOf(uri: string): string {
    let tail = uri
    const query = tail.indexOf('?')
    if (query > 0) {
      tail = tail.substring(0, query)
    }
    const cut = tail.lastIndexOf('/')
    if (cut >= 0) {
      tail = tail.substring(cut + 1)
    }
    try {
      tail = decodeURIComponent(tail)
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `file name decode failed: ${String(err)}`)
    }
    return tail.length > 0 ? tail.replace(/[\\/:*?"<>|]/g, '_') : 'import'
  }

  // 同名文件不覆盖：clip.mp4、clip-2.mp4、clip-3.mp4。
  private uniqueName(root: string, name: string): string {
    let candidate = `${root}/${name}`
    if (!fs.accessSync(candidate)) {
      return name
    }
    const dot = name.lastIndexOf('.')
    const stem = dot > 0 ? name.substring(0, dot) : name
    const extension = dot > 0 ? name.substring(dot) : ''
    let index = 2
    while (true) {
      const next = `${stem}-${index}${extension}`
      if (!fs.accessSync(`${root}/${next}`)) {
        return next
      }
      index++
    }
  }

  private projectName(uri: string): string {
    let tail = uri
    const query = tail.indexOf('?')
    if (query > 0) {
      tail = tail.substring(0, query)
    }
    const cut = tail.lastIndexOf('/')
    tail = cut >= 0 ? tail.substring(cut + 1) : tail
    let name = tail.length > 0 ? tail : 'project'
    try {
      name = decodeURIComponent(name)
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `project name decode failed: ${String(err)}`)
    }
    return name.replace(/[\\/:*?"<>|]/g, '_')
  }

  // 把清单里每个相对素材路径的 `path` 值换成沙箱副本的绝对路径。
  private rewritePaths(text: string, dest: string, assets: string[]): string {
    let out = text
    for (const rel of assets) {
      const pattern = new RegExp('("path"\\s*:\\s*")' + this.escapeRegExp(rel) + '(")', 'g')
      out = out.replace(pattern, '$1' + `${dest}/${rel}` + '$2')
    }
    return out
  }

  private escapeRegExp(value: string): string {
    return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2500 })
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `toast failed: ${String(err)}`)
    }
  }

  private readTextUri(uri: string): string {
    const file = fs.openSync(uri, fs.OpenMode.READ_ONLY)
    try {
      const size = fs.statSync(file.fd).size
      const buffer = new ArrayBuffer(size)
      fs.readSync(file.fd, buffer)
      const decoder = util.TextDecoder.create('utf-8')
      return decoder.decodeToString(new Uint8Array(buffer))
    } finally {
      fs.closeSync(file)
    }
  }

  private writeText(path: string, text: string): void {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
    try {
      fs.writeSync(file.fd, text)
    } finally {
      fs.closeSync(file)
    }
  }

  // 清单里只有 `path` 字段是素材位置。`name` 也会是 "x.mp4" 这样的字符串，
  // 不能按扩展名扫全篇，否则会把显示名当成文件去拷。
  private mediaPaths(text: string): string[] {
    const pattern = /"path"\s*:\s*"([^"\\]+\.(?:mp4|mov|m4v|mkv|webm|wav|mp3|m4a|aac|flac|ogg|png|jpe?g|webp|gif|tiff?|ttf|otf))"/gi
    const seen = new Set<string>()
    let match = pattern.exec(text)
    while (match !== null) {
      const rel = match[1]
      if (!rel.startsWith('/') && !rel.includes('..')) {
        seen.add(rel)
      }
      match = pattern.exec(text)
    }
    const out: string[] = []
    seen.forEach((rel: string) => {
      out.push(rel)
    })
    return out
  }

  // 返回拷贝后的字节数；失败返回 -1（单个素材失败只记 warn，不拖垮工程）。
  private copyUri(src: string, dst: string): number {
    try {
      const cut = dst.lastIndexOf('/')
      const parent = dst.substring(0, cut)
      try {
        // 递归建父目录；已存在时 mkdir 可能抛 EEXIST，忽略即可（r85 实测
        // accessSync 对不存在的深层目录会误报，不能拿它当开关）。
        fs.mkdirSync(parent, true)
      } catch (err) {
        hilog.info(0x0000, 'uiProbe', '%{public}s', `copy parent mkdir: ${String(err)}`)
      }
      const file = fs.openSync(src, fs.OpenMode.READ_ONLY)
      try {
        fs.copyFileSync(file.fd, dst)
      } finally {
        fs.closeSync(file)
      }
      return fs.statSync(dst).size
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `asset skip ${dst}: ${String(err)}`)
      return -1
    }
  }

  // 旧副本迁移（docs/70 §五 ④）+ 总量配额（r84 ⑪）+ 最近打开顺序（r86 ⑰）：
  // 1) r78/r79 的 `picked/<name>-<13 位时间戳>` 且不在 recents.json → 删；
  // 2) 不在 recents 的目录先淘汰（它们没有“最近打开”的记录），再按
  //    recents.json 的 openedAt 升序淘汰旧工程副本，直到 picked 总量 ≤ quota；
  // 3) 只保护 openedAt 最大的一条（当前/最近工程）；其余引用目录参与淘汰，
  //    否则 recents 引用越多，配额永远落不下来。
  // 新规则目录没有 -<ts> 后缀，只走配额分支。
  private gcPickedCopies(quota: number = 4 * 1024 * 1024 * 1024): void {
    if (this.pickedGcDone) {
      return
    }
    this.pickedGcDone = true
    const started = Date.now()
    const filesDir = getContext(this).filesDir
    const root = `${filesDir}/picked`
    if (!fs.accessSync(root)) {
      return
    }
    const keep = new Set<string>()
    const opened = new Map<string, number>()
    let newestPath = ''
    let newestAt = -1
    try {
      const recents = fs.readTextSync(`${filesDir}/app.concat.editor/recents.json`)
      const parsed = JSON.parse(recents) as RecentEntry[]
      for (const entry of parsed) {
        if (entry.path === undefined || entry.path.length === 0) {
          continue
        }
        const path = this.trimSlash(entry.path)
        const openedAt = entry.openedAt === undefined ? 0 : entry.openedAt
        keep.add(path)
        opened.set(path, openedAt)
        if (openedAt > newestAt) {
          newestAt = openedAt
          newestPath = path
        }
      }
      // recents 是“最近在前”的列表；没有任何 openedAt 时按第一行保护。
      if (newestPath.length === 0 && parsed.length > 0 && parsed[0].path !== undefined) {
        newestPath = this.trimSlash(parsed[0].path)
      }
    } catch (err) {
      // 没有 recents（还没打开过工程）时不做任何删除。
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `picked gc skip: recents unreadable ${String(err)}`)
      return
    }
    const candidates: PickedCandidate[] = []
    let scanned = 0
    let legacy = 0
    let removed = 0
    let failed = 0
    let freed = 0
    let total = 0
    const legacyPattern = /-\d{10,}$/
    try {
      for (const name of fs.listFileSync(root)) {
        const dir = `${root}/${name}`
        const stat = fs.statSync(dir)
        if (!stat.isDirectory()) {
          continue
        }
        scanned++
        const bytes = this.treeBytes(dir)
        total += bytes
        if (legacyPattern.test(name) && !keep.has(dir)) {
          try {
            this.removeTree(dir)
            total -= bytes
            freed += bytes
            legacy++
            removed++
            hilog.info(0x0000, 'uiProbe', '%{public}s', `picked gc removed ${name} bytes=${bytes} rule=legacy`)
          } catch (err) {
            failed++
            hilog.warn(0x0000, 'uiProbe', '%{public}s', `picked gc keep ${name}: ${String(err)}`)
          }
          continue
        }
        // 最近打开的那一条永不淘汰；其余（含旧工程副本）都进候选。
        if (keep.has(dir) && dir === newestPath) {
          continue
        }
        const openedAt = opened.get(dir)
        candidates.push({
          name: name,
          dir: dir,
          bytes: bytes,
          mtime: stat.mtime,
          openedAt: openedAt === undefined ? -1 : openedAt
        })
      }
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `picked gc list failed: ${String(err)}`)
    }
    // 淘汰顺序：不在 recents 的先走，然后按 openedAt 最久远优先；
    // 同一时间按目录 mtime、再按名字稳定排序。
    const quotaBase = total
    candidates.sort((left: PickedCandidate, right: PickedCandidate): number => {
      const leftRecent = left.openedAt >= 0 ? 1 : 0
      const rightRecent = right.openedAt >= 0 ? 1 : 0
      if (leftRecent !== rightRecent) {
        return leftRecent - rightRecent
      }
      if (leftRecent === 1 && left.openedAt !== right.openedAt) {
        return left.openedAt - right.openedAt
      }
      if (left.mtime !== right.mtime) {
        return left.mtime - right.mtime
      }
      return left.name.localeCompare(right.name)
    })
    let evicted = 0
    let evictedLru = 0
    for (const candidate of candidates) {
      if (total <= quota) {
        break
      }
      try {
        this.removeTree(candidate.dir)
        total -= candidate.bytes
        freed += candidate.bytes
        evicted++
        removed++
        if (candidate.openedAt >= 0) {
          evictedLru++
        }
        hilog.info(0x0000, 'uiProbe', '%{public}s',
          `picked gc evicted ${candidate.name} bytes=${candidate.bytes} rule=${candidate.openedAt >= 0 ? 'lru' : 'quota'} opened=${candidate.openedAt}`)
      } catch (err) {
        failed++
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `picked gc keep ${candidate.name}: ${String(err)}`)
      }
    }
    if (total > quota) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s',
        `picked gc over quota total=${total} quota=${quota} (the newest project is protected)`)
    }
    const kept = scanned - removed - failed
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `picked gc scanned=${scanned} removed=${removed} kept=${kept} failed=${failed} freed=${freed} legacy=${legacy} quota=${quota} total_before=${quotaBase} evicted=${evicted} total_after=${total} ms=${Date.now() - started} recent=${keep.size} protected=${newestPath.length > 0 ? newestPath.substring(newestPath.lastIndexOf('/') + 1) : '-'} evicted_lru=${evictedLru}`)
  }

  private treeBytes(dir: string): number {
    let bytes = 0
    try {
      for (const name of fs.listFileSync(dir)) {
        const path = `${dir}/${name}`
        const stat = fs.statSync(path)
        if (stat.isDirectory()) {
          bytes += this.treeBytes(path)
        } else {
          bytes += stat.size
        }
      }
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `picked gc size ${dir}: ${String(err)}`)
    }
    return bytes
  }

  private removeTree(dir: string): number {
    let bytes = 0
    for (const name of fs.listFileSync(dir)) {
      const path = `${dir}/${name}`
      const stat = fs.statSync(path)
      if (stat.isDirectory()) {
        bytes += this.removeTree(path)
      } else {
        bytes += stat.size
        fs.unlinkSync(path)
      }
    }
    fs.rmdirSync(dir)
    return bytes
  }

  private initCrashGuard(): void {
    try {
      const dir = `${getContext(this).filesDir}/crash`
      const report: string = `${concatOhos.uiCrashBoot(dir)}`
      this.crashReport = report
      hilog.info(0x0000, 'uiProbe', '%{public}s', report)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `crash boot failed: ${String(err)}`)
    }
  }

  // 夹具：造一个“旧命名（-<13 位时间戳>）+ 不在 recents”的副本目录，
  // 再立刻跑一次 GC，验证删除分支（r82 只验到了 kept 安全路径）。
  private makeGcFixture(): void {
    const root = `${getContext(this).filesDir}/picked`
    const name = `r83fx-${Date.now()}`
    const dir = `${root}/${name}`
    try {
      if (!fs.accessSync(root)) {
        fs.mkdirSync(root, true)
      }
      fs.mkdirSync(dir, true)
      this.writeText(`${dir}/fixture.bin`, 'r83 gc fixture')
      hilog.info(0x0000, 'uiProbe', '%{public}s', `picked gc fixture created ${name}`)
      this.pickedGcDone = false
      this.gcPickedCopies()
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `picked gc fixture failed: ${String(err)}`)
    }
  }

  // 熔断夹具（r86 ⑯）：写一个“上一轮开设备没收尾”的 gpu-open.lock；
  // 强制结束再启动时，Rust 侧应把它改名成 gpu-open-died-*.txt 并禁用本轮 GPU。
  private makeGpuBreakerFixture(): void {
    const dir = getContext(this).filesDir
    const lock = `${dir}/gpu-open.lock`
    try {
      this.writeText(lock, `fixture pid=0 time=${Date.now()} backends=VULKAN software=false\n`)
      hilog.info(0x0000, 'uiProbe', '%{public}s', `gpu breaker fixture created ${lock}`)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `gpu breaker fixture failed: ${String(err)}`)
    }
  }

  // 重试 GPU（r86）：删掉持久兼容标记与可能残留的开设备锁，下一次启动
  // 重新走 WgpuCompositor；不清应用数据，工程与 recents 都保留。
  private retryGpu(): void {
    const dir = getContext(this).filesDir
    for (const name of ['gpu-disabled.flag', 'gpu-open.lock']) {
      try {
        fs.unlinkSync(`${dir}/${name}`)
        hilog.info(0x0000, 'uiProbe', '%{public}s', `gpu retry: removed ${name}`)
      } catch (err) {
        hilog.info(0x0000, 'uiProbe', '%{public}s', `gpu retry: no ${name} (${String(err)})`)
      }
    }
    this.statsText = concatOhos.uiStats()
  }

  // 双指夹具（r90）：uitest/uinput 都注不进两个点。直接把两根手指喂进
  // 输入队列，落在时间线轨道区中间，互相拉开 2 倍——Slint 应当认出
  // ScaleRotateGesture，时间线随之放大（probe 的 zoom_calls 会涨）。
  private testPinch(): void {
    const message: string = `${concatOhos.uiTestPinch(1200, 1771, 1280, 1771, 12)}`
    hilog.info(0x0000, 'uiProbe', '%{public}s', message)
    this.statsText = concatOhos.uiStats()
  }

  // LRU 夹具（r86 ⑰）：造 4 个 1 MiB 副本，mtime 与 openedAt 故意相反——
  // a 的 mtime 最新但 openedAt 最旧，d 的 mtime 最旧但 openedAt 最新（保护）。
  // 配额 = 总量 − 2 MiB；若仍按 mtime 淘汰会先删 d/c，按 recents LRU 则应删 a/b。
  // recents.json 只在本夹具期间写入伪造条目，跑完立即恢复原文。
  private makeLruFixture(): void {
    const filesDir = getContext(this).filesDir
    const root = `${filesDir}/picked`
    const configDir = `${filesDir}/app.concat.editor`
    const recentsPath = `${configDir}/recents.json`
    let original = ''
    let hadRecents = false
    try {
      original = fs.readTextSync(recentsPath)
      hadRecents = true
    } catch (err) {
      hadRecents = false
    }
    const names: string[] = ['r86lrua', 'r86lrub', 'r86lruc', 'r86lrud']
    const size = 1024 * 1024
    try {
      if (!fs.accessSync(root)) {
        fs.mkdirSync(root, true)
      }
      if (!fs.accessSync(configDir)) {
        fs.mkdirSync(configDir, true)
      }
      for (const name of names) {
        const dir = `${root}/${name}`
        if (fs.accessSync(dir)) {
          this.removeTree(dir)
        }
        fs.mkdirSync(dir, true)
        const file = fs.openSync(`${dir}/fixture.bin`,
          fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
        try {
          fs.writeSync(file.fd, new ArrayBuffer(size))
        } finally {
          fs.closeSync(file)
        }
      }
      const now = Date.now()
      // mtime：a 最新 → d 最旧（与 LRU 顺序相反，用来证明排序口径）。
      fs.utimes(`${root}/r86lrua`, now)
      fs.utimes(`${root}/r86lrub`, now - 1000)
      fs.utimes(`${root}/r86lruc`, now - 2000)
      fs.utimes(`${root}/r86lrud`, now - 3000)
      // openedAt：a 最旧、d 最新（d 受保护，不应被删）。
      const fresh: RecentProject[] = []
      for (let index = 0; index < names.length; index++) {
        fresh.push({
          path: `${root}/${names[index]}`,
          name: names[index],
          width: 1280,
          height: 720,
          rateNum: 30,
          rateDen: 1,
          canvas: [0, 0, 0, 255],
          openedAt: now - (names.length - index) * 10000
        })
      }
      let kept: RecentProject[] = []
      if (hadRecents) {
        const parsed = JSON.parse(original) as RecentProject[]
        kept = parsed.filter((entry: RecentProject): boolean =>
          entry.path !== `${root}/r86lrua` && entry.path !== `${root}/r86lrub` &&
          entry.path !== `${root}/r86lruc` && entry.path !== `${root}/r86lrud`)
      }
      this.writeText(recentsPath, JSON.stringify(kept.concat(fresh)))
      const total = this.treeBytes(root)
      const quota = total - 2 * size
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `picked lru fixture dirs=${names.length} total=${total} quota=${quota} mtime=a>b>c>d openedAt=a<b<c<d`)
      this.pickedGcDone = false
      this.gcPickedCopies(quota)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `picked lru fixture failed: ${String(err)}`)
    } finally {
      try {
        if (hadRecents) {
          this.writeText(recentsPath, original)
        } else if (fs.accessSync(recentsPath)) {
          fs.unlinkSync(recentsPath)
        }
      } catch (err) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `picked lru restore failed: ${String(err)}`)
      }
    }
  }

  // 配额夹具（r84 ⑪）：造 4 个 1 MiB、非旧命名的副本目录，按“当前总量 - 2 MiB”
  // 跑一次 GC，验证“最久未用优先淘汰到配额线下”；recents 引用的工程目录不动。
  private makeQuotaFixture(): void {
    const root = `${getContext(this).filesDir}/picked`
    const base = Date.now()
    const size = 1024 * 1024
    try {
      if (!fs.accessSync(root)) {
        fs.mkdirSync(root, true)
      }
      const names: string[] = []
      for (let index = 0; index < 4; index++) {
        const name = `r84q${String.fromCharCode(97 + index)}-${base}-x`
        const dir = `${root}/${name}`
        fs.mkdirSync(dir, true)
        const file = fs.openSync(`${dir}/fixture.bin`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
        try {
          const buffer = new ArrayBuffer(size)
          fs.writeSync(file.fd, buffer)
        } finally {
          fs.closeSync(file)
        }
        names.push(name)
      }
      const total = this.treeBytes(root)
      const quota = total - 2 * size
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        `picked quota fixture dirs=${names.length} total=${total} quota=${quota}`)
      this.pickedGcDone = false
      this.gcPickedCopies(quota)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `picked quota fixture failed: ${String(err)}`)
    }
  }

  // r131 人声分离自检：HAP 的 rawfile 不解包成目录，Rust 读不到包内路径；
  // 这里把两网与样例拷进沙箱的 files/selftest，再叫原生跑一次真实分离。
  private async stageVoiceSelftest(): Promise<void> {
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', `ort probe: ${concatOhos.uiOrtProbe()}`)
      const context = getContext(this) as common.UIAbilityContext
      const dir = `${context.filesDir}/selftest`
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir)
      }
      const names: string[] = ['spleeter-vocals.onnx', 'spleeter-accompaniment.onnx', 'speech-rare.wav',
        'realesr-general-x4v3.onnx']
      // r168：两个 18.8 MB 的 ONNX 与样例已移出 HAP（见 port/testdata/hap-assets）。
      // 包里没有、沙箱里也没人手工推进来时，就静默跳过——这是"按需素材"，
      // 不是安装损坏，不该每次启动都报一条 error。
      let packaged = true
      try {
        await context.resourceManager.getRawFileContent('selftest/speech-rare.wav')
      } catch (err) {
        packaged = false
      }
      if (!packaged && !fs.accessSync(`${dir}/spleeter-vocals.onnx`)) {
        hilog.info(0x0000, 'uiProbe', '%{public}s',
          'voice selftest fixtures not packaged; skip (port/testdata/hap-assets)')
        return
      }
      for (const name of names) {
        const target = `${dir}/${name}`
        if (fs.accessSync(target)) {
          continue
        }
        const content: Uint8Array = await context.resourceManager.getRawFileContent(`selftest/${name}`)
        const file = fs.openSync(target, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
        fs.writeSync(file.fd, content.buffer as ArrayBuffer)
        fs.closeSync(file)
      }
      // r132：把两网种进官方的模型目录（cutout-models），平板无 Wi-Fi 时
      // 「人声分离 → 歌曲」才不需要下载。文件名照 concat_vision::models 的表。
      const models = `${context.filesDir}/app.concat.editor/cutout-models`
      if (!fs.accessSync(models)) {
        fs.mkdirSync(models, true)
      }
      const seeds: string[][] = [
        ['spleeter-vocals.onnx', 'spleeter-2stems-vocals.fp16.onnx'],
        ['spleeter-accompaniment.onnx', 'spleeter-2stems-accompaniment.fp16.onnx'],
        // r133：增强（Real-ESRGAN x4v3）也在这张表里；无网时检查器不因缺模型
        // 停在「下载中」，直接能跑预览与本片。
        ['realesr-general-x4v3.onnx', 'realesr-general-x4v3.onnx']
      ]
      for (const seed of seeds) {
        const installed = `${models}/${seed[1]}`
        if (fs.accessSync(installed)) {
          continue
        }
        fs.copyFileSync(`${dir}/${seed[0]}`, installed)
        hilog.info(0x0000, 'uiProbe', '%{public}s', `voice model seeded ${installed}`)
      }
      // r134：自检只跑一次。uiOrtSteps() 每次启动都建/毁一个 20 MB Session，
      // uiVoiceSelftest() 还要真跑一遍 4.8 s 分离，验收过后没有再来一次的理由。
      const marker = `${dir}/.selftest-done`
      if (!fs.accessSync(marker)) {
        // r132：ORT 分步探针（每步落 files/ort-steps.log，abort 也能看停在哪一步）。
        const steps: string = concatOhos.uiOrtSteps()
        hilog.info(0x0000, 'uiProbe', '%{public}s', `ort steps: ${steps}`)
        // r132：真分离（Model::from_bytes_on_cpu + 推理）。
        const result: string = concatOhos.uiVoiceSelftest()
        hilog.info(0x0000, 'uiProbe', '%{public}s', `voice selftest: ${result}`)
        const flag = fs.openSync(marker, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
        fs.writeSync(flag.fd, 'ok')
        fs.closeSync(flag.fd)
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'voice selftest done; skipped on later launches')
      }
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `voice selftest staging failed: ${String(err)}`)
    }
  }

  aboutToAppear(): void {
    this.loadRenderScale()
    this.loadRenderMode()
    // 崩溃兜底（r83）：先装信号处理器、上报上次现场，再开始出图。
    this.initCrashGuard()
    this.controller.onCreated = (id: string, w: number, h: number) => this.onSurfaceCreated(id, w, h)
    this.controller.onChanged = (id: string, w: number, h: number) => this.onSurfaceChanged(id, w, h)
    this.controller.onDestroyedEvent = (id: string) => this.onSurfaceDestroyed(id)
    this.createM0Dialogs()
    this.initIme()
    this.attachPicker()
    this.attachFilesPicker()
    this.attachLinkOpener()
    this.attachExportPublisher()
    this.attachTts()
    this.attachAudio()
    this.attachLogSharer()
    this.attachExportSharer()
    this.attachGallerySaver()
    this.attachShell()
    // 系统播控（r148）：只记上下文；第一次有工程时才建 AVSession。
    this.mediaSession.attach(getContext(this) as common.UIAbilityContext)
    // r131：人声分离自检素材的沙箱化与运行（一次性，成功后留 done 标记）。
    this.stageVoiceSelftest()
    // 冷启动后再扫旧副本，避免和首帧渲染抢 IO；结果只写 hilog（docs/71）。
    setTimeout(() => this.gcPickedCopies(), 800)
    // controller 的 onSurfaceCreated/Changed/Destroyed 在部分 API 版本不上抛到 ArkTS，
    // 这里用 300ms 轮询兜底：id 或矩形变化即转发给 Rust（docs/55 §2）。
    this.surfaceTimer = setInterval(() => this.pollSurface(), 300)
    this.statsTimer = setInterval(() => {
      // 菜单 Quit / 关闭窗口只停了 Slint 事件循环；Ability 还停在最后一帧上。
      // 轮询到退出标志后 terminateSelf，窗口和进程一起收掉（r136）。
      if (!this.quitHandled && concatOhos.uiQuitRequested()) {
        this.quitHandled = true
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'quit requested: terminateSelf')
        const context = getContext(this) as common.UIAbilityContext
        context.terminateSelf().catch((err: Error) => {
          hilog.error(0x0000, 'uiProbe', '%{public}s', `terminateSelf failed: ${String(err)}`)
        })
      }
      this.statsText = concatOhos.uiStats()
      this.trackExport(this.statsText)
      // M0：want 里的浮层请求，等 Slint 出帧后再执行。
      this.consumeM0Request()
      // 系统播控（r148）：每秒把工程名/播放头对齐到 AVSession 卡片。
      this.mediaSession.sync().catch((err: Error) => {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `media session sync failed: ${err.message}`)
      })
      // 最近工程卡片（r149）：工程库变了就推一次。
      this.refreshRecentForms(false)
      // 卡片点开的工程：等 Slint 出过帧再交，丢了会在下一秒重试。
      this.consumePendingProject()
      if (this.opened) {
        this.maybeForgetThemeChoice()
        this.maybeApplyFontScaleTest()
      }
      // HUD 会在 15 秒后自动让出画面，而且熄屏时无障碍树读不到它；把探针那一段
      // 也写进系统日志，键位取证就有一条不依赖屏幕的通道（docs/65）。
      const probeStats = this.statsText.substring(this.statsText.indexOf('copy_calls='),
        this.statsText.indexOf('frames='))
      if (probeStats !== this.lastProbeStats || this.probeHeartbeat === 0) {
        this.lastProbeStats = probeStats
        hilog.info(0x0000, 'uiProbe', '%{public}s', `probe ${probeStats}`)
      }
      if (this.probeHeartbeat === 0 && this.crashReport.length > 0) {
        hilog.info(0x0000, 'uiProbe', '%{public}s', `crash boot ${this.crashReport}`)
      }
      this.probeHeartbeat = (this.probeHeartbeat + 1) % 10
      // 输入计数（input_*）只在 HUD 文本里，无障碍树读不到——单独写一行日志。
      const inputStats = this.statsText.substring(0, this.statsText.indexOf('ime_requests='))
      if (inputStats !== this.lastInputStats) {
        this.lastInputStats = inputStats
        hilog.info(0x0000, 'uiProbe', '%{public}s', `input ${inputStats}`)
      }
      const imeStats = this.statsText.substring(this.statsText.indexOf('ime_requests='))
      if (imeStats !== this.lastImeStats) {
        this.lastImeStats = imeStats
        hilog.info(0x0000, 'uiProbe', '%{public}s', imeStats)
      }
    }, 1000)
  }

  // ---- Phase 6 M0：原生浮层可行性样机（docs/110） ----
  private createM0Dialogs(): void {
    this.m0Material = new CustomDialogController({
      builder: M0ProbeDialog({
        variant: 'material',
        title: 'M0 · 系统弹窗 + 沉浸材质',
        onRequestClose: () => this.closeM0()
      }),
      customStyle: false,
      autoCancel: false,
      alignment: DialogAlignment.Center,
      width: 980,
      height: 760,
      cornerRadius: 26,
      backgroundBlurStyle: BlurStyle.NONE,
      maskColor: '#66000000',
      openAnimation: { duration: 140, curve: Curve.EaseOut },
      closeAnimation: { duration: 110, curve: Curve.EaseIn },
      systemMaterial: new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.ULTRA_THIN }),
      onDidAppear: () => this.onM0Appeared('material'),
      onDidDisappear: () => this.onM0Disappeared('material')
    })
    this.m0Plain = new CustomDialogController({
      builder: M0ProbeDialog({
        variant: 'plain',
        title: 'M0 · 系统弹窗（无材质）',
        onRequestClose: () => this.closeM0()
      }),
      customStyle: false,
      autoCancel: false,
      alignment: DialogAlignment.Center,
      width: 980,
      height: 760,
      cornerRadius: 26,
      backgroundBlurStyle: BlurStyle.NONE,
      maskColor: '#66000000',
      openAnimation: { duration: 140, curve: Curve.EaseOut },
      closeAnimation: { duration: 110, curve: Curve.EaseIn },
      onDidAppear: () => this.onM0Appeared('plain'),
      onDidDisappear: () => this.onM0Disappeared('plain')
    })
    this.m0Custom = new CustomDialogController({
      builder: M0ProbeDialog({
        variant: 'custom',
        title: 'M0 · 自定义 26px 卡片',
        onRequestClose: () => this.closeM0()
      }),
      customStyle: true,
      autoCancel: false,
      alignment: DialogAlignment.Center,
      maskColor: '#66000000',
      onDidAppear: () => this.onM0Appeared('custom'),
      onDidDisappear: () => this.onM0Disappeared('custom')
    })
  }

  private openM0(kind: string): void {
    if (this.m0Active.length > 0) {
      hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 open ignored: ${this.m0Active} already open`)
      return
    }
    if (kind === 'page') {
      // P1：页面内 overlay 不建子窗口，只切一个 @State；用来对比打开耗时与 blur 取样。
      this.m0Active = 'page'
      this.m0RequestAt = Date.now()
      this.m0PageShownAt = 0
      hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 page pause -> ${concatOhos.uiPause()}`)
      this.m0PageVisible = true
      return
    }
    let controller: CustomDialogController | null = null
    if (kind === 'material') {
      controller = this.m0Material
    } else if (kind === 'plain') {
      controller = this.m0Plain
    } else if (kind === 'custom') {
      controller = this.m0Custom
    }
    if (controller === null) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `m0 open failed: unknown kind ${kind}`)
      return
    }    this.m0Active = kind
    this.m0StatsAtOpen = concatOhos.uiStats()
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `m0 open ${kind} supported=${uiMaterial.isImmersiveMaterialSupported()}` +
      ` level=${uiMaterial.getGlobalMaterialLevel()} state=${uiMaterial.getMaterialInfo().state}` +
      ` stats=${this.m0StatsAtOpen}`)
    // 规划里的 surface.setVisible(false) 在当前后端就是 uiPause：停止出帧与会话。
    hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 pause -> ${concatOhos.uiPause()}`)
    this.m0RequestAt = Date.now()
    controller.open()
    // 浮层稳定后取一次统计，frames 不再增长即证明 Slint 没有空转。
    setTimeout(() => {
      if (this.m0Active === kind) {
        hilog.info(0x0000, 'uiProbe', '%{public}s',
          `m0 paused ${kind} stats=${concatOhos.uiStats()}`)
      }
    }, 2500)
  }

  private closeM0(): void {
    this.m0CloseAt = Date.now()
    if (this.m0Active === 'page') {
      this.m0PageVisible = false
      const closeMs = this.m0RequestAt > 0 ? Date.now() - this.m0CloseAt : -1
      hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 closed page closeMs=${closeMs}`)
      this.m0Active = ''
      this.m0RequestAt = 0
      hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 resume -> ${concatOhos.uiResume()}`)
      setTimeout(() => {
        try {
          this.getUIContext().getFocusController().requestFocus('slint-ime-input')
          hilog.info(0x0000, 'uiProbe', '%{public}s', 'm0 focus returned to slint-ime-input')
        } catch (err) {
          hilog.error(0x0000, 'uiProbe', '%{public}s', `m0 focus return failed: ${String(err)}`)
        }
      }, 150)
      return
    }
    if (this.m0Active === 'material') {
      this.m0Material?.close()
    } else if (this.m0Active === 'plain') {
      this.m0Plain?.close()
    } else if (this.m0Active === 'custom') {
      this.m0Custom?.close()
    } else {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', 'm0 close ignored: no dialog open')
    }
  }

  private onM0Appeared(kind: string): void {
    this.m0AppearedAt = Date.now()
    const openMs = this.m0RequestAt > 0 ? this.m0AppearedAt - this.m0RequestAt : -1
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `m0 appeared ${kind} openMs=${openMs} stats=${concatOhos.uiStats()}`)
  }

  private onM0Disappeared(kind: string): void {
    const closeMs = this.m0CloseAt > 0 ? Date.now() - this.m0CloseAt : -1
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `m0 closed ${kind} closeMs=${closeMs} stats=${concatOhos.uiStats()}`)
    this.m0AppearedAt = 0
    this.m0CloseAt = 0
    this.m0Active = ''
    hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 resume -> ${concatOhos.uiResume()}`)
    // 关闭后把焦点还给编辑器输入通道。XComponent 是 SURFACE，不在 ArkUI 焦点树里；
    // 真正承接键盘/IME 的是常驻的隐藏 TextInput（slint-ime-input），焦点还给它即可。
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('slint-ime-input')
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'm0 focus returned to slint-ime-input')
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `m0 focus return failed: ${String(err)}`)
      }
    }, 150)
  }

  // 自动化入口：`aa start ... --ps m0Probe material|plain|custom|close`。
  // 等 Slint 出过帧再开，避免在 surface 还没上屏时拿不到材质底图。
  private consumeM0Request(): void {
    const pending = AppStorage.get<string>('m0Probe')
    if (pending !== undefined && pending.length > 0) {
      AppStorage.setOrCreate<string>('m0Probe', '')
      this.m0Requested = pending
      hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 request from want: ${pending}`)
    }
    if (this.m0Requested.length === 0 || !this.opened) {
      return
    }
    if (this.statValue(this.statsText, 'frames') <= 0) {
      return
    }
    const request = this.m0Requested
    this.m0Requested = ''
    if (request === 'close') {
      this.closeM0()
    } else {
      this.openM0(request)
    }
  }

  onPageShow(): void {
    if (this.m0Active.length > 0) {
      hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 active ${this.m0Active}; keep paused on page show`)
      return
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiResume())
  }

  onPageHide(): void {
    hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiPause())
  }

  aboutToDisappear(): void {
    if (this.statsTimer >= 0) {
      clearInterval(this.statsTimer)
      this.statsTimer = -1
    }
    if (this.hudTimer >= 0) {
      clearTimeout(this.hudTimer)
      this.hudTimer = -1
    }
    if (this.surfaceTimer >= 0) {
      clearInterval(this.surfaceTimer)
      this.surfaceTimer = -1
    }
    concatOhos.uiDetachIme()
    // 系统播控（r148）：页面走了就销毁会话，播控卡片不留一个空壳。
    this.mediaSession.destroy().catch((err: Error) => {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `media session destroy failed: ${err.message}`)
    })
    if (this.imeService !== null && this.imeAttached) {
      this.imeService.detach().catch((err: Error) => {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `IME detach failed: ${err.message}`)
      })
      this.imeAttached = false
    }
    concatOhos.uiSurfaceDestroyed('')
    concatOhos.uiClose()
  }

  private pollSurface(): void {
    let surfaceId = ''
    let width = 0
    let height = 0
    try {
      surfaceId = this.controller.getXComponentSurfaceId()
      const rect = this.controller.getXComponentSurfaceRect()
      width = rect.surfaceWidth
      height = rect.surfaceHeight
    } catch (err) {
      surfaceId = ''
    }
    if (surfaceId === this.currentSurfaceId && width === this.currentWidth && height === this.currentHeight) {
      return
    }
    const previousId = this.currentSurfaceId
    this.currentSurfaceId = surfaceId
    this.currentWidth = width
    this.currentHeight = height
    if (surfaceId.length === 0) {
      if (previousId.length > 0) {
        this.onSurfaceDestroyed(previousId)
      }
      return
    }
    if (!this.opened) {
      this.open(surfaceId, width, height)
      return
    }
    if (previousId.length === 0) {
      this.onSurfaceCreated(surfaceId, width, height)
    } else {
      this.onSurfaceChanged(surfaceId, width, height)
    }
  }

  // 不重建 XComponent 节点，只走 Rust 的 surface 销毁 → 重建状态机：
  // 验证 present 停摆、present_skips 增长、重新绑定后帧恢复。
  private simulateSurfaceRebuild(): void {
    const surfaceId = this.currentSurfaceId
    const width = this.currentWidth
    const height = this.currentHeight
    if (surfaceId.length === 0) {
      return
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', `simulate surface destroy ${surfaceId}`)
    concatOhos.uiSurfaceDestroyed(surfaceId)
    setTimeout(() => {
      hilog.info(0x0000, 'uiProbe', '%{public}s', `simulate surface rebind ${surfaceId}`)
      concatOhos.uiSurfaceReady(surfaceId, this.rasterWidth(width), this.rasterHeight(height))
    }, 1200)
  }

  private rasterWidth(width: number): number {
    return Math.max(1, Math.round(width * this.renderScale))
  }

  private rasterHeight(height: number): number {
    return Math.max(1, Math.round(height * this.renderScale))
  }

  private onSurfaceCreated(surfaceId: string, width: number, height: number): void {
    hilog.info(0x0000, 'uiProbe', '%{public}s', `surface created ${surfaceId} ${width}x${height}`)
    this.surfaceText = `created ${surfaceId} ${width}x${height}`
    if (!this.opened) {
      this.open(surfaceId, width, height)
      return
    }
    this.statusText = `${width}×${height}px · surface ${surfaceId}`
    concatOhos.uiSurfaceReady(surfaceId, this.rasterWidth(width), this.rasterHeight(height))
  }

  private onSurfaceChanged(surfaceId: string, width: number, height: number): void {
    hilog.info(0x0000, 'uiProbe', '%{public}s', `surface changed ${surfaceId} ${width}x${height}`)
    this.surfaceText = `changed ${surfaceId} ${width}x${height}`
    if (!this.opened) {
      this.open(surfaceId, width, height)
      return
    }
    this.statusText = `${width}×${height}px · surface ${surfaceId}`
    concatOhos.uiSurfaceChanged(surfaceId, this.rasterWidth(width), this.rasterHeight(height))
  }

  private onSurfaceDestroyed(surfaceId: string): void {
    hilog.info(0x0000, 'uiProbe', '%{public}s', `surface destroyed ${surfaceId}`)
    this.surfaceText = `destroyed ${surfaceId}`
    concatOhos.uiSurfaceDestroyed(surfaceId)
  }

  private initIme(): void {
    try {
      this.imeService = inputMethod.getController()
      concatOhos.uiAttachIme(this.onImeRequest)
      this.imeService.on('setPreviewText', (text: string, range: inputMethod.Range) => {
        this.previewText = text
        this.previewStart = range.start
        concatOhos.uiImeEvent(1, text, -1, -1)
      })
      this.imeService.on('finishTextPreview', () => this.finishPreview())
      hilog.info(0x0000, 'uiProbe', '%{public}s', 'ArkTS IME bridge ready')
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `IME init failed: ${String(err)}`)
      this.probeText = 'IME init failed'
    }
  }

  private onImeRequest: ImeRequestCallback = (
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
  ): void => {
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `IME request enabled=${enabled} cursor=${cursor} text=${text.length} preedit=${preedit.length}`)
    const wasActive = this.imeActive
    const shouldFocus = !wasActive || !this.imeAttached
    this.probeText = enabled
      ? `IME cursor=${cursor} text=${text.length} preedit=${preedit.length}`
      : 'IME disabled'
    if (!enabled) {
      this.imeActive = false
      this.imeAttachFailures = 0
      this.previewText = ''
      this.previewStart = -1
      if (this.imeService !== null && this.imeAttached) {
        this.imeService.hideTextInput().catch(() => undefined)
      }
      try {
        this.imeTextController.stopEditing()
        this.getUIContext().getFocusController().clearFocus()
      } catch (err) {
        hilog.error(0x0000, 'uiProbe', '%{public}s', `IME dismiss failed: ${String(err)}`)
      }
      return
    }
    this.imeActive = true
    if (preedit.length === 0) {
      this.imeText = text
    }
    this.imeCursor = Math.max(0, Math.min(cursor, text.length))
    this.imeAnchor = anchor
    this.imeInputType = inputType === 2
      ? InputType.Number
      : (inputType === 8 ? InputType.Password : InputType.Normal)
    this.previewText = preedit
    this.previewStart = preedit.length > 0 ? Math.max(0, this.imeCursor - preedit.length) : -1
    if (this.imeService !== null && this.imeAttached && preedit.length === 0) {
      const start = Math.max(0, Math.min(anchor < 0 ? this.imeCursor : anchor, text.length))
      const end = Math.max(0, Math.min(this.imeCursor, text.length))
      this.imeService.changeSelection(text, Math.min(start, end), Math.max(start, end))
        .catch(() => undefined)
    }
    if (shouldFocus) {
      setTimeout(() => {
        if (!this.imeActive) {
          return
        }
        try {
          this.getUIContext().getFocusController().requestFocus('slint-ime-input')
          setTimeout(() => {
            // 每次新聚焦都重新 attach：上一次字段失焦时只是 hideTextInput，
            // imeAttached 仍为 true，若在这里跳过，第二次点开字段键盘就再也不弹（r151）。
            if (this.imeActive) {
              this.attachIme()
            }
          }, 0)
        } catch (err) {
          hilog.error(0x0000, 'uiProbe', '%{public}s', `IME focus failed: ${String(err)}`)
        }
      }, 16)
    }
    this.imeCursorRect = { left, top, width: Math.max(1, width), height: Math.max(1, height) }
  }

  private registerImeListeners(): void {
    if (this.imeService === null || this.imeListenersReady) {
      return
    }
    this.imeService.on('insertText', (text: string) => {
      this.previewText = ''
      this.previewStart = -1
      concatOhos.uiImeEvent(0, text, -1, -1)
    })
    this.imeService.on('deleteLeft', (length: number) => this.onImeDelete(true, length))
    this.imeService.on('deleteRight', (length: number) => this.onImeDelete(false, length))
    this.imeService.on('moveCursor', (direction: inputMethod.Direction) => {
      this.finishPreview()
      concatOhos.uiImeEvent(4, '', direction, -1)
    })
    this.imeService.on('selectByRange', (range: inputMethod.Range) => {
      this.finishPreview()
      concatOhos.uiImeEvent(6, '', range.start, range.end)
    })
    this.imeService.on('handleExtendAction', () => {
      this.finishPreview()
      concatOhos.uiImeEvent(5, '', -1, -1)
    })
    this.imeListenersReady = true
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'IME text listeners registered')
  }

  private finishPreview(): void {
    if (this.previewText.length === 0) {
      return
    }
    const text = this.previewText
    this.previewText = ''
    this.previewStart = -1
    concatOhos.uiImeEvent(0, text, -1, -1)
  }

  private onImeDelete(left: boolean, length: number): void {
    if (length <= 0) {
      return
    }
    if (this.previewText.length > 0) {
      const base = this.previewStart >= 0 ? this.previewStart : 0
      let start = base
      let end = base + this.previewText.length
      if (left) {
        start = Math.max(base, end - Math.max(1, length))
      } else {
        end = Math.min(base + this.previewText.length, base + Math.max(1, length))
      }
      this.previewText = this.previewText.slice(start - base, end - base)
      concatOhos.uiImeEvent(1, this.previewText, -1, -1)
      return
    }
    concatOhos.uiImeEvent(left ? 2 : 3, '', Math.max(1, length), -1)
  }

  private attachIme(): void {
    if (!this.imeActive || this.imeService === null) {
      return
    }
    const cursor = Math.max(0, Math.min(this.imeCursor, this.imeText.length))
    const anchor = Math.max(0, Math.min(this.imeAnchor, this.imeText.length))
    const config: inputMethod.TextConfig = {
      inputAttribute: {
        textInputType: this.imeInputType === InputType.Number
          ? inputMethod.TextInputType.NUMBER
          : (this.imeInputType === InputType.Password
            ? inputMethod.TextInputType.VISIBLE_PASSWORD
            : inputMethod.TextInputType.TEXT),
        enterKeyType: inputMethod.EnterKeyType.DONE,
      },
      cursorInfo: this.imeCursorRect,
      selection: { start: Math.min(cursor, anchor), end: Math.max(cursor, anchor) },
      newEditBox: true,
    }
    const service = this.imeService
    service.attach(true, config).then(() => {
      if (!this.imeActive) {
        return
      }
      this.imeAttached = true
      this.imeAttachFailures = 0
      this.registerImeListeners()
      hilog.info(0x0000, 'uiProbe', '%{public}s', `IME attached cursor=${cursor}`)
      // attach 只建立会话；PC/2in1 上物理键盘在位时不一定自动弹软键盘，
      // 显式请一次，保证新建项目名称框点开就有键盘（r151）。
      try {
        service.showTextInput().catch((err: Error) => {
          hilog.warn(0x0000, 'uiProbe', '%{public}s', `IME show failed: ${err.message}`)
        })
      } catch (err) {
        hilog.warn(0x0000, 'uiProbe', '%{public}s', `IME show failed: ${String(err)}`)
      }
    }).catch((err: Error) => {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `IME attach failed: ${err.message}`)
      if (this.imeActive && this.imeAttachFailures < 2) {
        this.imeAttachFailures += 1
        setTimeout(() => {
          if (this.imeActive && !this.imeAttached) {
            this.attachIme()
          }
        }, 400)
      }
    })
  }

  // 输入回调只注册一次；surface 重建后原生输入仍挂在同一个 XComponent 上。
  private open(surfaceId: string, width: number, height: number): void {
    if (this.opened || surfaceId.length === 0 || width <= 0 || height <= 0) {
      return
    }
    const rasterWidth = this.rasterWidth(width)
    const rasterHeight = this.rasterHeight(height)
    const density: number = this.uiScale * this.renderScale
    let attached: string = ''
    try {
      attached = concatOhos.uiAttachInput()
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `native input attach failed: ${String(err)}`)
      this.statusText = '原生输入注册失败'
      return
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', attached)

    this.probeText = 'official PerlumeCut ui'
    // 触摸与 IME 光标按真实 density 换算，与内部光栅化比例无关。
    hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiSetSurfaceScale(this.uiScale))
    this.syncSystemDark()
    this.syncSystemFontScale()
    this.syncSystemLocale()
    // 刘海/挖孔：界面仍从窗口顶边开始（safe insets 只留给弹层和面板用），
    // 标题栏按挖孔的位置把项目名挪开（r152）。
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiSetSafeInsets(this.safeAreaTopPx, 0, 0, 0))
      const notchScale: number = this.uiScale > 0 ? this.uiScale : 1
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        concatOhos.uiSetNotch(this.safeAreaNotchLeftPx / notchScale, this.safeAreaNotchWidthPx / notchScale))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `safe insets failed: ${String(err)}`)
    }
    const opened: string = this.renderMode === 'gl'
      ? concatOhos.uiOpenOfficialGl(surfaceId, rasterWidth, rasterHeight, density)
      : concatOhos.uiOpenOfficial(surfaceId, rasterWidth, rasterHeight, density)
    hilog.info(0x0000, 'uiProbe', '%{public}s', opened)
    this.statusText = `${width}×${height}px → raster ${rasterWidth}×${rasterHeight} @${density} · ${opened}`
    this.opened = true
    // 记下首个 surface，轮询不必再报一次 created。
    this.currentSurfaceId = surfaceId
    this.currentWidth = width
    this.currentHeight = height
    // 卡片点了工程才走到这里：Slint 已在跑，open_project_later 有地方落。
    this.consumePendingProject()
    // 桌面上的最近工程卡片对齐一次工程库。
    this.refreshRecentForms(true)
    // HUD 只在起步诊断用；15 秒后让出画面，截图是干净的产品视角。
    this.hudTimer = setTimeout(() => {
      this.hudVisible = false
    }, 15000)
  }

  // 卡片带了工程路径：清掉 AppStorage，交给 Rust 的 open_project_later
  // （和「Open project」选完文件夹是同一条路）。
  private onPendingProjectChanged(): void {
    this.consumePendingProject()
  }

  // 避让区在开窗后变化（进全屏/窗口移动）：把新值送回已经跑起来的窗口。
  private onSafeAreaTopChanged(): void {
    if (!this.opened) {
      return
    }
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiSetSafeInsets(this.safeAreaTopPx, 0, 0, 0))
      const notchScale: number = this.uiScale > 0 ? this.uiScale : 1
      hilog.info(0x0000, 'uiProbe', '%{public}s',
        concatOhos.uiSetNotch(this.safeAreaNotchLeftPx / notchScale, this.safeAreaNotchWidthPx / notchScale))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `safe insets update failed: ${String(err)}`)
    }
  }

  private consumePendingProject(): void {
    if (!this.opened || this.pendingProject.length === 0) {
      return
    }
    // Slint 的事件循环还没跑起来时 invoke_from_event_loop 会静默丢弃；
    // 等 uiStats 报出至少一帧再交（统计每秒一次，冷启动也不会丢）。
    if (!this.slintRunning()) {
      return
    }
    const path = this.pendingProject
    AppStorage.setOrCreate<string>('pendingProjectPath', '')
    hilog.info(0x0000, 'uiProbe', '%{public}s', `card project: ${path}`)
    try {
      hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiOpenProjectAt(path))
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `card project open failed: ${String(err)}`)
    }
  }

  private slintRunning(): boolean {
    try {
      const stats: string = concatOhos.uiStats()
      const at: number = stats.indexOf('frames=')
      if (at < 0) {
        return false
      }
      const frames: number = parseInt(stats.substring(at + 7))
      return Number.isFinite(frames) && frames > 0
    } catch (err) {
      return false
    }
  }

  // 工程库变了（新建/打开/导入）就把桌面卡片推一遍；mtime+size 没变则跳过。
  private refreshRecentForms(force: boolean): void {
    const filesDir = getContext(this).filesDir
    const recents = `${filesDir}/app.concat.editor/recents.json`
    let stamp = 'none'
    try {
      const stat = fs.statSync(recents)
      stamp = `${stat.mtime}:${stat.size}`
    } catch (err) {
      stamp = 'none'
    }
    if (!force && stamp === this.recentFormsStamp) {
      return
    }
    this.recentFormsStamp = stamp
    try {
      const context = getContext(this) as common.UIAbilityContext
      refreshRecentProjectForms(context, context.config)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `card refresh failed: ${String(err)}`)
    }
  }

  // onLoad 前后表面尺寸可能还没量好，短轮询等它（onSurfaceCreated 通常先到）。
  private tryOpen(retries: number): void {
    if (this.opened) {
      return
    }
    let surfaceId = ''
    let width = 0
    let height = 0
    try {
      surfaceId = this.controller.getXComponentSurfaceId()
      const rect = this.controller.getXComponentSurfaceRect()
      width = rect.surfaceWidth
      height = rect.surfaceHeight
    } catch (err) {
      surfaceId = ''
    }
    if (surfaceId.length === 0 || width <= 0 || height <= 0) {
      if (retries <= 0) {
        this.statusText = 'XComponent 表面不可用'
        return
      }
      setTimeout(() => this.tryOpen(retries - 1), 300)
      return
    }
    this.open(surfaceId, width, height)
  }

  // 输入法开着时返回键先收键盘（M3-b，docs/145 §四遗留）。收起后重设
  // imeActive，再打一个 400 ms 的窗口，避免同一次 Back 又冒到 onBackPress
  // 把工程关掉。
  private dismissImeForBack(): void {
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'back: dismiss keyboard first')
    this.imeBackAt = Date.now()
    this.imeActive = false
    this.imeAttachFailures = 0
    this.previewText = ''
    this.previewStart = -1
    if (this.imeService !== null && this.imeAttached) {
      this.imeService.hideTextInput().catch(() => undefined)
    }
    try {
      this.imeTextController.stopEditing()
      this.getUIContext().getFocusController().clearFocus()
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `ime dismiss failed: ${String(err)}`)
    }
  }

  // 编辑器里的返回键（r160）：先收原生层，再把「返回」当成离开工程。
  // 以前这里返回 false，SceneBoard 会把窗口缩到桌面；现在无浮层时走
  // File→关闭项目同一条路（保存后回原生首页）。Slint 模态浮层开着
  // （chromeBlocked）时不能关工程，吞掉按键，等用户按浮层自己的关闭。
  private editorBack(): boolean {
    const now = Date.now()
    if (now - this.lastBackAt < 500) {
      return true
    }
    this.lastBackAt = now
    if (this.chromeBlocked) {
      hilog.info(0x0000, 'uiProbe', '%{public}s', 'back swallowed: slint sheet is up')
      return true
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'back: close project -> native home')
    this.chromeDispatch('chrome.menu', JSON.stringify('close-project'))
    return true
  }

  onBackPress(): boolean {
    // 键盘开着：Back 只收键盘，不关浮层/工程。
    if (this.imeActive) {
      this.dismissImeForBack()
      return true
    }
    if (Date.now() - this.imeBackAt < 400) {
      return true
    }
    if (this.shellVisible) {
      this.closeShell()
      return true
    }
    // 顶栏菜单开着：返回键只收菜单，不关工程（M2-b）。
    if (this.chromeVisible && this.chromeHasMenu) {
      this.chromeCloseMenuToken += 1
      this.chromeHasMenu = false
      return true
    }
    if (this.homeVisible && this.homeHasSheet) {
      this.homeDispatch('home.dismiss', 'null')
      return true
    }
    if (this.chromeVisible) {
      return this.editorBack()
    }
    return false
  }

  // 原生浮层里，物理键先到这里：Shortcuts 页正在听一个和弦时，把 keyCode
  // 与修饰键交给 Rust（`uiShellKey`）；不在听的时候它什么也不做。
  private shellKeyChord(event: KeyEvent): void {
    let shift = false
    let alt = false
    let control = false
    let meta = false
    try {
      shift = event.getModifierKeyState?.(['Shift']) === true
      alt = event.getModifierKeyState?.(['Alt']) === true
      control = event.getModifierKeyState?.(['Ctrl']) === true
    } catch (err) {
      hilog.debug(0x0000, 'shell', '%{public}s', `modifiers: ${String(err)}`)
    }
    try {
      const result = concatOhos.uiShellKey(event.keyCode, shift, alt, control, meta)
      hilog.info(0x0000, 'shell', '%{public}s',
        `uiShellKey ${event.keyCode} shift=${shift} alt=${alt} ctrl=${control} -> ${result}`)
    } catch (err) {
      hilog.error(0x0000, 'shell', '%{public}s', `uiShellKey: ${String(err)}`)
    }
  }

  // 隐藏输入框在 IME 之前拿到物理键：不在编辑字段时全部交给编辑器并吞掉，
  // 否则 Ctrl+Z 会先在输入法里组出一个 z（r160）。
  private preImeKey(event: KeyEvent): boolean {
    if (this.imeActive) {
      // 输入态按 Back：先收键盘，别让事件掉到编辑器里关工程（docs/145 §四）。
      if (event.keyCode === 2) {
        if (event.type === KeyType.Down) {
          this.dismissImeForBack()
        }
        return true
      }
      return false
    }
    this.forwardKeyEvent(event)
    return true
  }

  private forwardKeyEvent(event: KeyEvent): boolean {
    // 输入法激活时 Back 只收键盘（与 preImeKey 同一条；有的设备不派给 PreIme）。
    if (event.keyCode === 2 && this.imeActive) {
      if (event.type === KeyType.Down) {
        this.dismissImeForBack()
      }
      return true
    }
    if (Date.now() - this.imeBackAt < 400 && event.keyCode === 2) {
      return true
    }
    // 顶栏菜单是原生层：开着的时候按键归它（返回收菜单），编辑器
    // 快捷键一条也不该在这时被按下（M2-b）。
    if (this.chromeVisible && this.chromeHasMenu) {
      if (event.type === KeyType.Down && event.keyCode === 2) {
        this.chromeCloseMenuToken += 1
        this.chromeHasMenu = false
      }
      return true
    }
    if (this.homeVisible) {
      if (event.type === KeyType.Down && event.keyCode === 2 && this.homeHasSheet) {
        this.homeDispatch('home.dismiss', 'null')
        return true
      }
      // Tab 交给 ArkUI 焦点系统，让首页控件按树序走一遍（M3-b）。
      if (event.keyCode === 2049) {
        return false
      }
      // The home is native: keys belong to its fields or to nothing, never to
      // the editor shortcuts Slint would still be listening for.
      return this.homeHasSheet
    }
    if (this.shellVisible) {
      // Tab 是焦点遍历，不是快捷键；别在 shellKeyChord 里吞掉（M3-b）。
      if (event.keyCode === 2049) {
        return false
      }
      if (event.type === KeyType.Down) {
        if (event.keyCode === 2) {
          this.closeShell()
        } else {
          this.shellKeyChord(event)
        }
      }
      return true
    }
    // 编辑器没有原生浮层：返回键在这里接管，别让它落到 SceneBoard
    // 把窗口缩到桌面（r160）。抬起也吞掉，免得系统把整次按键补回去。
    if (this.chromeVisible && event.keyCode === 2) {
      if (event.type === KeyType.Down) {
        return this.editorBack()
      }
      return true
    }
    hilog.info(0x0000, 'uiProbe', '%{public}s',
      `key t=${event.type} c=${event.keyCode} ts=${event.timestamp}`)
    const code = event.keyCode
    if (event.type === KeyType.Down) {
      this.pendingDown.add(code)
      if (code === 14) {
        this.imeBackspaceSeen = true
      }
    } else if (event.type === KeyType.Up) {
      // 同一个抬起可能被 XComponent 与 IME 输入框各送一次；只认第一次。
      if (this.lastUpCode === code && this.lastUpTs === event.timestamp) {
        return true
      }
      this.lastUpCode = code
      this.lastUpTs = event.timestamp
      // 平台偶发吞掉某些键的按下（等号、减号、W、E、退格…），只把抬起交到
      // 这里。按下没到就补一个（时间戳取抬起前一瞬），否则 Ctrl+= 缩放、
      // Shift+退格波纹删除这类 chord 永远不会成立。与 IME 退格同一手法，
      // 只是不再只服务退格。
      if (!this.pendingDown.has(code)) {
        try {
          concatOhos.uiKeyEvent(KeyType.Down, code, event.timestamp - 1)
        } catch (err) {
          hilog.error(0x0000, 'uiProbe', '%{public}s', `down replay failed: ${String(err)}`)
        }
      }
      this.pendingDown.delete(code)
      if (code === 14) {
        this.imeBackspaceSeen = false
      }
    }
    let modified = event.metaKey !== 0
    try {
      modified = modified || event.getModifierKeyState?.(['Ctrl']) === true ||
        event.getModifierKeyState?.(['Alt']) === true
    } catch (err) {
      hilog.warn(0x0000, 'uiProbe', '%{public}s', `modifier query failed: ${String(err)}`)
    }
    if (code === 14 && this.imeActive && event.type === KeyType.Up) {
      // 输入态的退格由补上的那个按下交给 Slint；抬起本身不必再过一遍。
      event.stopPropagation()
      return true
    }
    try {
      concatOhos.uiKeyEvent(event.type, event.keyCode, event.timestamp)
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `key event forward failed: ${String(err)}`)
    }
    const consume = event.keyCode === 1 || modified
    if (consume) {
      event.stopPropagation()
    }
    return consume
  }

  /// 上架合规：隐私政策的一段（标题 + 正文）。
  @Builder
  privacyParagraph(title: string, body: string) {
    Column({ space: 6 }) {
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.systemDark ? '#F5F5F7' : '#12141A')
      Text(body)
        .fontSize(13)
        .lineHeight(20)
        .fontColor(this.systemDark ? '#C7C7CC' : '#3C4149')
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /// 上架合规：首次启动的隐私政策同意。全屏挡住界面，同意前不进入产品；
  /// 拒绝则退出应用。文案与应用实际行为一致：不收集、只在用户操作时联网、
  /// 麦克风仅旁白、后台任务仅导出。
  @Builder
  privacyDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
        })

      Column({ space: 16 }) {
        Text('欢迎使用 PerlumeCut')
          .fontSize(26)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.systemDark ? '#F5F5F7' : '#12141A')
        Text('开始剪辑前，请阅读并同意下面的隐私政策。')
          .fontSize(14)
          .fontColor(this.systemDark ? '#A0A0A6' : '#5A5F66')

        Scroll() {
          Column({ space: 14 }) {
            this.privacyParagraph('总则',
              'PerlumeCut 是一款在本机完成剪辑的视频编辑器：没有账号、没有云同步，也不会上传你的素材、工程或字幕。')
            this.privacyParagraph('我们收集什么',
              '不收集。应用不含埋点、崩溃上报、广告或第三方统计 SDK，不读取 OAID 等设备标识符，也不申请位置、通讯录、相册遍历等权限。')
            this.privacyParagraph('权限与用途',
              '· 网络（INTERNET）：仅在你点「下载模型」或「检查更新」时联网，请求不包含素材或工程内容。\n' +
              '· 麦克风（MICROPHONE）：仅在你录制旁白时申请；拒绝后其余功能不受影响。\n' +
              '· 后台任务（KEEP_BACKGROUND_RUNNING）：仅在视频导出期间保持任务，导出结束即停止。')
            this.privacyParagraph('本地数据',
              '工程、缓存、模型与日志保存在应用沙箱内，卸载即删除；导出只写入你通过系统文件或相册选择器指定的位置。')
            this.privacyParagraph('第三方组件',
              '应用包含 Concat（AGPL-3.0）、Slint（GPL-3.0）、FFmpeg（LGPL）、whisper.cpp、ONNX Runtime 等开源组件，完整许可证随应用提供。')
            this.privacyParagraph('变更与联系',
              '政策变更随版本更新在本页体现。问题可通过应用内「报告问题」或应用商店页的客服邮箱联系。')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .height(360)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)

        Row({ space: 12 }) {
          Button('不同意并退出')
            .fontSize(15)
            .fontColor(this.systemDark ? '#F5F5F7' : '#12141A')
            .backgroundColor(this.systemDark ? '#2C2C2E' : '#F1F2F4')
            .height(44)
            .borderRadius(22)
            .onClick(() => this.declinePrivacy())
          Button('同意并继续')
            .fontSize(15)
            .fontColor('#FFFFFF')
            .backgroundColor('#2E6BFF')
            .height(44)
            .borderRadius(22)
            .onClick(() => {
              try {
                const context = this.getUIContext().getHostContext() as common.UIAbilityContext
                writePrivacyAccepted(context)
              } catch (err) {
                hilog.error(0x0000, 'uiProbe', '%{public}s', `privacy persist failed: ${String(err)}`)
              }
              this.privacyAccepted = 'true'
              hilog.info(0x0000, 'uiProbe', '%{public}s', 'privacy policy accepted')
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
      }
      .width(720)
      .padding(28)
      .borderRadius(26)
      .backgroundColor(this.systemDark ? '#1C1C1E' : '#FFFFFF')
      .shadow({ radius: 40, color: '#33000000', offsetY: 16 })
    }
    .width('100%')
    .height('100%')
  }

  /// 拒绝隐私政策：按系统规范退出，不进入任何界面。
  private declinePrivacy(): void {
    hilog.info(0x0000, 'uiProbe', '%{public}s', 'privacy policy declined, exiting')
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      context.terminateSelf()
    } catch (err) {
      hilog.error(0x0000, 'uiProbe', '%{public}s', `terminateSelf failed: ${String(err)}`)
    }
  }

  @Builder
  surfaceView() {
    XComponent({ id: 'slint-ui', type: XComponentType.SURFACE, controller: this.controller, libraryname: 'concat_ohos' })
      .width(this.compact ? '72%' : '100%')
      .height(this.compact ? '72%' : '100%')
      .backgroundColor(Color.Black)
      .focusable(true)
      .tabIndex(0)
      .onKeyEvent((event: KeyEvent) => this.forwardKeyEvent(event))
      .onLoad((_context: Object) => this.tryOpen(8))
      .onDestroy(() => {
        hilog.info(0x0000, 'uiProbe', '%{public}s', 'XComponent destroyed')
        concatOhos.uiSurfaceDestroyed('')
      })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.surfaceView()

      // 导入进度：诊断层，仅导入时出现（大工程拷素材时证明事件循环还活着）。
      if (this.importBusy) {
        Column({ space: 6 }) {
          Text(this.importLabel)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Progress({ value: this.importPercent, total: 100, type: ProgressType.Linear })
            .width(320)
            .height(6)
            .color('#CBF53F')
            .backgroundColor('#323235')
        }
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .backgroundColor('#E612141A')
        .borderRadius(10)
        .alignItems(HorizontalAlign.Start)
        .position({ x: 560, y: 48 })
      }

      TextInput({ text: this.imeText, controller: this.imeTextController })
        .id('slint-ime-input')
        .width(1)
        .height(1)
        .position({ x: 0, y: 0 })
        .opacity(0)
        .fontSize(1)
        .type(this.imeInputType)
        .caretPosition(this.imeCursor)
        .enableKeyboardOnFocus(false)
        // 常驻可聚焦：若跟着 imeActive 开关，状态刷新慢一拍时 requestFocus 会落空（r151）。
        .focusable(true)
        .onKeyEvent((event: KeyEvent) => this.forwardKeyEvent(event))
        // 输入法之前先截住：不在编辑字段时（imeActive=false）隐藏输入框不该
        // 把 Ctrl+Z 的字面 z 拿去组词，全部转给编辑器；在编辑时才放给 IME。
        .onKeyPreIme((event: KeyEvent) => this.preImeKey(event))
        .hitTestBehavior(HitTestMode.None)

      // 左下角透明热区：点一下切换 HUD，方便收起后再叫出来。
      Text('')
        .width(44)
        .height(44)
        .position({ x: 0, y: '96%' })
        .backgroundColor('#00000001')
        .onClick(() => {
          if (!this.homeVisible) {
            this.hudVisible = !this.hudVisible
          }
        })

      if (this.hudVisible) {
        Column({ space: 4 }) {
          Text(this.statusText)
            .fontSize(11)
            .fontColor('#FFFFFF')
            .backgroundColor('#000000AA')
            .padding(6)
            .borderRadius(4)
            .hitTestBehavior(HitTestMode.None)
          Text(this.statsText)
            .fontSize(10)
            .fontColor('#CBF53F')
            .backgroundColor('#000000AA')
            .padding(4)
            .borderRadius(4)
            .hitTestBehavior(HitTestMode.None)
          Text(this.probeText)
            .fontSize(9)
            .fontColor('#9A9AA0')
            .backgroundColor('#000000AA')
            .padding(4)
            .borderRadius(4)
            .hitTestBehavior(HitTestMode.None)
          Text(this.surfaceText)
            .fontSize(9)
            .fontColor('#9A9AA0')
            .backgroundColor('#000000AA')
            .padding(4)
            .borderRadius(4)
            .hitTestBehavior(HitTestMode.None)
        }
        .alignItems(HorizontalAlign.Start)
        .position({ x: 8, y: 8 })

        Row({ space: 8 }) {
          Button(this.compact ? '尺寸还原' : '尺寸 72%')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.compact = !this.compact
              hilog.info(0x0000, 'uiProbe', '%{public}s', `surface size compact=${this.compact}`)
            })
          Button('清空统计')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiResetMetrics())
            })
          Button(`渲染 ${this.renderMode}`)
            .fontSize(10)
            .height(28)
            .backgroundColor(this.renderMode === 'gl' ? '#CBF53F' : '#2E6BFF')
            .fontColor(this.renderMode === 'gl' ? '#12141A' : '#FFFFFF')
            .onClick(() => {
              this.toggleRenderMode()
            })
          Button(`光栅 ×${this.renderScale}`)
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.cycleRenderScale()
            })
          Button('模拟 surface 重建')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.simulateSurfaceRebuild()
            })
          Button('GC 夹具')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.makeGcFixture()
            })
          Button('崩溃测试')
            .fontSize(10)
            .height(28)
            .backgroundColor('#B03A2E')
            .onClick(() => {
              hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiTestCrash('segv'))
            })
          Button('配额夹具')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.makeQuotaFixture()
            })
          Button('主题跟随')
            .fontSize(10)
            .height(28)
            .backgroundColor('#6B4EAA')
            .onClick(() => {
              hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiThemeFollowTest())
            })
          Button('GPU 熔断')
            .fontSize(10)
            .height(28)
            .backgroundColor('#8A5A00')
            .onClick(() => {
              this.makeGpuBreakerFixture()
            })
          Button('重试 GPU')
            .fontSize(10)
            .height(28)
            .backgroundColor('#8A5A00')
            .onClick(() => {
              this.retryGpu()
            })
          Button('LRU 夹具')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.makeLruFixture()
            })
          Button('双指夹具')
            .fontSize(10)
            .height(28)
            .backgroundColor('#2E6BFF')
            .onClick(() => {
              this.testPinch()
            })
          Button(this.crashFullMaps ? '全 maps 开' : '全 maps 关')
            .fontSize(10)
            .height(28)
            .backgroundColor('#6B4EAA')
            .onClick(() => {
              this.crashFullMaps = !this.crashFullMaps
              hilog.info(0x0000, 'uiProbe', '%{public}s',
                concatOhos.uiCrashFullMaps(this.crashFullMaps))
            })
        }
        .position({ x: 8, y: 132 })

        // Phase 6 M0 样机入口：材质 / 无材质 / 自定义卡片 / 关闭。
        Row({ space: 8 }) {
          Button('M0 材质')
            .fontSize(10)
            .height(28)
            .backgroundColor('#3A8F5E')
            .onClick(() => this.openM0('material'))
          Button('M0 无材质')
            .fontSize(10)
            .height(28)
            .backgroundColor('#3A8F5E')
            .onClick(() => this.openM0('plain'))
          Button('M0 卡片')
            .fontSize(10)
            .height(28)
            .backgroundColor('#3A8F5E')
            .onClick(() => this.openM0('custom'))
          Button('M0 关')
            .fontSize(10)
            .height(28)
            .backgroundColor('#8A5A00')
            .onClick(() => this.closeM0())
        }
        .position({ x: 8, y: 176 })

        Button('M0 页面')
          .fontSize(10)
          .height(28)
          .backgroundColor('#3A8F5E')
          .position({ x: 400, y: 176 })
          .onClick(() => this.openM0('page'))

        // Phase 6 M1 入口：不点 Slint 的齿轮也能把原生浮层叫出来对稿；
        // 壳开关切回 slint 就是回退路（进程内生效，下次启动仍 hybrid）。
        Row({ space: 8 }) {
          Button('原生设置')
            .fontSize(10)
            .height(28)
            .backgroundColor('#1F6FEB')
            .onClick(() => {
              hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiShellOpen('settings', 0))
            })
          Button('原生文档')
            .fontSize(10)
            .height(28)
            .backgroundColor('#1F6FEB')
            .onClick(() => {
              hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiShellOpen('docs', 0))
            })
          Button('原生报告')
            .fontSize(10)
            .height(28)
            .backgroundColor('#1F6FEB')
            .onClick(() => {
              hilog.info(0x0000, 'uiProbe', '%{public}s', concatOhos.uiShellOpen('report', 1))
            })
          Button(this.shellHybrid ? '壳 hybrid' : '壳 slint')
            .fontSize(10)
            .height(28)
            .backgroundColor(this.shellHybrid ? '#2E6BFF' : '#8A5A00')
            .onClick(() => {
              const mode: string = this.shellHybrid ? 'slint' : 'hybrid'
              hilog.info(0x0000, 'uiProbe', '%{public}s',
                `shell set mode ${mode} -> ${concatOhos.uiShellSetMode(mode)}`)
              this.shellHybrid = !this.shellHybrid
              if (mode === 'slint') {
                this.hideShell(false)
                this.hideHome()
                this.hideChrome()
              }
            })
        }
        .position({ x: 720, y: 176 })
      }

      // P1：页面内 overlay。不建 Dialog 子窗口，用来对比打开耗时与 backdropBlur 取样。
      if (this.m0PageVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#66000000')
            .onClick(() => {
            })

          Column({ space: 16 }) {
            Text('M0 · 页面内浮层（无子窗口）')
              .fontSize(26)
              .fontWeight(FontWeight.Medium)
              .fontColor('#12141A')
            Text('如果这层背后是糊掉的编辑器，说明同窗 backdropBlur 能取到 XComponent；' +
              '如果只是均匀半透明白，就说明取不到。')
              .fontSize(14)
              .fontColor('#333333')
              .width('100%')
            Button('关闭页面浮层')
              .width(180)
              .height(44)
              .fontSize(16)
              .backgroundColor('#2E6BFF')
              .fontColor('#FFFFFF')
              .borderRadius(22)
              .onClick(() => this.closeM0())
          }
          .width(760)
          .height(420)
          .padding(28)
          .backgroundColor('#4DFFFFFF')
          .backgroundBlurStyle(BlurStyle.Thin)
          .borderRadius(26)
          .border({ width: 1, color: '#33FFFFFF' })
          .alignItems(HorizontalAlign.Start)
          .onAreaChange(() => {
            if (this.m0PageVisible && this.m0PageShownAt === 0) {
              this.m0PageShownAt = Date.now()
              const openMs = this.m0RequestAt > 0 ? this.m0PageShownAt - this.m0RequestAt : -1
              hilog.info(0x0000, 'uiProbe', '%{public}s', `m0 page appeared openMs=${openMs}`)
            }
          })
        }
        .width('100%')
        .height('100%')
      }

      // Phase 6 M2-a：原生首页。它盖住 Slint 的启动页（Slint 侧由
      // `native-home` 同时收起自己的启动页与标题条），工程打开即退场。
      if (this.homeVisible) {
        HomeLayer({
          snapshotJson: this.homeSnapshot,
          themeJson: this.shellThemeJson,
          safeTop: px2vp(this.safeAreaTopPx),
          onAction: (action: string, payload: string) => this.homeDispatch(action, payload),
          onSheetVisibility: (open: boolean) => {
            this.homeHasSheet = open
          }
        })
      }

      // Phase 6 M2-b：原生编辑器顶栏。工程打开时盖在 Slint 窗口顶部
      // 48vp（Slint 同时把标题条收起并预留同高的空白），菜单与浮层
      // 都由 ArkUI 画；空白区域不拦截 XComponent 的触摸。
      if (this.chromeVisible) {
        EditorChrome({
          snapshotJson: this.chromeSnapshot,
          themeJson: this.chromeThemeJson,
          safeTop: px2vp(this.safeAreaTopPx),
          closeMenuToken: this.chromeCloseMenuToken,
          onAction: (action: string, payload: string) => this.chromeDispatch(action, payload),
          onMenuVisibility: (open: boolean) => {
            this.chromeHasMenu = open
          }
        })
      }

      // Phase 6 M1：原生设置/文档/报告浮层。页面内层级，覆盖 XComponent；
      // 打开时 uiPause 停 Slint 出帧，关闭时 uiResume 并交还键盘焦点。
      if (this.shellVisible) {
        ShellOverlay({
          kind: this.shellKind,
          snapshotJson: this.shellSnapshot,
          themeJson: this.shellThemeJson,
          onClose: () => this.closeShell(),
          onAction: (action: string, payload: string) => this.shellDispatch(action, payload)
        })
      }

      // 上架合规：首次启动的隐私政策同意，盖在所有产品 UI 之上。
      if (this.privacyAccepted !== 'true') {
        this.privacyDialog()
      }
    }
    .onKeyEvent((event: KeyEvent) => this.forwardKeyEvent(event))
    .width('100%')
    .height('100%')
    // 根容器也可聚焦：原生首页/浮层请求焦点时不能报「unfocusable ancestor」，
    // Tab 才能从容器进入子控件（M3-b）。
    .focusable(true)
    .backgroundColor('#000000')
  }
}

