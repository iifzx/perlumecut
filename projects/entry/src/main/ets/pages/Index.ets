// Phase 2 真机基准页：OH_AVCodec 硬编/硬解能力枚举 + 软/硬路径分段计时。
// AGPL-3.0-or-later。基准产物落在应用沙箱 files/，数据同步进 hilog
// （`hdc shell hilog | grep ConcutHarmony`），docs/06 留痕用。
import concatNative, { MediaSummary, RenderStats, CodecCapability, DecodeStats, DecodeCompareStats, AudioRenderStats, AacBenchStats, HdrDecodeStats, DepthEncodeStats, InputBenchStats } from 'libconcat_harmony.so'
import { fileIo as fs } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'

// NAPI 抛出的 JS Error 其 message 不可枚举，JSON.stringify 会得到 "{}"——
// 必须显式取 name/message/code。
function errText(err: BusinessError | Error | string): string {
  if (typeof err === 'string') {
    return err
  }
  // BusinessError 已含 message/name/stack（arkts 禁交集类型，不能写 Error 交叉 BusinessError）
  const e = err as BusinessError
  const parts = [e.message ?? '', e.code !== undefined ? `code=${e.code}` : '', e.stack ?? '']
  const joined = parts.filter((p) => p && p.length > 0).join(' | ')
  return joined.length > 0 ? joined : JSON.stringify(err)
}

@Entry
@Component
struct Index {
  @State message: string = 'PerlumeCut 引擎 · Phase 3 基准 v61'
  @State probeResult: string = ''
  @State renderResult: string = ''
  @State benchResult: string = ''
  @State capResult: string = ''
  @State probeOpenResult: string = ''
  @State encoderProbeResult: string = ''
  @State pushProbeResult: string = ''
  @State pushBenchResult: string = ''
  @State rateResult: string = ''
  @State depthResult: string = ''
  @State inputBenchResult: string = ''
  @State surfaceResult: string = ''
  @State surface10Result: string = ''
  @State directResult: string = ''
  @State vulkanResult: string = ''
  @State vulkanSurfaceResult: string = ''
  @State audioResult: string = ''
  @State hdrResult: string = ''
  // 导出带不带音轨（docs/13）。默认带；关掉即静音对照，文件加 -mute。
  @State exportAudio: boolean = true
  @State saverMode: boolean = false
  @State busy: boolean = false

  private sandboxVideoPath(context: Context): string {
    return `${context.filesDir}/bbb.mp4`
  }

  // rawfile 拷进沙箱（引擎按路径读文件，与上游解码器一致）。已存在则复用：
  // tone-b 是 10s 音轨，重复拷贝会白占时间。
  private prepareRaw(context: Context, raw: string, target: string): Promise<string> {
    if (fs.accessSync(target)) {
      return Promise.resolve(target)
    }
    return new Promise((resolve, reject) => {
      context.resourceManager.getRawFileContent(raw)
        .then((data: Uint8Array) => {
          const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
          fs.writeSync(file.fd, data.buffer as ArrayBuffer)
          fs.closeSync(file)
          resolve(target)
        })
        .catch((err: BusinessError) => reject(err))
    })
  }

  private prepareVideo(context: Context): Promise<string> {
    return this.prepareRaw(context, 'bbb.mp4', this.sandboxVideoPath(context))
  }

  private prepareAudio(context: Context): Promise<string> {
    return this.prepareRaw(context, 'tone-b.mp4', `${context.filesDir}/audio-tone.mp4`)
  }

  private runProbe(context: Context): void {
    this.busy = true
    this.probeResult = 'probe…'
    this.prepareVideo(context)
      .then((path: string) => {
        const info: MediaSummary = concatNative.probeMedia(path)
        this.probeResult =
          `codec=${info.codec} ${info.width}x${info.height} ` +
          `fr=${info.frameRate} dur=${info.durationMs}`
        this.busy = false
      })
      .catch((err: BusinessError) => {
        this.probeResult = `probe 失败: ${errText(err)}`
        this.busy = false
      })
  }

  // OH_AVCodec 硬编/硬解能力枚举（4K 尺寸，纯查询不开编码器）
  private runCapability(context: Context): void {
    this.busy = true
    this.benchResult = 'capability…'
    try {
      const cap: CodecCapability = concatNative.codecCapability(3840, 2160)
      this.benchResult =
        `4K 硬编 h264=${cap.encodeH264} hevc=${cap.encodeHevc} · 硬解 h264=${cap.decodeH264} hevc=${cap.decodeHevc} · ${cap.encoderName} x${cap.maxInstances}`
    } catch (err) {
      this.benchResult = `capability 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 解码器开箱探针（docs/19）：预览的 open 把失败压成 Option，这里逐步
  // 报 create/configure/start 的错误码，定位"4K 为什么没走硬解"。
  private runDecoderProbe(context: Context): void {
    this.busy = true
    this.probeOpenResult = '开箱探针…'
    try {
      const probe: string = concatNative.decoderProbe()
      const path = `${context.filesDir}/decoder-probe.txt`
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, probe)
      fs.closeSync(file)
      this.probeOpenResult = probe.split('\n').filter((line) => line.length > 0).slice(0, 16).join('\n')
    } catch (err) {
      this.probeOpenResult = `开箱探针失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 能力全枚举（docs/19）：把 GetCapabilityByCategory 只给一个实例的问题
  // 摊开成"每个 MIME 的所有实例"，落文件方便 hdc recv。
  private runCapabilityDump(context: Context): void {
    this.busy = true
    this.capResult = '能力全枚举…'
    try {
      const dump: string = concatNative.capabilityDump()
      const path = `${context.filesDir}/capability-dump.txt`
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, dump)
      fs.closeSync(file)
      const lines = dump.split('\n')
      const head = lines.filter((line) => line.startsWith('[') || line.startsWith('#') || line.startsWith('    探针'))
      this.capResult = `${head.slice(0, 12).join('\n')}\n… 全文 ${lines.length} 行 → capability-dump.txt`
    } catch (err) {
      this.capResult = `能力全枚举失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 渲染基准：codec + 输出尺寸 + 帧数，分段计时（解码/合成/编码）
  private async runBench(
    context: Context,
    name: string,
    codec: string,
    frames: number,
    scaleW: number,
    scaleH: number,
  ): Promise<void> {
    this.busy = true
    this.renderResult = `${name}…`
    try {
      const path = await this.prepareVideo(context)
      const out = `${context.filesDir}/${name}.mp4`
      const stats: RenderStats =
        await concatNative.renderClip(path, out, frames, 15, codec, scaleW, scaleH)
      const perFrame = (stats.elapsedMs / stats.frames).toFixed(1)
      this.renderResult =
        `[${name}] ${stats.encoder} hw=${stats.hardware} ${stats.frames}帧 ${stats.width}x${stats.height} ${(stats.outputBytes / 1024).toFixed(0)}KB\n` +
        `总 ${stats.elapsedMs.toFixed(0)}ms（${perFrame} ms/帧）| 解 ${stats.decodeMs.toFixed(0)} 合 ${stats.compositeMs.toFixed(0)} 编 ${stats.encodeMs.toFixed(0)} ms`
    } catch (err) {
      this.renderResult = `[${name}] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 解码基准：对已渲染的 1080p/4K H.264 文件，硬解/软解各跑一遍
  private async runDecodeBench(
    context: Context,
    hardware: boolean,
    fileName: string = 'bench-1080p-h264.mp4',
    frames: number = 300,
    tagFull: string = '1080p',
  ): Promise<void> {
    this.busy = true
    const tag = hardware ? '硬解' : '软解'
    this.benchResult = `${tag}…`
    try {
      const full = `${context.filesDir}/${fileName}`
      let input = full
      let tagName = tagFull
      if (!fs.accessSync(full)) {
        input = `${context.filesDir}/bbb.mp4`
        tagName = '360p'
      }
      const stats: DecodeStats = await concatNative.decodeBench(input, frames, hardware)
      let summary =
        `[${tagName} ${tag}] decoder=${stats.decoder} hw=${stats.hardware} ` +
        `${stats.frames}帧 ${stats.elapsedMs.toFixed(0)}ms（${stats.perFrameMs.toFixed(2)} ms/帧）`
      if (stats.trace.length > 0) {
        summary = summary + '\n' + stats.trace
      }
      this.benchResult = summary
    } catch (err) {
      this.benchResult = `[${tag}] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 硬解 vs 软解像素校验：色度平面偏移只有像素比对能抓到（docs/07 §四.5）
  private async runCompare(
    context: Context,
    frames: number,
    fileName: string = 'bench-1080p-h264.mp4',
    tagName: string = '1080p',
  ): Promise<void> {
    this.busy = true
    this.benchResult = '像素校验…'
    try {
      const full = `${context.filesDir}/${fileName}`
      let input = full
      let tag = tagName
      if (!fs.accessSync(full)) {
        input = `${context.filesDir}/bbb.mp4`
        tag = '360p'
      }
      const stats: DecodeCompareStats = await concatNative.decodeCompare(input, frames)
      this.benchResult =
        `[${tag} 像素校验] 硬=${stats.hardDecoder} 软=${stats.softDecoder} ${stats.frames}帧 ` +
        `${stats.width}x${stats.height} · 均值 ${stats.meanDiff.toFixed(2)} 最大 ${stats.maxDiff.toFixed(0)} ` +
        `>24占比 ${stats.largePct.toFixed(2)}%\n` +
        `硬 ${stats.hardMs.toFixed(0)}ms / 软 ${stats.softMs.toFixed(0)}ms · ${stats.note}`
      if (stats.trace.length > 0) {
        this.benchResult = this.benchResult + '\n' + stats.trace
      }
    } catch (err) {
      this.benchResult = `[像素校验] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // HEVC 1080p 硬/软对照：同一个文件顺序跑两遍（P0-1 的策略依据是
  // 「芯片只接它更快的流」，HEVC 是 8-bit H.264 之外唯一能走的 8-bit 硬解）。
  private async runHevcPair(context: Context): Promise<void> {
    this.busy = true
    this.benchResult = 'HEVC 1080p 硬/软对照…'
    try {
      const full = `${context.filesDir}/bench-1080p-hevc.mp4`
      let input = full
      let tag = '1080p HEVC'
      if (!fs.accessSync(full)) {
        input = `${context.filesDir}/bbb.mp4`
        tag = '360p'
      }
      const hard: DecodeStats = await concatNative.decodeBench(input, 300, true)
      const soft: DecodeStats = await concatNative.decodeBench(input, 300, false)
      this.benchResult =
        `[${tag} 硬/软] 硬=${hard.decoder} hw=${hard.hardware} ${hard.frames}帧 ` +
        `${hard.elapsedMs.toFixed(0)}ms（${hard.perFrameMs.toFixed(2)} ms/帧）\n` +
        `软=${soft.decoder} hw=${soft.hardware} ${soft.frames}帧 ` +
        `${soft.elapsedMs.toFixed(0)}ms（${soft.perFrameMs.toFixed(2)} ms/帧）`
      if (hard.trace.length > 0) {
        this.benchResult = this.benchResult + '\n' + hard.trace
      }
    } catch (err) {
      this.benchResult = `[HEVC 硬/软] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // AAC 编码器对照（docs/12）：同一段 10s 音轨，平台编码器 vs FFmpeg 原生；
  // 用 1.000s 点击测平台预读，并把测到的值写进进程（之后的导出都用它）。
  private async runAacBench(context: Context): Promise<void> {
    this.busy = true
    this.audioResult = 'AAC 对照…'
    try {
      const tone = await this.prepareAudio(context)
      const stats: AacBenchStats = await concatNative.audioAacBench(tone, context.filesDir)
      this.audioResult =
        `[AAC 对照] 平台 ${stats.platformEncoder} hw=${stats.platformHardware} ` +
        `${stats.platformMixMs.toFixed(0)}ms（编码 ${stats.platformEncodeMs.toFixed(0)}）` +
        ` ${(stats.platformBytes / 1024).toFixed(0)}KB ${stats.platformPackets}包` +
        `${stats.platformAdts ? ' ADTS' : ''} 预读 ${stats.platformDelayMs.toFixed(1)}ms\n` +
        `回读 ${(stats.platformDurationMs / 1000).toFixed(3)}s 峰值 ${stats.platformPeak.toFixed(3)} ` +
        `RMS ${stats.platformRmsDbfs.toFixed(1)}dBFS ` +
        `码率 ${stats.platformKbps.toFixed(0)}kbps\n` +
        `FFmpeg aac ${stats.ffmpegMixMs.toFixed(0)}ms ${(stats.ffmpegBytes / 1024).toFixed(0)}KB ` +
        `${stats.ffmpegPackets}包 回读 ${(stats.ffmpegDurationMs / 1000).toFixed(3)}s ` +
        `峰值 ${stats.ffmpegPeak.toFixed(3)} RMS ${stats.ffmpegRmsDbfs.toFixed(1)}dBFS ` +
        `码率 ${stats.ffmpegKbps.toFixed(0)}kbps（目标 ${stats.ffmpegTargetKbps.toFixed(0)}）\n` +
        `5s 噪声：平台 ${stats.noisePlatformKbps.toFixed(0)}kbps / FFmpeg ${stats.noiseFfmpegKbps.toFixed(0)}kbps\n` +
        stats.note
    } catch (err) {
      this.audioResult = `[AAC 对照] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 带音频导出（docs/12）：视频 1080p H.264 300 帧 + 10s 音轨 → AAC → 封装；
  // `audioEncoder` 传 "ffmpeg" 走软件编码对照，`exportAudio` 关则只渲视频。
  private async runAudioExport(context: Context, name: string, audioEncoder: string,
    decodeAhead: boolean = false): Promise<void> {
    this.busy = true
    const withAudio = this.exportAudio
    this.audioResult = `${name}${withAudio ? '' : '-mute'}…`
    try {
      const video = await this.prepareVideo(context)
      const audio = await this.prepareAudio(context)
      const out = `${context.filesDir}/${name}${withAudio ? '' : '-mute'}.mp4`
      const stats: AudioRenderStats =
        await concatNative.renderClipWithAudio(video, audio, out, 300, 15, 'h264', 1920, 1080, audioEncoder, withAudio,
          decodeAhead)
      this.audioResult =
        `[${name}${withAudio ? '' : '-mute'}] ${stats.encoder} hw=${stats.hardware} ${stats.frames}帧 ${stats.width}x${stats.height} ` +
        `${(stats.outputBytes / 1024).toFixed(0)}KB\n` +
        `总 ${(stats.elapsedMs / 1000).toFixed(2)}s | 解 ${stats.decodeMs.toFixed(0)} 合 ${stats.compositeMs.toFixed(0)} ` +
        `编 ${stats.encodeMs.toFixed(0)} ms | 混音 ${stats.audioMixMs.toFixed(0)}ms` +
        `（编码 ${stats.audioEncodeMs.toFixed(0)}）封装 ${stats.muxMs.toFixed(0)}ms\n` +
        `音频 ${stats.audioEncoder} hw=${stats.audioHardware} ${stats.audioCodec} ` +
        `${stats.audioChannels}ch ${stats.audioRate}Hz ${(stats.audioBytes / 1024).toFixed(0)}KB ` +
        `${stats.audioPackets}包 预读 ${stats.audioDelayMs.toFixed(1)}ms\n` +
        `回读 ${(stats.audioDurationMs / 1000).toFixed(3)}s / ${stats.audioSamples} 样本 ` +
        `峰值 ${stats.audioPeak.toFixed(3)} RMS ${stats.audioRmsDbfs.toFixed(1)}dBFS\n` +
        stats.note
    } catch (err) {
      this.audioResult = `[${name}] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 10-bit / HDR 解码评估（docs/13）：平台解码器的 profile 与输出格式清单，
  // 再把 10-bit HEVC 直通芯片量 RGBA1010102 / NV12 两路的速度。
  private async runHdrBench(context: Context): Promise<void> {
    this.busy = true
    this.hdrResult = '10-bit 解码评估…'
    try {
      // 10-bit HEVC Main10 HDR10 样片（5s 1080p30，libx265 生成），随
      // rawfile 进包再拷进沙箱：沙箱外 hdc 写不进去（shell 无权限）。
      const path = await this.prepareRaw(context, 'hdr10-1080p.mp4', `${context.filesDir}/hdr10-1080p.mp4`)
      const stats: HdrDecodeStats = await concatNative.decodeHdrBench(path, 60)
      this.hdrResult =
        `[10-bit] HEVC profile ${stats.hevcProfiles} → 输出 ${stats.hevcPixelFormats}\n` +
        `H.264 profile ${stats.h264Profiles} → 输出 ${stats.h264PixelFormats}\n` +
        `RGBA1010102 ${stats.rgbaOk ? 'OK' : 'FAIL'} ${stats.rgbaFrames}帧 ` +
        `${stats.rgbaPerFrameMs.toFixed(2)} ms/帧 每帧 ${(stats.rgbaBytes / 1024).toFixed(0)}KB\n` +
        `${stats.rgbaNote}\n` +
        `NV12 ${stats.nv12Ok ? 'OK' : 'FAIL'} ${stats.nv12Frames}帧 ` +
        `${stats.nv12PerFrameMs.toFixed(2)} ms/帧 每帧 ${(stats.nv12Bytes / 1024).toFixed(0)}KB\n` +
        `${stats.nv12Note}\n` +
        `${stats.width}x${stats.height} · ${stats.note}`
    } catch (err) {
      this.hdrResult = `[10-bit] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 10-bit 软解基准（docs/13）：同一段 Main10 流走 CPU，和 17 的芯片
  // 直通数对照——10-bit 目前在 `takes` 门外，主线预览只走软解。
  private async runHdrSoft(context: Context): Promise<void> {
    this.busy = true
    // 先留住 17 写下的能力/实测段：下面这行占位会把它覆盖掉。
    const previous = this.hdrResult
    this.hdrResult = '10-bit 软解…'
    try {
      const path = await this.prepareRaw(context, 'hdr10-1080p.mp4', `${context.filesDir}/hdr10-1080p.mp4`)
      const stats: DecodeStats = await concatNative.decodeBench(path, 60, false)
      const line =
        `[10-bit 软解] decoder=${stats.decoder} hw=${stats.hardware} ` +
        `${stats.frames}帧 ${stats.elapsedMs.toFixed(0)}ms（${stats.perFrameMs.toFixed(2)} ms/帧）`
      // 能力/实测那一段留着：两段同屏才看得出「芯片快 12 倍但没有 10-bit
      // 出口；CPU 有 10-bit 但 1080p 跑不满 30fps」。
      this.hdrResult = previous.startsWith('[10-bit]') ? `${previous}\n${line}` : line
    } catch (err) {
      this.hdrResult = `[10-bit 软解] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 码率控制（docs/20）：4K 源原尺寸解码 → GPU 合成 → 4K H.264 硬编，只改
  // 目标码率与速率模式；kbps=0 即引擎默认（CRF 推算的 VBR）。实测码率按
  // 输出字节/时长算，和目标同屏才看得出码率控制落不落实。
  private async runRateBench(
    context: Context,
    name: string,
    kbps: number,
    cbr: boolean,
    width: number = 3840,
    height: number = 2160,
  ): Promise<void> {
    this.busy = true
    this.rateResult = `${name}…`
    try {
      const path = await this.prepareRaw(context, 'bench-4k-h264.mp4', `${context.filesDir}/src-4k-h264.mp4`)
      const out = `${context.filesDir}/${name}.mp4`
      const stats: RenderStats =
        await concatNative.renderClipRate(path, out, 120, 15, 'h264', width, height, kbps, cbr)
      const seconds = stats.frames / 30
      const measuredKbps = seconds > 0 ? stats.outputBytes * 8 / seconds / 1000 : 0
      const target = kbps > 0 ? `${(kbps / 1000).toFixed(0)}Mbps ${cbr ? 'CBR' : 'VBR'}` : '默认 VBR'
      const line =
        `[${name}] ${stats.encoder} hw=${stats.hardware} path=${stats.path} ${stats.frames}帧 ${stats.width}x${stats.height}\n` +
        `目标 ${target} → 实测 ${(measuredKbps / 1000).toFixed(2)}Mbps ` +
        `落盘 ${(stats.outputBytes / 1024 / 1024).toFixed(1)}MB\n` +
        `总 ${stats.elapsedMs.toFixed(0)}ms | 解 ${stats.decodeMs.toFixed(0)} ` +
        `合 ${stats.compositeMs.toFixed(0)}（提 ${stats.compositeSubmitMs.toFixed(0)} 等 ${stats.compositeWaitMs.toFixed(0)}｜` +
        `询 ${stats.compositePollMs.toFixed(0)} 拷 ${stats.compositeCopyMs.toFixed(0)}｜槽 ${stats.compositeSlotMs.toFixed(0)}+${stats.compositeSlotNativeMs.toFixed(0)}｜传 ${stats.uploadMs.toFixed(0)} 域 ${stats.scopeMs.toFixed(0)}） 编 ${stats.encodeMs.toFixed(0)}ms`
      this.rateResult = line
      const file = fs.openSync(`${context.filesDir}/rate-${name}.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    } catch (err) {
      this.rateResult = `[${name}] 失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 合成/输入口 A/B（docs/21）：同一条管线，只换 `planar`（GPU 直接出
  // NV12 对旧的 RGBA 读回 + swscale）与 `inputFormat`（"rgba" 直喂编码器）。
  private async runRateEx(
    context: Context,
    name: string,
    kbps: number,
    cbr: boolean,
    codec: string,
    planar: boolean,
    inputFormat: string,
  ): Promise<void> {
    this.busy = true
    this.rateResult = `${name}…`
    try {
      const path = await this.prepareRaw(context, 'bench-4k-h264.mp4', `${context.filesDir}/src-4k-h264.mp4`)
      const out = `${context.filesDir}/${name}.mp4`
      const stats: RenderStats =
        await concatNative.renderClipEx(path, out, 120, 15, codec, 3840, 2160, kbps, cbr, planar, inputFormat)
      const seconds = stats.frames / 30
      const measuredKbps = seconds > 0 ? stats.outputBytes * 8 / seconds / 1000 : 0
      const target = kbps > 0 ? `${(kbps / 1000).toFixed(0)}Mbps ${cbr ? 'CBR' : 'VBR'}` : '默认 VBR'
      const line =
        `[${name}] ${stats.encoder} hw=${stats.hardware} path=${stats.path} ${stats.frames}帧 ${stats.width}x${stats.height}\n` +
        `目标 ${target} → 实测 ${(measuredKbps / 1000).toFixed(2)}Mbps ` +
        `落盘 ${(stats.outputBytes / 1024 / 1024).toFixed(1)}MB\n` +
        `总 ${stats.elapsedMs.toFixed(0)}ms | 解 ${stats.decodeMs.toFixed(0)} ` +
        `合 ${stats.compositeMs.toFixed(0)}（提 ${stats.compositeSubmitMs.toFixed(0)} 等 ${stats.compositeWaitMs.toFixed(0)}｜` +
        `询 ${stats.compositePollMs.toFixed(0)} 拷 ${stats.compositeCopyMs.toFixed(0)}｜槽 ${stats.compositeSlotMs.toFixed(0)}+${stats.compositeSlotNativeMs.toFixed(0)}｜传 ${stats.uploadMs.toFixed(0)} 域 ${stats.scopeMs.toFixed(0)}） 编 ${stats.encodeMs.toFixed(0)}ms`
      this.rateResult = line
      const file = fs.openSync(`${context.filesDir}/rate-${name}.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    } catch (err) {
      const line = `[${name}] 失败: ${errText(err as BusinessError)}`
      this.rateResult = line
      const file = fs.openSync(`${context.filesDir}/rate-${name}.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    }
    this.busy = false
  }

  // 读回直写编码器输入缓冲（docs/24）：与 20 号同一条 4K GPU NV12 管线，
  // 唯一的差别是读回那一步——映射出来的行直接写进 OH 输入缓冲，不再先攒
  // 一个 12.4MB 的 Vec。两号并排跑，才是同一台机器上的 A/B。
  private async runRateDirect(
    context: Context,
    name: string,
    kbps: number,
    cbr: boolean,
    width: number = 3840,
    height: number = 2160,
    external: boolean = false,
    pipeline: boolean = true,
    nv12: boolean = false,
    autoRoute: boolean = false,
    drainEvery: number = 4,
    forceCompute: boolean = false,
    decodeAhead: boolean = false,
    hashInput: boolean = false,
    tailPace: number = 0,
    quality: number = 0,
    srcName: string = '',
  ): Promise<void> {
    this.busy = true
    this.directResult = `${name}…`
    try {
      // srcName 非空时直接读 filesDir 下已有的素材（外部复杂度素材用，不复制 raw）。
      const path = srcName.length > 0
        ? `${context.filesDir}/${srcName}`
        : await this.prepareRaw(context, 'bench-4k-h264.mp4', `${context.filesDir}/src-4k-h264.mp4`)
      const out = `${context.filesDir}/${name}.mp4`
      const stats: RenderStats = autoRoute
        ? await concatNative.renderClipAuto(path, out, 120, 15, 'h264', width, height, kbps, cbr, pipeline,
          drainEvery, forceCompute, decodeAhead, hashInput, tailPace, quality)
        : external
          ? (nv12
            ? await concatNative.renderClipExternalNv12(path, out, 120, 15, 'h264', width, height, kbps, cbr, pipeline, drainEvery)
            : await concatNative.renderClipExternal(path, out, 120, 15, 'h264', width, height, kbps, cbr, pipeline))
          : await concatNative.renderClipDirect(path, out, 120, 15, 'h264', width, height, kbps, cbr)
      const seconds = stats.frames / 30
      const measuredKbps = seconds > 0 ? stats.outputBytes * 8 / seconds / 1000 : 0
      const qualityLabel = quality > 0 ? `CQ ${quality}` :
        (quality === -1 ? 'CQ min' : (quality === -2 ? 'CQ mid' : 'CQ max'))
      const target = quality !== 0 ? qualityLabel :
        (kbps > 0 ? `${(kbps / 1000).toFixed(0)}Mbps ${cbr ? 'CBR' : 'VBR'}` : '默认 VBR')
      const line =
        `[${name}] ${stats.encoder} hw=${stats.hardware} path=${stats.path} ${stats.frames}帧 ${stats.width}x${stats.height}\n` +
        `目标 ${target} → 实测 ${(measuredKbps / 1000).toFixed(2)}Mbps ` +
        `落盘 ${(stats.outputBytes / 1024 / 1024).toFixed(1)}MB\n` +
        `总 ${stats.elapsedMs.toFixed(0)}ms | 解 ${stats.decodeMs.toFixed(0)} ` +
        `合 ${stats.compositeMs.toFixed(0)}（提 ${stats.compositeSubmitMs.toFixed(0)} 等 ${stats.compositeWaitMs.toFixed(0)}｜` +
        `询 ${stats.compositePollMs.toFixed(0)} 拷 ${stats.compositeCopyMs.toFixed(0)}｜槽 ${stats.compositeSlotMs.toFixed(0)}+${stats.compositeSlotNativeMs.toFixed(0)}｜传 ${stats.uploadMs.toFixed(0)} 域 ${stats.scopeMs.toFixed(0)}） 编 ${stats.encodeMs.toFixed(0)}ms`
      this.directResult = line
      const file = fs.openSync(`${context.filesDir}/rate-${name}.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    } catch (err) {
      const line = `[${name}] 失败: ${errText(err as BusinessError)}`
      this.directResult = line
      const file = fs.openSync(`${context.filesDir}/rate-${name}.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    }
    this.busy = false
  }

  // 外部 NV12 槽输出读取 A/B（docs/31）：同样推画面字节，只比较每帧 drain
  // 与每 4 帧批量 drain；54 先旧后新，55 交换顺序控制趟次/热态。
  private async runNv12PushBench(context: Context): Promise<void> {
    this.busy = true
    this.pushBenchResult = 'NV12 drain A/B…'
    try {
      const baseline: string = await concatNative.nv12PushBench(context.filesDir, 120, false, 1)
      const batched: string = await concatNative.nv12PushBench(context.filesDir, 120, false, 4)
      const tail = (text: string): string => text.split('\n').filter((line) => line.length > 0).slice(-5).join('\n')
      this.pushBenchResult = `每帧 drain：\n${tail(baseline)}\n\n每 4 帧 drain：\n${tail(batched)}`
    } catch (err) {
      this.pushBenchResult = `拆账失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  private async runNv12PushBenchSwapped(context: Context): Promise<void> {
    this.busy = true
    this.pushBenchResult = 'NV12 drain A/B（批量→每帧）…'
    try {
      const batched: string = await concatNative.nv12PushBench(context.filesDir, 120, false, 4)
      const baseline: string = await concatNative.nv12PushBench(context.filesDir, 120, false, 1)
      const tail = (text: string): string => text.split('\n').filter((line) => line.length > 0).slice(-5).join('\n')
      this.pushBenchResult = `每 4 帧 drain（第一趟）：\n${tail(batched)}\n\n每帧 drain（第二趟）：\n${tail(baseline)}`
    } catch (err) {
      this.pushBenchResult = `拆账失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // Vulkan 扩展探测（docs/24 §二）：第 1 项先问驱动有没有把 OH_NativeBuffer
  // 当外部显存的口子（VK_OHOS_external_memory 一类），再谈 wgpu 能不能接。
  private async runVulkanProbe(context: Context): Promise<void> {
    this.busy = true
    this.vulkanResult = 'Vulkan 扩展探测…'
    try {
      const text: string = concatNative.vulkanExtProbe()
      this.vulkanResult = text
      const file = fs.openSync(`${context.filesDir}/vulkan-ext.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, text)
      fs.closeSync(file)
    } catch (err) {
      this.vulkanResult = `探测失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // surface / input buffer → Vulkan 导入（docs/25、docs/25 §九）：35 整幅写，
  // 36 只导入，37 局部写，38/39 external-memory，40 DeviceWaitIdle，
  // 41 输入 buffer，42 导入期间持续持有 native-buffer 引用；43 与 42 精确
  // 只差引用生命周期，用于判断崩溃是否由引用提前释放造成。
  private async runVulkanSurfaceProbe(context: Context, probeId: number): Promise<void> {
    this.busy = true
    this.vulkanSurfaceResult = `探针 ${probeId}：surface / input buffer → Vulkan…`
    try {
      const text: string = concatNative.vulkanSurfaceProbe(context.filesDir, probeId !== 36, probeId)
      const lines = text.split('\n').filter((line) => line.length > 0)
      this.vulkanSurfaceResult = lines.join('\n')
      const file = fs.openSync(`${context.filesDir}/vulkan-surface-${probeId}.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, text)
      fs.closeSync(file)
    } catch (err) {
      this.vulkanSurfaceResult = `探测失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  private async runWgpuInputProbe(context: Context): Promise<void> {
    this.busy = true
    this.vulkanSurfaceResult = 'wgpu 合成 → Vulkan 外部纹理 → OH 输入 buffer…'
    try {
      const text: string = concatNative.wgpuInputProbe(context.filesDir, 12)
      this.vulkanSurfaceResult = text.split('\n').filter((line) => line.length > 0).join('\n')
      const file = fs.openSync(`${context.filesDir}/wgpu-input.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, text)
      fs.closeSync(file)
    } catch (err) {
      this.vulkanSurfaceResult = `探测失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 编码器输入口 A/B（docs/21）：4K 源按 NV12（先 swscale）与 RGBA 直喂各
  // 编一条，回读首帧比色卡 - 通道顺序与转换矩阵一起看。
  private async runInputBench(context: Context): Promise<void> {
    this.busy = true
    this.inputBenchResult = '编码器输入 A/B…'
    try {
      const path = await this.prepareRaw(context, 'bench-4k-h264.mp4', `${context.filesDir}/src-4k-h264.mp4`)
      const stats: InputBenchStats =
        await concatNative.encodeInputBench(path, context.filesDir, 120, 40000, true)
      const lines = stats.report.split('\n').filter((line) => line.length > 0)
      this.inputBenchResult = lines.join('\n')
      const file = fs.openSync(`${context.filesDir}/input-bench.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${stats.report}\n`)
      fs.closeSync(file)
    } catch (err) {
      const line = `[编码器输入 A/B] 失败: ${errText(err as BusinessError)}`
      this.inputBenchResult = line
      const file = fs.openSync(`${context.filesDir}/input-bench.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    }
    this.busy = false
  }

  // 编码器开箱探针（docs/20）：能力表说支持不等于开得起来。avc/hevc ×
  // 1080p/4K × NV12/RGBA/RGBA1010102 逐档 create→configure→start→stop。
  private runEncoderProbe(context: Context): void {
    this.busy = true
    this.encoderProbeResult = '编码器开箱探针…'
    try {
      const probe: string = concatNative.encoderProbe()
      const path = `${context.filesDir}/encoder-probe.txt`
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, probe)
      fs.closeSync(file)
      const lines = probe.split('\n').filter((line) => line.length > 0)
      this.encoderProbeResult = `${lines.slice(0, 24).join('\n')}\n… 全文 ${lines.length} 行 → encoder-probe.txt`
    } catch (err) {
      this.encoderProbeResult = `编码器开箱探针失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 编码器吃数据探针（docs/20）：configure 接受不等于输入口收数据。每档
  // 推三帧合成画面，失败的档位会停在推帧那一步。
  private runEncoderPushProbe(context: Context): void {
    this.busy = true
    this.pushProbeResult = '编码器吃数据探针…'
    try {
      const probe: string = concatNative.encoderPushProbe()
      const path = `${context.filesDir}/encoder-push-probe.txt`
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, probe)
      fs.closeSync(file)
      const lines = probe.split('\n').filter((line) => line.length > 0)
      this.pushProbeResult = `${lines.slice(0, 20).join('\n')}\n… 全文 ${lines.length} 行 → encoder-push-probe.txt`
    } catch (err) {
      this.pushProbeResult = `编码器吃数据探针失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 编码器 surface 输入口（docs/21 §八.1）：configure(SURFACE_FORMAT) →
  // GetSurface → RequestBuffer，读平台实际分配的 BufferHandle
  // format/stride/size；sync 模式再写三帧收包。十位答案在 4K Main10 档。
  private runEncoderSurfaceProbe(context: Context): void {
    this.busy = true
    this.surfaceResult = '编码器 surface 输入口探针…'
    try {
      const probe: string = concatNative.encoderSurfaceProbe()
      const path = `${context.filesDir}/encoder-surface-probe.txt`
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, probe)
      fs.closeSync(file)
      const lines = probe.split('\n').filter((line) => line.length > 0)
      this.surfaceResult = `${lines.slice(0, 26).join('\n')}\n… 全文 ${lines.length} 行 → encoder-surface-probe.txt`
    } catch (err) {
      this.surfaceResult = `编码器 surface 输入口探针失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // surface 十位出口（docs/22）：configure 与 buffer 同口径四档对照，码流
  // 写进 filesDir，桌面 ffprobe / ffmpeg 校验 profile、位深与样本值。
  private runEncoderSurface10bit(context: Context): void {
    this.busy = true
    this.surface10Result = '十位 surface 出口…'
    try {
      const report: string = concatNative.encoderSurface10Bit(context.filesDir)
      const path = `${context.filesDir}/surface-10bit.txt`
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, report)
      fs.closeSync(file)
      const lines = report.split('\n').filter((line) => line.length > 0)
      this.surface10Result = `${lines.slice(0, 30).join('\n')}\n… 全文 ${lines.length} 行 → surface-10bit.txt`
    } catch (err) {
      this.surface10Result = `十位 surface 出口失败: ${errText(err as BusinessError)}`
    }
    this.busy = false
  }

  // 10-bit 编码出口（docs/20）：深帧 RGBA64 打包成 RGBA1010102 喂 HEVC
  // Main 10，不经 P010；从平台解码器回读前两张色卡验证通道顺序。
  private async runDepthEncode(context: Context): Promise<void> {
    this.busy = true
    this.depthResult = '10-bit 编码出口…'
    try {
      const path = await this.prepareRaw(context, 'hdr10-1080p.mp4', `${context.filesDir}/hdr10-1080p.mp4`)
      const out = `${context.filesDir}/depth-10bit.h265`
      const stats: DepthEncodeStats = await concatNative.encode10BitBench(path, out, 60, 20000, true)
      const line =
        `[10-bit 编码] ${stats.width}x${stats.height} ${stats.frames}帧 ` +
        `profile_idc=${stats.profileIdc}（2=Main10）码流 ${(stats.bytes / 1024).toFixed(0)}KB\n` +
        `编码 ${stats.encodePerFrameMs.toFixed(2)} ms/帧（总 ${stats.encodeMs.toFixed(0)}ms）` +
        ` 打包 ${stats.packMs.toFixed(0)}ms 解码 ${stats.decodeMs.toFixed(0)}ms\n` +
        `目标 ${(stats.askedKbps / 1000).toFixed(0)}Mbps → 实测 ${(stats.measuredKbps / 1000).toFixed(2)}Mbps\n` +
        `通道顺序 ${stats.layoutOk ? 'OK' : '异常'}：红 ${stats.redWord} 蓝 ${stats.blueWord}` +
        `（源最大通道 ${stats.sourceMax}）\n` +
        stats.note
      this.depthResult = line
      const file = fs.openSync(`${context.filesDir}/depth-10bit.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    } catch (err) {
      // 失败也落盘（docs/20）：这台机器的 HEVC 编码器收不下 RGBA1010102，
      // 错误原文比屏幕一行更值得留档。
      const line = `[10-bit 编码] 失败: ${errText(err as BusinessError)}`
      this.depthResult = line
      const file = fs.openSync(`${context.filesDir}/depth-10bit.txt`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      fs.writeSync(file.fd, `${line}\n`)
      fs.closeSync(file)
    }
    this.busy = false
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
      Text(this.message).fontSize(22).fontWeight(FontWeight.Bold)

      Button('0 · Probe 测试视频')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => this.runProbe(getContext(this)))
      Text(this.probeResult).fontSize(13).width('88%')

      Button('1 · 能力枚举（OH_AVCodec 4K）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => this.runCapability(getContext(this)))
      Text(this.benchResult).fontSize(13).width('88%')

      Button('1b · 能力全枚举（GetCapabilityList）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => this.runCapabilityDump(getContext(this)))
      Text(this.capResult).fontSize(12).width('88%')

      Button('1c · 解码器开箱探针（4K/1080p × MIME/名字）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => this.runDecoderProbe(getContext(this)))
      Text(this.probeOpenResult).fontSize(12).width('88%')

      Button('2 · 渲染基准 1080p·H.264·300帧（OH硬编）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runBench(getContext(this), 'bench-1080p-h264', 'h264', 300, 1920, 1080)
        })
      Button('3 · 渲染基准 4K·H.264·120帧（OH硬编）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runBench(getContext(this), 'bench-4k-h264', 'h264', 120, 3840, 2160)
        })
      Button('4 · 渲染基准 4K·HEVC·120帧（OH硬编）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runBench(getContext(this), 'bench-4k-hevc', 'hevc', 120, 3840, 2160)
        })
      Button('5 · 渲染基准 1080p·MPEG-4·300帧（软编对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runBench(getContext(this), 'bench-1080p-soft', 'mpeg4', 300, 1920, 1080)
        })
      Text(this.renderResult).fontSize(13).width('88%')

      Button('6 · 解码基准 1080p·硬解（需先跑 2）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runDecodeBench(getContext(this), true)
        })
      Button('7 · 解码基准 1080p·软解（需先跑 2）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runDecodeBench(getContext(this), false)
        })
      Button('8 · 硬解/软解像素校验 1080p（60帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runCompare(getContext(this), 60)
        })
      Button('9 · 解码基准 4K·硬解（需先跑 3）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runDecodeBench(getContext(this), true, 'bench-4k-h264.mp4', 120, '4K')
        })
      Button('10 · 解码基准 4K·软解（需先跑 3）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runDecodeBench(getContext(this), false, 'bench-4k-h264.mp4', 120, '4K')
        })
      Button('11 · 硬解/软解像素校验 4K（30帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runCompare(getContext(this), 30, 'bench-4k-h264.mp4', '4K')
        })
      Button('12 · 渲染基准 1080p·HEVC·300帧（OH硬编）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runBench(getContext(this), 'bench-1080p-hevc', 'hevc', 300, 1920, 1080)
        })
      Button('13 · HEVC 1080p 硬/软解码对照')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runHevcPair(getContext(this))
        })

      Button('14 · AAC 对照（平台 vs FFmpeg，10s）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runAacBench(getContext(this))
        })
      Row({ space: 8 }) {
        Text('导出带音频（关 = 静音对照）').fontSize(13)
        Toggle({ type: ToggleType.Switch, isOn: this.exportAudio })
          .onChange((on: boolean) => {
            this.exportAudio = on
          })
      }
      .width('86%')

      Button('15 · 带音导出 1080p·H.264·300帧（平台 AAC）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runAudioExport(getContext(this), 'export-1080p-audio', 'oh')
        })
      Button('16 · 带音导出 1080p·H.264·300帧（FFmpeg AAC 对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runAudioExport(getContext(this), 'export-1080p-audio-ffmpeg', 'ffmpeg')
        })
      Button('79 · 带音导出 1080p·解码预取（A/B 对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runAudioExport(getContext(this), 'export-1080p-audio-ahead', 'oh', true)
        })
      Text(this.audioResult).fontSize(13).width('88%')

      Button('17 · 10-bit / HDR 解码评估（hdr10-1080p·60帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runHdrBench(getContext(this))
        })
      Button('18 · 10-bit 软解基准（hdr10-1080p·60帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runHdrSoft(getContext(this))
        })
      Text(this.hdrResult).fontSize(13).width('88%')

      Button('19 · 4K源·H.264·120帧·默认码率（VBR·GPU NV12）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateBench(getContext(this), 'rate-4k-default', 0, false)
        })
      Button('20 · 4K源·H.264·120帧·CBR 40Mbps（GPU NV12）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateBench(getContext(this), 'rate-4k-cbr40', 40000, true)
        })
      Button('21 · 4K源·H.264·120帧·CBR 20Mbps（GPU NV12）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateBench(getContext(this), 'rate-4k-cbr20', 20000, true)
        })
      Text(this.rateResult).fontSize(13).width('88%')

      Button('22 · 编码器开箱探针（avc/hevc × 1080p/4K × 3 格式）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runEncoderProbe(getContext(this))
        })
      Text(this.encoderProbeResult).fontSize(12).width('88%')

      Button('24 · 编码器吃数据探针（3 帧合成 × 3 格式）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runEncoderPushProbe(getContext(this))
        })
      Text(this.pushProbeResult).fontSize(12).width('88%')

      Button('23 · 10-bit 编码出口（hdr10-1080p·60帧 → HEVC Main10）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runDepthEncode(getContext(this))
        })
      Text(this.depthResult).fontSize(13).width('88%')

      Button('25 · 4K源·HEVC·120帧·CBR 40Mbps（端到端）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateEx(getContext(this), 'rate-4k-hevc-cbr40', 40000, true, 'hevc', true, '')
        })
      Button('26 · 4K源·H.264·120帧·CBR40·旧路径（RGBA读回+swscale）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateEx(getContext(this), 'rate-4k-old-cbr40', 40000, true, 'h264', false, '')
        })
      Button('27 · 4K源·H.264·120帧·CBR40·RGBA 直喂')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateEx(getContext(this), 'rate-4k-rgba-cbr40', 40000, true, 'h264', false, 'rgba')
        })
      Button('28 · 编码器输入 A/B（4K·120帧 NV12+swscale vs RGBA）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runInputBench(getContext(this))
        })
      Text(this.inputBenchResult).fontSize(12).width('88%')

      Button('29 · 编码器 surface 输入口（5 档 × async/sync）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runEncoderSurfaceProbe(getContext(this))
        })
      Text(this.surfaceResult).fontSize(12).width('88%')

      Button('30 · 十位 surface 出口（五档·末档会崩）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runEncoderSurface10bit(getContext(this))
        })
      Text(this.surface10Result).fontSize(12).width('88%')

      Button('31 · 4K源·H.264·120帧·CBR40·读回直写编码缓冲')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-direct-cbr40', 40000, true)
        })
      Text(this.directResult).fontSize(13).width('88%')

      Button('45 · 4K源·H.264·120帧·CBR40·wgpu外部纹理零拷贝（poll 流水化）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-external-cbr40', 40000, true, 3840, 2160, true, true)
        })
      Button('46 · 4K源缩1080p·H.264·120帧·CBR40·wgpu外部纹理（poll 流水化）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-external', 40000, true, 1920, 1080, true, true)
        })
      Button('47 · 对照：4K源·wgpu外部纹理·提交即等（旧行为）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-external-nowait', 40000, true, 3840, 2160, true, false)
        })
      Button('48 · 对照：4K源缩1080p·wgpu外部纹理·提交即等（旧行为）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-external-nowait', 40000, true, 1920, 1080, true, false)
        })
      Button('49 · 4K源·H.264·120帧·CBR40·GPU直出YUV（外部NV12·poll 流水化）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-external-nv12', 40000, true, 3840, 2160, true, true, true)
        })
      Button('50 · 4K源缩1080p·H.264·120帧·CBR40·GPU直出YUV（外部NV12·poll 流水化）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-external-nv12', 40000, true, 1920, 1080, true, true, true)
        })
      Button('51 · 对照：4K源·GPU直出YUV·提交即等（旧行为）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-external-nv12-nowait', 40000, true, 3840, 2160, true, false, true)
        })
      Button('52 · 自动出口：4K（应选直出·解码预取默认）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto', 40000, true, 3840, 2160, false, true, false, true,
            4, false, true)
        })
      Button('73 · 4K自动·单次compute（A/B对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-compute', 40000, true, 3840, 2160, false, true,
            false, true, 4, true)
        })
      Button('76 · 4K自动·预取 + drain=1')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-ahead-drain1', 40000, true, 3840, 2160, false, true,
            false, true, 1, false, true)
        })
      Button('77 · 4K自动·串行解码（旧行为 A/B）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-serial', 40000, true, 3840, 2160, false, true,
            false, true, 4, false, false)
        })
      Row({ space: 8 }) {
        Text('Saver · 体积优先（仅入口 53，CQ50）').fontSize(13)
        Toggle({ type: ToggleType.Switch, isOn: this.saverMode })
          .enabled(!this.busy)
          .onChange((on: boolean) => {
            this.saverMode = on
          })
      }
      .width('86%')
      Button('53 · 自动出口：4K源缩1080p（应选读回·解码预取默认）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto', 40000, true, 1920, 1080, false, true, false, true,
            4, false, true, false, 0, this.saverMode ? 50 : 0)
        })
      Button('78 · 1080p自动·串行解码（回退 A/B）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-serial', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, false)
        })
      Button('80 · 4K自动·串行 + 帧哈希（像素证据）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-serial-hash', 40000, true, 3840, 2160, false, true,
            false, true, 4, false, false, true)
        })
      Button('81 · 4K自动·预取 + 帧哈希（像素证据）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-hash', 40000, true, 3840, 2160, false, true,
            false, true, 4, false, true, true)
        })
      Button('82 · 1080p自动·串行 + 帧哈希')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-serial-hash', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, false, true)
        })
      Button('83 · 1080p自动·预取 + 帧哈希')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-hash', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, true)
        })
      Button('84 · 1080p自动·预取 + 尾段节流12（消费速率喂帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-tail12', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, true, 12)
        })
      Button('85 · 1080p自动·预取 + 尾段节流60（整段末GOP）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-tail60', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, true, 60)
        })
      Button('86 · 1080p自动·预取 + VBR40（码控对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-vbr', 40000, false, 1920, 1080, false, true,
            false, true, 4, false, true)
        })
      Button('87 · 1080p自动·预取 + CQ固定质量 min（码控对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-cq-min', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, -1)
        })
      Button('88 · 1080p自动·预取 + CQ固定质量 mid（码控对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-cq-mid', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, -2)
        })
      Button('89 · 1080p自动·预取 + CQ固定质量 max（码控对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-auto-cq-max', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, -3)
        })
      Button('90 · 1080p自动·外部素材 CBR40（复杂度素材对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-cbr40', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, 0, 'bench-4k-h264.mp4')
        })
      Button('91 · 1080p自动·外部素材 CQ50（复杂度素材对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-cq50', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, -2, 'bench-4k-h264.mp4')
        })
      Button('92 · 1080p自动·外部素材打印 CNT 与源分辨率（诊断）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-diag', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, true, 0, 0, 'bench-4k-h264.mp4')
        })
      Button('93 · 1080p自动·外部素材 VBR40（复杂度素材对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-vbr40', 40000, false, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, 0, 'bench-4k-h264.mp4')
        })
      Button('94 · 1080p自动·外部素材 CQ100（复杂度素材对照）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-cq100', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, -3, 'bench-4k-h264.mp4')
        })
      Button('95 · 1080p自动·外部素材 CQ20（体积曲线）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-cq20', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, 20, 'bench-4k-h264.mp4')
        })
      Button('96 · 1080p自动·外部素材 CQ40（体积曲线）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-x-cq40', 40000, true, 1920, 1080, false, true,
            false, true, 4, false, true, false, 0, 40, 'bench-4k-h264.mp4')
        })
      Button('54 · NV12 drain A/B：每帧 → 每4帧（画面字节）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runNv12PushBench(getContext(this))
        })
      Button('55 · 对照：drain A/B·交换顺序（每4帧 → 每帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runNv12PushBenchSwapped(getContext(this))
        })
      Button('56 · 4K自动直出·drain=1（旧行为）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-drain1', 40000, true, 3840, 2160, false, true, false, true, 1)
        })
      Button('57 · 4K自动直出·drain=4（批量读包）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-4k-auto-drain4', 40000, true, 3840, 2160, false, true, false, true, 4)
        })
      Button('58 · 自动出口：1440p 2560×1440（应选读回）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1440-auto', 40000, true, 2560, 1440, false, true, false, true)
        })
      Button('59 · 自动出口：2.7K 2704×1520（应选直出）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2k7-auto', 40000, true, 2704, 1520, false, true, false, true)
        })
      Button('60 · 自动出口：2880×1620（应选直出）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2880-auto', 40000, true, 2880, 1620, false, true, false, true)
        })
      Button('61 · 对照：1440p·读回直写')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1440-direct', 40000, true, 2560, 1440)
        })
      Button('62 · 对照：1440p·外部NV12直出')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1440-external-nv12', 40000, true, 2560, 1440, true, true, true)
        })
      Button('63 · 对照：2.7K·读回直写')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2k7-direct', 40000, true, 2704, 1520)
        })
      Button('64 · 对照：2.7K·外部NV12直出')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2k7-external-nv12', 40000, true, 2704, 1520, true, true, true)
        })
      Button('65 · 对照：2880×1620·读回直写')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2880-direct', 40000, true, 2880, 1620)
        })
      Button('66 · 对照：2880×1620·外部NV12直出')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2880-external-nv12', 40000, true, 2880, 1620, true, true, true)
        })
      Button('67 · 2.7K·GPU NV12 读回（非直写·旧入口）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runBench(getContext(this), 'rate-2k7-planar', 'h264', 120, 2704, 1520)
        })
      // docs/32：非整跨距的宽度不止 2704 一个。2000（64 对齐到 2048，48 填充）
      // 与 1928（1984，56 填充）在 5.5MiB 以下走读回，正好压住 write_rows 的
      // 小填充量分支；同一尺寸再跑一趟显式直出，两路哈希相同才算修好。
      Button('68 · 2000×1200·自动（应选读回）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2000-auto', 40000, true, 2000, 1200, false, true, false, true)
        })
      Button('69 · 对照：2000×1200·外部NV12直出')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-2000-external-nv12', 40000, true, 2000, 1200, true, true, true)
        })
      Button('70 · 1928×1088·自动（应选读回）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1928-auto', 40000, true, 1928, 1088, false, true, false, true)
        })
      Button('71 · 对照：1928×1088·外部NV12直出')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1928-external-nv12', 40000, true, 1928, 1088, true, true, true)
        })
      Text(this.pushBenchResult).fontSize(12).width('88%')

      Button('32 · Vulkan 扩展探测（外部显存口子）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanProbe(getContext(this))
        })
      Text(this.vulkanResult).fontSize(12).width('88%')

      Button('35 · surface buffer → Vulkan 导入（GPU 直写七帧）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 35)
        })
      Button('36 · 对照：只导入、不清屏（看 40601000）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 36)
        })
      Button('37 · 对照：只写左上 64×64')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 37)
        })
      Button('38 · 对照：强制 external-memory · 整幅写')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 38)
        })
      Button('39 · 对照：external-memory · 只写 64×64')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 39)
        })
      Button('40 · 对照：整幅写后 DeviceWaitIdle')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 40)
        })
      Button('41 · 输入 buffer → Vulkan（绕开 surface 队列）')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 41)
        })
      Button('42 · 对照：导入期间持续持有 native-buffer 引用')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 42)
        })
      Button('43 · 对照：整幅写·不抽样·不额外持有引用')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runVulkanSurfaceProbe(getContext(this), 43)
        })
      Button('44 · wgpu 合成 → Vulkan 外部纹理 → OH 输入 buffer')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runWgpuInputProbe(getContext(this))
        })
      Text(this.vulkanSurfaceResult).fontSize(12).width('88%')

      Button('33 · 4K源缩1080p·H.264·120帧·CBR40·读回直写')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateDirect(getContext(this), 'rate-1080-direct', 40000, true, 1920, 1080)
        })
      Button('34 · 4K源缩1080p·H.264·120帧·CBR40·旧路径')
        .width('86%').height(40)
        .enabled(!this.busy)
        .onClick(() => {
          this.runRateBench(getContext(this), 'rate-1080-old', 40000, true, 1920, 1080)
        })

      Text('AGPL-3.0-or-later · engine = jub0t/Concat 移植 · Kirin 9020')
        .fontSize(11).fontColor('#888')
      }
      .width('100%')
      .padding({ top: 24, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
  }
}


