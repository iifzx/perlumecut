// Phase 6 M0 可行性样机：原生浮层盖在 XComponent(SURFACE) 上。
// 三种变体用于对比：
//   material —— 系统弹窗背板 + 沉浸光感（customStyle=false）；
//   plain    —— 系统弹窗背板，无材质；
//   custom   —— 自定义 26px 圆角卡片（customStyle=true，官方明确不支持系统材质）。
// 只做探针，不是产品 UI；AGPL-3.0-or-later。

import { uiMaterial } from '@kit.ArkUI'

@CustomDialog
export struct M0ProbeDialog {
  controller?: CustomDialogController
  variant: string = 'material'
  title: string = 'M0 浮层'
  onRequestClose: () => void = () => {
  }

  @State private switchOn: boolean = false
  @State private selected: number = 0
  @State private typed: string = ''

  private materialSupported: boolean = uiMaterial.isImmersiveMaterialSupported()
  private materialLevel: number = uiMaterial.getGlobalMaterialLevel()
  private materialState: number = uiMaterial.getMaterialInfo().state

  private isCustom(): boolean {
    return this.variant === 'custom'
  }

  private bodyColor(): ResourceColor {
    return this.isCustom() ? '#F514161C' : '#00000000'
  }

  build() {
    Column({ space: 18 }) {
      Row() {
        Column({ space: 4 }) {
          Text(this.title)
            .fontSize(24)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.isCustom() ? '#FFFFFF' : '#E5000000')
          Text(`variant=${this.variant} · materialSupported=${this.materialSupported} · level=${this.materialLevel} · state=${this.materialState}`)
            .fontSize(12)
            .fontColor(this.isCustom() ? '#B3FFFFFF' : '#99000000')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('✕')
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .fontSize(18)
          .fontColor(this.isCustom() ? '#FFFFFF' : '#E5000000')
          .backgroundColor(this.isCustom() ? '#26FFFFFF' : '#14000000')
          .borderRadius(18)
          .onClick(() => this.onRequestClose())
      }
      .width('100%')

      Divider()
        .strokeWidth(1)
        .color(this.isCustom() ? '#26FFFFFF' : '#1A000000')

      Row({ space: 20 }) {
        Text('开关（Toggle）')
          .fontSize(16)
          .fontColor(this.isCustom() ? '#FFFFFF' : '#E5000000')
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.switchOn })
          .id('m0-toggle')
          .onChange((value: boolean) => {
            this.switchOn = value
          })
      }
      .width('100%')
      .height(44)

      Row({ space: 20 }) {
        Text('下拉（Select）')
          .fontSize(16)
          .fontColor(this.isCustom() ? '#FFFFFF' : '#E5000000')
          .layoutWeight(1)
        Select([{ value: 'REGULAR' }, { value: 'THIN' }, { value: 'ULTRA_THIN' }])
          .id('m0-select')
          .selected(this.selected)
          .value(this.selected === 0 ? 'REGULAR' : (this.selected === 1 ? 'THIN' : 'ULTRA_THIN'))
          .width(220)
          .height(38)
          .onSelect((index: number) => {
            this.selected = index
          })
      }
      .width('100%')
      .height(44)

      TextInput({ placeholder: '焦点探针：在这里输入，不应落进编辑器', text: this.typed })
        .id('m0-input')
        .width('100%')
        .height(44)
        .fontSize(14)
        .backgroundColor(this.isCustom() ? '#14FFFFFF' : '#0D000000')
        .fontColor(this.isCustom() ? '#FFFFFF' : '#E5000000')
        .placeholderColor(this.isCustom() ? '#80FFFFFF' : '#66000000')
        .onChange((value: string) => {
          this.typed = value
        })

      Text(`输入：${this.typed.length > 0 ? this.typed : '（空）'} · 开关：${this.switchOn ? '开' : '关'} · 选项：${this.selected}`)
        .fontSize(12)
        .fontColor(this.isCustom() ? '#99FFFFFF' : '#80000000')
        .width('100%')

      Button('关闭浮层')
        .width(180)
        .height(44)
        .fontSize(16)
        .backgroundColor('#2E6BFF')
        .fontColor('#FFFFFF')
        .borderRadius(22)
        .onClick(() => this.onRequestClose())
    }
    .width(this.isCustom() ? 980 : '100%')
    .constraintSize({ maxHeight: 700 })
    .padding(this.isCustom() ? 28 : 24)
    .backgroundColor(this.bodyColor())
    .borderRadius(this.isCustom() ? 26 : 0)
    .border({ width: this.isCustom() ? 1 : 0, color: this.isCustom() ? '#33FFFFFF' : '#00000000' })
    .shadow({
      radius: this.isCustom() ? 40 : 0,
      color: this.isCustom() ? '#66000000' : '#00000000',
      offsetX: 0,
      offsetY: this.isCustom() ? 12 : 0
    })
  }
}
