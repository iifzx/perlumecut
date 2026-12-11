// Phase 3 预览播放器（docs/07）：XComponent surface → NAPI 预览线程 → wgpu 上屏。
// AGPL-3.0-or-later。
import concatNative, { AudioRenderStats, PreviewStatus } from 'libconcat_harmony.so'
import { fileIo as fs } from '@kit.CoreFileKit'
import { BusinessError, zlib } from '@kit.BasicServicesKit'
import { router } from '@kit.ArkUI'
import picker from '@ohos.file.picker'
import { photoAccessHelper } from '@kit.MediaLibraryKit'

interface ProjectDoc {
  fps?: number
  clips: ProjectClip[]
}

interface ProjectClip {
  path: string
  startMs: number
  durationMs: number
  sourceStartMs: number
}

// 时间线片段视图（UI 只读）：宽度按片段时长在总时长里的占比归一。
interface ClipView {
  index: number
  startMs: number
  durationMs: number
  width: number
}

function projectErrorText(err: BusinessError | Error | string): string {
  if (typeof err === 'string') {
    return err
  }
  const e = err as BusinessError
  return e.message ?? String(err)
}

@Entry
@Component
struct Player {
  @State statusText: string = '准备中…'
  @State detailText: string = ''
  @State playing: boolean = false
  @State positionMs: number = 0
  @State durationMs: number = 0
  @State decoding: boolean = false
  @State surfaceTag: string = 'surface …'
  @State traceText: string = ''
  @State composeTrace: string = ''
  @State trialText: string = ''
  @State audioText: string = ''
  @State videoText: string = ''

  private controller: XComponentController = new XComponentController()
  // 表面 ≥720vp 时（1440p）整页比屏高长：用 Scroll 兜住，控制行不再被裁出屏幕（docs/17 §五）。
  private scroller: Scroller = new Scroller()
  // "看画面/回控制"（docs/18 §三）：1440p 表面下控制区占满屏，给一个一键
  // 滚到视频区／滚回控制区的开关，不改表面像素尺寸。
  @State private atVideoTop: boolean = false
  private timer: number = -1
  private traceTick: number = 0
  private opened: boolean = false
  private seeking: boolean = false
  @State private useHardware: boolean = true
  @State private useCompositor: boolean = false
  // 音频开关（docs/11）：关声用于和上一轮的视频基线对照。
  @State private useAudio: boolean = true
  // 0 单片段 / 1 多轨 / 2 特效 / 3 擦除 / 4 有声（docs/10/11 的演示）
  // 5 导出片 / 6 静音片（docs/12/13） / 7 HDR 10-bit / 8 长片流式（docs/14）。
  // 9 三段 120s 交叉淡入淡出（docs/15） / 10 HDR 深帧 + 流式音频。
  // 11 HDR+有声 20s（docs/16 的 83ms 瞬态） / 12 混分辨率多段 / 13 非零 sourceStart 交叉。
  // 14 4K 源（docs/18）：3840x2160 H.264，只看"4K→表面"的缩放开销与代理。
  @State private demoMode: number = 0
  // HDR 深帧开关（docs/14）：true 走 16 位 + 合成器 BT.2390，false 是 8 位对照。
  @State private hdrDeep: boolean = true
  // 深帧代理四态（docs/16 / docs/17）：2 小代理 1280x720（默认，1080p 表面 30fps
  // 且颜色正确）/ 1 缩到表面 / 3 半代理 960x540（SDR 评估档）/ 0 全尺寸（A/B 与排查用）。
  // 小代理/半代理对 8bit 源同样生效（docs/17 §三）。
  @State private proxyMode: number = 2
  // 解码跟不上音频时丢展示帧（docs/16）：默认开，关掉是旧行为（A/V 持续漂移）。
  @State private dropLate: boolean = true
  // 表面尺寸（docs/16）：0 1080p / 1 540p / 2 720p / 3 1440p，设备 2x 即 px。
  @State private surfaceIndex: number = 0
  @State private projectJson: string = ''
  @State private projectText: string = ''
  @State private projectEditing: boolean = false
  @State private projectInfo: string = '未保存工程'
  @State private projectMessage: string = ''
  @State private projectBusy: boolean = false
  // 工程视频导出到沙箱后，才允许“到文件/到相册”（docs/45）。
  @State private videoReady: boolean = false
  // 产品化外壳（docs/49）：调试控件收进底部折叠区，默认收起。
  @State private devOpen: boolean = false
  // 时间线视图缓存：build 里直接读 state，才能在工程/时长变化时刷新（方法调用不参与依赖追踪）。
  @State private clipViews: ClipView[] = []
  // 工程导出参数：4K 与“高码率 CBR”（docs/46）。默认仍 1080p + 引擎自动 VBR。
  // 高码率目标按分辨率给：4K 40M、1080p 26M（1080p 受 H.264 level 4.0 限制，40M 达不到，docs/47）。
  @State private export4K: boolean = false
  @State private exportHighRate: boolean = false
  private currentTimelineJson: string = ''

  aboutToAppear(): void {
    this.timer = setInterval(() => this.pollStatus(), 400)
    this.videoReady = fs.accessSync(this.projectVideoPath())
    this.restoreProject(false)
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer)
      this.timer = -1
    }
    concatNative.previewStop()
    this.opened = false
  }

  private async prepareVideo(context: Context, name: string): Promise<string> {
    const target = `${context.filesDir}/${name}`
    if (fs.accessSync(target)) {
      return target
    }
    return new Promise<string>((resolve, reject) => {
      context.resourceManager.getRawFileContent(name)
        .then((data: Uint8Array) => {
          const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
          fs.writeSync(file.fd, data.buffer as ArrayBuffer)
          fs.closeSync(file)
          resolve(target)
        })
        .catch((err: BusinessError) => {
          // r168：4K/长片等大样片已移出安装包（合计 88 MB），不再随 HAP 装。
          // 开发机用 port/tools/stage-demo-assets.ps1 推进沙箱同名目录即可。
          reject(new Error(`${name}: ${err.message}（大样片不再随包，见 port/testdata/hap-assets）`))
        })
    })
  }

  // onLoad 触发时表面可能还没量好；用短轮询等 surfaceId 与 rect 就绪。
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
    this.surfaceTag = `${width}x${height} px · id ${surfaceId}`
    this.opened = true
    const context = getContext(this) as Context
    if (this.projectJson.length > 0) {
      concatNative.previewOpenTimeline(surfaceId, this.projectJson, width, height,
        this.useHardware, true, this.useAudio)
      this.statusText = '打开工程…'
      return
    }
    // 5/6 导出片（docs/12、13）：基准页写出的 mp4，直接按路径打开——导出
    // 管线（硬编视频 + 平台 AAC + 封装）的端到端回放；6 是不带音轨的
    // 静音对照，用于主观听感 A/B。
    if (this.demoMode === 5 || this.demoMode === 6) {
      const exported = `${context.filesDir}/${this.demoMode === 5 ? 'export-1080p-audio.mp4' : 'export-1080p-audio-mute.mp4'}`
      if (!fs.accessSync(exported)) {
        this.statusText = `导出片不存在：先在基准页跑 15 · 带音导出${this.demoMode === 6 ? '（关掉“导出带音频”）' : ''}`
        return
      }
      this.openPreview(surfaceId, exported, '', width, height)
      return
    }
    // 7 HDR 10-bit 样片 / 8 120s 长片 / 10 HDR 有声 / 11 HDR 有声 20s（docs/16）：
    // 单片段，走合成器。
    if (this.demoMode === 7 || this.demoMode === 8 || this.demoMode === 10 ||
        this.demoMode === 11) {
      const raw = this.demoMode === 7 ? 'hdr10-1080p.mp4' :
        (this.demoMode === 8 ? 'long-120s.mp4' :
          (this.demoMode === 10 ? 'hdr10-audio-1080p.mp4' : 'hdr10-audio-20s.mp4'))
      this.prepareVideo(context, raw)
        .then((path: string) => this.openPreview(surfaceId, path, '', width, height))
        .catch((err: BusinessError) => {
          this.statusText = `样片准备失败: ${err.message}`
        })
      return
    }
    // 14/15 4K 源（docs/18）：3840x2160 样片，14 是 H.264（SDR/8bit）、
    // 15 是 HEVC 10-bit（HDR/深帧）。样片随 rawfile 打包，首次打开复制到
    // files 目录（与其它样片同一条路），重装/清数据后仍能复现。
    if (this.demoMode === 14 || this.demoMode === 15) {
      const name = this.demoMode === 14 ? 'bench-4k-h264.mp4' : 'bench-4k-hdr10.mp4'
      this.prepareVideo(context, name)
        .then((sample: string) => this.openPreview(surfaceId, sample, '', width, height))
        .catch((err: BusinessError) => {
          this.statusText = `4K 样片准备失败: ${err.message}`
        })
      return
    }
    // 12 混分辨率多段（docs/16）：480x270@15 → 1280x720@24 → 640x360@30，
    // 时间线固定 30fps，验"每个图层按自己的源帧率取帧 + GPU 缩到表面"。
    if (this.demoMode === 12) {
      this.prepareVideo(context, 'tone-440-120s.mp4')
        .then((first: string) => this.prepareVideo(context, 'mix-720p-24.mp4')
          .then((second: string) => this.prepareVideo(context, 'bbb.mp4')
            .then((third: string) => this.openPreview(surfaceId, first, second, width, height, third))))
        .catch((err: BusinessError) => {
          this.statusText = `混分辨率样片准备失败: ${err.message}`
        })
      return
    }
    // 13 非零 sourceStart + 切点淡入淡出（docs/16）：同一条 120s 长片开两个
    // 解码器，第二段从源 30s 起，19–20s 交叉。
    if (this.demoMode === 13) {
      this.prepareVideo(context, 'long-120s.mp4')
        .then((path: string) => this.openPreview(surfaceId, path, path, width, height))
        .catch((err: BusinessError) => {
          this.statusText = `长片样片准备失败: ${err.message}`
        })
      return
    }
    // 9 三段 120s（docs/15）：三个不同色调的 120s 样片，1s 交叉淡入淡出，
    // 总时长 358s；切点处同时有两条音轨在解码（预开/预取的实测面）。
    if (this.demoMode === 9) {
      this.prepareVideo(context, 'tone-440-120s.mp4')
        .then((first: string) => this.prepareVideo(context, 'tone-660-120s.mp4')
          .then((second: string) => this.prepareVideo(context, 'tone-880-120s.mp4')
            .then((third: string) => this.openPreview(surfaceId, first, second, width, height, third))))
        .catch((err: BusinessError) => {
          this.statusText = `三段样片准备失败: ${err.message}`
        })
      return
    }
    const needsSecond = this.demoMode === 1 || this.demoMode === 3 || this.demoMode === 4
    this.prepareVideo(context, 'bbb.mp4')
      .then((path: string) => {
        if (!needsSecond) {
          this.openPreview(surfaceId, path, '', width, height)
          return
        }
        const aux = this.demoMode === 4 ? 'tone-b.mp4' : 'wipe-b.mp4'
        this.prepareVideo(context, aux)
          .then((second: string) => this.openPreview(surfaceId, path, second, width, height))
          .catch((err: BusinessError) => {
            this.statusText = `第二段样片准备失败: ${err.message}`
          })
      })
      .catch((err: BusinessError) => {
        this.statusText = `样片准备失败: ${err.message}`
      })
  }

  private openPreview(surfaceId: string, path: string, second: string, width: number, height: number,
    third: string = ''): void {
    if (this.demoMode === 1 || this.demoMode === 2 || this.demoMode === 3 ||
        this.demoMode === 4 || this.demoMode === 9 || this.demoMode === 12 || this.demoMode === 13) {
      this.currentTimelineJson = this.demoJson(this.demoMode, path, second, third)
    } else {
      const clip: ProjectClip = { path, startMs: 0, durationMs: 0, sourceStartMs: 0 }
      const doc: ProjectDoc = { fps: 30, clips: [clip] }
      this.currentTimelineJson = JSON.stringify(doc)
    }
    if (this.demoMode === 0 || this.demoMode === 5 || this.demoMode === 6 ||
        this.demoMode === 7 || this.demoMode === 8 || this.demoMode === 10 ||
        this.demoMode === 11 || this.demoMode === 14 || this.demoMode === 15) {
      // 7/8/10/11/14/15 必须走合成器：HDR 深帧要在 GPU 上做色调映射，4K 源用 GPU 缩放。
      const compose = this.demoMode >= 7 ? true : this.useCompositor
      concatNative.previewOpen(surfaceId, path, width, height, this.useHardware, compose, this.useAudio)
    } else {
      concatNative.previewOpenTimeline(
        surfaceId, this.demoJson(this.demoMode, path, second, third), width, height,
        this.useHardware, true, this.useAudio)
    }
    this.statusText = '打开中…'
  }

  // 三个演示时间线（docs/10）：
  // 1 多轨：bbb 底片 + 4s 起测试图普通溶解（不同素材才看得出）+ 7s 起测试图画中画。
  // 2 特效：底片 vignette + sharpen；4s 起画中画 mono + gaussian-blur，状态面显示 pass 数。
  // 3 擦除：测试图底片 + 4s 起 bbb 线性蒙版从左到右揭开（x -0.5→0.5，1.5s）。
  private demoJson(mode: number, path: string, second: string, third: string = ''): string {
    if (mode === 9) {
      // 三段 120s、1s 交叉淡入淡出：总时长 358s；切点 119s / 238s。
      return `{"fps":30,"clips":[` +
        `{"path":"${path}","startMs":0,"durationMs":120000,"sourceStartMs":0,` +
        `"fadeInMs":1500,"fadeOutMs":1000},` +
        `{"path":"${second}","startMs":119000,"durationMs":120000,"sourceStartMs":0,` +
        `"fadeInMs":1000,"fadeOutMs":1000},` +
        `{"path":"${third}","startMs":238000,"durationMs":120000,"sourceStartMs":0,` +
        `"fadeInMs":1000}]}`
    }
    if (mode === 12) {
      // 混分辨率（docs/16）：480x270@15、1280x720@24、640x360@30 各 6s，
      // 时间线 30fps；每个图层按自己的源帧率取帧，合成器缩到表面。
      return `{"fps":30,"clips":[` +
        `{"path":"${path}","startMs":0,"durationMs":6000,"sourceStartMs":0,"fadeInMs":300},` +
        `{"path":"${second}","startMs":6000,"durationMs":6000,"sourceStartMs":0,` +
        `"fadeInMs":300,"fadeOutMs":300},` +
        `{"path":"${third}","startMs":12000,"durationMs":6000,"sourceStartMs":0,"fadeInMs":300}]}`
    }
    if (mode === 13) {
      // 非零 sourceStart（docs/16）：第二段从源 30s 起，17–20s 交叉 3s；
      // 15fps 与源一致，避免"复用帧"掩盖切点问题。
      return `{"fps":15,"clips":[` +
        `{"path":"${path}","startMs":0,"durationMs":20000,"sourceStartMs":0,"fadeOutMs":3000},` +
        `{"path":"${second}","startMs":17000,"durationMs":20000,"sourceStartMs":30000,"fadeInMs":3000}]}`
    }
    if (mode === 1) {
      return `{"fps":30,"clips":[` +
        `{"path":"${path}","startMs":0,"durationMs":10000,"sourceStartMs":0,"fadeInMs":300,"fadeOutMs":800},` +
        `{"path":"${second}","startMs":4000,"durationMs":3000,"sourceStartMs":0,"fadeInMs":2000},` +
        `{"path":"${second}","startMs":7000,"durationMs":3000,"sourceStartMs":0,"scale":0.36,` +
        `"offsetX":0.28,"offsetY":-0.24,"fadeInMs":300}]}`
    }
    if (mode === 2) {
      return `{"fps":30,"clips":[` +
        `{"path":"${path}","startMs":0,"durationMs":10000,"sourceStartMs":0,"fadeInMs":300,` +
        `"effects":[{"id":"concat.vignette","params":{"strength":65}},` +
        `{"id":"concat.sharpen","params":{"amount":1.6}}]},` +
        `{"path":"${path}","startMs":4000,"durationMs":6000,"sourceStartMs":1000,"scale":0.42,` +
        `"offsetX":0.27,"offsetY":-0.23,"fadeInMs":500,` +
        `"effects":[{"id":"concat.mono","params":{"contrast":55}},` +
        `{"id":"concat.gaussian-blur","params":{"radius":12}}]}]}`
    }
    // 4 有声（docs/11）：底片 tone-b（自带 AAC 音轨）+ bbb 溶解 + 画中画；
    // 音频时钟是主时钟，状态面出 A/V 漂移与欠载计数。
    if (mode === 4) {
      return `{"fps":30,"clips":[` +
        `{"path":"${second}","startMs":0,"durationMs":10000,"sourceStartMs":0},` +
        `{"path":"${path}","startMs":4000,"durationMs":3000,"sourceStartMs":1000,"fadeInMs":2000},` +
        `{"path":"${path}","startMs":7000,"durationMs":3000,"sourceStartMs":3000,"scale":0.36,` +
        `"offsetX":0.28,"offsetY":-0.24,"fadeInMs":300}]}`
    }
    // 3 擦除（也是默认的兜底）
    return `{"fps":30,"clips":[` +
      `{"path":"${second}","startMs":0,"durationMs":10000,"sourceStartMs":0,"fadeInMs":200},` +
      `{"path":"${path}","startMs":4000,"durationMs":6000,"sourceStartMs":1000,` +
      `"mask":{"shape":"linear","rotation":-90,"x":-0.5,"y":0,"feather":0.02,"mode":"add",` +
      `"opacity":1,"keys":{"x":[{"at":0,"value":-0.5},{"at":0.25,"value":0.5}]}}}]}`
  }

  private projectPath(): string {
    return `${getContext(this).filesDir}/project.json`
  }

  private projectVideoPath(): string {
    return `${getContext(this).filesDir}/project-export.mp4`
  }

  private parseProject(text: string): ProjectDoc {
    const root = JSON.parse(text) as ProjectDoc
    if (root === null || typeof root !== 'object' || !Array.isArray(root.clips) || root.clips.length === 0) {
      throw new Error('工程 JSON 必须包含非空 clips 数组')
    }
    if (root.fps !== undefined &&
        (!Number.isFinite(root.fps) || root.fps <= 0 || root.fps > 240)) {
      throw new Error('fps 必须是非零有限数，且不超过 240')
    }
    const clips = root.clips.map((clip: ProjectClip, index: number): ProjectClip => {
      if (clip === null || typeof clip !== 'object' || typeof clip.path !== 'string' || clip.path.length === 0) {
        throw new Error(`clip ${index} 缺少 path`)
      }
      const startMs = clip.startMs ?? 0
      const durationMs = clip.durationMs ?? 0
      const sourceStartMs = clip.sourceStartMs ?? 0
      if (!Number.isFinite(startMs) || startMs < 0) {
        throw new Error(`clip ${index} startMs 必须是非负有限数`)
      }
      if (!Number.isFinite(durationMs) || durationMs < 0) {
        throw new Error(`clip ${index} durationMs 必须是非负有限数`)
      }
      if (!Number.isFinite(sourceStartMs) || sourceStartMs < 0) {
        throw new Error(`clip ${index} sourceStartMs 必须是非负有限数`)
      }
      const normalized: ProjectClip = clip
      normalized.startMs = startMs
      normalized.durationMs = durationMs
      normalized.sourceStartMs = sourceStartMs
      return normalized
    })
    const normalized: ProjectDoc = root
    normalized.clips = clips
    return normalized
  }

  private describeProject(root: ProjectDoc): string {
    const fps = root.fps !== undefined && root.fps > 0 ? root.fps : 30
    return `${root.clips.length} 片段 · ${fps} fps`
  }

  private setProject(root: ProjectDoc, pretty: string, message: string): void {
    this.projectJson = JSON.stringify(root)
    this.projectText = pretty
    this.projectInfo = this.describeProject(root)
    this.projectMessage = message
  }

  private writeProject(pretty: string): void {
    const path = this.projectPath()
    const temporary = `${path}.tmp`
    const file = fs.openSync(temporary, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
    try {
      fs.writeSync(file.fd, pretty)
    } finally {
      fs.closeSync(file.fd)
    }
    fs.renameSync(temporary, path)
  }

  private saveProject(): void {
    const source = this.projectJson.length > 0 ? this.projectJson : this.currentTimelineJson
    if (source.length === 0) {
      this.projectMessage = '没有可保存的时间线'
      this.statusText = this.projectMessage
      return
    }
    try {
      const root = this.parseProject(source)
      const pretty = JSON.stringify(root, null, 2)
      this.writeProject(pretty)
      this.setProject(root, pretty, `工程已保存：${this.describeProject(root)}`)
      this.statusText = this.projectMessage
    } catch (err) {
      this.projectMessage = `工程保存失败: ${projectErrorText(err as BusinessError | Error)}`
      this.statusText = this.projectMessage
    }
  }

  private async importProject(): Promise<void> {
    if (this.projectBusy) {
      return
    }
    this.projectBusy = true
    const context = getContext(this) as Context
    let temporary = `${context.filesDir}/project-import.json`
    try {
      const documentPicker = new picker.DocumentViewPicker(context)
      const uris = await documentPicker.select({
        fileSuffixFilters: ['工程包或 JSON|.zip,.json'],
        maxSelectNumber: 1,
      })
      if (uris.length === 0) {
        this.projectMessage = '已取消导入'
        return
      }
      const isZip = uris[0].toLowerCase().endsWith('.zip')
      temporary = `${context.filesDir}/project-import.${isZip ? 'zip' : 'json'}`
      const source = fs.openSync(uris[0], fs.OpenMode.READ_ONLY)
      try {
        fs.copyFileSync(source.fd, temporary)
      } finally {
        fs.closeSync(source.fd)
      }
      if (isZip) {
        await this.importProjectPack(context, temporary)
        return
      }
      const root = this.parseProject(fs.readTextSync(temporary))
      const pretty = JSON.stringify(root, null, 2)
      this.writeProject(pretty)
      this.setProject(root, pretty, `工程已导入：${this.describeProject(root)}`)
      this.projectEditing = false
      this.reopenProject()
    } catch (err) {
      const error = err as BusinessError
      if (error.code === 139000042) {
        this.projectMessage = '已取消导入'
      } else {
        this.projectMessage = `工程导入失败: ${projectErrorText(error)}`
        this.statusText = this.projectMessage
      }
    } finally {
      this.projectBusy = false
      if (fs.accessSync(temporary)) {
        try {
          fs.unlinkSync(temporary)
        } catch (err) {
        }
      }
    }
  }

  // 工程包（docs/48）：project.json + assets/ 打成一个 zip，素材路径写成包内相对路径。
  // 目的是让工程能跨设备/跨重装迁移，不再依赖沙箱绝对路径。
  private async exportProjectPack(): Promise<void> {
    if (this.projectBusy) {
      return
    }
    const source = this.projectJson.length > 0 ? this.projectJson : this.currentTimelineJson
    if (source.length === 0) {
      this.projectMessage = '没有可导出的时间线'
      this.statusText = this.projectMessage
      return
    }
    this.projectBusy = true
    this.projectEditing = false
    const context = getContext(this) as Context
    const work = `${context.cacheDir}/pack-work`
    const zip = `${context.cacheDir}/perlumecut-project.zip`
    try {
      const root = this.parseProject(source)
      if (fs.accessSync(work)) {
        fs.rmdirSync(work)
      }
      fs.mkdirSync(`${work}/assets`, true)
      const from: string[] = []
      const to: string[] = []
      for (let i = 0; i < root.clips.length; i++) {
        const path = root.clips[i].path
        if (from.includes(path)) {
          continue
        }
        const base = path.substring(path.lastIndexOf('/') + 1)
        const name = `${from.length + 1}-${base}`
        from.push(path)
        to.push(`assets/${name}`)
        if (fs.accessSync(path)) {
          await fs.copyFile(path, `${work}/assets/${name}`)
        }
      }
      const packed = JSON.parse(JSON.stringify(root)) as ProjectDoc
      let missing = 0
      for (let i = 0; i < packed.clips.length; i++) {
        const idx = from.indexOf(packed.clips[i].path)
        if (idx >= 0) {
          const target = `${work}/${to[idx]}`
          packed.clips[i].path = to[idx]
          if (!fs.accessSync(target)) {
            missing += 1
          }
        }
      }
      this.writeTextFile(`${work}/project.json`, JSON.stringify(packed, null, 2))
      if (fs.accessSync(zip)) {
        fs.unlinkSync(zip)
      }
      await zlib.compressFile(work, zip, { level: zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION })
      const zipBytes = fs.statSync(zip).size
      const documentPicker = new picker.DocumentViewPicker(context)
      const uris = await documentPicker.save({
        newFileNames: ['perlumecut-project.zip'],
        fileSuffixChoices: ['工程包|.zip'],
      })
      if (uris.length === 0) {
        this.projectMessage = '已取消导出'
        return
      }
      const dest = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC)
      try {
        await fs.copyFile(zip, dest.fd)
      } finally {
        fs.closeSync(dest.fd)
      }
      const lost = missing > 0 ? ` · ${missing} 段素材缺失` : ''
      this.projectMessage =
        `工程包已导出：${from.length} 个素材 · ${(zipBytes / 1024 / 1024).toFixed(1)}MB${lost}`
      this.statusText = this.projectMessage
      this.projectInfo = `${root.clips.length} 片段 · 工程包`
    } catch (err) {
      const error = err as BusinessError
      if (error.code === 139000042) {
        this.projectMessage = '已取消导出'
      } else {
        this.projectMessage = `工程包导出失败: ${projectErrorText(error)}`
        this.statusText = this.projectMessage
      }
    } finally {
      this.projectBusy = false
      this.cleanPackWork(work)
    }
  }

  private writeTextFile(path: string, text: string): void {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
    try {
      fs.writeSync(file.fd, text)
    } finally {
      fs.closeSync(file.fd)
    }
  }

  private cleanPackWork(path: string): void {
    if (fs.accessSync(path)) {
      try {
        fs.rmdirSync(path)
      } catch (err) {
      }
    }
  }

  // 导入工程包：解压到 files/media-<ts>，把包内相对路径重写成沙箱绝对路径。
  private async importProjectPack(context: Context, zipPath: string): Promise<void> {
    const stamp = Date.now()
    const target = `${context.filesDir}/media-${stamp}`
    fs.mkdirSync(target, true)
    await zlib.decompressFile(zipPath, target)
    let base = target
    let docPath = `${target}/project.json`
    if (!fs.accessSync(docPath)) {
      const entries = fs.listFileSync(target)
      for (const name of entries) {
        const candidate = `${target}/${name}/project.json`
        if (fs.accessSync(candidate)) {
          base = `${target}/${name}`
          docPath = candidate
          break
        }
      }
    }
    if (!fs.accessSync(docPath)) {
      throw new Error('工程包里没有 project.json')
    }
    const raw = JSON.parse(fs.readTextSync(docPath)) as ProjectDoc
    if (raw.clips === undefined || raw.clips.length === 0) {
      throw new Error('工程包的 clips 为空')
    }
    let missing = 0
    for (let i = 0; i < raw.clips.length; i++) {
      const path = raw.clips[i].path
      if (!path.startsWith('/')) {
        const absolute = `${base}/${path}`
        if (!fs.accessSync(absolute)) {
          missing += 1
        }
        raw.clips[i].path = absolute
      }
    }
    const root = this.parseProject(JSON.stringify(raw))
    const pretty = JSON.stringify(root, null, 2)
    this.writeProject(pretty)
    const keep = base.substring(base.lastIndexOf('/') + 1)
    const removed = this.pruneMediaDirs(context, keep)
    const lost = missing > 0 ? ` · ${missing} 段素材缺失` : ''
    const cleaned = removed > 0 ? ` · 清理 ${removed} 个旧素材目录` : ''
    this.setProject(root, pretty, `工程包已导入：${this.describeProject(root)}${lost}${cleaned}`)
    this.projectEditing = false
    this.reopenProject()
  }

  // 只保留当前工程引用的 media-<ts> 素材目录，避免多次导入把沙箱撑爆。
  private pruneMediaDirs(context: Context, keep: string): number {
    let removed = 0
    const entries = fs.listFileSync(context.filesDir)
    for (const name of entries) {
      if (!name.startsWith('media-') || name === keep) {
        continue
      }
      try {
        fs.rmdirSync(`${context.filesDir}/${name}`)
        removed += 1
      } catch (err) {
      }
    }
    return removed
  }

  private async exportProject(): Promise<void> {
    if (this.projectBusy) {
      return
    }
    const source = this.projectJson.length > 0 ? this.projectJson : this.currentTimelineJson
    if (source.length === 0) {
      this.projectMessage = '没有可导出的时间线'
      this.statusText = this.projectMessage
      return
    }
    this.projectBusy = true
    try {
      const root = this.parseProject(source)
      const context = getContext(this) as Context
      const documentPicker = new picker.DocumentViewPicker(context)
      const uris = await documentPicker.save({
        newFileNames: ['perlumecut-project.json'],
        fileSuffixChoices: ['工程 JSON|.json'],
      })
      if (uris.length === 0) {
        this.projectMessage = '已取消导出'
        return
      }
      const pretty = JSON.stringify(root, null, 2)
      const file = fs.openSync(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      try {
        fs.writeSync(file.fd, pretty)
      } finally {
        fs.closeSync(file.fd)
      }
      this.setProject(root, pretty, `工程已导出：${this.describeProject(root)}`)
      this.statusText = this.projectMessage
    } catch (err) {
      const error = err as BusinessError
      if (error.code === 139000042) {
        this.projectMessage = '已取消导出'
      } else {
        this.projectMessage = `工程导出失败: ${projectErrorText(error)}`
        this.statusText = this.projectMessage
      }
    } finally {
      this.projectBusy = false
    }
  }

  private async exportProjectVideo(): Promise<void> {
    if (this.projectBusy) {
      return
    }
    const source = this.projectJson.length > 0 ? this.projectJson : this.currentTimelineJson
    if (source.length === 0) {
      this.projectMessage = '没有可导出的时间线'
      this.statusText = this.projectMessage
      return
    }
    try {
      this.parseProject(source)
    } catch (err) {
      this.projectMessage = `工程视频导出失败: ${projectErrorText(err as BusinessError | Error)}`
      this.statusText = this.projectMessage
      return
    }
    const context = getContext(this) as Context
    const output = `${context.filesDir}/project-export.mp4`
    const withAudio = this.useAudio
    const width = this.export4K ? 3840 : 1920
    const height = this.export4K ? 2160 : 1080
    // 目标码率按分辨率给：11 level 4.0 封顶，1080p 不再请求 40M（docs/47）。
    const kbps = this.exportHighRate ? (this.export4K ? 40000 : 26000) : 0
    const rateLabel = this.exportHighRate ? (this.export4K ? '高码率 40M' : '高码率 26M') : '自动'
    this.projectBusy = true
    this.projectEditing = false
    this.projectMessage = `工程视频导出中：${width}×${height} · ${rateLabel} · ${withAudio ? '带音' : '静音'}…`
    concatNative.previewStop()
    this.opened = false
    try {
      const stats: AudioRenderStats =
        await concatNative.renderProjectWithAudio(
          source, output, 'h264', width, height, withAudio, kbps, this.exportHighRate, 0)
      const audio = withAudio && stats.audioCodec.length > 0 ?
        ` · ${stats.audioCodec} ${stats.audioChannels}ch ${stats.audioRate}Hz` : ' · 静音'
      this.projectMessage =
        `工程视频已导出：${stats.frames.toFixed(0)} 帧 · ${stats.width}×${stats.height}` +
        ` · ${(stats.outputBytes / 1024 / 1024).toFixed(1)}MB · ${(stats.elapsedMs / 1000).toFixed(1)}s` +
        ` · ${rateLabel}${audio}`
      this.statusText = this.projectMessage
      this.videoReady = fs.accessSync(output)
    } catch (err) {
      this.projectMessage = `工程视频导出失败: ${projectErrorText(err as BusinessError | Error)}`
      this.statusText = this.projectMessage
    } finally {
      this.projectBusy = false
      this.positionMs = 0
      this.statusText = '预览已暂停，点“播放”恢复'
    }
  }

  // 工程视频 → 用户指定位置（系统文件保存页）。不申请全盘文件权限。
  private async saveVideoToFile(): Promise<void> {
    if (this.projectBusy) {
      return
    }
    const path = this.projectVideoPath()
    if (!fs.accessSync(path)) {
      this.projectMessage = '没有可保存的工程视频，请先“导出视频”'
      this.statusText = this.projectMessage
      return
    }
    this.projectBusy = true
    try {
      const context = getContext(this) as Context
      const documentPicker = new picker.DocumentViewPicker(context)
      const uris = await documentPicker.save({
        newFileNames: ['perlumecut-project.mp4'],
        fileSuffixChoices: ['视频|.mp4'],
      })
      if (uris.length === 0) {
        this.projectMessage = '已取消保存'
        return
      }
      const dest = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC)
      try {
        await fs.copyFile(path, dest.fd)
      } finally {
        fs.closeSync(dest.fd)
      }
      const size = fs.statSync(path).size
      this.projectMessage = `工程视频已保存到文件：${(size / 1024 / 1024).toFixed(1)}MB`
      this.statusText = this.projectMessage
    } catch (err) {
      const error = err as BusinessError
      if (error.code === 139000042) {
        this.projectMessage = '已取消保存'
      } else {
        this.projectMessage = `视频保存到文件失败: ${projectErrorText(error)}`
        this.statusText = this.projectMessage
      }
    } finally {
      this.projectBusy = false
    }
  }

  // 工程视频 → 相册。SaveButton 负责临时授权，走 media library createAsset + 写入。
  private async saveVideoToGallery(result: SaveButtonOnClickResult): Promise<void> {
    if (this.projectBusy) {
      return
    }
    if (result !== SaveButtonOnClickResult.SUCCESS) {
      this.projectMessage = '保存到相册未获授权'
      this.statusText = this.projectMessage
      return
    }
    const path = this.projectVideoPath()
    if (!fs.accessSync(path)) {
      this.projectMessage = '没有可保存的工程视频，请先“导出视频”'
      this.statusText = this.projectMessage
      return
    }
    this.projectBusy = true
    try {
      const context = getContext(this) as Context
      const helper = photoAccessHelper.getPhotoAccessHelper(context)
      const now = new Date()
      const pad2 = (value: number): string => value < 10 ? `0${value}` : `${value}`
      const title = `工程视频-${now.getFullYear()}${pad2(now.getMonth() + 1)}${pad2(now.getDate())}` +
        `-${pad2(now.getHours())}${pad2(now.getMinutes())}${pad2(now.getSeconds())}`
      const options: photoAccessHelper.CreateOptions = { title: title }
      const uri = await helper.createAsset(photoAccessHelper.PhotoType.VIDEO, 'mp4', options)
      const dest = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC)
      try {
        await fs.copyFile(path, dest.fd)
      } finally {
        fs.closeSync(dest.fd)
      }
      const size = fs.statSync(path).size
      this.projectMessage = `工程视频已保存到相册：${(size / 1024 / 1024).toFixed(1)}MB · ${title}`
      this.statusText = this.projectMessage
    } catch (err) {
      this.projectMessage = `视频保存到相册失败: ${projectErrorText(err as BusinessError)}`
      this.statusText = this.projectMessage
    } finally {
      this.projectBusy = false
    }
  }

  private restoreProject(reopen: boolean): void {
    try {
      const path = this.projectPath()
      if (!fs.accessSync(path)) {
        this.projectMessage = '没有已保存工程'
        if (reopen) {
          this.statusText = '没有已保存工程'
        }
        return
      }
      const text = fs.readTextSync(path)
      const root = this.parseProject(text)
      this.projectJson = JSON.stringify(root)
      this.projectText = JSON.stringify(root, null, 2)
      this.projectInfo = this.describeProject(root)
      this.projectMessage = `工程已恢复：${this.projectInfo}`
      if (reopen) {
        this.reopenProject()
      } else {
        this.statusText = `已恢复工程：${this.projectInfo}`
      }
    } catch (err) {
      this.projectMessage = `工程恢复失败: ${projectErrorText(err as BusinessError)}`
      this.statusText = `工程恢复失败: ${projectErrorText(err as BusinessError)}`
    }
  }

  private reopenProject(): void {
    concatNative.previewStop()
    this.opened = false
    this.positionMs = 0
    this.statusText = '打开工程…'
    setTimeout(() => this.tryOpen(6), 300)
  }

  private applyProjectText(): void {
    try {
      const root = this.parseProject(this.projectText)
      this.projectJson = JSON.stringify(root)
      this.projectText = JSON.stringify(root, null, 2)
      this.projectInfo = this.describeProject(root)
      this.projectEditing = false
      this.saveProject()
      this.reopenProject()
    } catch (err) {
      this.projectMessage = `工程 JSON 无效: ${projectErrorText(err as BusinessError)}`
      this.statusText = `工程 JSON 无效: ${projectErrorText(err as BusinessError)}`
    }
  }

  private toggleProjectEditor(): void {
    if (!this.projectEditing) {
      const source = this.projectJson.length > 0 ? this.projectJson : this.currentTimelineJson
      this.projectText = source.length > 0 ? JSON.stringify(JSON.parse(source), null, 2) : ''
    }
    this.projectEditing = !this.projectEditing
  }

  private pollStatus(): void {
    this.refreshClipViews()
    if (!this.opened) {
      return
    }
    try {
      const status: PreviewStatus = concatNative.previewStatus()
      this.playing = status.playing
      this.durationMs = status.durationMs > 0 ? status.durationMs : 0
      if (!this.seeking && status.positionMs >= 0) {
        this.positionMs = status.positionMs
      }
      const dropNote: string = status.framesDropped > 0 ?
        ` · 丢 ${status.framesDropped.toFixed(0)}` : ''
      this.statusText =
        `${status.status} · ${status.mode} · ${status.adapter} ${status.backend} · ` +
        `${status.width}x${status.height} · ${status.fps.toFixed(1)} fps · ` +
        `${status.frames.toFixed(0)} 帧（屏 ${status.presentedFrames.toFixed(0)}${dropNote}） · ` +
        `${status.layers} 层 · 特效 ${status.effects}${status.masked ? ' · 蒙版' : ''}`
      this.detailText =
        `${(status.positionMs / 1000).toFixed(2)}s / ${(status.durationMs / 1000).toFixed(2)}s · ` +
        `解 ${status.decodeMs.toFixed(1)} 合 ${status.compositeMs.toFixed(1)} 屏 ${status.presentMs.toFixed(1)} ms/帧` +
        (status.audio ? ` · A/V ${status.audioDriftMs.toFixed(1)}ms（峰 ${status.audioDriftMaxMs.toFixed(1)}` +
          ` / 起播 ${status.audioDriftStartupMaxMs.toFixed(1)}）` +
          ` · 欠载 ${status.audioUnderflows}` : '') +
        (status.error.length > 0 ? ` · 错误: ${status.error}` : '')
      this.audioText = status.audio ?
        `音频 ${status.audioNote} · 缓冲 ${(status.audioBufferedMs / 1000).toFixed(2)}s / 环 ${(status.audioRingMs / 1000).toFixed(1)}s` +
        ` · 解码 ${status.audioDecodeMs.toFixed(1)}ms/窗` +
        (status.audioDecodeMaxMs > 0 ? ` · 峰值 ${status.audioDecodeMaxMs.toFixed(1)}ms` : '') +
        ` · 延迟 ${status.audioLatencyMs.toFixed(0)}ms` :
        (status.audioNote.length > 0 ? `音频: ${status.audioNote}` : '')
      this.videoText = status.videoNote.length > 0 ?
        `画面 ${status.videoNote}` +
          (status.videoDecodeSpikes > 0 ? ` · 毛刺 ${status.videoDecodeSpikes}` : '') : ''
      this.trialText = status.trial.length > 0 ? `试编译: ${status.trial}` : ''
      const trace: string = concatNative.previewTrace()
      const lines: string[] = trace.split('\n')
      this.traceText = lines.slice(Math.max(0, lines.length - 8)).join('\n')
      // 状态面在 1080p 表面下会被裁到屏幕外：每 5 次轮询把完整轨迹（120 行）
      // 落盘到 files/preview-trace.txt，`hdc file recv` 直接取证（docs/16）。
      this.traceTick++
      if (this.traceTick % 5 === 0) {
        try {
          const file = fs.openSync(`${getContext(this).filesDir}/preview-trace.txt`,
            fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
          fs.writeSync(file.fd, trace)
          fs.closeSync(file)
        } catch (err) {
        }
      }
      // 合成器构造阶段（gpu: 前缀）单独透出：卡在哪一步就看最后一行。
      const gpuLines: string[] = lines.filter((line: string) => line.startsWith('gpu:') || line.includes('compositor'))
      this.composeTrace = gpuLines.slice(Math.max(0, gpuLines.length - 12)).join('\n')
    } catch (err) {
      this.statusText = `状态读取失败: ${(err as BusinessError).message}`
    }
  }

  // 软/硬解对照 + 直传/合成器对照：停掉当前预览线程，用同一 surface 重开。
  private reopen(hardware: boolean, compose: boolean): void {
    concatNative.previewStop()
    this.opened = false
    this.useHardware = hardware
    // 演示时间线必须走合成器（直传只认单层）。
    this.useCompositor = this.demoMode > 0 ? true : compose
    this.positionMs = 0
    setTimeout(() => this.tryOpen(6), 300)
  }

  private reopenDemo(mode: number): void {
    concatNative.previewStop()
    this.opened = false
    this.demoMode = mode
    this.projectJson = ''
    this.projectEditing = false
    this.useCompositor = mode > 0 && mode !== 5 && mode !== 6
    this.positionMs = 0
    this.statusText = mode === 0 ? '单片段…' : (mode === 5 ? '导出片…' : '演示时间线…')
    setTimeout(() => this.tryOpen(6), 300)
  }

  // HDR 深帧 / 8bit 对照（docs/14）：切完必须重开预览才生效。
  private toggleHdrDeep(): void {
    this.hdrDeep = !this.hdrDeep
    concatNative.previewHdrDeep(this.hdrDeep)
    this.reopenDemo(this.demoMode)
  }

  // 深帧代理五态（docs/16/docs/17/docs/19）：1 代理（缩到表面）→ 2 小代理
  // （1280x720）→ 3 半代理（960x540）→ 4 中代理（1600x900）→ 0 全尺寸。
  private toggleDeepProxy(): void {
    this.proxyMode = this.proxyMode === 1 ? 2 : (this.proxyMode === 2 ? 3 :
      (this.proxyMode === 3 ? 4 : (this.proxyMode === 4 ? 0 : 1)))
    concatNative.previewDeepProxyMode(this.proxyMode)
    this.reopenDemo(this.demoMode)
  }

  private proxyLabel(): string {
    return this.proxyMode === 1 ? '深帧代理' : (this.proxyMode === 2 ? '深帧小代' :
      (this.proxyMode === 3 ? '深帧半代' : (this.proxyMode === 4 ? '深帧中代' : '深帧全尺')))
  }

  // 模式名（docs/18）：原来是一串嵌套三元表达式，14 个模式之后改成 switch。
  private modeLabel(): string {
    switch (this.demoMode) {
      case 1: return '多轨/溶解'
      case 2: return '特效'
      case 4: return '有声/A-V'
      case 5: return '导出片回放'
      case 6: return '静音导出片'
      case 7: return 'HDR 10-bit'
      case 8: return '长片 120s · 流式音频'
      case 9: return '三段 120s · 交叉淡入'
      case 10: return 'HDR 深帧 + 有声'
      case 11: return 'HDR 20s · 瞬态'
      case 12: return '混分辨率 3 段'
      case 13: return '非零源起点 交叉'
      case 14: return '4K 源 SDR'
      case 15: return '4K 源 HDR10'
      default: return '单片段'
    }
  }

  // 表面四档（docs/16）：1080p 960x540vp / 540p 480x270 / 720p 640x360 / 1440p 1280x720。
  private surfaceWidthVp(): number {
    return this.surfaceIndex === 1 ? 480 : (this.surfaceIndex === 2 ? 640 :
      (this.surfaceIndex === 3 ? 1280 : 960))
  }

  private surfaceHeightVp(): number {
    return this.surfaceIndex === 1 ? 270 : (this.surfaceIndex === 2 ? 360 :
      (this.surfaceIndex === 3 ? 720 : 540))
  }

  private surfaceLabel(): string {
    return this.surfaceIndex === 1 ? '540p 表面' : (this.surfaceIndex === 2 ? '720p 表面' :
      (this.surfaceIndex === 3 ? '1440p 表面' : '1080p 表面'))
  }

  private toggleSurface(): void {
    this.surfaceIndex = (this.surfaceIndex + 1) % 4
    concatNative.previewStop()
    this.opened = false
    this.positionMs = 0
    this.statusText = `切到 ${this.surfaceWidthVp() * 2}x${this.surfaceHeightVp() * 2} px 表面…`
    setTimeout(() => this.tryOpen(12), 700)
    // 1440p 的整页高过屏幕：开完后把控制行滚回视野内（视频仍可向上滚回去看）。
    if (this.surfaceIndex === 3) {
      this.atVideoTop = false
      setTimeout(() => {
        try {
          this.scroller.scrollEdge(Edge.Bottom)
        } catch (err) {
        }
      }, 1800)
    }
  }

  // 看画面/回控制（docs/18 §三）：一键在"视频区"与"控制区"之间来回滚。
  private toggleScrollView(): void {
    try {
      if (this.atVideoTop) {
        this.scroller.scrollEdge(Edge.Bottom)
        this.atVideoTop = false
      } else {
        this.scroller.scrollEdge(Edge.Top)
        this.atVideoTop = true
      }
    } catch (err) {
    }
  }

  // 丢展示帧（docs/16）：立即生效，不重开；关掉回到"允许 A/V 持续漂移"的旧行为。
  private toggleDropLate(): void {
    this.dropLate = !this.dropLate
    concatNative.previewDropLate(this.dropLate)
    this.statusText = this.dropLate ? '丢展示帧: 开' : '丢展示帧: 关'
  }

  private togglePlay(): void {
    if (!this.opened) {
      this.tryOpen(6)
      return
    }
    if (this.playing) {
      concatNative.previewPause()
    } else {
      concatNative.previewPlay()
    }
  }

  // 时间码：毫秒 → m:ss（UI 只做粗粒度展示，精确帧号看 trace）。
  private formatMs(ms: number): string {
    const total = Math.max(0, Math.floor(ms / 1000))
    const m = Math.floor(total / 60)
    const s = total % 60
    return `${m}:${s < 10 ? '0' : ''}${s}`
  }

  // 把当前工程 JSON 摊成时间线视图：durationMs 为 0 的片段按“到片尾”处理。
  private projectClips(): ClipView[] {
    const source = this.projectJson.length > 0 ? this.projectJson : this.currentTimelineJson
    if (source.length === 0) {
      return []
    }
    let doc: ProjectDoc
    try {
      doc = JSON.parse(source) as ProjectDoc
    } catch (err) {
      return []
    }
    if (doc.clips === undefined || doc.clips.length === 0) {
      return []
    }
    let total = 0
    for (let i = 0; i < doc.clips.length; i++) {
      const start = doc.clips[i].startMs ?? 0
      const raw = doc.clips[i].durationMs ?? 0
      const dur = raw > 0 ? raw : Math.max(this.durationMs - start, 1000)
      total = Math.max(total, start + dur)
    }
    const views: ClipView[] = []
    for (let i = 0; i < doc.clips.length; i++) {
      const start = doc.clips[i].startMs ?? 0
      const raw = doc.clips[i].durationMs ?? 0
      const dur = raw > 0 ? raw : Math.max(this.durationMs - start, 1000)
      const ratio = total > 0 ? dur / total : 1
      views.push({
        index: i,
        startMs: start,
        durationMs: dur,
        width: Math.max(64, Math.min(240, 880 * ratio)),
      })
    }
    return views
  }

  private clipActive(clip: ClipView): boolean {
    return this.positionMs >= clip.startMs && this.positionMs < clip.startMs + clip.durationMs
  }

  // 只在结构变化时替换数组，避免每 400ms 轮询都重建时间线节点。
  private refreshClipViews(): void {
    const views = this.projectClips()
    if (views.length !== this.clipViews.length) {
      this.clipViews = views
      return
    }
    for (let i = 0; i < views.length; i++) {
      if (views[i].startMs !== this.clipViews[i].startMs ||
          views[i].durationMs !== this.clipViews[i].durationMs ||
          views[i].width !== this.clipViews[i].width) {
        this.clipViews = views
        return
      }
    }
  }

  private exportTargetLabel(): string {
    if (!this.exportHighRate) {
      return '分辨率自适应 VBR'
    }
    return this.export4K ? '目标 40Mbps CBR' : '目标 26Mbps CBR'
  }

  @Builder
  headerBar() {
    Row({ space: 12 }) {
      Text('C')
        .width(28)
        .height(28)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .textAlign(TextAlign.Center)
        .backgroundColor('#2E6BFF')
        .borderRadius(8)
      Text('Concut')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#F2F4F8')
      Text(`${this.clipViews.length} 段 · ${this.formatMs(this.durationMs)} · ${this.export4K ? '4K' : '1080p'}`)
        .fontSize(12)
        .fontColor('#5B6270')
        .margin({ left: 6 })
      Blank()
      Button(this.projectBusy ? '导出中…' : '导出视频')
        .height(36)
        .width(112)
        .fontSize(13)
        .borderRadius(10)
        .backgroundColor(this.projectBusy ? '#2B3040' : '#2E6BFF')
        .fontColor(this.projectBusy ? '#8C93A3' : '#FFFFFF')
        .enabled(!this.projectBusy)
        .onClick(() => this.exportProjectVideo())
      Button('基准页')
        .height(36)
        .width(76)
        .fontSize(12)
        .borderRadius(10)
        .backgroundColor('#232733')
        .fontColor('#C9CFDB')
        .onClick(() => router.pushUrl({ url: 'pages/Index' }))
    }
    .width('100%')
    .height(56)
    .padding({ left: 18, right: 18 })
    .backgroundColor('#181B22')
    .border({ width: { bottom: 1 }, color: '#242936' })
  }

  @Builder
  previewPane() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        XComponent({ id: 'preview', type: XComponentType.SURFACE, controller: this.controller })
          .width(this.surfaceWidthVp())
          .height(this.surfaceHeightVp())
          .backgroundColor(Color.Black)
          .onLoad((_context: Object) => this.tryOpen(6))
        if (this.clipViews.length === 0) {
          Column({ space: 6 }) {
            Text('还没有工程')
              .fontSize(14)
              .fontColor('#E6E8EC')
            Text('导入工程包，或在开发者选项里选一个演示时间线')
              .fontSize(11)
              .fontColor('#8C93A3')
          }
          .padding(16)
          .backgroundColor('#101318CC')
          .borderRadius(10)
        }
      }
      .layoutWeight(1)
      .width('100%')

      Row({ space: 10 }) {
        Button(this.playing ? '❚❚' : '▶')
          .width(44)
          .height(34)
          .fontSize(13)
          .borderRadius(8)
          .backgroundColor('#2E6BFF')
          .fontColor('#FFFFFF')
          .onClick(() => this.togglePlay())
        Button('■')
          .width(36)
          .height(34)
          .fontSize(12)
          .borderRadius(8)
          .backgroundColor('#232733')
          .fontColor('#C9CFDB')
          .onClick(() => {
            concatNative.previewStop()
            this.opened = false
            this.statusText = '已停止'
            this.detailText = ''
          })
        Text(this.formatMs(this.positionMs))
          .fontSize(12)
          .fontColor('#E6E8EC')
          .width(46)
        Slider({
          value: this.positionMs,
          min: 0,
          max: Math.max(this.durationMs, 1),
          step: 50,
          style: SliderStyle.OutSet,
        })
          .layoutWeight(1)
          .blockColor('#2E6BFF')
          .trackColor('#2B3040')
          .selectedColor('#2E6BFF')
          .onChange((value: number, mode: SliderChangeMode) => {
            this.positionMs = value
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              this.seeking = true
              concatNative.previewSeek(value)
              setTimeout(() => {
                this.seeking = false
              }, 600)
            }
          })
        Text(this.formatMs(this.durationMs))
          .fontSize(12)
          .fontColor('#8C93A3')
          .width(52)
        Button(this.useAudio ? '有声' : '静音')
          .width(56)
          .height(32)
          .fontSize(11)
          .borderRadius(8)
          .backgroundColor(this.useAudio ? '#1F3A6B' : '#232733')
          .fontColor(this.useAudio ? '#7FB0FF' : '#9AA0AA')
          .onClick(() => {
            this.useAudio = !this.useAudio
            this.reopen(this.useHardware, this.useCompositor)
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 12 })
      .backgroundColor('#15171E')
    }
    .layoutWeight(1)
    .height('100%')
    .clip(true)
  }

  @Builder
  sidePane() {
    Scroll() {
      Column({ space: 12 }) {
        Column({ space: 10 }) {
          Row() {
            Text('导出')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor('#C9CFDB')
            Blank()
            Text(this.export4K ? '3840×2160' : '1920×1080')
              .fontSize(11)
              .fontColor('#7F8797')
          }
          .width('100%')

          Text('分辨率').fontSize(11).fontColor('#7F8797')
          Row({ space: 8 }) {
            Button('1080p')
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor(this.export4K ? '#232733' : '#2E6BFF')
              .fontColor(this.export4K ? '#9AA0AA' : '#FFFFFF')
              .enabled(!this.projectBusy)
              .onClick(() => {
                this.export4K = false
              })
            Button('4K')
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor(this.export4K ? '#2E6BFF' : '#232733')
              .fontColor(this.export4K ? '#FFFFFF' : '#9AA0AA')
              .enabled(!this.projectBusy)
              .onClick(() => {
                this.export4K = true
              })
          }
          .width('100%')

          Text('码率').fontSize(11).fontColor('#7F8797')
          Row({ space: 8 }) {
            Button('自动')
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor(this.exportHighRate ? '#232733' : '#2E6BFF')
              .fontColor(this.exportHighRate ? '#9AA0AA' : '#FFFFFF')
              .enabled(!this.projectBusy)
              .onClick(() => {
                this.exportHighRate = false
              })
            Button('高码率')
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor(this.exportHighRate ? '#2E6BFF' : '#232733')
              .fontColor(this.exportHighRate ? '#FFFFFF' : '#9AA0AA')
              .enabled(!this.projectBusy)
              .onClick(() => {
                this.exportHighRate = true
              })
          }
          .width('100%')

          Text(this.exportTargetLabel()).fontSize(11).fontColor('#5B6270')

          Button(this.projectBusy ? '导出中…' : '导出视频')
            .width('100%')
            .height(40)
            .fontSize(13)
            .borderRadius(10)
            .backgroundColor(this.projectBusy ? '#2B3040' : '#2E6BFF')
            .fontColor(this.projectBusy ? '#8C93A3' : '#FFFFFF')
            .enabled(!this.projectBusy)
            .onClick(() => this.exportProjectVideo())

          if (this.projectMessage.length > 0) {
            Text(this.projectMessage)
              .fontSize(11)
              .fontColor('#E0A458')
              .width('100%')
          }
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#1A1E27')
        .borderRadius(12)

        Column({ space: 10 }) {
          Row() {
            Text('交付')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor('#C9CFDB')
            Blank()
            Text(this.videoReady ? '视频已就绪' : '待导出')
              .fontSize(11)
              .fontColor(this.videoReady ? '#4ADE80' : '#5B6270')
          }
          .width('100%')

          Row({ space: 8 }) {
            Button('视频到文件')
              .layoutWeight(1)
              .height(36)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor('#232733')
              .fontColor('#C9CFDB')
              .enabled(!this.projectBusy && this.videoReady)
              .onClick(() => this.saveVideoToFile())
            if (this.videoReady) {
              SaveButton({
                icon: SaveIconStyle.FULL_FILLED,
                text: SaveDescription.SAVE_TO_GALLERY,
                buttonType: ButtonType.Capsule,
              })
                .width(132)
                .height(36)
                .fontSize(12)
                .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
                  this.saveVideoToGallery(result)
                })
            } else {
              Button('保存到相册')
                .width(132)
                .height(36)
                .fontSize(12)
                .borderRadius(8)
                .backgroundColor('#232733')
                .fontColor('#5B6270')
                .enabled(false)
            }
          }
          .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#1A1E27')
        .borderRadius(12)

        Column({ space: 10 }) {
          Row() {
            Text('工程')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor('#C9CFDB')
            Blank()
            Text(this.projectInfo.length > 0 ? this.projectInfo : '未保存')
              .fontSize(11)
              .fontColor('#5B6270')
          }
          .width('100%')

          Row({ space: 8 }) {
            Button('保存')
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor('#232733')
              .fontColor('#C9CFDB')
              .enabled(!this.projectBusy)
              .onClick(() => this.saveProject())
            Button('加载')
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .borderRadius(8)
              .backgroundColor('#232733')
              .fontColor('#C9CFDB')
              .enabled(!this.projectBusy)
              .onClick(() => this.restoreProject(true))
          }
          .width('100%')

          Row({ space: 8 }) {
            Button('导入工程包')
              .layoutWeight(1)
              .height(34)
              .fontSize(11)
              .borderRadius(8)
              .backgroundColor('#232733')
              .fontColor('#C9CFDB')
              .enabled(!this.projectBusy)
              .onClick(() => this.importProject())
            Button('导出工程包')
              .layoutWeight(1)
              .height(34)
              .fontSize(11)
              .borderRadius(8)
              .backgroundColor('#232733')
              .fontColor('#C9CFDB')
              .enabled(!this.projectBusy)
              .onClick(() => this.exportProjectPack())
          }
          .width('100%')

          Button(this.projectEditing ? '收起 JSON' : '编辑工程 JSON')
            .width('100%')
            .height(34)
            .fontSize(12)
            .borderRadius(8)
            .backgroundColor('#232733')
            .fontColor('#C9CFDB')
            .enabled(!this.projectBusy)
            .onClick(() => this.toggleProjectEditor())
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#1A1E27')
        .borderRadius(12)

        if (this.projectEditing) {
          Column({ space: 8 }) {
            TextArea({ text: this.projectText, placeholder: '{"fps":30,"clips":[...]}' })
              .width('100%')
              .height(200)
              .fontSize(11)
              .backgroundColor('#12141A')
              .fontColor('#C9CFDB')
              .onChange((value: string) => {
                this.projectText = value
              })
            Row({ space: 8 }) {
              Button('应用')
                .layoutWeight(1)
                .height(34)
                .fontSize(12)
                .borderRadius(8)
                .backgroundColor('#2E6BFF')
                .fontColor('#FFFFFF')
                .onClick(() => this.applyProjectText())
              Button('导出 JSON')
                .layoutWeight(1)
                .height(34)
                .fontSize(12)
                .borderRadius(8)
                .backgroundColor('#232733')
                .fontColor('#C9CFDB')
                .enabled(!this.projectBusy)
                .onClick(() => this.exportProject())
              Button('取消')
                .layoutWeight(1)
                .height(34)
                .fontSize(12)
                .borderRadius(8)
                .backgroundColor('#232733')
                .fontColor('#C9CFDB')
                .onClick(() => {
                  this.projectEditing = false
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor('#1A1E27')
          .borderRadius(12)
        }

        Text(this.detailText).fontSize(10).fontColor('#5B6270').width('100%')
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 12, bottom: 12 })
    }
    .width(332)
    .height('100%')
    .backgroundColor('#101318')
    .scrollBar(BarState.Off)
  }

  @Builder
  timelinePane() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Text('时间线')
          .fontSize(12)
          .fontColor('#8C93A3')
        Text(`${this.clipViews.length} 段 · ${this.formatMs(this.durationMs)}`)
          .fontSize(11)
          .fontColor('#6B7280')
        Blank()
        Text('点片段跳到该段起点')
          .fontSize(11)
          .fontColor('#4E5563')
      }
      .width('100%')

      Scroll() {
        Row({ space: 6 }) {
          if (this.clipViews.length === 0) {
            Text('无片段 · 导入工程包或选演示时间线')
              .fontSize(11)
              .fontColor('#5B6270')
              .height(52)
              .padding({ left: 12, right: 12 })
              .backgroundColor('#1F2430')
              .borderRadius(6)
          }
          ForEach(this.clipViews, (clip: ClipView) => {
            Column({ space: 3 }) {
              Text(`${clip.index + 1}`)
                .fontSize(11)
                .fontColor(this.positionMs >= clip.startMs && this.positionMs < clip.startMs + clip.durationMs ?
                  '#CFE0FF' : '#8C93A3')
              Text(`${(clip.durationMs / 1000).toFixed(1)}s`)
                .fontSize(10)
                .fontColor(this.positionMs >= clip.startMs && this.positionMs < clip.startMs + clip.durationMs ?
                  '#7FB0FF' : '#5B6270')
            }
            .width(clip.width)
            .height(52)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(this.positionMs >= clip.startMs && this.positionMs < clip.startMs + clip.durationMs ?
              '#1E3A6E' : '#1F2430')
            .borderRadius(6)
            .border({
              width: this.positionMs >= clip.startMs && this.positionMs < clip.startMs + clip.durationMs ? 1 : 0,
              color: '#4C8DFF',
            })
            .onClick(() => {
              this.positionMs = clip.startMs
              concatNative.previewSeek(clip.startMs)
            })
          }, (clip: ClipView) => `${clip.index}`)
        }
        .height(56)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 10, bottom: 12 })
    .backgroundColor('#181B22')
    .border({ width: { top: 1 }, color: '#242936' })
  }

  @Builder
  devPanel() {
    Row({ space: 8 }) {
      Text(this.devOpen ? '开发者选项 ▴' : '开发者选项 ▾')
        .fontSize(12)
        .fontColor('#8C93A3')
      Blank()
      Text(this.statusText)
        .fontSize(11)
        .fontColor('#6B7280')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .height(34)
    .padding({ left: 18, right: 18 })
    .backgroundColor('#141720')
    .onClick(() => {
      this.devOpen = !this.devOpen
    })
  }

  // 调试抽屉：覆盖在底部，不挤压预览与时间线（展开时主布局高度不变）。
  @Builder
  devSheet() {
    Column() {
      Row({ space: 8 }) {
        Text('开发者选项')
          .fontSize(12)
          .fontColor('#C9CFDB')
        Blank()
        Button('收起')
          .height(28)
          .width(64)
          .fontSize(11)
          .borderRadius(8)
          .backgroundColor('#232733')
          .fontColor('#C9CFDB')
          .onClick(() => {
            this.devOpen = false
          })
      }
      .width('100%')
      .height(44)
      .padding({ left: 18, right: 18 })
      .backgroundColor('#1A1E27')

      Scroll() {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Button('单片段').height(32).fontSize(11).onClick(() => this.reopenDemo(0))
              Button('多轨').height(32).fontSize(11).onClick(() => this.reopenDemo(1))
              Button('特效').height(32).fontSize(11).onClick(() => this.reopenDemo(2))
              Button('擦除').height(32).fontSize(11).onClick(() => this.reopenDemo(3))
              Button('有声').height(32).fontSize(11).onClick(() => this.reopenDemo(4))
              Button('导出片').height(32).fontSize(11).onClick(() => this.reopenDemo(5))
              Button('静音片').height(32).fontSize(11).onClick(() => this.reopenDemo(6))
              Button('HDR 10-bit').height(32).fontSize(11).onClick(() => this.reopenDemo(7))
              Button('长片120s').height(32).fontSize(11).onClick(() => this.reopenDemo(8))
              Button('三段120s').height(32).fontSize(11).onClick(() => this.reopenDemo(9))
            }
            .width('100%')

            Row({ space: 8 }) {
              Button('HDR+有声').height(32).fontSize(11).onClick(() => this.reopenDemo(10))
              Button('HDR+20s').height(32).fontSize(11).onClick(() => this.reopenDemo(11))
              Button('混分辨率').height(32).fontSize(11).onClick(() => this.reopenDemo(12))
              Button('非零起点').height(32).fontSize(11).onClick(() => this.reopenDemo(13))
              Button('4K 源').height(32).fontSize(11).onClick(() => this.reopenDemo(14))
              Button('4K HDR').height(32).fontSize(11).onClick(() => this.reopenDemo(15))
              Button(this.hdrDeep ? 'HDR 深帧' : 'HDR 8bit').height(32).fontSize(11).onClick(() => this.toggleHdrDeep())
              Text(this.modeLabel()).fontSize(11).fontColor('#0A7F5A')
            }
            .width('100%')

            Row({ space: 8 }) {
              Button(this.surfaceLabel()).height(32).fontSize(11).onClick(() => this.toggleSurface())
              Button(this.useHardware ? '强制软解' : '切自动').height(32).fontSize(11)
                .onClick(() => this.reopen(!this.useHardware, this.useCompositor))
              Button(this.useCompositor ? '切直传' : '切合成器').height(32).fontSize(11)
                .onClick(() => this.reopen(this.useHardware, !this.useCompositor))
              Button(this.proxyLabel()).height(32).fontSize(11).onClick(() => this.toggleDeepProxy())
              Button(this.dropLate ? '丢帧开' : '丢帧关').height(32).fontSize(11).onClick(() => this.toggleDropLate())
              Button('跳4.5s').height(32).fontSize(11).onClick(() => concatNative.previewSeek(4500))
              Button('跳5.2s').height(32).fontSize(11).onClick(() => concatNative.previewSeek(5200))
              Button('跳118s').height(32).fontSize(11).onClick(() => concatNative.previewSeek(118000))
              Button('跳238s').height(32).fontSize(11).onClick(() => concatNative.previewSeek(238000))
              Button('跳358s').height(32).fontSize(11).onClick(() => concatNative.previewSeek(358000))
              Text(this.surfaceTag).fontSize(10).fontColor('#5B6270')
            }
            .width('100%')

            Text(this.detailText).fontSize(11).fontColor('#8C93A3').width('100%')
            Text(this.videoText).fontSize(11).fontColor('#A78BFA').width('100%')
            Text(this.audioText).fontSize(11).fontColor('#60A5FA').width('100%')
            Text(this.trialText).fontSize(11).fontColor('#E0A458').width('100%')
            Text(this.traceText).fontSize(10).fontColor('#6B7280').width('100%')
            Text(this.composeTrace).fontSize(10).fontColor('#0A7F5A').width('100%')
            Text('AGPL-3.0-or-later · engine = jub0t/Concat 移植 · Kirin 9020')
              .fontSize(10)
              .fontColor('#4E5563')
              .width('100%')
          }
        .width('100%')
        .padding({ left: 18, right: 18, top: 10, bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .width('100%')
    }
    .width('100%')
    .height(320)
    .backgroundColor('#101318')
    .borderRadius({ topLeft: 14, topRight: 14 })
    .shadow({ radius: 24, color: '#000000AA', offsetY: -4 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.headerBar()
        Row() {
          this.previewPane()
          this.sidePane()
        }
        .width('100%')
        .layoutWeight(1)

        this.timelinePane()
        this.devPanel()
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#12141A')

      if (this.devOpen) {
        this.devSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#12141A')
  }
}
