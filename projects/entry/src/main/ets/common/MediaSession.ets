// 系统播控（r148，docs/50 §九 #9）：把时间线预览挂进鸿蒙 AVSession。
// 官方前端没有媒体会话这一层；播控中心、锁屏和蓝牙耳机的播放/暂停/跳转
// 都从这里回到 Rust 的 transport（uiMediaCommand），状态由 uiMediaState 每秒取一次。

import { avSession } from '@kit.AVSessionKit'
import { common, wantAgent, WantAgent } from '@kit.AbilityKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { BusinessError } from '@kit.BasicServicesKit'
import concatOhos from 'libconcat_ohos.so'

// 与 Rust `media_session::json` 的字段一一对应。
interface MediaSnapshot {
  opened: boolean
  title: string
  playing: boolean
  positionMs: number
  durationMs: number
}

const TAG = 'mediaSession'
// 快进的步长：播控中心只给「快进/快退」，没有具体秒数时按 15 秒走。
const SKIP_MS = 15000

export class SystemMediaSession {
  private context: common.UIAbilityContext | null = null
  private session: avSession.AVSession | null = null
  private creating: boolean = false
  private syncing: boolean = false
  private active: boolean = false
  private lastTitle: string = ''
  private lastDuration: number = -1
  private lastState: number = -1
  private lastPosition: number = -1

  attach(context: common.UIAbilityContext): void {
    this.context = context
  }

  // 每秒一次：没有工程就把卡片收掉；有工程才建会话，元数据/状态只在变化时写。
  async sync(): Promise<void> {
    if (this.context === null || this.syncing) {
      return
    }
    this.syncing = true
    try {
      await this.syncOnce()
    } finally {
      this.syncing = false
    }
  }

  private async syncOnce(): Promise<void> {
    let snapshot: MediaSnapshot
    try {
      snapshot = JSON.parse(concatOhos.uiMediaState()) as MediaSnapshot
    } catch (err) {
      hilog.error(0x0000, TAG, '%{public}s', `state parse failed: ${String(err)}`)
      return
    }
    if (!snapshot.opened || snapshot.durationMs <= 0) {
      await this.hide()
      return
    }
    const session = await this.ensure()
    if (session === null) {
      return
    }
    if (snapshot.title !== this.lastTitle || Math.abs(snapshot.durationMs - this.lastDuration) > 1) {
      const metadata: avSession.AVMetadata = {
        assetId: 'concat-preview',
        title: snapshot.title,
        artist: 'ConcutHarmony',
        duration: snapshot.durationMs
      }
      try {
        await session.setAVMetadata(metadata)
        this.lastTitle = snapshot.title
        this.lastDuration = snapshot.durationMs
        hilog.info(0x0000, TAG, '%{public}s',
          `metadata ${snapshot.title} · ${Math.round(snapshot.durationMs / 1000)}s`)
      } catch (err) {
        const error = err as BusinessError
        hilog.error(0x0000, TAG, '%{public}s',
          `metadata failed: code=${error.code} message=${error.message}`)
      }
    }
    const state = snapshot.playing
      ? avSession.PlaybackState.PLAYBACK_STATE_PLAY
      : avSession.PlaybackState.PLAYBACK_STATE_PAUSE
    // 播放头可以停在片尾之外（官方允许），卡片上的位置不能超过时长。
    const position = Math.min(snapshot.positionMs, snapshot.durationMs)
    const changed = state !== this.lastState
    const moved = Math.abs(position - this.lastPosition) > 400
    if (changed || moved) {
      const playback: avSession.AVPlaybackState = {
        state: state,
        speed: 1.0,
        position: { elapsedTime: position, updateTime: Date.now() },
        duration: snapshot.durationMs
      }
      try {
        await session.setAVPlaybackState(playback)
        this.lastState = state
        this.lastPosition = position
        if (changed) {
          hilog.info(0x0000, TAG, '%{public}s',
            `state ${snapshot.playing ? 'play' : 'pause'} @ ${Math.round(position)}ms`)
        }
      } catch (err) {
        const error = err as BusinessError
        hilog.error(0x0000, TAG, '%{public}s',
          `playback state failed: code=${error.code} message=${error.message}`)
      }
    }
    // 元数据与状态先写好，再激活：播控卡片一出现就是对的。
    if (!this.active) {
      try {
        await session.activate()
        this.active = true
        hilog.info(0x0000, TAG, '%{public}s', 'avsession activated')
      } catch (err) {
        const error = err as BusinessError
        hilog.error(0x0000, TAG, '%{public}s',
          `activate failed: code=${error.code} message=${error.message}`)
      }
    }
  }

  // 第一次有工程才建会话；一个 Ability 只建一个。
  private async ensure(): Promise<avSession.AVSession | null> {
    if (this.session !== null) {
      return this.session
    }
    if (this.creating || this.context === null) {
      return null
    }
    this.creating = true
    try {
      const session = await avSession.createAVSession(this.context, 'ConcutHarmony', 'video')
      this.register(session)
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: 'com.concutharmony.editor',
          abilityName: 'EntryAbility'
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      }
      try {
        const agent: WantAgent = await wantAgent.getWantAgent(info)
        await session.setLaunchAbility(agent)
      } catch (err) {
        const error = err as BusinessError
        hilog.warn(0x0000, TAG, '%{public}s',
          `launch ability failed: code=${error.code} message=${error.message}`)
      }
      this.session = session
      this.lastTitle = ''
      this.lastDuration = -1
      this.lastState = -1
      this.lastPosition = -1
      hilog.info(0x0000, TAG, '%{public}s', 'avsession created (video)')
      return session
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, TAG, '%{public}s',
        `create failed: code=${error.code} message=${error.message}`)
      return null
    } finally {
      this.creating = false
    }
  }

  private register(session: avSession.AVSession): void {
    session.on('play', () => {
      hilog.info(0x0000, TAG, '%{public}s', 'control: play')
      this.control('play', 0)
    })
    session.on('pause', () => {
      hilog.info(0x0000, TAG, '%{public}s', 'control: pause')
      this.control('pause', 0)
    })
    session.on('stop', () => {
      hilog.info(0x0000, TAG, '%{public}s', 'control: stop')
      this.control('stop', 0)
    })
    session.on('seek', (time: number) => {
      hilog.info(0x0000, TAG, '%{public}s', `control: seek ${time}ms`)
      this.control('seek', time)
    })
    session.on('fastForward', (time?: number) => {
      hilog.info(0x0000, TAG, '%{public}s', `control: fastForward ${time === undefined ? '' : time}`)
      this.skip(SKIP_MS)
    })
    session.on('rewind', (time?: number) => {
      hilog.info(0x0000, TAG, '%{public}s', `control: rewind ${time === undefined ? '' : time}`)
      this.skip(-SKIP_MS)
    })
  }

  // 播控中心的快进/快退没有目标位置；按上一次同步的位置加/减 15 秒，夹在片长内。
  private skip(deltaMs: number): void {
    const base = this.lastPosition >= 0 ? this.lastPosition : 0
    const limit = this.lastDuration > 0 ? this.lastDuration : Number.MAX_SAFE_INTEGER
    this.control('seek', Math.min(Math.max(0, base + deltaMs), limit))
  }

  private control(action: string, value: number): void {
    try {
      hilog.info(0x0000, TAG, '%{public}s', concatOhos.uiMediaCommand(action, value))
    } catch (err) {
      hilog.error(0x0000, TAG, '%{public}s', `command ${action} failed: ${String(err)}`)
    }
  }

  // 没工程/工程关了：卡片收掉，但会话留着，下一个工程直接再激活。
  private async hide(): Promise<void> {
    this.lastTitle = ''
    this.lastDuration = -1
    this.lastState = -1
    this.lastPosition = -1
    if (this.session === null || !this.active) {
      return
    }
    try {
      await this.session.deactivate()
      hilog.info(0x0000, TAG, '%{public}s', 'avsession deactivated')
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, TAG, '%{public}s',
        `deactivate failed: code=${error.code} message=${error.message}`)
    }
    this.active = false
  }

  async destroy(): Promise<void> {
    const session = this.session
    this.session = null
    this.active = false
    if (session === null) {
      return
    }
    try {
      await session.destroy()
      hilog.info(0x0000, TAG, '%{public}s', 'avsession destroyed')
    } catch (err) {
      const error = err as BusinessError
      hilog.error(0x0000, TAG, '%{public}s',
        `destroy failed: code=${error.code} message=${error.message}`)
    }
  }
}
