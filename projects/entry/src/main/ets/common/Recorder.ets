// 旁白录制：鸿蒙 AudioCapturer 采 16 kHz / 16 bit / 单声道 PCM，直接写 WAV。
// Rust 的 concat-host::record 把麦克风抽象成 SystemMicrophone；UiProbe 把
// open/begin/pause/resume/end/close 转到这里，电平与完成由 uiAudio* 回信
// （docs/119）。AGPL-3.0-or-later。

import { audio } from '@kit.AudioKit'
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import concatOhos from 'libconcat_ohos.so'

interface AudioError {
  code?: number
  message?: string
}

// 一次录音会话：一个 capturer 从 open 开到 close；take 只是其中一个文件。
export class SystemRecorder {
  private context: common.UIAbilityContext | null = null
  private capturer: audio.AudioCapturer | null = null
  private session: number = 0
  private running: boolean = false
  private busy: boolean = false
  private writing: boolean = false
  private paused: boolean = false
  private fd: number = -1
  private path: string = ''
  private dataBytes: number = 0
  private rate: number = 16000
  private gain: number = 1.0
  private heard: boolean = false
  private timer: number = -1

  setContext(context: common.UIAbilityContext): void {
    this.context = context
  }

  // Rust 投过来的命令；open/begin 要回信，其余只是改状态。
  async handle(id: number, op: string, path: string, value: number): Promise<void> {
    try {
      switch (op) {
        case 'open':
          await this.open(id)
          break
        case 'begin':
          this.begin(id, path)
          break
        case 'pause':
          this.paused = true
          break
        case 'resume':
          this.paused = false
          break
        case 'gain':
          this.gain = Math.min(16, Math.max(0, value))
          break
        case 'end':
          this.end(id)
          break
        case 'close':
          await this.close()
          break
        default:
          hilog.warn(0x0000, 'audio', '%{public}s', `unknown audio op ${op}`)
      }
    } catch (err) {
      const message = this.describe(err)
      hilog.error(0x0000, 'audio', '%{public}s', `${op} failed: ${message}`)
      concatOhos.uiAudioError(id, message)
    }
  }

  private async open(id: number): Promise<void> {
    if (this.running && this.capturer !== null) {
      this.session = id
      concatOhos.uiAudioOpened(id, true, '', this.rate)
      return
    }
    if (this.context === null) {
      throw new Error('没有 UI 上下文，无法申请麦克风')
    }
    await this.ensurePermission()
    const options: audio.AudioCapturerOptions = {
      streamInfo: {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW,
      },
      capturerInfo: {
        source: audio.SourceType.SOURCE_TYPE_MIC,
        capturerFlags: 0,
      },
    }
    const capturer = await audio.createAudioCapturer(options)
    await capturer.start()
    this.capturer = capturer
    this.running = true
    this.session = id
    this.rate = 16000
    this.heard = false
    this.startPump()
    hilog.info(0x0000, 'audio', '%{public}s', `microphone open: ${this.rate}Hz/16bit/1ch`)
    concatOhos.uiAudioOpened(id, true, '', this.rate)
  }

  private async ensurePermission(): Promise<void> {
    const context = this.context
    if (context === null) {
      throw new Error('没有 UI 上下文，无法申请麦克风')
    }
    const atManager = abilityAccessCtrl.createAtManager()
    const permission: Permissions = 'ohos.permission.MICROPHONE'
    const result = await atManager.requestPermissionsFromUser(context, [permission])
    if (result.authResults.length === 0 || result.authResults[0] !== 0) {
      throw new Error('麦克风权限被拒绝，请在系统设置里允许 PerlumeCut 使用麦克风')
    }
  }

  private startPump(): void {
    if (this.timer >= 0) {
      return
    }
    this.timer = setInterval(() => {
      this.pump()
    }, 20)
  }

  // 每次读 100 ms；read(blocking) 没数据就等，不会空转。
  private async pump(): Promise<void> {
    if (this.busy || !this.running || this.capturer === null) {
      return
    }
    this.busy = true
    try {
      const buffer = await this.capturer.read(3200, true)
      if (!this.running) {
        return
      }
      this.consume(buffer)
    } catch (err) {
      if (this.running) {
        this.running = false
        concatOhos.uiAudioError(this.session, `麦克风读取失败：${this.describe(err)}`)
      }
    } finally {
      this.busy = false
    }
  }

  private consume(buffer: ArrayBuffer): void {
    const samples = new Int16Array(buffer)
    if (samples.length === 0) {
      return
    }
    let peak = 0
    let squares = 0
    let clipped = false
    let heard = false
    for (let index = 0; index < samples.length; index++) {
      let value = samples[index]
      if (value !== 0) {
        heard = true
      }
      if (this.gain !== 1) {
        const scaled = Math.round(value * this.gain)
        value = Math.min(32767, Math.max(-32768, scaled))
        samples[index] = value
      }
      const size = Math.abs(value) / 32768
      if (size > peak) {
        peak = size
      }
      if (size >= 1) {
        clipped = true
      }
      squares += size * size
    }
    const rms = Math.sqrt(squares / samples.length)
    if (heard) {
      this.heard = true
    }
    if (this.writing && !this.paused && this.fd >= 0) {
      fs.writeSync(this.fd, buffer)
      this.dataBytes += buffer.byteLength
    }
    const seconds = this.dataBytes / 2 / this.rate
    concatOhos.uiAudioLevel(this.session, peak, rms, clipped, seconds, this.heard)
  }

  private begin(id: number, path: string): void {
    if (!this.running) {
      concatOhos.uiAudioBegin(id, false, '麦克风还没有打开')
      return
    }
    this.finishTake()
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
    this.fd = file.fd
    this.path = path
    this.dataBytes = 0
    this.heard = false
    this.paused = false
    this.writing = true
    const header = this.wavHeader(0)
    fs.writeSync(this.fd, header.buffer)
    hilog.info(0x0000, 'audio', '%{public}s', `take begins: ${path}`)
    concatOhos.uiAudioBegin(id, true, '')
  }

  private end(id: number): void {
    if (!this.writing) {
      concatOhos.uiAudioFinished(id, false, '没有正在录制的旁白', 0)
      return
    }
    const seconds = this.finishTake()
    hilog.info(0x0000, 'audio', '%{public}s',
      `take finished: ${this.dataBytes} bytes, ${seconds.toFixed(2)}s, ${this.path}`)
    concatOhos.uiAudioFinished(id, true, '', seconds)
  }

  // 补 WAV 头、关文件；返回时长。暂停段没有写样本，自然被剪掉。
  private finishTake(): number {
    const seconds = this.dataBytes / 2 / this.rate
    if (this.fd >= 0) {
      const header = this.wavHeader(this.dataBytes)
      fs.writeSync(this.fd, header.buffer, { offset: 0, length: 44 })
      fs.closeSync(this.fd)
      this.fd = -1
    }
    this.writing = false
    this.paused = false
    return seconds
  }

  private async close(): Promise<void> {
    if (this.timer >= 0) {
      clearInterval(this.timer)
      this.timer = -1
    }
    this.running = false
    if (this.writing) {
      this.finishTake()
    }
    const capturer = this.capturer
    this.capturer = null
    if (capturer !== null) {
      try {
        await capturer.stop()
      } catch (err) {
        hilog.warn(0x0000, 'audio', '%{public}s', `stop: ${this.describe(err)}`)
      }
      try {
        await capturer.release()
      } catch (err) {
        hilog.warn(0x0000, 'audio', '%{public}s', `release: ${this.describe(err)}`)
      }
    }
    hilog.info(0x0000, 'audio', '%{public}s', 'microphone closed')
  }

  private wavHeader(dataBytes: number): Uint8Array {
    const out = new Uint8Array(44)
    const view = new DataView(out.buffer)
    this.ascii(out, 0, 'RIFF')
    view.setUint32(4, 36 + dataBytes, true)
    this.ascii(out, 8, 'WAVE')
    this.ascii(out, 12, 'fmt ')
    view.setUint32(16, 16, true)
    view.setUint16(20, 1, true)
    view.setUint16(22, 1, true)
    view.setUint32(24, this.rate, true)
    view.setUint32(28, this.rate * 2, true)
    view.setUint16(32, 2, true)
    view.setUint16(34, 16, true)
    this.ascii(out, 36, 'data')
    view.setUint32(40, dataBytes, true)
    return out
  }

  private ascii(out: Uint8Array, offset: number, text: string): void {
    for (let index = 0; index < text.length; index++) {
      out[offset + index] = text.charCodeAt(index) & 0xff
    }
  }

  private describe(err: Object): string {
    const error = err as AudioError
    if (error.code !== undefined) {
      return `${error.code} ${error.message}`
    }
    return error.message !== undefined ? error.message : String(err)
  }
}
