// 系统 TTS：把文字用鸿蒙 Core Speech Kit 离线合成成 16 kHz / 16 bit / 单声道 WAV。
// Rust 的 concat-speech 把「手机自己的声音」抽象成同步钩子；UiProbe 把请求转到这里，
// 合成完成后由 uiTtsResult 回信（docs/118）。
// AGPL-3.0-or-later。

import { textToSpeech } from '@kit.CoreSpeechKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { hilog } from '@kit.PerformanceAnalysisKit'

interface TtsJob {
  path: string
  chunks: Map<number, Uint8Array>
  rate: number
  bits: number
  channels: number
  resolve: () => void
  reject: (error: Error) => void
}

interface TtsError {
  code?: number
  message?: string
}

// 一次引擎只服务一种语言；中英各缓存一个，最多两个实例（系统上限 3）。
export class SystemTts {
  private engines: Map<string, textToSpeech.TextToSpeechEngine> = new Map()
  private jobs: Map<string, TtsJob> = new Map()
  private next: number = 0

  // 合成一段文字到 path。resolve 时文件已经写完；reject 带系统错误码/原因。
  async speak(text: string, path: string, speed: number): Promise<void> {
    let language = this.languageOf(text)
    let engine: textToSpeech.TextToSpeechEngine
    try {
      engine = await this.engine(language)
    } catch (err) {
      // 英文音色需要单独下载（person 8）；没有就退回中文引擎，
      // Core Speech Kit 的中文引擎也能读中文语境下的英文。
      if (language === 'zh-CN') {
        throw new Error(`创建语音引擎失败：${this.describe(err)}`)
      }
      hilog.warn(0x0000, 'tts', '%{public}s', `en-US engine unavailable (${this.describe(err)}); falling back to zh-CN`)
      language = 'zh-CN'
      engine = await this.engine(language)
    }
    const requestId = `concat-tts-${Date.now()}-${this.next++}`
    return new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
      const job: TtsJob = {
        path,
        chunks: new Map<number, Uint8Array>(),
        rate: 16000,
        bits: 16,
        channels: 1,
        resolve,
        reject,
      }
      this.jobs.set(requestId, job)
      const params: textToSpeech.SpeakParams = {
        requestId,
        extraParams: {
          'queueMode': 0,
          'speed': Math.min(2.0, Math.max(0.5, speed)),
          'volume': 1,
          'pitch': 1,
          'languageContext': language,
          'audioType': 'pcm',
          'soundChannel': 1,
          'playType': 0,
        } as Record<string, Object>,
      }
      try {
        engine.speak(text, params)
      } catch (err) {
        this.jobs.delete(requestId)
        reject(new Error(`调用语音合成失败：${this.describe(err)}`))
      }
    })
  }

  private async engine(language: string): Promise<textToSpeech.TextToSpeechEngine> {
    const cached = this.engines.get(language)
    if (cached !== undefined) {
      return cached
    }
    const params: textToSpeech.CreateEngineParams = {
      language,
      person: language === 'en-US' ? 8 : 13,
      online: 1,
      extraParams: {
        'style': 'interaction-broadcast',
        'locate': 'CN',
        'name': 'ConcatNarration',
      } as Record<string, Object>,
    }
    const engine = await textToSpeech.createEngine(params)
    engine.setListener(this.listener())
    this.engines.set(language, engine)
    hilog.info(0x0000, 'tts', '%{public}s', `engine ready: ${language} person ${language === 'en-US' ? 8 : 13}`)
    return engine
  }

  private listener(): textToSpeech.SpeakListener {
    return {
      onStart: (requestId: string, response: textToSpeech.StartResponse) => {
        const job = this.jobs.get(requestId)
        if (job === undefined) {
          return
        }
        if (response.sampleRate > 0) {
          job.rate = response.sampleRate
        }
        if (response.sampleBit > 0) {
          job.bits = response.sampleBit
        }
        if (response.audioChannel > 0) {
          job.channels = response.audioChannel
        }
        hilog.info(0x0000, 'tts', '%{public}s',
          `start ${requestId}: ${response.sampleRate}Hz/${response.sampleBit}bit/${response.audioChannel}ch`)
      },
      onData: (requestId: string, audio: ArrayBuffer, response: textToSpeech.SynthesisResponse) => {
        const job = this.jobs.get(requestId)
        if (job === undefined) {
          return
        }
        job.chunks.set(response.sequence, new Uint8Array(audio.slice(0)))
      },
      onComplete: (requestId: string, response: textToSpeech.CompleteResponse) => {
        const job = this.jobs.get(requestId)
        if (job === undefined) {
          return
        }
        if (response.type !== 0) {
          return
        }
        this.jobs.delete(requestId)
        try {
          this.writeWav(job)
          job.resolve()
        } catch (err) {
          job.reject(new Error(`写入旁白文件失败：${this.describe(err)}`))
        }
      },
      onStop: (requestId: string, _response: textToSpeech.StopResponse) => {
        const job = this.jobs.get(requestId)
        if (job === undefined) {
          return
        }
        this.jobs.delete(requestId)
        job.reject(new Error('语音合成已停止'))
      },
      onError: (requestId: string, errorCode: number, errorMessage: string) => {
        const job = this.jobs.get(requestId)
        if (job === undefined) {
          return
        }
        this.jobs.delete(requestId)
        job.reject(new Error(`语音合成失败：${errorCode} ${errorMessage}`))
      },
    }
  }

  private writeWav(job: TtsJob): void {
    const order = Array.from(job.chunks.keys()).sort((a: number, b: number) => a - b)
    if (order.length === 0) {
      throw new Error('语音引擎没有返回音频')
    }
    let bytes = 0
    order.forEach((sequence: number) => {
      const part = job.chunks.get(sequence)
      if (part !== undefined) {
        bytes += part.byteLength
      }
    })
    if (bytes === 0) {
      throw new Error('语音引擎返回了空音频')
    }
    const channels = Math.max(1, job.channels)
    const bits = Math.max(8, job.bits)
    const rate = Math.max(8000, job.rate)
    const blockAlign = channels * Math.floor(bits / 8)
    const byteRate = rate * blockAlign
    const out = new Uint8Array(44 + bytes)
    const view = new DataView(out.buffer)
    this.ascii(out, 0, 'RIFF')
    view.setUint32(4, 36 + bytes, true)
    this.ascii(out, 8, 'WAVE')
    this.ascii(out, 12, 'fmt ')
    view.setUint32(16, 16, true)
    view.setUint16(20, 1, true)
    view.setUint16(22, channels, true)
    view.setUint32(24, rate, true)
    view.setUint32(28, byteRate, true)
    view.setUint16(32, blockAlign, true)
    view.setUint16(34, bits, true)
    this.ascii(out, 36, 'data')
    view.setUint32(40, bytes, true)
    let offset = 44
    order.forEach((sequence: number) => {
      const part = job.chunks.get(sequence)
      if (part !== undefined) {
        out.set(part, offset)
        offset += part.byteLength
      }
    })
    const file = fs.openSync(job.path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
    try {
      fs.writeSync(file.fd, out.buffer)
    } finally {
      fs.closeSync(file)
    }
    hilog.info(0x0000, 'tts', '%{public}s',
      `wrote ${job.path}: ${bytes} bytes, ${rate}Hz/${bits}bit/${channels}ch`)
  }

  private ascii(out: Uint8Array, offset: number, text: string): void {
    for (let index = 0; index < text.length; index++) {
      out[offset + index] = text.charCodeAt(index) & 0xff
    }
  }

  // 有汉字就按中文读；纯英文走 en-US。中文语境下的英文由中文引擎处理。
  private languageOf(text: string): string {
    for (let index = 0; index < text.length; index++) {
      const code = text.charCodeAt(index)
      if (code >= 0x4e00 && code <= 0x9fff) {
        return 'zh-CN'
      }
    }
    return 'en-US'
  }

  private describe(err: Object): string {
    const error = err as TtsError
    if (error.code !== undefined) {
      return `${error.code} ${error.message}`
    }
    return error.message !== undefined ? error.message : String(err)
  }
}
