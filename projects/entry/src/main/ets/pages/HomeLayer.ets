// Phase 6 M2-a：原生首页（r158）。Rust 推来最近工程、新建表单和文案，
// 这里只绘制并把动作原样交回 `uiShellDispatch`；原生首页盖住 Slint 的
// 启动页时，Slint 侧只留窗口背景，等工程打开再把编辑器与标题栏放回来。
// AGPL-3.0-or-later。

import { hilog } from '@kit.PerformanceAnalysisKit'
import { fileUri } from '@kit.CoreFileKit'
import { PathShape } from '@kit.ArkUI'
import { blurMode, blurOf, materialIndex, rimLight, veil, glassFill, glassEffect, glassBase, glassTint, glassSheen, tintInk, buttonBlur, glassEdge, glassShadow, accentGlow, playGlassTop, playGlassMid, playGlassBottom, playSheen, playStreak, playRim, playContact, playInnerLight, playInnerShade } from '../common/Material'

const DOMAIN = 0x0000
/// 排序分段控件：两格等宽，滑块才有一个确定的落点（r170）。
const SORT_ITEM_W = 58
const SORT_PAD = 3
/// 空态播放三角（r173）：92×92 的框里画一个 66×74、圆角 7 的三角。
/// 注意：Path 的 commands 是按 px 解释的，而 width/height 是 vp——2x 屏上直接写
/// vp 数值会画成一半大、还贴在左上角。所以坐标统一由 vp 乘 vp2px(1) 生成。
const PLAY_BOX = 92

/// Path 的 commands 以 px 计，这里把 vp 坐标乘上屏幕密度再拼字符串。
/// 三角：左竖边 13、右尖 79、上 9、下 83（66×74，圆角 7），在 92 的框里居中。
function playTriangle(): string {
  const s = vp2px(1)
  const p = (v: number): string => (v * s).toFixed(1)
  return `M ${p(20)} ${p(9)} L ${p(72)} ${p(42.1)} Q ${p(79)} ${p(46)} ${p(72)} ${p(49.9)} `
    + `L ${p(20)} ${p(83)} Q ${p(13)} ${p(83)} ${p(13)} ${p(76)} `
    + `L ${p(13)} ${p(16)} Q ${p(13)} ${p(9)} ${p(20)} ${p(9)} Z`
}

interface HomeRecent {
  path: string
  name: string
  frame: string
  when: string
  length: string
  ratio: number
  missing: boolean
  poster: string
}

interface HomeChip {
  label: string
  ratio?: number
}

interface HomeStart {
  name: string
  location: string
  aspect: number
  size: number
  rate: number
  sizeReadout: string
  rateReadout: string
  customWidth: number
  customHeight: number
  customFps: number
  frameAspect: number
  canvas: string
  rateOptions: string[]
  error: string
  dropped: number
}

interface HomeData {
  recents: HomeRecent[]
  total: number
  query: string
  sort: number
  busy: boolean
  composing: boolean
  version: string
  capcut: boolean
  start: HomeStart
  aspects: HomeChip[]
  sizes: HomeChip[]
  rates: string[]
  texts: Record<string, string>
}

interface HomeTheme {
  dark: boolean
  accent: string
  accentSoft: string
  onAccent: string
  window: string
  card: string
  field: string
  fg: string
  fgMuted: string
  fgDim: string
  line: string
  lineStrong: string
  scrim: string
  launchPage: string
  launchPanel: string
  launchWell: string
  launchField: string
  launchRaised: string
  danger: string
  dangerSoft: string
}

interface HomeLinkItem {
  name: string
  label: string
  external: boolean
}

interface HomeEvent {
  type: string
  home?: HomeData
  theme?: HomeTheme
}

const EMPTY_START: HomeStart = {
  name: '', location: '', aspect: 0, size: 1, rate: 2,
  sizeReadout: '1920 x 1080', rateReadout: '24/1 fps',
  customWidth: 1920, customHeight: 1080, customFps: 24,
  frameAspect: 1.7777, canvas: '#000000', rateOptions: [], error: '', dropped: 0
}

const EMPTY_HOME: HomeData = {
  recents: [], total: 0, query: '', sort: 0, busy: false, composing: false,
  version: '', capcut: false,
  start: EMPTY_START,
  aspects: [], sizes: [], rates: [],
  texts: JSON.parse('{}') as Record<string, string>
}

const EMPTY_THEME: HomeTheme = {
  dark: true,
  accent: '#CBF53F',
  accentSoft: '#33CBF53F',
  onAccent: '#12141A',
  window: '#FF1D1D20',
  card: '#FF2B2B2E',
  field: '#FF232326',
  fg: '#FFF2F2F3',
  fgMuted: '#FF9A9AA0',
  fgDim: '#FF6E6E74',
  line: '#FF3A3A3E',
  lineStrong: '#FF4A4A50',
  scrim: '#66000000',
  launchPage: '#FF0E0E10',
  launchPanel: '#FF161619',
  launchWell: '#FF1D1D21',
  launchField: '#FF232328',
  launchRaised: '#FF28282D',
  danger: '#FFEF5F5F',
  dangerSoft: '#33EF5F5F'
}

@Component
export struct HomeLayer {
  @Prop @Watch('onSnapshotChanged') snapshotJson: string = ''
  @Prop @Watch('onThemeChanged') themeJson: string = ''
  @Prop safeTop: number = 0
  onAction: (action: string, payload: string) => void = () => {}
  onSheetVisibility: (open: boolean) => void = () => {}

  @State theme: HomeTheme = EMPTY_THEME
  @State home: HomeData = EMPTY_HOME
  /// 设置 → 外观 里选的界面材质（0 无 / 1 薄 / 2 常规 / 3 厚）。
  @StorageLink('shellMaterial') material: number = 2
  @State queryDraft: string = ''
  @State nameDraft: string = ''
  @State locationDraft: string = ''
  @State customWidthDraft: string = ''
  @State customHeightDraft: string = ''
  @State customFpsDraft: string = ''
  @State menuPath: string = ''
  @State menuName: string = ''
  /// 排序分段控件的滑块位置。点下去先本地动（不等 Rust 快照回来），
  /// 快照回来再对齐一次。
  @State sortIndex: number = 0
  private queryFocused: boolean = false
  private nameFocused: boolean = false
  private locationFocused: boolean = false
  private widthFocused: boolean = false
  private heightFocused: boolean = false
  private fpsFocused: boolean = false
  private canvasPresets: string[] = [
    '#FF000000', '#FFFFFFFF', '#FF141416', '#FF3A3A3F',
    '#FF1F7A4D', '#FF2B4C88', '#00FFFFFF'
  ]

  aboutToAppear(): void {
    this.parseSnapshot()
    this.onThemeChanged()
  }

  onSnapshotChanged(): void {
    this.parseSnapshot()
  }

  onThemeChanged(): void {
    try {
      if (this.themeJson.length > 0) {
        this.theme = JSON.parse(this.themeJson) as HomeTheme
      }
    } catch (err) {
      hilog.error(DOMAIN, 'home', '%{public}s', `theme parse failed: ${String(err)}`)
    }
  }

  private parseSnapshot(): void {
    if (this.snapshotJson.length === 0) {
      return
    }
    const wasComposing = this.home.composing
    try {
      const event: HomeEvent = JSON.parse(this.snapshotJson) as HomeEvent
      if (event.theme !== undefined) {
        this.theme = event.theme
      }
      if (event.home !== undefined) {
        this.home = event.home
      }
    } catch (err) {
      hilog.error(DOMAIN, 'home', '%{public}s', `snapshot parse failed: ${String(err)}`)
      return
    }
    if (!wasComposing && this.home.composing) {
      this.syncDrafts()
      this.onSheetVisibility(true)
    } else if (wasComposing && !this.home.composing) {
      this.onSheetVisibility(false)
      try {
        this.getUIContext().getFocusController().clearFocus()
      } catch (err) {
        hilog.debug(DOMAIN, 'home', '%{public}s', `clear focus: ${String(err)}`)
      }
    }
    if (!this.queryFocused) {
      this.queryDraft = this.home.query
    }
    this.sortIndex = this.home.sort === 1 ? 1 : 0
    if (!this.nameFocused && this.home.composing) {
      this.nameDraft = this.home.start.name
    }
    if (!this.locationFocused && this.home.composing) {
      this.locationDraft = this.home.start.location
    }
    if (this.home.composing) {
      if (!this.widthFocused) {
        this.customWidthDraft = this.intText(this.home.start.customWidth)
      }
      if (!this.heightFocused) {
        this.customHeightDraft = this.intText(this.home.start.customHeight)
      }
      if (!this.fpsFocused) {
        this.customFpsDraft = this.fpsText(this.home.start.customFps)
      }
    }
  }

  private syncDrafts(): void {
    this.queryDraft = this.home.query
    this.nameDraft = this.home.start.name
    this.locationDraft = this.home.start.location
    this.customWidthDraft = this.intText(this.home.start.customWidth)
    this.customHeightDraft = this.intText(this.home.start.customHeight)
    this.customFpsDraft = this.fpsText(this.home.start.customFps)
  }

  private intText(value: number): string {
    if (!isFinite(value) || value <= 0) {
      return ''
    }
    return Math.round(value).toString()
  }

  private fpsText(value: number): string {
    if (!isFinite(value) || value <= 0) {
      return ''
    }
    return (Math.round(value * 100) / 100).toString()
  }

  private t(key: string): string {
    const texts: Record<string, string> = this.home.texts
    const value = texts[key]
    return value !== undefined ? value : key
  }

  private send(action: string, value: string | number | boolean | null): void {
    this.onAction(action, JSON.stringify(value))
  }

  // r168：$rawfile() 只接受字面量——写成 `$rawfile(cond ? a : b)` 会拿不到资源，
  // 图片直接空白（r167 到 r168 之间的真机现象）。所以在这里分两支返回。
  // r168：标志只用 mark-tight（viewBox 已收边，glyph 占满 36）。
  // 试过给同一条 path 加 stroke 做粗体版，真机上 ArkUI 的 SVG 解析器会直接
  // 丢掉整个文件（两版都试过，图片区域空白），所以粗细只能靠画稿本身——
  // 这里改用 40vp 让细线在平板上读得清。
  private markSource(): Resource {
    return $rawfile('icons/mark-tight.svg')
  }

  private sendJson(action: string): void {
    this.onAction(action, 'null')
  }

  private num(value: string): number {
    if (value.trim().length === 0) {
      return 0
    }
    const parsed = parseFloat(value)
    return isFinite(parsed) ? parsed : 0
  }

  private noMatchesText(): string {
    return this.t('noMatches').replace('{0}', this.home.query)
  }

  private links(): HomeLinkItem[] {
    return [
      { name: 'guides', label: this.t('documentation'), external: false },
      { name: 'shortcuts', label: this.t('keyboardShortcuts'), external: false },
      { name: 'github', label: this.t('github'), external: true },
      { name: 'report', label: this.t('reportProblem'), external: false }
    ]
  }

  private rateOptions(): SelectOption[] {
    const labels: string[] = this.home.start.rateOptions
    const out: SelectOption[] = []
    for (let i = 0; i < labels.length; i += 1) {
      out.push({ value: labels[i] })
    }
    return out
  }

  private rateLabel(): string {
    const labels: string[] = this.home.start.rateOptions
    const index = this.home.start.rate
    return index >= 0 && index < labels.length ? labels[index] : ''
  }

  private isCustomSize(): boolean {
    return this.home.start.size >= this.home.sizes.length
  }

  private isCustomRate(): boolean {
    return this.home.start.rate >= this.home.start.rateOptions.length - 1
  }

  private currentRgba(): string {
    let h = this.home.start.canvas.trim().toLowerCase()
    if (h.startsWith('#')) {
      h = h.substring(1)
    }
    if (h.length === 6) {
      h = h + 'ff'
    }
    return '#' + h
  }

  private presetRgba(preset: string): string {
    let h = preset.trim().toLowerCase()
    if (h.startsWith('#')) {
      h = h.substring(1)
    }
    if (h.length !== 8) {
      return preset
    }
    return '#' + h.substring(2) + h.substring(0, 2)
  }

  private canvasSelected(preset: string): boolean {
    const current = this.currentRgba()
    if (preset.toLowerCase() === '#00ffffff') {
      return current.endsWith('00')
    }
    return this.presetRgba(preset) === current
  }

  private openMenu(recent: HomeRecent): void {
    this.menuPath = recent.path
    this.menuName = recent.name
  }

  /// 排序切换：滑块先在本地上滑（点击当下就有反馈），再把动作交给 Rust。
  private pickSort(index: number): void {
    if (this.sortIndex !== index) {
      this.sortIndex = index
    }
    this.send('home.sort', index)
  }

  private closeMenu(): void {
    this.menuPath = ''
    this.menuName = ''
  }

  // ── the page ────────────────────────────────────────────────────────

  @Builder
  page() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 背景两层：底色 + 一团强调色柔光。光感要能看见，就必須有东西可透——
      // 面板是磨砂的时候，这层柔光从下面透上来（r166 沉浸光效）。
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.theme.launchPage)
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 135,
          colors: [[this.theme.accentSoft, 0.0], ['#00FFFFFF', 1.0]]
        })
        .opacity(0.75)

      Column() {
        Row() {
        Row() {
          // r167：去掉 34×34 的方块徽章，标志按原样直接摆在背景上。原图
          // viewBox 1024 里只有 700 的内容（四周一圈空白），所以换成补齐
          // 内容的 mark-tight.svg（viewBox 140 143 747 729），36vp 时文字
          // 实际占满 36，而不是看起来只有 24。矢量图任意 DPI 都锐。
          // r168：细线稿在 36vp 下还是偏「线」，给同一条 path 加 20（路径空间，
          // 约 6.7 画布单位）的圆头描边，等于把笔画加粗一倍。fillColor 只染
          // fill、染不到 stroke，所以描边颜色直接烘进两个文件，按主题取一个。
          Image(this.markSource())
            .width(40)
            .height(40)
            .fillColor(this.theme.fg)
            .objectFit(ImageFit.Contain)
            .draggable(false)
          // r167：PerlumeCut 从 21fp 粗体字换成品牌字标（Dancing Script 矢量，
          // 4292×936）。32 高比旧字高约 1.5 倍；字标很宽，宽高一起钉住比例。
          Image($rawfile('icons/wordmark-perlumecut.svg'))
            .width(147)
            .height(32)
            .fillColor(this.theme.fg)
            .objectFit(ImageFit.Contain)
            .draggable(false)
            .margin({ left: 10 })
          Text(`v${this.home.version}`)
            .fontSize(12)
            .fontColor(this.theme.fgDim)
            .height(22)
            .padding({ left: 8, right: 8 })
            .borderRadius(11)
            .border({ width: 1, color: this.theme.line })
            .margin({ left: 10 })
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        // 设置入口：扁平齿轮（Huawei 官方应用在用的线性样式），不再用 emoji
        // ⚙——emoji 在鸿蒙上会被渲染成彩色立体图标，和整屏风格打架。
        // r170：实色圆钮 → 毛玻璃圆钮（BlurStyle 材质 + 半透底 + 高光边 + 落影
        // + 顶面一道反光）。原先用 veil（79% 不透），压在首页平底上就是一块白饼。
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .borderRadius(22)
            .linearGradient({
              angle: 180,
              colors: [[glassSheen(this.material, this.theme.dark), 0.0], ['#00FFFFFF', 1.0]]
            })
          Image($rawfile('icons/ic-gear.svg'))
            .width(22)
            .height(22)
            .fillColor(this.theme.fg)
            .objectFit(ImageFit.Contain)
            .draggable(false)
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        // r171：无材质时 backgroundEffect 整层不画，这里补一块实底。
        .backgroundColor(glassBase(this.material, this.theme.launchField))
        .backgroundEffect(glassEffect(this.material, this.theme.dark, this.theme.launchField))
        .border({
          width: 1,
          color: materialIndex(this.material) === 0 ? this.theme.line : glassEdge(this.material, this.theme.dark)
        })
        .shadow(glassShadow(this.theme.dark))
        .id('home-settings')
        .onClick(() => this.sendJson('home.settings'))
        .focusable(true)
        .accessibilityText(this.t('settings'))
      }
      .width('100%')
      .height(58)
      .padding({ left: 28, right: 20 })
      .alignItems(VerticalAlign.Center)

      Row({ space: 12 }) {
        this.rail()
        this.mainPage()
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 12, right: 12, bottom: 12 })
      }
      .width('100%')
      .height('100%')
      // 状态栏占的高度从顶部让出来（safeTop 是物理 px 换的 vp）。
      .padding({ top: Math.max(10, this.safeTop + 8) })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  rail() {
    Column() {
      // r162：容器 Row 不获焦，Tab 走不到；换成 Button（原生入焦点序列）。
      // r167：实色主按钮 → 强调色「沉浸光效」玻璃：半透强调底 + 模糊 + 高光边
      // + 一圈同色辉光。强调色本身够亮，字仍用 onAccent，深/浅主题都压得住。
      Text(`+  ${this.t('newProject')}`)
      .width('100%')
      .height(46)
      .padding({ left: 14, right: 12 })
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.theme.onAccent)
      .textAlign(TextAlign.Center)
      .borderRadius(12)
      .backgroundColor(glassFill(this.material, this.theme.accent))
      .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
      .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
      .shadow(accentGlow(this.theme.accent))
      .id('home-new')
      .focusable(true)
      .tabIndex(0)
      .accessibilityText(this.t('newProject'))
      .onClick(() => this.sendJson('home.compose'))

      // r167：实色次按钮 → 中性玻璃；边框用高光细线，不再压一条深灰线。
      Text(`▢  ${this.t('openProject')}`)
      .width('100%')
      .height(44)
      .margin({ top: 9 })
      .padding({ left: 14, right: 12 })
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.theme.fg)
      .textAlign(TextAlign.Center)
      .borderRadius(12)
      .backgroundColor(glassFill(this.material, this.theme.launchRaised))
      .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
      .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
      .shadow(glassShadow(this.theme.dark))
      .id('home-open')
      .focusable(true)
      .tabIndex(0)
      .accessibilityText(this.t('openProject'))
      .onClick(() => this.sendJson('home.open'))

      if (this.home.capcut) {
        Text(this.t('importCapcut'))
          .width('100%')
          .height(44)
          .margin({ top: 9 })
          .padding({ left: 12, right: 12 })
          .fontSize(13)
          .fontColor(this.theme.fgMuted)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(glassFill(this.material, this.theme.launchRaised))
          .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
          .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
          .focusable(true)
          .tabIndex(0)
          .onClick(() => this.sendJson('home.importCapcut'))
      }

      Blank()

      // r166：这一块原来是 Concat 的橙色渐变推广卡（图一蓝圈），换成鸿蒙版自己的
      // 功能介绍：不再用花哨渐变，改成强调色淡底 + 一条强调色竖条，材质跟着外观走。
      Row({ space: 12 }) {
        Column()
          .width(3)
          .height(46)
          .borderRadius(2)
          .backgroundColor(this.theme.accent)

        Column({ space: 6 }) {
          Text(this.t('whatsNew'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
            .maxLines(2)
            .focusable(true)
            .tabIndex(0)
            .accessibilityText(this.t('whatsNew'))
            .onClick(() => this.send('home.link', 'news'))
          Text(this.t('newsNote'))
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .lineHeight(18)
            .maxLines(4)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 14, bottom: 14 })
      .alignItems(VerticalAlign.Top)
      .borderRadius(16)
      // 强调色雾保持 20% 原样（不要 glassFill 的 70%——那会变成一块实色蓝）。
      .backgroundColor(this.theme.accentSoft)
      .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
      .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
      .onClick(() => this.send('home.link', 'news'))

      // r167：四条链接收进一块玻璃「菜单」，行本身保持透明——一眼读成菜单，
      // 而不是四个各带底色的按钮。
      Column({ space: 2 }) {
        ForEach(this.links(), (item: HomeLinkItem) => {
          Text(item.external ? `${item.label}  ↗` : item.label)
          .width('100%')
          .height(44)
          .padding({ left: 10, right: 10 })
          .fontSize(13)
          .fontColor(this.theme.fgMuted)
          .textAlign(TextAlign.Start)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .borderRadius(8)
          .focusable(true)
          .tabIndex(0)
          .accessibilityText(item.label)
          .onClick(() => this.send('home.link', item.name))
        }, (item: HomeLinkItem) => `${item.name}-${item.label}`)
      }
      .width('100%')
      .padding(6)
      .margin({ top: 10 })
      .borderRadius(14)
      .backgroundColor(glassFill(this.material, this.theme.launchField))
      .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
      .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
      .shadow(glassShadow(this.theme.dark))
    }
    .width(258)
    .height('100%')
    .padding(12)
    .backgroundColor(veil(this.material, this.theme.launchPanel))
    .backgroundBlurStyle(blurOf(this.material), blurMode(this.theme.dark))
    .borderRadius(18)
    .border({ width: 1, color: rimLight(this.material, this.theme.dark) })
    .clip(true)
  }

  /// 排序分段控件（r170）：轨道是一块中性玻璃，选中态是一块染色玻璃滑块，
  /// 点哪一格滑块就滑到哪一格（position + 隐式动画 260 ms）。两格等宽，
  /// 滑块才有确定的落点；文字颜色跟着选中态走，滑块滑过时会一起过渡。
  @Builder
  sortControl() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width(SORT_ITEM_W)
        .height(38)
        .borderRadius(19)
        .backgroundColor(glassTint(this.material, this.theme.accent))
        .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
        .border({ width: 1, color: this.theme.accent })
        .shadow(glassShadow(this.theme.dark))
        .position({ x: SORT_PAD + this.sortIndex * SORT_ITEM_W, y: SORT_PAD })
        .animation({ duration: 260, curve: Curve.FastOutSlowIn })

      Row() {
        Text(this.t('sortRecent'))
          .width(SORT_ITEM_W)
          .height(38)
          .fontSize(12)
          .textAlign(TextAlign.Center)
          .fontColor(this.sortIndex === 0 ? tintInk(this.material, this.theme.fg, this.theme.onAccent) : this.theme.fgMuted)
          .animation({ duration: 200 })
          .focusable(true)
          .responseRegion({ x: 0, y: -3, width: '100%', height: 44 })
          .onClick(() => this.pickSort(0))
        Text(this.t('sortName'))
          .width(SORT_ITEM_W)
          .height(38)
          .fontSize(12)
          .textAlign(TextAlign.Center)
          .fontColor(this.sortIndex === 1 ? tintInk(this.material, this.theme.fg, this.theme.onAccent) : this.theme.fgMuted)
          .animation({ duration: 200 })
          .focusable(true)
          .responseRegion({ x: 0, y: -3, width: '100%', height: 44 })
          .onClick(() => this.pickSort(1))
      }
      .width(SORT_ITEM_W * 2)
      .height(38)
    }
    .width(SORT_ITEM_W * 2 + SORT_PAD * 2)
    .height(44)
    .borderRadius(22)
    .backgroundColor(glassFill(this.material, this.theme.launchField))
    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
    .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
  }

  @Builder
  mainPage() {
    Column() {
      Row({ space: 16 }) {
        Column({ space: 4 }) {
          Text(this.t('welcome'))
            .fontSize(29)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme.fg)
            .maxLines(1)
          Text(this.t('welcomeNote'))
            .fontSize(13)
            .fontColor(this.theme.fgMuted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.home.total > 0) {
          TextInput({ text: this.queryDraft, placeholder: this.t('searchProjects') })
            .width(236)
            .height(44)
            .fontSize(13)
            .fontColor(this.theme.fg)
            .placeholderColor(this.theme.fgDim)
            .caretColor(this.theme.accent)
            .backgroundColor(glassFill(this.material, this.theme.launchField))
            .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
            .borderRadius(10)
            .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
            .padding({ left: 12, right: 12 })
            .onChange((value: string) => {
              this.queryFocused = true
              this.queryDraft = value
              this.send('home.search', value)
            })
            .onFocus(() => {
              this.queryFocused = true
            })
            .onBlur(() => {
              this.queryFocused = false
            })

          this.sortControl()
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.home.total === 0) {
        this.emptyPage()
      } else if (this.home.recents.length === 0) {
        Column({ space: 8 }) {
          Text(this.noMatchesText())
            .fontSize(17)
            .fontColor(this.theme.fgMuted)
            .textAlign(TextAlign.Center)
          Text(this.t('searchProjects'))
            .fontSize(12)
            .fontColor(this.theme.fgDim)
            .onClick(() => {
              this.queryDraft = ''
              this.send('home.search', '')
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Grid() {
            ForEach(this.home.recents, (recent: HomeRecent) => {
              GridItem() {
                this.projectCard(recent)
              }
            }, (recent: HomeRecent) => `${recent.path}-${recent.poster}-${recent.missing}-${recent.when}-${recent.length}`)
          }
          .columnsTemplate('1fr 1fr 1fr')
          .columnsGap(16)
          .rowsGap(16)
          .width('100%')
          .padding({ bottom: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.TopStart)
        .margin({ top: 18 })
      }
    }
    .layoutWeight(1)
    .height('100%')
    .padding({ left: 26, right: 26, top: 22, bottom: 18 })
    .backgroundColor(veil(this.material, this.theme.launchPanel))
    .backgroundBlurStyle(blurOf(this.material), blurMode(this.theme.dark))
    .borderRadius(18)
    .border({ width: 1, color: rimLight(this.material, this.theme.dark) })
  }

  @Builder
  emptyPage() {
    Column({ space: 12 }) {
      // r173：只留一枚玻璃三角，外面不包任何东西。
      // 三角按 66×74vp 画、92vp 的框里居中；Path 的 commands 是 px，坐标由 vp2px 换算，
      // 不换算的话 2x 屏上会被画成一半大、还紧贴左上角（r172 就是栽在这里）。
      Stack({ alignContent: Alignment.Center }) {
        Stack() {
          Column()
            .width(PLAY_BOX)
            .height(PLAY_BOX)
            .linearGradient({
              angle: 162,
              colors: [
                [playGlassTop(this.theme.dark), 0.0],
                [playGlassMid(this.theme.dark), 0.52],
                [playGlassBottom(this.theme.dark), 1.0]
              ]
            })
          // 边缘折射：中心透、越靠近轮廓越亮，玻璃的「透镜感」全在这一层，
          // 只靠整片渐变的话永远像一张磨砂纸。
          Column()
            .width(PLAY_BOX)
            .height(PLAY_BOX)
            .radialGradient({
              center: [PLAY_BOX / 2, PLAY_BOX / 2],
              radius: PLAY_BOX * 0.54,
              colors: [
                ['#00FFFFFF', 0.0],
                ['#00FFFFFF', 0.42],
                [playGlassMid(this.theme.dark), 0.74],
                [playGlassTop(this.theme.dark), 0.92],
                [playRim(this.theme.dark), 1.0]
              ]
            })
          Column()
            .width(PLAY_BOX)
            .height(PLAY_BOX)
            .linearGradient({
              angle: 180,
              colors: [[playSheen(this.theme.dark), 0.0], ['#00FFFFFF', 0.46]]
            })
          // 斜向高光带：只留很淡的一条，压在上缘内侧。太亮会在三角中间拉出一道
          // 像「折痕」的斜向分界，反而不像玻璃。
          Column()
            .width(PLAY_BOX)
            .height(18)
            .linearGradient({
              angle: 90,
              colors: [['#00FFFFFF', 0.0], [playStreak(this.theme.dark), 0.5], ['#00FFFFFF', 1.0]]
            })
            .rotate({ angle: -34 })
            .translate({ x: -4, y: -20 })
            .blur(9)
            .opacity(0.55)
          // 底边内反射：玻璃贴底那一条总是比中间亮，少了它就只是一块磨砂片。
          Column()
            .width(PLAY_BOX)
            .height(PLAY_BOX)
            .linearGradient({
              angle: 0,
              colors: [['#00FFFFFF', 0.0], ['#00FFFFFF', 0.84], [playInnerLight(this.theme.dark), 1.0]]
            })
          // 内侧受光棱：同一条 path 描白边、往右下错一点再模糊，被裁掉一半只剩左上那条。
          Path({ commands: playTriangle() })
            .width(PLAY_BOX)
            .height(PLAY_BOX)
            .fill('#00000000')
            .stroke(playInnerLight(this.theme.dark))
            .strokeWidth(5)
            .blur(2)
            .translate({ x: 1.5, y: 1.5 })
          // 内侧背光棱：反方向压一道暗边，右下角才有厚度。
          Path({ commands: playTriangle() })
            .width(PLAY_BOX)
            .height(PLAY_BOX)
            .fill('#00000000')
            .stroke(playInnerShade(this.theme.dark))
            .strokeWidth(6)
            .blur(2.5)
            .translate({ x: -1.5, y: -1.5 })
        }
        .width(PLAY_BOX)
        .height(PLAY_BOX)
        .clipShape(new PathShape({ commands: playTriangle() }))

        // 外圈高光边：玻璃的边是整枚三角最亮的一笔。
        Path({ commands: playTriangle() })
          .width(PLAY_BOX)
          .height(PLAY_BOX)
          .fill('#00000000')
          .stroke(playRim(this.theme.dark))
          .strokeWidth(1.6)
      }
      .width(PLAY_BOX)
      .height(PLAY_BOX)

      Text(this.t('noProjectsYet'))
        .fontSize(23)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.fg)
        .margin({ top: 6 })
      Text(this.t('noProjectsNote'))
        .fontSize(13)
        .fontColor(this.theme.fgMuted)
      Text(this.t('newProject'))
        .height(44)
        .padding({ left: 22, right: 22 })
        .fontSize(15)
        .fontColor(this.theme.onAccent)
        .fontWeight(FontWeight.Medium)
        .textAlign(TextAlign.Center)
        .borderRadius(22)
        .backgroundColor(glassFill(this.material, this.theme.accent))
        .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
        .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
        .shadow(accentGlow(this.theme.accent))
        .margin({ top: 6 })
        .id('home-empty-new')
        .focusable(true)
        .tabIndex(0)
        .accessibilityText(this.t('newProject'))
        .onClick(() => this.sendJson('home.compose'))
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  projectCard(recent: HomeRecent) {
    Column({ space: 9 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.theme.launchWell)
          .borderRadius(12)
        // r172：同空态——`Text('▶')` 在鸿蒙上是彩色 emoji（蓝底方块），
        // 没有海报的工程卡会露出一块蓝砖；改用系统 symbol。
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.play_fill'))
            .fontSize(26)
            .fontColor([this.theme.fgDim])
            .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .height('100%')
        .onClick(() => this.send('home.openRecent', recent.path))

        if (recent.poster.length > 0) {
          Image(fileUri.getUriFromPath(recent.poster))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .borderRadius(12)
            .onClick(() => this.send('home.openRecent', recent.path))
        }

        Text('⋯')
          .fontSize(16)
          .fontColor('#FFFFFFFF')
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(18)
          // r167：压在封面上的小圆钮改成深色玻璃，别用一块死黑。
          .backgroundColor(glassFill(this.material, '#99000000'))
          .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
          .border({ width: 1, color: glassEdge(this.material, true) })
          .margin({ top: 8, right: 8 })
          .responseRegion({ x: -4, y: -4, width: 44, height: 44 })
          .onClick(() => this.openMenu(recent))
          .focusable(true)
          .tabIndex(0)
          .accessibilityText(this.t('removeFromList'))
      }
      .width('100%')
      .aspectRatio(1.7778)
      .borderRadius(12)
      .clip(true)
      .border({ width: 1, color: this.theme.line })

      Column({ space: 3 }) {
        Text(recent.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.fg)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .focusable(true)
          .tabIndex(0)
          .accessibilityText(recent.name)
          .onClick(() => this.send('home.openRecent', recent.path))
        if (recent.missing) {
          Text(this.t('folderNotFound'))
            .fontSize(12)
            .fontColor(this.theme.danger)
            .maxLines(1)
        } else {
          Text(recent.length.length > 0 ? `${recent.frame} · ${recent.when} · ${recent.length}`
            : `${recent.frame} · ${recent.when}`)
            .fontSize(12)
            .fontColor(this.theme.fgMuted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .onClick(() => this.send('home.openRecent', recent.path))
    }
    .width('100%')
    .padding(9)
    .borderRadius(16)
    // 卡片本身不再叠一层模糊（父面板已经磨过一遍），只跟着材质调透明度，
    // 让面板那层磨砂在卡片与卡片之间继续透出来。
    .backgroundColor(veil(this.material, this.theme.launchRaised))
    .border({ width: 1, color: rimLight(this.material, this.theme.dark) })
    .focusable(true)
    .tabIndex(0)
  }

  // ── the new-project sheet ────────────────────────────────────────────

  @Builder
  sheetLabel(text: string) {
    Text(text)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.theme.fgDim)
      .letterSpacing(0.6)
  }

  @Builder
  chip(text: string, selected: boolean, action: () => void) {
    Text(text)
      .fontSize(13)
      .fontColor(selected ? this.theme.accent : this.theme.fgMuted)
      .height(40)
      .padding({ left: 13, right: 13 })
      .borderRadius(20)
      // r167：选项按钮也是玻璃——选中项用强调色雾+强调描边，未选中项中性玻璃。
      .backgroundColor(selected ? this.theme.accentSoft : glassFill(this.material, this.theme.launchField))
      .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
      .border({ width: 1, color: selected ? this.theme.accent : glassEdge(this.material, this.theme.dark) })
      .margin({ right: 8, bottom: 8 })
      .focusable(true)
      .responseRegion({ x: 0, y: -2, width: '100%', height: 44 })
      .onClick(action)
  }

  @Builder
  newProjectSheet() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#A6000000')
        .onClick(() => {
        })

      Column() {
        Row() {
          Column({ space: 3 }) {
            Text(this.t('newProject'))
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme.fg)
            Text(this.t('newProjectNote'))
              .fontSize(12)
              .fontColor(this.theme.fgMuted)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Text('×')
            .fontSize(19)
            .fontColor(this.theme.fgMuted)
            .width(44)
            .height(44)
            .textAlign(TextAlign.Center)
            .borderRadius(22)
            .backgroundColor(glassFill(this.material, this.theme.launchField))
            .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
            .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
            .onClick(() => this.sendJson('home.dismiss'))
            .focusable(true)
        }
        .width('100%')
        .padding({ left: 26, right: 18, top: 18, bottom: 12 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 16 }) {
            Column({ space: 7 }) {
              this.sheetLabel(this.t('name'))
              TextInput({ text: this.nameDraft, placeholder: this.t('untitledProject') })
                .id('home-name-field')
                .height(44)
                .fontSize(15)
                .fontColor(this.theme.fg)
                .placeholderColor(this.theme.fgDim)
                .caretColor(this.theme.accent)
                .backgroundColor(glassFill(this.material, this.theme.launchField))
                .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
                .borderRadius(10)
                .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                .padding({ left: 13, right: 13 })
                .onChange((value: string) => {
                  this.nameFocused = true
                  this.nameDraft = value
                  this.send('home.name', value)
                })
                .onFocus(() => {
                  this.nameFocused = true
                })
                .onBlur(() => {
                  this.nameFocused = false
                  this.nameDraft = this.home.start.name
                })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 7 }) {
              this.sheetLabel(this.t('location'))
              Row({ space: 8 }) {
                TextInput({ text: this.locationDraft, placeholder: this.t('chooseAFolder') })
                  .layoutWeight(1)
                  .height(44)
                  .fontSize(13)
                  .fontColor(this.theme.fg)
                  .placeholderColor(this.theme.fgDim)
                  .caretColor(this.theme.accent)
                  .backgroundColor(glassFill(this.material, this.theme.launchField))
                  .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
                  .borderRadius(10)
                  .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                  .padding({ left: 13, right: 13 })
                  .onChange((value: string) => {
                    this.locationFocused = true
                    this.locationDraft = value
                    this.send('home.location', value)
                  })
                  .onFocus(() => {
                    this.locationFocused = true
                  })
                  .onBlur(() => {
                    this.locationFocused = false
                    this.locationDraft = this.home.start.location
                  })
                Text(this.t('choose'))
                  .fontSize(13)
                  .fontColor(this.theme.fg)
                  .height(44)
                  .padding({ left: 15, right: 15 })
                  .borderRadius(10)
                  .backgroundColor(glassFill(this.material, this.theme.launchRaised))
                  .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
                  .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                  .textAlign(TextAlign.Center)
                  .onClick(() => this.sendJson('home.browse'))
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 7 }) {
              Row() {
                this.sheetLabel(this.t('shape'))
                Blank()
                Text(`${Math.round(this.home.start.frameAspect * 100) / 100} : 1`)
                  .fontSize(12)
                  .fontColor(this.theme.fgDim)
              }
              .width('100%')
              Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                ForEach(this.home.aspects, (chip: HomeChip, index: number) => {
                  this.chip(chip.label, this.home.start.aspect === index,
                    () => this.send('home.aspect', index))
                }, (chip: HomeChip, index: number) =>
                  `aspect-${index}-${chip.label}-${this.home.start.aspect === index}`)
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 7 }) {
              Row() {
                this.sheetLabel(this.t('size'))
                Blank()
                Text(this.home.start.sizeReadout)
                  .fontSize(12)
                  .fontColor(this.theme.fgDim)
              }
              .width('100%')
              Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                ForEach(this.home.sizes, (chip: HomeChip, index: number) => {
                  this.chip(chip.label, this.home.start.size === index,
                    () => this.send('home.size', index))
                }, (chip: HomeChip, index: number) =>
                  `size-${index}-${chip.label}-${this.home.start.size === index}`)
                this.chip(this.t('custom'), this.isCustomSize(), () => this.send('home.size', this.home.sizes.length))
              }
              .width('100%')

              if (this.isCustomSize()) {
                Row({ space: 10 }) {
                  TextInput({ text: this.customWidthDraft, placeholder: '1920' })
                    .layoutWeight(1)
                    .height(40)
                    .fontSize(13)
                    .fontColor(this.theme.fg)
                    .placeholderColor(this.theme.fgDim)
                    .caretColor(this.theme.accent)
                    .backgroundColor(glassFill(this.material, this.theme.launchField))
                    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
                    .borderRadius(9)
                    .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                    .padding({ left: 12, right: 12 })
                    .onChange((value: string) => {
                      this.widthFocused = true
                      this.customWidthDraft = value
                      this.send('home.customWidth', this.num(value))
                    })
                    .onFocus(() => {
                      this.widthFocused = true
                    })
                    .onBlur(() => {
                      this.widthFocused = false
                      this.customWidthDraft = this.intText(this.home.start.customWidth)
                    })
                  Text('×')
                    .fontSize(13)
                    .fontColor(this.theme.fgDim)
                  TextInput({ text: this.customHeightDraft, placeholder: '1080' })
                    .layoutWeight(1)
                    .height(40)
                    .fontSize(13)
                    .fontColor(this.theme.fg)
                    .placeholderColor(this.theme.fgDim)
                    .caretColor(this.theme.accent)
                    .backgroundColor(glassFill(this.material, this.theme.launchField))
                    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
                    .borderRadius(9)
                    .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                    .padding({ left: 12, right: 12 })
                    .onChange((value: string) => {
                      this.heightFocused = true
                      this.customHeightDraft = value
                      this.send('home.customHeight', this.num(value))
                    })
                    .onFocus(() => {
                      this.heightFocused = true
                    })
                    .onBlur(() => {
                      this.heightFocused = false
                      this.customHeightDraft = this.intText(this.home.start.customHeight)
                    })
                }
                .width('100%')
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 7 }) {
              Row() {
                this.sheetLabel(this.t('frameRate'))
                Blank()
                Text(this.home.start.rateReadout)
                  .fontSize(12)
                  .fontColor(this.theme.fgDim)
              }
              .width('100%')
              Row({ space: 10 }) {
                Select(this.rateOptions())
                  .selected(this.home.start.rate)
                  .value(this.rateLabel())
                  .font({ size: 13 })
                  .fontColor(this.theme.fg)
                  // r167：应用级沉浸光感已开（module.json5 UIMaterial.state=enable），
                  // Select 的系统材质会盖过这里的底色；材质关掉时退回同色半透玻璃。
                  .backgroundColor(glassFill(this.material, this.theme.launchField))
                  .borderRadius(10)
                  .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                  .height(42)
                  .constraintSize({ minWidth: 220 })
                  .onSelect((index: number) => this.send('home.rate', index))
                if (this.isCustomRate()) {
                  TextInput({ text: this.customFpsDraft, placeholder: '24' })
                    .layoutWeight(1)
                    .height(42)
                    .fontSize(13)
                    .fontColor(this.theme.fg)
                    .placeholderColor(this.theme.fgDim)
                    .caretColor(this.theme.accent)
                    .backgroundColor(glassFill(this.material, this.theme.launchField))
                    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
                    .borderRadius(9)
                    .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
                    .padding({ left: 12, right: 12 })
                    .onChange((value: string) => {
                      this.fpsFocused = true
                      this.customFpsDraft = value
                      this.send('home.customFps', this.num(value))
                    })
                    .onFocus(() => {
                      this.fpsFocused = true
                    })
                    .onBlur(() => {
                      this.fpsFocused = false
                      this.customFpsDraft = this.fpsText(this.home.start.customFps)
                    })
                }
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 7 }) {
              Row() {
                this.sheetLabel(this.t('background'))
                Blank()
                if (this.currentRgba().endsWith('00')) {
                  Text(this.t('transparent'))
                    .fontSize(12)
                    .fontColor(this.theme.fgDim)
                }
              }
              .width('100%')
              Row({ space: 9 }) {
                ForEach(this.canvasPresets, (preset: string) => {
                  Stack({ alignContent: Alignment.Center }) {
                    Column()
                      .width(30)
                      .height(30)
                      .borderRadius(8)
                      .backgroundColor(preset === '#00FFFFFF' ? '#33FFFFFF' : preset)
                      .border({
                        width: this.canvasSelected(preset) ? 2 : 1,
                        color: this.canvasSelected(preset) ? this.theme.accent : this.theme.lineStrong
                      })
                    if (preset === '#00FFFFFF') {
                      Text('◫')
                        .fontSize(13)
                        .fontColor(this.theme.fgMuted)
                    }
                  }
                  .width(34)
                  .height(34)
                  .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
                  .focusable(true)
                  .onClick(() => this.send('home.canvas', this.presetRgba(preset)))
                  .accessibilityText(preset === '#00FFFFFF' ? this.t('transparent') : preset)
                }, (preset: string) => `${preset}-${this.canvasSelected(preset)}`)
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            if (this.home.start.error.length > 0) {
              Row({ space: 8 }) {
                Text('!')
                  .fontSize(13)
                  .fontColor(this.theme.danger)
                  .width(22)
                  .height(22)
                  .textAlign(TextAlign.Center)
                  .borderRadius(11)
                  .backgroundColor(this.theme.dangerSoft)
                Text(this.home.start.error)
                  .fontSize(12)
                  .fontColor(this.theme.danger)
                  .layoutWeight(1)
                  .lineHeight(18)
                  .onClick(() => this.sendJson('home.dismissError'))
              }
              .width('100%')
              .padding(12)
              .borderRadius(10)
              .backgroundColor(this.theme.dangerSoft)
              .border({ width: 1, color: this.theme.danger })
            }

            Button(this.home.busy ? this.t('creating') : this.t('create'))
              .width('100%')
              .height(46)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme.onAccent)
              .backgroundColor(glassFill(this.material, this.theme.accent))
              .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
              .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
              .shadow(accentGlow(this.theme.accent))
              .borderRadius(23)
              .enabled(!this.home.busy && this.home.start.location.length > 0)
              .opacity(!this.home.busy && this.home.start.location.length > 0 ? 1 : 0.45)
              .onClick(() => this.sendJson('home.create'))

            Text(this.t('projectFolderCreatedNow'))
              .fontSize(12)
              .fontColor(this.theme.fgDim)
              .lineHeight(17)
              .width('100%')

            Text(this.t('settingsApplyWholeEdit'))
              .fontSize(12)
              .fontColor(this.theme.fgDim)
              .lineHeight(17)
              .width('100%')
          }
          .width('100%')
          .padding({ left: 26, right: 26, bottom: 24 })
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.TopStart)
      }
      .width(680)
      .height('88%')
      .constraintSize({ maxWidth: 760, maxHeight: 940 })
      // r167：整张新建表单改成厚玻璃——面板背后的首页会透过它，边界靠高光细线立住。
      .backgroundColor(veil(this.material, this.theme.window))
      .backgroundBlurStyle(blurOf(this.material), blurMode(this.theme.dark))
      .borderRadius(24)
      .border({ width: 1, color: rimLight(this.material, this.theme.dark) })
      .shadow({ radius: 50, color: '#3D000000', offsetY: 18 })
      .clip(true)
    }
    .width('100%')
    .height('100%')
  }

  // ── the project menu ─────────────────────────────────────────────────

  @Builder
  menuSheet() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#73000000')
        .onClick(() => this.closeMenu())

      Column({ space: 6 }) {
        Text(this.menuName)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.fg)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ bottom: 8 })
        Row() {
          Text(this.t('openProject'))
            .fontSize(13)
            .fontColor(this.theme.fg)
            .layoutWeight(1)
            .height(44)
            .textAlign(TextAlign.Start)
        }
        .width('100%')
        .padding({ left: 12, right: 12 })
        .borderRadius(10)
        .backgroundColor(glassFill(this.material, this.theme.launchField))
        .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
        .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
        .onClick(() => {
          const path = this.menuPath
          this.closeMenu()
          this.send('home.openRecent', path)
        })
        Row() {
          Text(this.t('removeFromList'))
            .fontSize(13)
            .fontColor(this.theme.danger)
            .layoutWeight(1)
            .height(44)
            .textAlign(TextAlign.Start)
        }
        .width('100%')
        .padding({ left: 12, right: 12 })
        .borderRadius(10)
        .backgroundColor(glassFill(this.material, this.theme.launchField))
        .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
        .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
        .onClick(() => {
          const path = this.menuPath
          this.closeMenu()
          this.send('home.forgetRecent', path)
        })
        Text(this.t('cancel'))
          .fontSize(13)
          .fontColor(this.theme.fgMuted)
          .width('100%')
          .height(44)
          .textAlign(TextAlign.Center)
          .onClick(() => this.closeMenu())
      }
      .width(380)
      .padding(16)
      .backgroundColor(veil(this.material, this.theme.window))
      .backgroundBlurStyle(blurOf(this.material), blurMode(this.theme.dark))
      .borderRadius(20)
      .border({ width: 1, color: rimLight(this.material, this.theme.dark) })
      .shadow({ radius: 40, color: '#3D000000', offsetY: 14 })
      .margin({ bottom: 28, left: 24 })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.page()
      if (this.menuPath.length > 0) {
        this.menuSheet()
      }
      if (this.home.composing) {
        this.newProjectSheet()
      }
    }
    .width('100%')
    .height('100%')
    .focusable(true)
    .id('home-layer')
  }
}
