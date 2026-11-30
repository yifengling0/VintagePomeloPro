import { DesktopLayer } from '../components/DesktopLayer';

@Entry
@Component
struct DesktopPage {
  @StorageProp('vdTitleBarInsetVp') private titleBarInsetVp: number = 0;

  build() {
    Stack() {
      DesktopLayer({ floating: false })
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.titleBarInsetVp })
    .backgroundColor('#000000')
  }
}
