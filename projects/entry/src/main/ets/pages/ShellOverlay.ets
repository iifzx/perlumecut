// Phase 6 M1-b：原生设置 / 文档 / 报告浮层（页面内层级，不建 Dialog 子窗口）。
// Rust 是唯一的数据与文案来源；这里只按快照绘制，并把选择原样交回
// `uiShellDispatch`。r157 把快捷键 / 语音识别 / 语音 / 自动化四页与取色器
// 也搬到原生，页面上不再留 Slint 回退入口（About 页保留一个整体回退）。
// AGPL-3.0-or-later。

import { hilog } from '@kit.PerformanceAnalysisKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { blurMode, materialIndex, materialLabels, rimLight, glassFill, glassEffect, glassBase, glassCardEffect, glassTint, tintInk, buttonBlur, glassEdge, glassShadow, accentGlow } from '../common/Material'

const DOMAIN = 0x0000
const SV_W = 260
const SV_H = 150
const HUE_H = 18
/// 主题分段控件每格的宽度（r170）：两格等宽，滑块才有确定的落点。
const SEG_ITEM_W = 76

interface ShellPage {
  id: string
  page: number
  label: string
  native: boolean
}

interface ShellRow {
  kind: string
  id?: string
  title?: string
  hint?: string
  body?: string
  text?: string
  value?: number
  on?: boolean
  enabled?: boolean
  options?: string[]
  choice?: number
  names?: string[]
  keys?: string[]
  colors?: string[]
  custom?: string
  customSet?: boolean
}

interface ShellShortcut {
  id: string
  label: string
  keys: string
  custom: boolean
}

interface ShellModel {
  id: string
  name: string
  note: string
  size: string
  accuracy: number
  installed: boolean
  active: boolean
  downloading: boolean
  progress: number
  transferred: string
  eta: string
  problem: string
  manual: boolean
  file: string
}

interface ShellModels {
  transcribers: ShellModel[]
  voices: ShellModel[]
  disk: string
}

interface ShellServer {
  enabled: boolean
  host: string
  port: number
  token: string
  status: string
  state: number
  local: boolean
}

interface ShellVersionPage {
  version: string
  status: string
  checking: boolean
  versions: string[]
  details: string[]
  choice: number
  installing: boolean
  progress: number
  transferred: string
  canInstall: boolean
  note: string
}

interface ShellFact {
  label: string
  value: string
}

interface ShellAbout {
  version: string
  facts: ShellFact[]
  report: string
  sharesLog: boolean
}

interface ShellSettingsData {
  pages: ShellPage[]
  tab: number
  general: ShellRow[]
  appearance: ShellRow[]
  shortcuts: ShellShortcut[]
  capturing: string
  models: ShellModels
  server: ShellServer
  versionPage: ShellVersionPage
  about: ShellAbout
  texts: Record<string, string>
}

interface ShellInfoData {
  page: number
  title: string
  chapters: string[]
  chapter: number
  sections: ShellSection[]
  repo: string
  email: string
  version: string
  texts: Record<string, string>
}

interface ShellSection {
  title: string
  body: string
}

interface ShellTheme {
  dark: boolean
  palette: string[]
  playheadDefault: string
  accentIsCustom: boolean
  accentCustom: string
  playheadIsCustom: boolean
  playheadCustom: string
  accent: string
  accentSoft: string
  onAccent: string
  window: string
  card: string
  cardHover: string
  field: string
  fieldHover: string
  fg: string
  fgMuted: string
  fgDim: string
  line: string
  lineStrong: string
  scrim: string
  accentChoice: number
  playheadChoice: number
  playhead: string
  uiScale: number
}

interface ShellEvent {
  type: string
  overlay?: string
  tab?: number
  settings?: ShellSettingsData
  info?: ShellInfoData
  theme?: ShellTheme
}

const EMPTY_THEME: ShellTheme = {
  dark: true,
  palette: ['#CBF53F', '#5FB8FF', '#B394FF', '#FF6FA3', '#FFB340', '#3FDCC4'],
  playheadDefault: '#CBF53F',
  accentIsCustom: false,
  accentCustom: '#CBF53F',
  playheadIsCustom: false,
  playheadCustom: '#CBF53F',
  accent: '#CBF53F',
  accentSoft: '#33CBF53F',
  onAccent: '#12141A',
  window: '#FF1D1D20',
  card: '#FF2B2B2E',
  cardHover: '#FF333338',
  field: '#FF232326',
  fieldHover: '#FF2E2E33',
  fg: '#FFF2F2F3',
  fgMuted: '#FF9A9AA0',
  fgDim: '#FF6E6E74',
  line: '#FF3A3A3E',
  lineStrong: '#FF4A4A50',
  scrim: '#66000000',
  accentChoice: 0,
  playheadChoice: 0,
  playhead: '#CBF53F',
  uiScale: 0
}

const EMPTY_SETTINGS: ShellSettingsData = {
  pages: [],
  tab: 0,
  general: [],
  appearance: [],
  shortcuts: [],
  capturing: '',
  models: { transcribers: [], voices: [], disk: '' },
  server: { enabled: false, host: '127.0.0.1', port: 7420, token: '', status: '', state: 0, local: true },
  versionPage: {
    version: '', status: '', checking: false, versions: [], details: [], choice: 0,
    installing: false, progress: 0, transferred: '', canInstall: false, note: ''
  },
  about: { version: '', facts: [], report: '', sharesLog: true },
  texts: JSON.parse('{}') as Record<string, string>
}

const EMPTY_INFO: ShellInfoData = {
  page: 0,
  title: '文档',
  chapters: [],
  chapter: 0,
  sections: [],
  repo: '',
  email: '',
  version: '',
  texts: JSON.parse('{}') as Record<string, string>
}

@Component
export struct ShellOverlay {
  @Prop kind: string = ''
  @Prop @Watch('onSnapshotChanged') snapshotJson: string = ''
  @Prop @Watch('onThemeChanged') themeJson: string = ''
  onClose: () => void = () => {}
  onAction: (action: string, payload: string) => void = () => {}

  @State theme: ShellTheme = EMPTY_THEME
  @State settings: ShellSettingsData = EMPTY_SETTINGS
  @State info: ShellInfoData = EMPTY_INFO
  /// 界面材质：设置 → 外观 第二行自己画（Rust 的 settings_json 里没有这一行，
  /// 因为它只影响原生壳，引擎不需要知道）。
  @StorageLink('shellMaterial') material: number = 2
  @State copiedKey: string = ''
  // 模型页的导入行：一次只开一行，地址也只留一份草稿。
  @State importingId: string = ''
  @State importUrl: string = ''
  // 自动化页的字段草稿：快照每 150 ms 可能回来一次，正在编辑的值不能被它覆盖。
  @State hostEditing: boolean = false
  @State hostDraft: string = ''
  @State portEditing: boolean = false
  @State portDraft: string = ''
  @State tokenEditing: boolean = false
  @State tokenDraft: string = ''
  @State tokenShown: boolean = false
  @State tokenCopied: boolean = false
  // 取色器：一个浮层内浮层，accent / playhead 共用。
  @State pickerVisible: boolean = false
  @State pickerAction: string = 'settings.accentCustom'
  @State pickerTitle: string = ''
  @State pickerHue: number = 0
  @State pickerSat: number = 1
  @State pickerVal: number = 1
  // 进场：遮罩淡入 + 卡片从 94% 放大到 100%，和 Slint 那侧的 180 ms 对齐。
  @State shellIn: boolean = false
  // r170：滑块位置都留一份本地状态——点下去先动，不等 Rust 快照回来
  // （快照最长 150 ms，等它回来再滑会像慢半拍）。
  @State tabPick: number = 0
  @State themePick: number = 0
  // 分段轨道量出来的宽度：滑块按它算落点（百分比 position 在动画里不可靠）。
  @State materialTrackW: number = 0
  @State themeTrackW: number = 0
  private shellOpenAt: number = 0
  private closing: boolean = false

  aboutToAppear(): void {
    this.parseEvent()
    this.shellOpenAt = Date.now()
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: 200, curve: Curve.FastOutSlowIn }, () => {
        this.shellIn = true
      })
    }, 16)
  }

  onSnapshotChanged(): void {
    this.parseEvent()
  }

  onThemeChanged(): void {
    try {
      if (this.themeJson.length > 0) {
        this.theme = JSON.parse(this.themeJson) as ShellTheme
      }
    } catch (err) {
      hilog.error(DOMAIN, 'shell', '%{public}s', `theme parse failed: ${String(err)}`)
    }
  }

  private parseEvent(): void {
    try {
      const event: ShellEvent = JSON.parse(this.snapshotJson) as ShellEvent
      if (event.theme !== undefined) {
        this.theme = event.theme
      }
      if (event.settings !== undefined) {
        this.settings = event.settings
      }
      if (event.info !== undefined) {
        this.info = event.info
      }
    } catch (err) {
      hilog.error(DOMAIN, 'shell', '%{public}s', `snapshot parse failed: ${String(err)}`)
      return
    }
    this.tabPick = this.tabRow()
    this.themePick = this.themeValue()
  }

  /// 页签在列表里的第几行（页签的 page 值和行号不一定一一对应）。
  private tabRow(): number {
    for (let i = 0; i < this.settings.pages.length; i += 1) {
      if (this.settings.pages[i].page === this.settings.tab) {
        return i
      }
    }
    return 0
  }

  /// 主题分段（浅色 / 深色）的选中项，取自外观页那一行。
  private themeValue(): number {
    for (let i = 0; i < this.settings.appearance.length; i += 1) {
      const row: ShellRow = this.settings.appearance[i]
      if (row.id === 'theme') {
        return row.value ?? 0
      }
    }
    return 0
  }

  private pickTab(page: number, index: number): void {
    this.tabPick = index
    this.pickerVisible = false
    this.send('settings.page', page)
  }

  private pickTheme(index: number): void {
    this.themePick = index
    this.send('settings.theme', index)
  }

  // ── 玻璃（r170）───────────────────────────────────────────────────────
  // 设置 / 文档 / 报告三页的卡片与按钮统一走原生材质：半透底 + BlurStyle
  // 模糊 + 一圈高光边（按钮再压一道落影，强调色按钮带同色辉光）。
  // 材质选「无」时 glassFill 退成实色、模糊退成 NONE、高光边退成全透明。

  @Styles
  glassCard() {
    // r171：无材质时 backgroundEffect 不画，实底与描边都得自己补。
    .backgroundColor(glassBase(this.material, this.theme.card))
    .backgroundEffect(glassCardEffect(this.material, this.theme.dark, this.theme.card))
    .border({
      width: 1,
      color: materialIndex(this.material) === 0 ? this.theme.line : glassEdge(this.material, this.theme.dark)
    })
  }

  @Styles
  glassField() {
    .backgroundColor(glassFill(this.material, this.theme.field))
    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
    .border({
      width: 1,
      color: materialIndex(this.material) === 0 ? this.theme.line : glassEdge(this.material, this.theme.dark)
    })
  }

  @Styles
  glassAccent() {
    .backgroundColor(glassFill(this.material, this.theme.accent))
    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
    .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
    .shadow(accentGlow(this.theme.accent))
  }

  /// 染色玻璃滑块：分段控件和页签的选中态。
  @Styles
  glassThumb() {
    .backgroundColor(glassTint(this.material, this.theme.accent))
    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
    .border({ width: 1, color: this.theme.accent })
    .shadow(glassShadow(this.theme.dark))
  }

  private t(key: string): string {
    const texts: Record<string, string> = this.settings.texts
    const value = texts[key]
    return value !== undefined ? value : key
  }

  private ti(key: string): string {
    const texts: Record<string, string> = this.info.texts
    const value = texts[key]
    return value !== undefined ? value : key
  }

  private send(action: string, value: string | number | boolean | null): void {
    this.onAction(action, JSON.stringify(value))
  }

  // 退场 180 ms：先把遮罩和卡片淡回 0，再交给宿主卸载；宿主那边的
  // uiResume 要等动画放完才发。重复点 X / 点空白只算一次。
  private closeWithAnimation(): void {
    if (this.closing) {
      return
    }
    this.closing = true
    this.getUIContext().animateTo({ duration: 180, curve: Curve.FastOutSlowIn }, () => {
      this.shellIn = false
    })
    setTimeout(() => this.onClose(), 180)
  }

  private sendJson(action: string, payload: string): void {
    this.onAction(action, payload)
  }

  private selectOptions(labels: string[] | undefined): SelectOption[] {
    const list: string[] = labels !== undefined ? labels : []
    const out: SelectOption[] = []
    for (let i = 0; i < list.length; i += 1) {
      out.push({ value: list[i] })
    }
    return out
  }

  private copy(text: string, key: string): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text)
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.copiedKey = key
      setTimeout(() => {
        if (this.copiedKey === key) {
          this.copiedKey = ''
        }
      }, 1500)
    }).catch((err: Error) => {
      hilog.error(DOMAIN, 'shell', '%{public}s', `copy failed: ${err.message}`)
    })
  }

  private isSettings(): boolean {
    return this.kind === 'settings'
  }

  private isReport(): boolean {
    return this.kind === 'report' || (this.kind === 'docs' && this.info.page === 1)
  }

  private title(): string {
    if (this.isSettings()) {
      return this.t('title')
    }
    return this.isReport() ? this.ti('report') : this.ti('docs')
  }

  // 系统材质/模糊要能透出后面的编辑器，卡片底就得留一点透明度；
  // 主题色本身是 #AARRGGBB，只改 alpha 不换色相。
  private glass(color: string): string {
    if (color.length === 9 && color.startsWith('#FF')) {
      return '#E8' + color.substring(3)
    }
    return color
  }

  // ── 取色器 ────────────────────────────────────────────────────────────

  private clamp(value: number, low: number, high: number): number {
    if (value < low) {
      return low
    }
    if (value > high) {
      return high
    }
    return value
  }

  private pad2(value: number): string {
    const rounded = Math.round(this.clamp(value, 0, 255))
    return rounded < 16 ? `0${rounded.toString(16)}` : rounded.toString(16)
  }

  private hsvToHex(h: number, s: number, v: number): string {
    const c = v * s
    const hp = (h % 360) / 60
    const x = c * (1 - Math.abs((hp % 2) - 1))
    let r = 0
    let g = 0
    let b = 0
    if (hp < 1) {
      r = c
      g = x
    } else if (hp < 2) {
      r = x
      g = c
    } else if (hp < 3) {
      g = c
      b = x
    } else if (hp < 4) {
      g = x
      b = c
    } else if (hp < 5) {
      r = x
      b = c
    } else {
      r = c
      b = x
    }
    const m = v - c
    return `#${this.pad2((r + m) * 255)}${this.pad2((g + m) * 255)}${this.pad2((b + m) * 255)}`
  }

  private hexToHsv(hex: string): number[] {
    let digits = hex.trim()
    if (digits.startsWith('#')) {
      digits = digits.substring(1)
    }
    if (digits.length !== 6) {
      return [0, 1, 1]
    }
    const r = parseInt(digits.substring(0, 2), 16) / 255
    const g = parseInt(digits.substring(2, 4), 16) / 255
    const b = parseInt(digits.substring(4, 6), 16) / 255
    const max = Math.max(r, Math.max(g, b))
    const min = Math.min(r, Math.min(g, b))
    const delta = max - min
    let h = 0
    if (delta > 0.00001) {
      if (max === r) {
        h = 60 * (((g - b) / delta) % 6)
      } else if (max === g) {
        h = 60 * ((b - r) / delta + 2)
      } else {
        h = 60 * ((r - g) / delta + 4)
      }
    }
    if (h < 0) {
      h += 360
    }
    const s = max <= 0 ? 0 : delta / max
    return [h, s, max]
  }

  private pickerHex(): string {
    return this.hsvToHex(this.pickerHue, this.pickerSat, this.pickerVal)
  }

  private pickerR(): number {
    return parseInt(this.pickerHex().substring(1, 3), 16)
  }

  private pickerG(): number {
    return parseInt(this.pickerHex().substring(3, 5), 16)
  }

  private pickerB(): number {
    return parseInt(this.pickerHex().substring(5, 7), 16)
  }

  private hueHex(): string {
    return this.hsvToHex(this.pickerHue, 1, 1)
  }

  private openPicker(action: string, title: string, seed: string): void {
    const hsv = this.hexToHsv(seed)
    this.pickerHue = hsv[0]
    this.pickerSat = hsv[1]
    this.pickerVal = hsv[2]
    this.pickerAction = action
    this.pickerTitle = title
    this.pickerVisible = true
  }

  private pickSV(x: number, y: number): void {
    this.pickerSat = this.clamp(x / SV_W, 0, 1)
    this.pickerVal = 1 - this.clamp(y / SV_H, 0, 1)
  }

  private pickHue(x: number): void {
    this.pickerHue = this.clamp(x / SV_W, 0, 1) * 360
  }

  private svColors(): Array<[string, number]> {
    return [['#FFFFFF', 0], [this.hueHex(), 1]]
  }

  private shadeColors(): Array<[string, number]> {
    return [['#00000000', 0], ['#000000', 1]]
  }

  private hueColors(): Array<[string, number]> {
    return [
      ['#FF0000', 0],
      ['#FFFF00', 0.17],
      ['#00FF00', 0.33],
      ['#00FFFF', 0.5],
      ['#0000FF', 0.67],
      ['#FF00FF', 0.83],
      ['#FF0000', 1]
    ]
  }

  @Builder
  colorPickerPage() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Text('←')
          .fontSize(20)
          .fontColor(this.theme.fg)
          .width(44)
          .height(44)
          .textAlign(TextAlign.Center)
          .borderRadius(22)
          .glassField()
          .focusable(true)
          .accessibilityText(this.t('back'))
          .onClick(() => {
            this.pickerVisible = false
          })
        Text(this.pickerTitle)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.fg)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column({ space: 14 }) {
        Stack({ alignContent: Alignment.TopStart }) {
          Row()
            .width(SV_W)
            .height(SV_H)
            .linearGradient({ angle: 90, colors: this.svColors() })
          Row()
            .width(SV_W)
            .height(SV_H)
            .linearGradient({ angle: 180, colors: this.shadeColors() })
          Circle()
            .width(14)
            .height(14)
            .fill(Color.Transparent)
            .stroke('#FFFFFF')
            .strokeWidth(2)
            .position({
              x: this.pickerSat * (SV_W - 14),
              y: (1 - this.pickerVal) * (SV_H - 14)
            })
        }
        .width(SV_W)
        .height(SV_H)
        .borderRadius(10)
        .clip(true)
        .onTouch((event: TouchEvent) => {
          if (event.touches.length > 0) {
            this.pickSV(event.touches[0].x, event.touches[0].y)
          }
        })

        Stack({ alignContent: Alignment.TopStart }) {
          Row()
            .width(SV_W)
            .height(HUE_H)
            .linearGradient({ angle: 90, colors: this.hueColors() })
          Circle()
            .width(14)
            .height(14)
            .fill(this.hueHex())
            .stroke('#FFFFFF')
            .strokeWidth(2)
            .position({ x: (this.pickerHue / 360) * (SV_W - 14), y: 2 })
        }
        .width(SV_W)
        .height(HUE_H)
        .borderRadius(9)
        .clip(true)
        .onTouch((event: TouchEvent) => {
          if (event.touches.length > 0) {
            this.pickHue(event.touches[0].x)
          }
        })

        Row({ space: 12 }) {
          Circle()
            .width(44)
            .height(44)
            .fill(this.pickerHex())
            .stroke(this.theme.lineStrong)
            .strokeWidth(1)
          Column({ space: 2 }) {
            Text(this.pickerHex().toUpperCase())
              .fontSize(15)
              .fontColor(this.theme.fg)
            Text(`R ${this.pickerR()} · G ${this.pickerG()} · B ${this.pickerB()}`)
              .fontSize(12)
              .fontColor(this.theme.fgDim)
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width(SV_W)
        .alignItems(VerticalAlign.Center)

        Row({ space: 10 }) {
          Button(this.t('cancel'))
            .fontSize(13)
            .height(44)
            .padding({ left: 18, right: 18 })
            .borderRadius(22)
            .glassField()
            .fontColor(this.theme.fg)
            .onClick(() => {
              this.pickerVisible = false
            })
          Button('OK')
            .fontSize(13)
            .height(44)
            .padding({ left: 22, right: 22 })
            .borderRadius(22)
            .glassAccent()
            .fontColor(this.theme.onAccent)
            .onClick(() => {
              const hex = this.pickerHex()
              this.send(this.pickerAction, hex)
              this.pickerVisible = false
            })
        }
        .width(SV_W)
        .justifyContent(FlexAlign.End)
      }
      .width('100%')
      .layoutWeight(1)
      .padding(24)
      .glassCard()
      .borderRadius(16)
      .alignItems(HorizontalAlign.Center)
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.theme.scrim)
        .opacity(this.shellIn ? 1 : 0)
        .onClick(() => this.closeWithAnimation())

      Column() {
        Row() {
          Text(this.title())
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme.fg)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('×')
            .fontSize(20)
            .fontColor(this.theme.fgMuted)
            .textAlign(TextAlign.Center)
            .width(44)
            .height(44)
            .borderRadius(22)
            // r167：浮层右上角的关闭钮改成玻璃圆钮，跟首页/顶栏同一套材质。
            .backgroundColor(glassFill(this.material, this.theme.card))
            .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
            .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
            .shadow(glassShadow(this.theme.dark))
            .id('shell-close')
            .onClick(() => this.closeWithAnimation())
            .focusable(true)
            .tabIndex(0)
            .accessibilityText('关闭')
        }
        .width('100%')
        .height(68)
        .padding({ left: 24, right: 16 })
        .alignItems(VerticalAlign.Center)

        Row() {
          if (this.isSettings()) {
            Column() {
              Stack({ alignContent: Alignment.TopStart }) {
                // r170：选中态不再是一块底色，而是一块染色玻璃滑块——点哪个
                // 页签，它就竖着滑过去（position + 隐式动画）。
                Column()
                  .width('100%')
                  .height(44)
                  .borderRadius(22)
                  .glassThumb()
                  .position({ x: 0, y: this.tabPick * 44 })
                  .animation({ duration: 260, curve: Curve.FastOutSlowIn })

                Column() {
                  ForEach(this.settings.pages, (page: ShellPage, index: number) => {
                    // 一条 44 vp 的整行文字就是命中区：Row 包 Text 时 Row 获不了焦，
                    // 触摸又会和 Text 的 onClick 各发一次 settings.page（r161）。
                    Text(page.label)
                      .fontSize(13)
                      .fontWeight(this.tabPick === index ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor(this.tabPick === index ? tintInk(this.material, this.theme.fg, this.theme.onAccent) : this.theme.fgMuted)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                      .height(44)
                      .padding({ left: 14, right: 10 })
                      .textAlign(TextAlign.Start)
                      .focusable(true)
                      .tabIndex(0)
                      .onClick(() => this.pickTab(page.page, index))
                  }, (page: ShellPage) => `${page.id}-${page.label}`)
                }
                .width('100%')
              }
              .width('100%')
            }
            .width(196)
            .height('100%')
            .padding({ left: 10, right: 10, top: 4 })
            .alignItems(HorizontalAlign.Start)
          }

          Column() {
            if (this.isSettings() && this.pickerVisible) {
              this.colorPickerPage()
            } else if (this.isSettings()) {
              this.settingsPage()
            } else {
              this.infoPage()
            }
          }
          .layoutWeight(1)
          .height('100%')
          .padding({
            left: this.isSettings() ? 6 : 24,
            right: this.isSettings() ? 20 : 24,
            top: this.isSettings() ? 6 : 10,
            bottom: 20
          })
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('92%')
      .height('86%')
      .constraintSize({ maxWidth: 980, maxHeight: 760 })
      // r170：浮层本身是「最上面那层玻璃」——用原生 backgroundEffect（模糊 +
      // 饱和度 + 自己的半透明底），背后的首页隔着磨砂真的透上来；里面再套卡片、
      // 卡片上再套按钮，三层玻璃各自透一档。
      // r171：无材质时 backgroundEffect 整层不画，浮层要靠这块实底立住。
      .backgroundColor(glassBase(this.material, this.theme.window))
      .backgroundEffect(glassEffect(this.material, this.theme.dark, this.theme.window))
      .borderRadius(26)
      .border({ width: 1, color: materialIndex(this.material) === 0 ? this.theme.line : rimLight(this.material, this.theme.dark) })
      .shadow({ radius: 56, color: '#3D000000', offsetY: 20 })
      .opacity(this.shellIn ? 1 : 0)
      .scale({ x: this.shellIn ? 1 : 0.94, y: this.shellIn ? 1 : 0.94 })
      .clip(true)
      .onAreaChange(() => {
        if (this.shellOpenAt > 0) {
          const openMs = Date.now() - this.shellOpenAt
          this.shellOpenAt = 0
          hilog.info(DOMAIN, 'shell', '%{public}s', `overlay appeared openMs=${openMs}`)
          // 设备上三方应用的 hilog 读不到，这条同时走 Rust 日志（`shell: action`）。
          this.send('shell.openMs.' + openMs, '')
        }
      })
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
    .focusable(true)
    // 退场 180 ms 里卡片还在树上但已经淡到 0；这段时间不能继续吃点击，
    // 否则关掉设置后马上点顶栏会被空遮罩吞掉一次（r159 遗留，r160 修）。
    .hitTestBehavior(this.shellIn ? HitTestMode.Default : HitTestMode.None)
    .id('shell-overlay')
  }

  // ── 设置 ──────────────────────────────────────────────────────────────

  @Builder
  settingsPage() {
    if (this.settings.tab === 0) {
      Scroll() {
        Column({ space: 10 }) {
          ForEach(this.settings.general, (row: ShellRow) => {
            this.rowView(row)
          }, (row: ShellRow) => JSON.stringify(row))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ bottom: 12 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
    } else if (this.settings.tab === 1) {
      Scroll() {
        Column({ space: 10 }) {
          // r166：界面材质（无 / 薄 / 常规 / 厚）。写在 Rust 行前面，因为它管的是
          // 这一层原生壳本身：改完立刻能看到浮层、顶栏、首页一起变。
          this.materialRow()
          ForEach(this.settings.appearance, (row: ShellRow) => {
            this.rowView(row)
          }, (row: ShellRow) => row.kind === 'segmented'
            ? `seg-${row.id ?? ''}`
            : JSON.stringify(row))
          Text(this.settings.texts.switchNote)
            .fontSize(12)
            .fontColor(this.theme.fgDim)
            .lineHeight(18)
            .padding({ left: 4, right: 4, top: 6 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ bottom: 12 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
    } else if (this.settings.tab === 2) {
      this.modelPage(false)
    } else if (this.settings.tab === 3) {
      this.modelPage(true)
    } else if (this.settings.tab === 4) {
      this.automationPage()
    } else if (this.settings.tab === 7) {
      this.shortcutsPage()
    } else if (this.settings.tab === 6) {
      this.versionPage()
    } else if (this.settings.tab === 5) {
      this.aboutPage()
    } else {
      this.notMigratedPage()
    }
  }

  @Builder
  materialRow() {
    Column({ space: 12 }) {
      Column({ space: 3 }) {
        Text('界面材质')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.fg)
        Text('原生外壳（首页 / 顶栏 / 浮层）背后的模糊与透光。关掉即实色，最省电。')
          .fontSize(12)
          .fontColor(this.theme.fgDim)
          .maxLines(2)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      // r170：四档材质变成「轨道 + 染色玻璃滑块」，选哪一档滑块就滑过去。
      // 轨道留 3 vp 内边距，量宽度的那层不吃内边距，滑块落点才准。
      Column() {
        Stack({ alignContent: Alignment.TopStart }) {
          Column()
            .width(this.materialTrackW > 0 ? this.materialTrackW / 4 : 0)
            .height(38)
            .borderRadius(19)
            .glassThumb()
            .position({ x: materialIndex(this.material) * this.materialTrackW / 4, y: 0 })
            .animation({ duration: 260, curve: Curve.FastOutSlowIn })

          Row() {
            ForEach(materialLabels(), (label: string, index: number) => {
              Text(label)
                .layoutWeight(1)
                .fontSize(13)
                .fontColor(materialIndex(this.material) === index ? tintInk(this.material, this.theme.fg, this.theme.onAccent) : this.theme.fgMuted)
                .textAlign(TextAlign.Center)
                .height(38)
                .focusable(true)
                .tabIndex(0)
                .responseRegion({ x: 0, y: -3, width: '100%', height: 44 })
                .accessibilityText(`界面材质 ${label}`)
                .onClick(() => {
                  this.material = index
                })
            }, (label: string) => label)
          }
          .width('100%')
          .height(38)
        }
        .width('100%')
        .height(38)
        .onAreaChange((_oldValue: Area, newValue: Area) => {
          this.materialTrackW = Number(newValue.width)
        })
      }
      .width('100%')
      .padding(3)
      .glassField()
      .borderRadius(22)
    }
    .width('100%')
    .padding({ left: 18, right: 14, top: 14, bottom: 14 })
    .glassCard()
    .borderRadius(16)
  }

  @Builder
  rowView(row: ShellRow) {
    if (row.kind === 'select') {
      Row() {
        Column({ space: 3 }) {
          Text(row.title ?? '')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
            .maxLines(1)
          if (row.hint !== undefined && row.hint.length > 0) {
            Text(row.hint)
              .fontSize(12)
              .fontColor(this.theme.fgDim)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Select(this.selectOptions(row.options))
          .selected(row.value ?? 0)
          .value((row.options !== undefined && (row.value ?? 0) < row.options.length)
            ? row.options[row.value ?? 0] : '')
          .font({ size: 13 })
          .fontColor(this.theme.fg)
          .glassField()
          .borderRadius(22)
          .height(44)
          .constraintSize({ maxWidth: 210 })
          .enabled(row.enabled ?? true)
          .tabIndex(0)
          .onSelect((index: number) => this.send(`settings.${row.id ?? ''}`, index))
      }
      .width('100%')
      .constraintSize({ minHeight: 64 })
      .padding({ left: 18, right: 14, top: 10, bottom: 10 })
      .glassCard()
      .borderRadius(16)
    } else if (row.kind === 'switch') {
      Row() {
        Column({ space: 3 }) {
          Text(row.title ?? '')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
            .maxLines(1)
          if (row.hint !== undefined && row.hint.length > 0) {
            Text(row.hint)
              .fontSize(12)
              .fontColor(this.theme.fgDim)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Toggle({ type: ToggleType.Switch, isOn: row.on ?? false })
          .selectedColor(this.theme.accent)
          .width(44)
          .height(26)
          // 视觉仍是 44×26，命中补到 44×44（M3-b）。
          .responseRegion({ x: 0, y: -9, width: 44, height: 44 })
          .enabled(row.enabled ?? true)
          .tabIndex(0)
          .onChange((isOn: boolean) => this.send(`settings.${row.id ?? ''}`, isOn))
      }
      .width('100%')
      .constraintSize({ minHeight: 64 })
      .padding({ left: 18, right: 16, top: 10, bottom: 10 })
      .glassCard()
      .borderRadius(16)
    } else if (row.kind === 'segmented') {
      Row() {
        Column({ space: 3 }) {
          Text(row.title ?? '')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        // r170：主题分段和首页排序同一套做法——玻璃轨道 + 染色玻璃滑块，
        // 两格等宽，滑块在两格之间滑动。选中值走 this.themePick（本地状态），
        // 不读 row.value：这一行在 ForEach 里是稳定 key，行不会重建，滑块才动得起来。
        Column() {
          Stack({ alignContent: Alignment.TopStart }) {
            Column()
              .width(this.themeTrackW > 0 ? this.themeTrackW / 2 : 0)
              .height(38)
              .borderRadius(19)
              .glassThumb()
              .position({ x: this.themePick * this.themeTrackW / 2, y: 0 })
              .animation({ duration: 260, curve: Curve.FastOutSlowIn })

            Row() {
              ForEach(row.options !== undefined ? row.options : [], (label: string, index: number) => {
                Text(label)
                  .layoutWeight(1)
                  .fontSize(13)
                  .fontColor(this.themePick === index ? tintInk(this.material, this.theme.fg, this.theme.onAccent) : this.theme.fgMuted)
                  .textAlign(TextAlign.Center)
                  .height(38)
                  .focusable(true)
                  .tabIndex(0)
                  .responseRegion({ x: 0, y: -3, width: '100%', height: 44 })
                  .onClick(() => this.pickTheme(index))
              }, (label: string, index: number) => `${row.id ?? ''}-${index}-${label}`)
            }
            .width('100%')
            .height(38)
          }
          .width('100%')
          .height(38)
          .onAreaChange((_oldValue: Area, newValue: Area) => {
            this.themeTrackW = Number(newValue.width)
          })
        }
        .width(SEG_ITEM_W * 2)
        .padding(3)
        .glassField()
        .borderRadius(21)
      }
      .width('100%')
      .constraintSize({ minHeight: 64 })
      .padding({ left: 18, right: 14, top: 10, bottom: 10 })
      .glassCard()
      .borderRadius(16)
    } else if (row.kind === 'swatches') {
      Column({ space: 12 }) {
        Column({ space: 3 }) {
          Text(row.title ?? '')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
          if (row.hint !== undefined && row.hint.length > 0) {
            Text(row.hint)
              .fontSize(12)
              .fontColor(this.theme.fgDim)
              .maxLines(2)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Row({ space: 10 }) {
          ForEach(row.colors !== undefined ? row.colors : this.theme.palette,
            (colour: string, index: number) => {
              Stack() {
                Circle()
                  .width(24)
                  .height(24)
                  .fill(colour)
                if (row.choice === index && row.customSet !== true) {
                  Circle()
                    .width(32)
                    .height(32)
                    .fill(Color.Transparent)
                    .stroke(this.theme.accent)
                    .strokeWidth(2)
                }
              }
              .width(34)
              .height(34)
              // 色点视觉 34，命中 44（M3-b）。
              .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
              .focusable(true)
              .tabIndex(0)
              .onClick(() => {
                const action = row.id === 'playheadColor' ? 'settings.playhead' : `settings.${row.id ?? ''}`
                this.send(action, index)
              })
              .accessibilityText(row.names !== undefined && index < row.names.length ? row.names[index] : colour)
            }, (colour: string, index: number) => `${row.id ?? ''}-${index}-${colour}-${row.choice === index}-${row.customSet}`)

          // 第七个点是「任意颜色」，开原生取色器；不喜欢取色器的人仍可从
          // About 页回退到 Slint 设置里挑。
          Stack() {
            Circle()
              .width(24)
              .height(24)
              .fill(row.customSet === true && row.custom !== undefined ? row.custom : this.theme.field)
            if (row.customSet !== true) {
              Text('+')
                .fontSize(16)
                .fontColor(this.theme.fgDim)
            } else {
              Circle()
                .width(32)
                .height(32)
                .fill(Color.Transparent)
                .stroke(this.theme.accent)
                .strokeWidth(2)
            }
          }
          .width(34)
          .height(34)
          .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
          .focusable(true)
          .tabIndex(0)
          .onClick(() => {
            const action = row.id === 'playheadColor' ? 'settings.playheadCustom' : 'settings.accentCustom'
            const seed = row.customSet === true && row.custom !== undefined
              ? row.custom : (row.id === 'playheadColor' ? this.theme.playhead : this.theme.accent)
            this.openPicker(action, row.title ?? '', seed)
          })
          .accessibilityText(this.t('custom'))

          if (row.names !== undefined && row.choice !== undefined) {
            Text(row.customSet === true ? this.t('custom')
              : (row.choice >= 0 && row.choice < row.names.length ? row.names[row.choice] : ''))
              .fontSize(12)
              .fontColor(this.theme.fgMuted)
              .layoutWeight(1)
              .textAlign(TextAlign.End)
          }
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 18, right: 18, top: 14, bottom: 16 })
      .glassCard()
      .borderRadius(16)
    } else if (row.kind === 'note') {
      Column({ space: 6 }) {
        Text(row.title ?? '')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.fg)
        Text(row.body ?? '')
          .fontSize(12)
          .fontColor(this.theme.fgMuted)
          .lineHeight(19)
      }
      .width('100%')
      .padding({ left: 18, right: 18, top: 14, bottom: 16 })
      .glassCard()
      .borderRadius(16)
      .alignItems(HorizontalAlign.Start)
    } else if (row.kind === 'footnote') {
      Text(row.text ?? '')
        .fontSize(12)
        .fontColor(this.theme.fgDim)
        .padding({ left: 4, top: 2 })
    }
  }

  @Builder
  notMigratedPage() {
    Column({ space: 14 }) {
      Text(this.pageLabel())
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.fg)
      Text(this.t('openLegacy'))
        .fontSize(13)
        .fontColor(this.theme.fgMuted)
        .lineHeight(20)
      Button(this.t('openLegacy'))
        .fontSize(13)
        .height(44)
        .padding({ left: 20, right: 20 })
        .borderRadius(22)
        .glassAccent()
        .fontColor(this.theme.onAccent)
        .onClick(() => this.send('settings.openLegacy', this.settings.tab))
    }
    .width('100%')
    .padding(22)
    .glassCard()
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
  }

  private pageLabel(): string {
    for (let i = 0; i < this.settings.pages.length; i += 1) {
      if (this.settings.pages[i].page === this.settings.tab) {
        return this.settings.pages[i].label
      }
    }
    return this.t('title')
  }

  // ── 语音识别 / 语音：模型列表 ─────────────────────────────────────────

  @Builder
  modelPage(voices: boolean) {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 6 }) {
          Text(voices ? this.t('voices') : this.t('models'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
          if (!voices) {
            Text(this.t('modelsNotProvided'))
              .fontSize(12)
              .fontColor(this.theme.fgMuted)
              .lineHeight(19)
          }
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 14, bottom: 14 })
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        ForEach(voices ? this.settings.models.voices : this.settings.models.transcribers,
          (model: ShellModel) => {
            this.modelRow(model)
          },
          (model: ShellModel) => `${JSON.stringify(model)}-${this.importingId === model.id}`)

        Row({ space: 8 }) {
          Text(this.settings.models.disk)
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .layoutWeight(1)
          Text(`✓ ${this.t('runsLocally')}`)
            .fontSize(12)
            .fontColor(this.theme.accent)
        }
        .width('100%')
        .padding({ left: 6, right: 6, top: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  @Builder
  modelRow(model: ShellModel) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Circle()
          .width(16)
          .height(16)
          .fill(model.active ? this.theme.accent : Color.Transparent)
          .stroke(model.active ? this.theme.accent
            : (model.installed ? this.theme.lineStrong : this.theme.fieldHover))
          .strokeWidth(model.active ? 5 : 1.5)

        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(model.name)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (model.active) {
              Text(this.t('inUse'))
                .fontSize(10)
                .fontColor(this.theme.onAccent)
                .backgroundColor(this.theme.accent)
                .borderRadius(7)
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            }
          }
          Text(model.note)
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 8 }) {
            Row({ space: 2 }) {
              ForEach([0, 1, 2, 3, 4], (step: number) => {
                Row()
                  .width(4)
                  .height(9)
                  .borderRadius(2)
                  .backgroundColor(step < model.accuracy ? this.theme.accent : this.theme.fieldHover)
              }, (step: number) => `${model.id}-pip-${step}-${model.accuracy}`)
            }
            Text(model.size)
              .fontSize(11)
              .fontColor(this.theme.fgDim)
            if (model.downloading) {
              Text(model.transferred)
                .fontSize(11)
                .fontColor(this.theme.fgMuted)
            }
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (model.downloading) {
          Text(this.t('cancel'))
            .fontSize(12)
            .fontColor(this.theme.fg)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(14)
            .glassField()
            .responseRegion({ x: 0, y: -10, width: '100%', height: 44 })
            .onClick(() => this.send('settings.modelCancel', model.id))
        } else if (model.installed) {
          Text(this.t('delete'))
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(14)
            .glassField()
            .responseRegion({ x: 0, y: -10, width: '100%', height: 44 })
            .onClick(() => this.send('settings.modelRemove', model.id))
        } else {
          Text(this.t('importModel'))
            .fontSize(12)
            .fontColor(this.theme.fg)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(14)
            .glassField()
            .responseRegion({ x: 0, y: -10, width: '100%', height: 44 })
            .onClick(() => {
              this.importingId = this.importingId === model.id ? '' : model.id
              this.importUrl = ''
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .onClick(() => {
        if (model.installed && !model.active) {
          this.send('settings.modelActivated', model.id)
        }
      })

      if (model.downloading) {
        Column({ space: 4 }) {
          Progress({ value: model.progress * 100, total: 100, type: ProgressType.Linear })
            .color(this.theme.accent)
            .backgroundColor(glassFill(this.material, this.theme.field))
            .width('100%')
            .height(4)
        }
        .width('100%')
      }

      if (model.problem.length > 0 && !model.downloading && !model.installed) {
        Column({ space: 6 }) {
          Text(model.problem)
            .fontSize(12)
            .fontColor('#FF6B6B')
            .lineHeight(17)
          if (model.manual) {
            Text(this.t('chooseFile'))
              .fontSize(12)
              .fontColor(this.theme.fg)
              .padding({ left: 12, right: 12, top: 5, bottom: 5 })
              .borderRadius(14)
              .glassField()
              .responseRegion({ x: 0, y: -10, width: '100%', height: 44 })
              .onClick(() => this.send('settings.modelChooseFile', model.id))
          }
        }
        .width('100%')
        .padding({ left: 26 })
        .alignItems(HorizontalAlign.Start)
      }

      if (!model.installed && !model.downloading && this.importingId === model.id) {
        Column({ space: 8 }) {
          Text(`${model.file} · ${model.size}`)
            .fontSize(12)
            .fontColor(this.theme.fgDim)
          Row({ space: 8 }) {
            TextInput({ text: this.importUrl, placeholder: this.t('modelUrlPlaceholder') })
              .layoutWeight(1)
              .height(44)
              .fontSize(12)
              .fontColor(this.theme.fg)
              .placeholderColor(this.theme.fgDim)
              .glassField()
              .borderRadius(10)
              .padding({ left: 10, right: 10 })
              .onChange((value: string) => {
                this.importUrl = value
              })
            Text(this.t('downloadFromUrl'))
              .fontSize(12)
              .fontColor(this.importUrl.length > 0 ? this.theme.onAccent : this.theme.fgDim)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(16)
              .backgroundColor(this.importUrl.length > 0
                ? glassFill(this.material, this.theme.accent)
                : glassFill(this.material, this.theme.field))
              .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
              .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
              .responseRegion({ x: 0, y: -7, width: '100%', height: 44 })
              .onClick(() => {
                if (this.importUrl.length === 0) {
                  return
                }
                const payload = `{"id":${JSON.stringify(model.id)},"url":${JSON.stringify(this.importUrl)}}`
                this.sendJson('settings.modelImported', payload)
                this.importingId = ''
                this.importUrl = ''
              })
            Text(this.t('chooseFile'))
              .fontSize(12)
              .fontColor(this.theme.fg)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(16)
              .glassField()
              .responseRegion({ x: 0, y: -7, width: '100%', height: 44 })
              .onClick(() => this.send('settings.modelChooseFile', model.id))
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 26 })
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(model.active
      ? glassTint(this.material, this.theme.accent)
      : glassFill(this.material, this.theme.field))
    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
    .borderRadius(14)
    .border({
      width: 1,
      color: model.active ? this.theme.accent : glassEdge(this.material, this.theme.dark)
    })
  }

  // ── 自动化：API 服务器 ────────────────────────────────────────────────

  @Builder
  automationPage() {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 10 }) {
          Row() {
            Column({ space: 3 }) {
              Text(this.t('scriptsAndApps'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme.fg)
              Text(this.t('servesApi'))
                .fontSize(12)
                .fontColor(this.theme.fgDim)
                .lineHeight(17)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Toggle({ type: ToggleType.Switch, isOn: this.settings.server.enabled })
              .selectedColor(this.theme.accent)
              .width(44)
              .height(26)
              .onChange((isOn: boolean) => this.send('settings.serverEnabled', isOn))
          }
          .width('100%')

          Row({ space: 8 }) {
            Circle()
              .width(8)
              .height(8)
              .fill(this.settings.server.state === 1 ? this.theme.accent
                : (this.settings.server.state === 2 ? '#FF6B6B' : this.theme.fgDim))
            Text(this.settings.server.status)
              .fontSize(12)
              .fontColor(this.settings.server.state === 2 ? '#FF6B6B' : this.theme.fgMuted)
              .layoutWeight(1)
              .lineHeight(17)
          }
          .width('100%')

          Text(this.t('agentsConnectWithMcp'))
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .lineHeight(17)
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 10 }) {
          Text(this.t('address'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
          Text(this.t('addressHint'))
            .fontSize(12)
            .fontColor(this.theme.fgDim)
            .lineHeight(17)
          Row({ space: 0 }) {
            TextInput({
              text: this.hostEditing ? this.hostDraft : this.settings.server.host,
              placeholder: '127.0.0.1'
            })
              .layoutWeight(1)
              .height(44)
              .fontSize(12)
              .fontColor(this.theme.fg)
              .placeholderColor(this.theme.fgDim)
              .glassField()
              .borderRadius({ topLeft: 10, bottomLeft: 10, topRight: 0, bottomRight: 0 })
              .padding({ left: 10, right: 8 })
              .onFocus(() => {
                this.hostEditing = true
                this.hostDraft = this.settings.server.host
              })
              .onBlur(() => {
                this.hostEditing = false
                this.send('settings.serverHost', this.hostDraft)
              })
              .onChange((value: string) => {
                this.hostDraft = value
              })
            Text(':')
              .width(10)
              .fontSize(13)
              .fontColor(this.theme.fgDim)
              .textAlign(TextAlign.Center)
            TextInput({
              text: this.portEditing ? this.portDraft : `${this.settings.server.port}`,
              placeholder: '7420'
            })
              .width(72)
              .height(44)
              .type(InputType.Number)
              .fontSize(12)
              .fontColor(this.theme.fg)
              .placeholderColor(this.theme.fgDim)
              .glassField()
              .borderRadius({ topLeft: 0, bottomLeft: 0, topRight: 10, bottomRight: 10 })
              .padding({ left: 8, right: 8 })
              .onFocus(() => {
                this.portEditing = true
                this.portDraft = `${this.settings.server.port}`
              })
              .onBlur(() => {
                this.portEditing = false
                let port = parseInt(this.portDraft)
                if (isNaN(port)) {
                  port = this.settings.server.port
                }
                port = this.clamp(port, 0, 65535)
                this.send('settings.serverPort', Math.round(port))
              })
              .onChange((value: string) => {
                this.portDraft = value
              })
          }
          .width('100%')

          if (!this.settings.server.local) {
            Row({ space: 10 }) {
              Text(this.t('exposedAddressWarning'))
                .fontSize(12)
                .fontColor(this.theme.fg)
                .layoutWeight(1)
                .lineHeight(17)
              Text(this.t('thisComputerOnly'))
                .fontSize(12)
                .fontColor(this.theme.fg)
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .borderRadius(14)
                .glassField()
                .responseRegion({ x: 0, y: -9, width: '100%', height: 44 })
                .onClick(() => this.send('settings.serverHost', '127.0.0.1'))
            }
            .width('100%')
            .padding(10)
            .backgroundColor('#33FF6B6B')
            .borderRadius(10)
          }
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 10 }) {
          Text(this.t('token'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
          Text(this.t('whatConnectionMustPresent'))
            .fontSize(12)
            .fontColor(this.theme.fgDim)
            .lineHeight(17)
          Row({ space: 8 }) {
            TextInput({
              text: this.tokenEditing ? this.tokenDraft : this.settings.server.token,
              placeholder: this.t('none')
            })
              .layoutWeight(1)
              .height(44)
              .type(this.tokenShown ? InputType.Normal : InputType.Password)
              .fontSize(12)
              .fontColor(this.theme.fg)
              .placeholderColor(this.theme.fgDim)
              .glassField()
              .borderRadius(10)
              .padding({ left: 10, right: 10 })
              .onFocus(() => {
                this.tokenEditing = true
                this.tokenDraft = this.settings.server.token
              })
              .onBlur(() => {
                this.tokenEditing = false
                this.send('settings.serverToken', this.tokenDraft)
              })
              .onChange((value: string) => {
                this.tokenDraft = value
              })
            Text(this.tokenShown ? this.t('hideTheToken') : this.t('showTheToken'))
              .fontSize(12)
              .fontColor(this.theme.fgMuted)
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .borderRadius(14)
              .glassField()
              .responseRegion({ x: 0, y: -8, width: '100%', height: 44 })
              .onClick(() => {
                this.tokenShown = !this.tokenShown
              })
            Text(this.tokenCopied ? '✓' : this.t('copyTheToken'))
              .fontSize(12)
              .fontColor(this.tokenCopied ? this.theme.accent : this.theme.fgMuted)
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .borderRadius(14)
              .glassField()
              .responseRegion({ x: 0, y: -8, width: '100%', height: 44 })
              .onClick(() => {
                const token = this.tokenEditing ? this.tokenDraft : this.settings.server.token
                if (token.length === 0) {
                  return
                }
                this.tokenCopied = true
                setTimeout(() => {
                  this.tokenCopied = false
                }, 1500)
                this.copy(token, 'token')
              })
            Text(this.t('newToken'))
              .fontSize(12)
              .fontColor(this.theme.fg)
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .borderRadius(14)
              .glassField()
              .responseRegion({ x: 0, y: -8, width: '100%', height: 44 })
              .onClick(() => this.send('settings.serverTokenGenerated', null))
          }
          .width('100%')
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  // ── 快捷键 ────────────────────────────────────────────────────────────

  @Builder
  shortcutsPage() {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 10 }) {
          Text(this.t('shortcutsHint'))
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .lineHeight(19)
          Column({ space: 2 }) {
            ForEach(this.settings.shortcuts, (row: ShellShortcut) => {
              Row({ space: 10 }) {
                Text(row.label)
                  .fontSize(13)
                  .fontColor(this.theme.fg)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.settings.capturing === row.id
                  ? this.t('press')
                  : (row.keys.length > 0 ? row.keys : '—'))
                  .fontSize(12)
                  .fontColor(this.settings.capturing === row.id ? this.theme.accent : this.theme.fg)
                  .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                  .borderRadius(8)
                  .backgroundColor(this.settings.capturing === row.id
                    ? Color.Transparent : glassFill(this.material, this.theme.field))
                  .border({
                    width: 1,
                    color: this.settings.capturing === row.id
                      ? this.theme.accent : glassEdge(this.material, this.theme.dark)
                  })
                if (row.custom) {
                  Text('↺')
                    .fontSize(13)
                    .fontColor(this.theme.fgMuted)
                    .width(26)
                    .height(24)
                    .textAlign(TextAlign.Center)
                    .borderRadius(8)
                    .glassField()
                    .responseRegion({ x: -9, y: -10, width: 44, height: 44 })
                    .focusable(true)
                    .accessibilityText(this.t('resetShortcut'))
                    .onClick(() => this.send('settings.shortcutReset', row.id))
                }
              }
              .width('100%')
              .height(44)
              .padding({ left: 12, right: 6 })
              .borderRadius(10)
              .backgroundColor(this.settings.capturing === row.id
                ? glassTint(this.material, this.theme.accent) : Color.Transparent)
              .focusable(true)
              .tabIndex(0)
              .onClick(() => this.send('settings.shortcutCapture', row.id))
            }, (row: ShellShortcut) => `${JSON.stringify(row)}-${this.settings.capturing === row.id}`)
          }
          .width('100%')

          Row() {
            Text(this.t('resetAll'))
              .fontSize(13)
              .fontColor(this.theme.fg)
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .borderRadius(18)
              .glassField()
              .responseRegion({ x: 0, y: -7, width: '100%', height: 44 })
              .onClick(() => this.send('settings.shortcutResetAll', null))
          }
          .width('100%')
          .height(44)
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  // ── 版本 ──────────────────────────────────────────────────────────────

  @Builder
  versionPage() {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 6 }) {
          Text(this.t('versionOf'))
            .fontSize(12)
            .fontColor(this.theme.fgDim)
          Text(this.settings.versionPage.version)
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme.fg)
          Text('更新由华为应用市场提供。')
            .fontSize(13)
            .fontColor(this.theme.fgMuted)
            .lineHeight(19)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 18, bottom: 18 })
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        // 上架合规：商店版不提供应用内下载/安装其他版本的能力，
        // 也不展示 GitHub 上游发布记录，避免被判定为绕过应用市场自更新。
        Column({ space: 8 }) {
          Text('PerlumeCut 的安装与更新由华为应用市场负责。')
            .fontSize(13)
            .fontColor(this.theme.fg)
            .lineHeight(20)
          Text('应用内不下载、不安装其他版本。')
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .lineHeight(19)
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  @Builder
  aboutPage() {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 4 }) {
          Text(this.settings.about.version)
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme.fg)
          Text('PerlumeCut')
            .fontSize(13)
            .fontColor(this.theme.fgMuted)
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 12 }) {
          Text(this.t('systemInformation'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
          ForEach(this.settings.about.facts, (fact: ShellFact) => {
            Row({ space: 12 }) {
              Text(fact.label)
                .fontSize(12)
                .fontColor(this.theme.fgMuted)
                .width(130)
                .maxLines(1)
              Text(fact.value)
                .fontSize(12)
                .fontColor(this.theme.fg)
                .layoutWeight(1)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }, (fact: ShellFact) => `${fact.label}-${fact.value}`)
          Row({ space: 10 }) {
            Button(this.copiedKey === 'system' ? this.t('copied') : this.t('copySystemInformation'))
              .fontSize(13)
              .height(44)
              .padding({ left: 16, right: 16 })
              .borderRadius(22)
              .glassField()
              .fontColor(this.copiedKey === 'system' ? this.theme.accent : this.theme.fg)
              .onClick(() => this.copy(this.settings.about.report, 'system'))
            if (this.settings.about.sharesLog) {
              Button(this.t('shareTheLog'))
                .fontSize(13)
                .height(44)
                .padding({ left: 16, right: 16 })
                .borderRadius(22)
                .glassField()
                .fontColor(this.theme.fg)
                .onClick(() => this.send('settings.showLog', null))
            }
          }
          .width('100%')
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Button(this.t('openLegacy'))
          .fontSize(13)
          .height(44)
          .padding({ left: 16, right: 16 })
          .borderRadius(22)
          .backgroundColor(Color.Transparent)
          .fontColor(this.theme.fgMuted)
          .onClick(() => this.send('settings.openLegacy', 5))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  // ── 文档 / 报告 ───────────────────────────────────────────────────────

  @Builder
  infoPage() {
    if (this.isReport()) {
      this.reportPage()
    } else {
      this.docsPage()
    }
  }

  @Builder
  docsPage() {
    Scroll() {
      Column({ space: 10 }) {
        if (this.info.chapters.length > 0) {
          Row() {
            Text(this.ti('chapter'))
              .fontSize(13)
              .fontColor(this.theme.fgMuted)
              .layoutWeight(1)
            Select(this.selectOptions(this.info.chapters))
              .selected(this.info.chapter)
              .value(this.info.chapter < this.info.chapters.length ? this.info.chapters[this.info.chapter] : '')
              .font({ size: 13 })
              .fontColor(this.theme.fg)
              .glassField()
              .borderRadius(22)
              .height(44)
              .constraintSize({ maxWidth: 320 })
              .onSelect((index: number) => this.send('info.chapter', index))
          }
          .width('100%')
          .padding({ left: 18, right: 14, top: 10, bottom: 10 })
          .glassCard()
          .borderRadius(16)
          .alignItems(VerticalAlign.Center)
        }

        ForEach(this.info.sections, (section: ShellSection) => {
          Column({ space: 8 }) {
            if (section.title.length > 0) {
              Text(section.title)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme.fg)
            }
            Text(section.body)
              .fontSize(13)
              .fontColor(this.theme.fgMuted)
              .lineHeight(20)
              .width('100%')
          }
          .width('100%')
          .padding(18)
          .glassCard()
          .borderRadius(16)
          .alignItems(HorizontalAlign.Start)
        }, (section: ShellSection) => JSON.stringify(section))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }

  @Builder
  reportPage() {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 8 }) {
          Text(this.ti('feedbackIntro'))
            .fontSize(13)
            .fontColor(this.theme.fgMuted)
            .lineHeight(20)
          Text(this.ti('feedbackNote'))
            .fontSize(12)
            .fontColor(this.theme.fgDim)
            .lineHeight(18)
        }
        .width('100%')
        .padding(18)
        .glassCard()
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        if (this.info.repo.length > 0) {
          Column({ space: 10 }) {
            Text(this.ti('repository'))
              .fontSize(13)
              .fontColor(this.theme.fgMuted)
            Text(this.info.repo)
              .fontSize(13)
              .fontColor(this.theme.fg)
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
            Row({ space: 10 }) {
              Button(this.copiedKey === 'repo' ? this.ti('copied') : this.ti('copy'))
                .fontSize(13)
                .height(44)
                .padding({ left: 16, right: 16 })
                .borderRadius(22)
                .glassField()
                .fontColor(this.copiedKey === 'repo' ? this.theme.accent : this.theme.fg)
                .onClick(() => this.copy(this.info.repo, 'repo'))
              Button(this.ti('openInBrowser'))
                .fontSize(13)
                .height(44)
                .padding({ left: 16, right: 16 })
                .borderRadius(22)
                .glassField()
                .fontColor(this.theme.fg)
                .onClick(() => this.send('info.openLink', this.info.repo))
            }
          }
          .width('100%')
          .padding(18)
          .glassCard()
          .borderRadius(16)
          .alignItems(HorizontalAlign.Start)
        }

        if (this.info.email.length > 0) {
          Column({ space: 10 }) {
            Text(this.ti('email'))
              .fontSize(13)
              .fontColor(this.theme.fgMuted)
            Text(this.info.email)
              .fontSize(13)
              .fontColor(this.theme.fg)
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
            Row({ space: 10 }) {
              Button(this.copiedKey === 'email' ? this.ti('copied') : this.ti('copy'))
                .fontSize(13)
                .height(44)
                .padding({ left: 16, right: 16 })
                .borderRadius(22)
                .glassField()
                .fontColor(this.copiedKey === 'email' ? this.theme.accent : this.theme.fg)
                .onClick(() => this.copy(this.info.email, 'email'))
              Button(this.ti('openInBrowser'))
                .fontSize(13)
                .height(44)
                .padding({ left: 16, right: 16 })
                .borderRadius(22)
                .glassField()
                .fontColor(this.theme.fg)
                .onClick(() => this.send('info.openLink', `mailto:${this.info.email}`))
            }
          }
          .width('100%')
          .padding(18)
          .glassCard()
          .borderRadius(16)
          .alignItems(HorizontalAlign.Start)
        }

        Text(this.ti('versionOf'))
          .fontSize(12)
          .fontColor(this.theme.fgDim)
          .padding({ left: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 12 })
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }
}
