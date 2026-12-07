// Phase 1 真机验证页：probe + render 切片直驱 concat 引擎。
// AGPL-3.0-or-later。导出文件落在应用沙箱 files/out.mp4。
import concatNative, { MediaSummary, RenderStats } from 'libconcat_harmony.so'
import { fileIo as fs } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'

// NAPI 抛出的 JS Error 其 message 不可枚举，JSON.stringify 会得到 "{}"——
// 必须显式取 name/message/code。
function errText(err: BusinessError | Error | string): string {
  if (typeof err === 'string') {
    return err
  }
  // BusinessError 已含 message/name/stack（arkts 禁交叉类型，不能写 Error & BusinessError）
  const e = err as BusinessError
  const parts = [e.message ?? '', e.code !== undefined ? `code=${e.code}` : '', e.stack ?? '']
  const joined = parts.filter((p) => p && p.length > 0).join(' | ')
  return joined.length > 0 ? joined : JSON.stringify(err)
}

@Entry
@Component
struct Index {
  @State message: string = 'Concat 引擎 · 鸿蒙移植验证'
  @State probeResult: string = ''
  @State renderResult: string = ''
  @State busy: boolean = false

  private sandboxVideoPath(context: Context): string {
    return `${context.filesDir}/bbb.mp4`
  }

  // rawfile 的测试视频拷进沙箱（引擎按路径读文件，与上游解码器一致）
  private prepareVideo(context: Context): Promise<string> {
    const target = this.sandboxVideoPath(context)
    return new Promise((resolve, reject) => {
      context.resourceManager.getRawFileContent('bbb.mp4')
        .then((data: Uint8Array) => {
          const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
          fs.writeSync(file.fd, data.buffer as ArrayBuffer)
          fs.closeSync(file)
          resolve(target)
        })
        .catch((err: BusinessError) => reject(err))
    })
  }

  private runProbe(context: Context): void {
    this.busy = true
    this.probeResult = 'probe…'
    this.prepareVideo(context)
      .then((path: string) => {
        const info: MediaSummary = concatNative.probeMedia(path)
        this.probeResult =
          `codec=${info.codec}  ${info.width}x${info.height}  ` +
          `${info.frameRate.toFixed(2)}fps  ${(info.durationMs / 1000).toFixed(1)}s`
        this.busy = false
      })
      .catch((err: BusinessError) => {
        this.probeResult = `probe 失败: ${errText(err)}`
        this.busy = false
      })
  }

  private async runRender(context: Context): Promise<void> {
    this.busy = true
    this.renderResult = 'render…'
    try {
      const path = await this.prepareVideo(context)
      const out = `${context.filesDir}/out.mp4`
      const stats: RenderStats = await concatNative.renderClip(path, out, 90, 15)
      this.renderResult =
        `encoder=${stats.encoder}  ${stats.frames}帧 ${stats.width}x${stats.height}\n` +
        `耗时 ${(stats.elapsedMs / 1000).toFixed(2)}s（${(stats.elapsedMs / stats.frames).toFixed(1)} ms/帧）\n` +
        `输出 ${(stats.outputBytes / 1024).toFixed(0)} KB → ${stats.output}`
    } catch (err) {
      this.renderResult = `render 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  build() {
    Column({ space: 16 }) {
      Text(this.message).fontSize(22).fontWeight(FontWeight.Bold)

      Button('1 · Probe 测试视频')
        .width('80%').height(44)
        .enabled(!this.busy)
        .onClick(() => this.runProbe(getContext(this)))
      Text(this.probeResult).fontSize(14).width('88%')

      Button('2 · Render 90 帧（解码→GPU合成→编码）')
        .width('80%').height(44)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRender(getContext(this))
        })
      Text(this.renderResult).fontSize(14).width('88%')

      Text('AGPL-3.0-or-later · engine = jub0t/Concat 移植')
        .fontSize(11).fontColor('#888')
    }
    .width('100%').height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
