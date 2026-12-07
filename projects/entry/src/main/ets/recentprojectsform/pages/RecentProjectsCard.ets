// 最近工程卡片（r149，docs/50 §九 #12）。ArkTS 卡片只做展示与跳转：
// 数据由 RecentProjectsFormAbility 通过 formBindingData 推进 LocalStorage，
// 点一条用 postCardAction/router 拉起 EntryAbility，参数 projectPath。
// 2*4 卡片约 260×110vp，只放得下两行；更多工程留给应用里的欢迎页。

let storage: LocalStorage = new LocalStorage();

@Entry(storage)
@Component
struct RecentProjectsCard {
  @LocalStorageProp('bg') bg: string = '#212123';
  @LocalStorageProp('fg') fg: string = '#F2F2F2';
  @LocalStorageProp('muted') muted: string = '#9A9A9E';
  @LocalStorageProp('accent') accent: string = '#CBF53F';
  @LocalStorageProp('divider') divider: string = '#33FFFFFF';
  @LocalStorageProp('heading') heading: string = 'ConcutHarmony';
  @LocalStorageProp('subheading') subheading: string = '最近工程';
  @LocalStorageProp('empty') empty: string = '还没有工程';
  @LocalStorageProp('emptyHint') emptyHint: string = '打开应用新建一个';
  @LocalStorageProp('footer') footer: string = '打开编辑器';
  @LocalStorageProp('count') count: number = 0;
  @LocalStorageProp('name1') name1: string = '';
  @LocalStorageProp('meta1') meta1: string = '';
  @LocalStorageProp('path1') path1: string = '';
  @LocalStorageProp('name2') name2: string = '';
  @LocalStorageProp('meta2') meta2: string = '';
  @LocalStorageProp('path2') path2: string = '';

  private openEditor(projectPath: string): void {
    if (projectPath.length > 0) {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: {
          projectPath: projectPath
        }
      });
    } else {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: {}
      });
    }
  }

  build() {
    Column() {
      Row() {
        Text(this.heading)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.fg)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.subheading)
          .fontSize(9)
          .fontColor(this.muted)
          .maxLines(1)
      }
      .width('100%')
      .height(18)
      .onClick(() => this.openEditor(''))

      Divider()
        .strokeWidth(1)
        .color(this.divider)
        .margin({ top: 4, bottom: 2 })

      if (this.count > 0) {
        Row() {
          Column() {
            Text(this.name1)
              .fontSize(12)
              .fontColor(this.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.meta1)
              .fontSize(8)
              .fontColor(this.muted)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .height(26)
        .onClick(() => this.openEditor(this.path1))
      }

      if (this.count > 1) {
        Row() {
          Column() {
            Text(this.name2)
              .fontSize(12)
              .fontColor(this.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.meta2)
              .fontSize(8)
              .fontColor(this.muted)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .height(26)
        .onClick(() => this.openEditor(this.path2))
      }

      if (this.count === 0) {
        Column() {
          Text(this.empty)
            .fontSize(12)
            .fontColor(this.fg)
            .maxLines(1)
          Text(this.emptyHint)
            .fontSize(9)
            .fontColor(this.muted)
            .margin({ top: 2 })
            .maxLines(1)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Blank()
      }

      Row() {
        Text(this.footer)
          .fontSize(9)
          .fontColor(this.accent)
          .maxLines(1)
      }
      .width('100%')
      .height(12)
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.openEditor(''))
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 8, bottom: 6 })
    .backgroundColor(this.bg)
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
  }
}
