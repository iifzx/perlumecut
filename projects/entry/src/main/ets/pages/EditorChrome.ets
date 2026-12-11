// Phase 6 M2-b：原生编辑器顶栏（r159）。工程名/保存状态、File/Edit/View 菜单、
// 添加面板、设置与导出都由 ArkUI 画；Slint 侧只把标题条让出来，并在窗口顶部
// 预留同样的 48vp。菜单模型（enabled/checked/快捷键）由 Rust 一次下发，这里
// 只渲染并把选中的 id 原样交回 `uiShellDispatch`。
// AGPL-3.0-or-later。

import { LengthMetrics } from '@kit.ArkUI'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { blurMode, blurOf, rimLight, veil, glassFill, buttonBlur, glassEdge, glassShadow, accentGlow } from '../common/Material'

const DOMAIN = 0x0000
/// 顶栏内容行的高度（不含状态栏与顶部留白）。
const CONTENT_H = 48
/// 状态栏与本栏之间再让出的呼吸量（r167）。系统避让区只报 36px，通知图标
/// 却画到 ~42px，不留这 10vp 时菜单胶囊的顶边会贴住状态栏图标。
const TOP_GAP = 10
/// 顶栏占的总高：Slint 侧 CHROME_HEIGHT 必须与之相等（r167 48 → 58）。
const BAR_HEIGHT = CONTENT_H + TOP_GAP
const MENU_WIDTH = 252
// 触屏行高按 44vp 起（M3 无障碍尺寸；r159 是 40）。
const MENU_ROW = 44
// r166：菜单项改成鸿蒙 7 的胶囊（72 宽 + 4 间隙），menuX() 跟着这两个值算。
const TAB_W = 72
const TAB_GAP = 4
const TAB_LEFT = 8

interface ChromeItem {
  kind: string
  id?: string
  label?: string
  shortcut?: string
  enabled?: boolean
  checked?: boolean
  checkable?: boolean
  danger?: boolean
}

interface ChromeMenu {
  id: string
  label: string
  items: ChromeItem[]
}

interface ChromePane {
  id: string
  label: string
  current: boolean
}

interface ChromeData {
  visible: boolean
  name: string
  status: string
  blocked: boolean
  menus: ChromeMenu[]
  panes: ChromePane[]
  texts: Record<string, string>
}

interface ChromeTheme {
  dark: boolean
  accent: string
  accentSoft: string
  onAccent: string
  window: string
  page: string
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
  danger: string
  dangerSoft: string
}

interface ChromeEvent {
  type: string
  chrome?: ChromeData
  theme?: ChromeTheme
}

const EMPTY_CHROME: ChromeData = {
  visible: false,
  name: '',
  status: '',
  blocked: false,
  menus: [],
  panes: [],
  texts: JSON.parse('{}') as Record<string, string>
}

const EMPTY_THEME: ChromeTheme = {
  dark: true,
  accent: '#CBF53F',
  accentSoft: '#33CBF53F',
  onAccent: '#12141A',
  window: '#FF1D1D20',
  page: '#FF151517',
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
  danger: '#FFEF5F5F',
  dangerSoft: '#33EF5F5F'
}

@Component
export struct EditorChrome {
  @Prop @Watch('onSnapshotChanged') snapshotJson: string = ''
  @Prop @Watch('onThemeChanged') themeJson: string = ''
  @Prop safeTop: number = 0
  /// 父层每次加一就收起菜单：返回键、打开浮层、切回 Slint 都走这里。
  @Prop @Watch('onCloseMenu') closeMenuToken: number = 0
  onAction: (action: string, payload: string) => void = () => {}
  onMenuVisibility: (open: boolean) => void = () => {}

  @State theme: ChromeTheme = EMPTY_THEME
  @State chrome: ChromeData = EMPTY_CHROME
  /// 设置 → 外观 里选的界面材质（0 无 / 1 薄 / 2 常规 / 3 厚）。
  @StorageLink('shellMaterial') material: number = 2
  /// -1 收起；0/1/2 是 File/Edit/View，3 是添加面板。
  @State menuIndex: number = -1
  @State barWidth: number = 1200
  @State rootHeight: number = 1080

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
        this.theme = JSON.parse(this.themeJson) as ChromeTheme
      }
    } catch (err) {
      hilog.error(DOMAIN, 'chrome', '%{public}s', `theme parse failed: ${String(err)}`)
    }
  }

  onCloseMenu(): void {
    this.setMenu(-1)
  }

  private parseSnapshot(): void {
    if (this.snapshotJson.length === 0) {
      return
    }
    try {
      const event: ChromeEvent = JSON.parse(this.snapshotJson) as ChromeEvent
      if (event.theme !== undefined) {
        this.theme = event.theme
      }
      if (event.chrome !== undefined) {
        this.chrome = event.chrome
        if (!event.chrome.visible || event.chrome.blocked) {
          this.setMenu(-1)
        }
      }
    } catch (err) {
      hilog.error(DOMAIN, 'chrome', '%{public}s', `snapshot parse failed: ${String(err)}`)
    }
  }

  private t(key: string): string {
    const texts: Record<string, string> = this.chrome.texts
    const value = texts[key]
    return value !== undefined ? value : key
  }

  private send(action: string, value: string | null): void {
    this.onAction(action, value === null ? 'null' : JSON.stringify(value))
  }

  private setMenu(index: number): void {
    if (this.menuIndex === index) {
      return
    }
    this.menuIndex = index
    this.onMenuVisibility(index >= 0)
  }

  private openMenu(index: number): void {
    if (this.chrome.blocked) {
      return
    }
    this.setMenu(this.menuIndex === index ? -1 : index)
  }

  private menuLabel(index: number): string {
    if (index >= 0 && index < this.chrome.menus.length) {
      return this.chrome.menus[index].label
    }
    return ''
  }

  private barHeight(): number {
    return this.safeTop + BAR_HEIGHT
  }

  /// 菜单项里真正要画的行（separator 交给系统菜单的分隔线）。
  private rows(index: number): ChromeItem[] {
    if (index >= 0 && index < this.chrome.menus.length) {
      return this.chrome.menus[index].items.filter((item: ChromeItem) => item.kind !== 'separator')
    }
    return []
  }

  private runItem(item: ChromeItem): void {
    this.setMenu(-1)
    if (item.enabled === false || item.id === undefined) {
      return
    }
    if (this.menuIndex === 3) {
      this.send('chrome.addPane', item.id)
    } else {
      this.send('chrome.menu', item.id)
    }
  }

  private runPane(pane: ChromePane): void {
    this.setMenu(-1)
    this.send('chrome.addPane', pane.id)
  }

  @Builder
  menuTab(index: number, label: string) {
    // 鸿蒙 7 的顶栏是「文字胶囊」：常态无底、无边框，字色就是前景色（不用
    // 次要灰，菜单是主入口，压灰了在浅色主题下几乎看不见）；打开时是一块
    // 透光的强调色玻璃，把这一项托起来（r167：加了一圈强调色细边）。
    Text(label)
      .width(TAB_W)
      .height(34)
      .margin({ left: index === 0 ? 0 : TAB_GAP })
      .fontSize(14)
      .fontWeight(this.menuIndex === index ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(this.theme.fg)
      .textAlign(TextAlign.Center)
      .borderRadius(10)
      .backgroundColor(this.menuIndex === index ? this.theme.accentSoft : '#00000000')
      .border({ width: 1, color: this.menuIndex === index ? this.theme.accent : '#00000000' })
      .onClick(() => this.openMenu(index))
      .focusable(true)
      .accessibilityText(label)
  }

  @Builder
  iconButton(icon: Resource, label: string, action: string) {
    Stack({ alignContent: Alignment.Center }) {
      Image(icon)
        .width(20)
        .height(20)
        .fillColor(this.theme.fgMuted)
        .objectFit(ImageFit.Contain)
        .draggable(false)
    }
    .width(44)
    .height(44)
    .borderRadius(22)
    // r167：顶栏右侧的两个工具钮从「裸图标」改成玻璃圆钮；加号面板打开时
    // 换成强调色玻璃，跟菜单胶囊同一套语言。
    .backgroundColor(this.menuIndex === 3 && action === 'chrome.addPane'
      ? this.theme.accentSoft
      : glassFill(this.material, this.theme.field))
    .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
    .border({
      width: 1,
      color: this.menuIndex === 3 && action === 'chrome.addPane'
        ? this.theme.accent
        : glassEdge(this.material, this.theme.dark)
    })
    .onClick(() => {
      if (action === 'chrome.addPane') {
        this.openMenu(3)
      } else {
        this.send(action, null)
      }
    })
    .focusable(true)
    .accessibilityText(label)
  }

  /// 系统菜单那层材质取不到 XComponent（Slint 画面）的像素做模糊，79% 的
  /// 透度会让编辑器工具栏的字透上来、看着像菜单项。菜单自己补一层更实的
  /// 底色（仍带 5–6% 透光），材料 "薄" 时靠 blur 撑，其余当实色。
  private menuFill(): string {
    const colour = this.theme.card
    const alpha = this.material <= 1 ? 'E8' : 'F0'
    if (colour.length === 9 && colour.startsWith('#')) {
      return `#${alpha}${colour.substring(3)}`
    }
    if (colour.length === 7 && colour.startsWith('#')) {
      return `#${alpha}${colour.substring(1)}`
    }
    return colour
  }

  // r168：菜单改由系统的 Menu（bindMenu）来画，这样才吃得到 UIMaterial 的
  // 沉浸光效材质——自绘 Column 拿不到，只能按同样参数仿。菜单模型仍然全部
  // 来自 Rust：勾选/快捷键/禁用分别映射到 MenuItem 的 selected/selectIcon/
  // labelInfo/enabled，separator 交给菜单自己的分隔线。
  @Builder
  menuBody(index: number) {
    Menu() {
      if (index === 3) {
        ForEach(this.chrome.panes, (pane: ChromePane, i: number) => {
          MenuItem({ content: pane.label })
            .selected(pane.current)
            .selectIcon(pane.current)
            .contentFont({ size: 14 })
            .contentFontColor(this.theme.fg)
            .onClick(() => this.runPane(pane))
        }, (pane: ChromePane, i: number) => `${i}-${pane.id}-${pane.current}`)
      } else {
        ForEach(this.rows(index), (item: ChromeItem, i: number) => {
          MenuItem({
            content: item.label !== undefined ? item.label : '',
            labelInfo: item.shortcut !== undefined ? item.shortcut : ''
          })
            .selected(item.checked === true)
            .selectIcon(item.checked === true)
            .contentFont({ size: 14 })
            .contentFontColor(item.danger === true ? this.theme.danger : this.theme.fg)
            .labelFont({ size: 12 })
            .labelFontColor(this.theme.fgDim)
            .enabled(item.enabled !== false)
            .onClick(() => this.runItem(item))
        }, (item: ChromeItem, i: number) => `${i}-${JSON.stringify(item)}`)
      }
    }
    .radius(14)
    .backgroundColor(this.menuFill())
    .backgroundBlurStyle(blurOf(this.material), blurMode(this.theme.dark))
    .shadow({ radius: 30, color: this.theme.dark ? '#66000000' : '#33000000', offsetY: 12 })
    .menuItemDivider({
      strokeWidth: LengthMetrics.vp(1),
      color: this.theme.line,
      startMargin: LengthMetrics.vp(12),
      endMargin: LengthMetrics.vp(12)
    })
  }

  @Builder
  fileMenu() {
    this.menuBody(0)
  }

  @Builder
  editMenu() {
    this.menuBody(1)
  }

  @Builder
  viewMenu() {
    this.menuBody(2)
  }

  @Builder
  addPaneMenu() {
    this.menuBody(3)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row() {
        Row() {
          // r168：每个胶囊自己 bindMenu(isShow)，开合仍由 menuIndex 一套状态机
          // 控制——这样返回键、打开浮层、切回 Slint 都能把它收起来（自绘菜单
          // 时代的行为全部保留），而且弹层自带系统的点击外部收起。
          Row() {
            this.menuTab(0, this.t('file'))
          }
          .bindMenu(this.menuIndex === 0, this.fileMenu, {
            onDisappear: () => {
              if (this.menuIndex === 0) {
                this.setMenu(-1)
              }
            }
          })

          Row() {
            this.menuTab(1, this.t('edit'))
          }
          .bindMenu(this.menuIndex === 1, this.editMenu, {
            onDisappear: () => {
              if (this.menuIndex === 1) {
                this.setMenu(-1)
              }
            }
          })

          Row() {
            this.menuTab(2, this.t('view'))
          }
          .bindMenu(this.menuIndex === 2, this.viewMenu, {
            onDisappear: () => {
              if (this.menuIndex === 2) {
                this.setMenu(-1)
              }
            }
          })
        }
        .width(TAB_LEFT + 3 * TAB_W + 2 * TAB_GAP + 8)
        .height(CONTENT_H)
        .padding({ left: TAB_LEFT })
        .alignItems(VerticalAlign.Center)

        // r166：工程名从「居中」改到「菜单右边、左对齐」。两个原因：状态栏
        // 居中会画一条「•••」通知胶囊，居中的标题正好顶在它下面；鸿蒙 7 的
        // 桌面级应用（文件管理、图库）也是左标题、右操作。
        Divider()
          .vertical(true)
          .height(16)
          .strokeWidth(1)
          .color(this.theme.line)
          .margin({ left: 10, right: 12 })

        Column({ space: 1 }) {
          Text(this.chrome.name)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme.fg)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 520 })
          Text(this.chrome.status)
            .fontSize(11)
            .fontColor(this.theme.fgDim)
            .maxLines(1)
        }
        .layoutWeight(1)
        .height(CONTENT_H)
        .alignItems(HorizontalAlign.Start)
        .justifyContent(FlexAlign.Center)

        Row({ space: 2 }) {
          Row() {
            this.iconButton($rawfile('icons/ic-plus.svg'), this.t('addPane'), 'chrome.addPane')
          }
          .bindMenu(this.menuIndex === 3, this.addPaneMenu, {
            onDisappear: () => {
              if (this.menuIndex === 3) {
                this.setMenu(-1)
              }
            }
          })
          this.iconButton($rawfile('icons/ic-gear.svg'), this.t('settings'), 'chrome.settings')
          Row({ space: 6 }) {
            Image($rawfile('icons/ic-export.svg'))
              .width(16)
              .height(16)
              .fillColor(this.theme.onAccent)
              .objectFit(ImageFit.Contain)
              .draggable(false)
            Text(this.t('export'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme.onAccent)
          }
          .height(34)
          .padding({ left: 13, right: 15 })
          .borderRadius(17)
          // r167：主操作胶囊也走玻璃——强调色半透 + 高光边 + 一圈同色辉光。
          .backgroundColor(glassFill(this.material, this.theme.accent))
          .backgroundBlurStyle(buttonBlur(this.material), blurMode(this.theme.dark))
          .border({ width: 1, color: glassEdge(this.material, this.theme.dark) })
          .shadow(accentGlow(this.theme.accent))
          .margin({ left: 8 })
          // 视觉 34vp，命中按 44vp 起（M3 无障碍尺寸）。
          .responseRegion({ x: 0, y: -5, width: '100%', height: 44 })
          .onClick(() => this.send('chrome.export', null))
          .accessibilityText(this.t('export'))
        }
        .height(CONTENT_H)
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height(this.barHeight())
      .padding({ top: this.safeTop + TOP_GAP, left: 8, right: 12 })
      // r166：顶栏不再是一块不透明实色——材质开起来时它是压在编辑器上的一层
      // 磨砂玻璃（沉浸光效），关掉材质就退回实色。
      .backgroundColor(veil(this.material, this.theme.page))
      .backgroundBlurStyle(blurOf(this.material), blurMode(this.theme.dark))
      .border({ width: { bottom: 1 }, color: rimLight(this.material, this.theme.dark) })
      .alignItems(VerticalAlign.Center)

      // Slint 浮层（导出/信息/工程信息等）开着时，顶栏留在原位但不再接受点击，
      // 并压暗一层，表明它属于被模态盖住的那部分。
      if (this.chrome.blocked) {
        Row()
          .width('100%')
          .height(this.barHeight())
          .position({ x: 0, y: 0 })
          // 与 Slint 浮层同一档压暗；原来的 20% 压不住 accent 胶囊（r159）。
          .backgroundColor(this.theme.scrim)
          .onClick(() => {
          })
      }

      // r168：菜单不再画在页面里，改为 bindMenu 的系统弹层（见各胶囊的
      // .bindMenu）。它是独立的一层，位置由系统贴着触发组件算。
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
    .onAreaChange((_old: Area, next: Area) => {
      const width = Number(next.width)
      const height = Number(next.height)
      if (isFinite(width) && width > 0 && width !== this.barWidth) {
        this.barWidth = width
      }
      if (isFinite(height) && height > 0 && height !== this.rootHeight) {
        this.rootHeight = height
      }
    })
  }
}
