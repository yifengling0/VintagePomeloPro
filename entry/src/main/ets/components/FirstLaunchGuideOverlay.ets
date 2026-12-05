import { LengthMetrics } from '@kit.ArkUI';
import { skinColor } from '../service/SkinColors';

/**
 * 首次安装落地经典界面时的轻量新手指引浮层。
 * 引导用户任选：导入 Windows Steam、尝试启动 Wine 桌面（顺带完成首次初始化）或切换 Deck 模式。
 */
@Component
export struct FirstLaunchGuideOverlay {
  @Prop steamInstalled: boolean = false;
  @Prop wineInitialized: boolean = false;
  @Prop desktopAvailable: boolean = true;
  @Prop compact: boolean = false;
  onImportSteam: () => void = (): void => {};
  onLaunchDesktop: () => void = (): void => {};
  onSwitchDeck: () => void = (): void => {};
  onDismiss: () => void = (): void => {};
  private actionHandled: boolean = false;

  aboutToAppear(): void {
    this.actionHandled = false;
  }

  private triggerOnce(action: () => void): void {
    if (this.actionHandled) return;
    this.actionHandled = true;
    action();
  }

  @Builder
  private StatusPill(label: string, ready: boolean) {
    Row({ space: 6 }) {
      Circle().width(7).height(7).fill(ready ? '#16A34A' : '#E59A2B')
      Text(label).fontSize(11).fontWeight(FontWeight.Medium)
        .fontColor(ready ? '#15803D' : skinColor('text_secondary'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
    .borderRadius(999)
    .backgroundColor(ready ? '#1E16A34A' : skinColor('search_background'))
    .border({ width: 1, color: ready ? '#3816A34A' : skinColor('card_border'), radius: 999 })
  }

  @Builder
  private ActionCard(title: string, badge: string, description: string, actionLabel: string,
    icon: Resource | null, useDeckAsset: boolean, primary: boolean, id: string, callback: () => void) {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Stack({ alignContent: Alignment.Center }) {
          if (useDeckAsset) {
            Image($r('app.media.deck_mode')).width(24).height(24)
              .fillColor(primary ? '#FFFFFFFF' : skinColor('accent')).draggable(false)
          } else if (icon) {
            SymbolGlyph(icon).fontSize(21)
              .fontColor([primary ? '#FFFFFFFF' : skinColor('accent')])
          }
        }
        .width(42).height(42).borderRadius(13)
        .backgroundColor(primary ? skinColor('accent') : skinColor('selected_background'))

        Column({ space: 4 }) {
          Row({ space: 8 }) {
            Text(title).fontSize(15).fontWeight(FontWeight.Bold)
              .fontColor(skinColor('text_primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            if (badge.length > 0) {
              Text(badge).fontSize(10).fontWeight(FontWeight.Medium)
                .fontColor(primary ? skinColor('accent') : skinColor('text_secondary'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(999)
                .backgroundColor(primary ? skinColor('selected_background') : skinColor('card_background'))
            }
          }.width('100%')
          Text(description).fontSize(12).lineHeight(18)
            .fontColor(skinColor('text_secondary')).width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        if (!this.compact) {
          Button(actionLabel).height(38).borderRadius(12).fontSize(13).fontWeight(FontWeight.Medium)
            .padding({ left: 16, right: 16 })
            .backgroundColor(primary ? skinColor('accent') : skinColor('selected_background'))
            .fontColor(primary ? '#FFFFFFFF' : skinColor('accent'))
            .hitTestBehavior(HitTestMode.None)
            .id(id + '-btn')
        }
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.compact) {
        Button(actionLabel).width('100%').height(38).borderRadius(12).fontSize(13).fontWeight(FontWeight.Medium)
          .backgroundColor(primary ? skinColor('accent') : skinColor('selected_background'))
          .fontColor(primary ? '#FFFFFFFF' : skinColor('accent'))
          .hitTestBehavior(HitTestMode.None)
          .id(id + '-btn')
      }
    }
    .width('100%')
    .padding(this.compact ? 14 : 16)
    .borderRadius(16)
    .backgroundColor(skinColor('search_background'))
    .border({ width: 1, color: primary ? skinColor('accent') : skinColor('card_border'), radius: 16 })
    .onClick((): void => this.triggerOnce(callback))
    .id(id)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%').height('100%')
        .backgroundColor('#990B1220')
        .hitTestBehavior(HitTestMode.Block)
        .onClick((): void => {})

      Column({ space: 0 }) {
        Scroll() {
          Column({ space: 14 }) {
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text('欢迎使用旧柚 Pro')
                  .fontSize(12).fontWeight(FontWeight.Medium).fontColor(skinColor('accent'))
                Text('新手快速上手')
                  .fontSize(this.compact ? 20 : 24).fontWeight(FontWeight.Bold).fontColor(skinColor('text_primary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([skinColor('text_primary')])
              }
              .width(36).height(36)
              .backgroundColor(skinColor('search_background'))
              .accessibilityText('关闭新手指引')
              .onClick((): void => this.triggerOnce((): void => this.onDismiss()))
              .id('onboarding-close')
            }.width('100%').alignItems(VerticalAlign.Top)

            Text('安装后默认进入经典界面并开启虚拟桌面模式。选择下方任意一项即可开始，也可以先直接浏览应用库。')
              .fontSize(13).lineHeight(19).fontColor(skinColor('text_secondary')).width('100%')

            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              this.StatusPill(this.steamInstalled ? 'Windows Steam：已导入' : 'Windows Steam：未导入', this.steamInstalled)
              this.StatusPill(this.wineInitialized ? 'Wine 环境：已初始化' : 'Wine 环境：首次启动将自动初始化', this.wineInitialized)
            }.width('100%')

            Column({ space: 10 }) {
              this.ActionCard(
                '导入 Windows Steam',
                this.steamInstalled ? '已导入' : '推荐',
                '选择含 steam.exe 的 Windows Steam ZIP 导入并设定，自动保留游戏库与存档，经典界面和 Deck 模式共用。',
                this.steamInstalled ? '管理 / 启动' : '去导入设定',
                $r('sys.symbol.archivebox'),
                false,
                !this.steamInstalled,
                'onboarding-import-steam',
                (): void => this.onImportSteam()
              )

              if (this.desktopAvailable) {
                this.ActionCard(
                  '尝试启动 Wine 桌面',
                  this.wineInitialized ? '虚拟桌面' : '推荐先初始化',
                  this.wineInitialized ?
                    '进入完整 Windows 虚拟桌面体验，支持文件管理、自由窗口与键鼠操作。' :
                    '首次使用会解压组件并初始化 Wine（约 1~3 分钟）；先启动一次桌面完成初始化，之后开 Steam 或游戏更快。',
                  '启动桌面',
                  $r('sys.symbol.rectangle_grid_1x2'),
                  false,
                  this.steamInstalled && !this.wineInitialized,
                  'onboarding-launch-desktop',
                  (): void => this.onLaunchDesktop()
                )
              }

              this.ActionCard(
                '体验 Deck 模式',
                '大屏 / 手柄',
                '沉浸式游戏库界面，适合手柄操作与 Steam 游戏快速启动，可随时一键切回经典界面。',
                '切换 Deck',
                null,
                true,
                false,
                'onboarding-open-deck',
                (): void => this.onSwitchDeck()
              )
            }.width('100%')

            Row({ space: 10 }) {
              if (!this.compact) {
                Text('随时可在侧边栏「新手指引」或「帮助中心」重新打开。')
                  .fontSize(11).fontColor(skinColor('text_secondary')).layoutWeight(1)
              }
              Button('直接进入经典界面')
                .width(this.compact ? '100%' : undefined)
                .height(42).borderRadius(12).fontSize(13).fontWeight(FontWeight.Medium)
                .padding({ left: 18, right: 18 })
                .backgroundColor(skinColor('search_background'))
                .fontColor(skinColor('text_primary'))
                .onClick((): void => this.triggerOnce((): void => this.onDismiss()))
                .id('onboarding-dismiss')
            }.width('100%').padding({ top: 4 }).alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .padding(this.compact ? 18 : 24)
        }
        .width('100%')
        .scrollBar(BarState.Off)
      }
      .width(this.compact ? '92%' : '86%')
      .constraintSize({ maxWidth: 660, maxHeight: '88%' })
      .backgroundColor(skinColor('card_glass_background'))
      .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
      .border({ width: 1, color: skinColor('card_border'), radius: 22 })
      .borderRadius(22)
      .shadow({ radius: 28, color: '#66000000', offsetX: 0, offsetY: 12 })
      .id('first-launch-guide-panel')
    }
    .width('100%').height('100%')
    .zIndex(900)
    .id('first-launch-guide-overlay')
  }
}
