import { common } from '@kit.AbilityKit';
import { promptAction, router, window } from '@kit.ArkUI';
import { SteamClientPanel } from './SteamClientPanel';
import { WineEngineBlockingOverlay } from './WineEngineBlockingOverlay';
import { EngineState } from '../model/AppModels';
import { WineEngineService, EngineStateListener } from '../service/WineEngineService';
import { applyStatusOnlyImmersiveShell, getStatusOnlyWindowInsets, observeStatusOnlyWindowInsets } from '../common/StatusOnlyImmersiveShell';
import { hilog } from '../service/LogService';

@Component
export struct SteamComponentsPanel {
  legacyLinux: boolean = false;
  @State private top: number = 12;
  @State private bottom: number = 16;
  @State private coldWineNeeded: boolean = false;
  @State private warmingWine: boolean = false;
  private lifecycle: number = 0;
  private disposeInsets: (() => void) | null = null;
  private engineListener: EngineStateListener | null = null;
  aboutToAppear(): void {
    const lifecycle = ++this.lifecycle;
    this.refreshWineStatus();
    this.engineListener = (state: EngineState, _message: string): void => {
      if (state === EngineState.READY) {
        this.coldWineNeeded = false;
      } else if (state === EngineState.STOPPED || state === EngineState.ERROR) {
        this.refreshWineStatus();
      }
    };
    WineEngineService.getInstance().subscribe(this.engineListener);
    const context = getContext(this) as common.UIAbilityContext;
    void window.getLastWindow(context).then(async (w: window.Window): Promise<void> => {
      if (lifecycle !== this.lifecycle) return;
      await applyStatusOnlyImmersiveShell(w);
      if (lifecycle !== this.lifecycle) return;
      const update = (): void => {
        const insets = getStatusOnlyWindowInsets(w);
        this.top = insets.top + 12; this.bottom = insets.bottom + 16;
      };
      update(); this.disposeInsets = observeStatusOnlyWindowInsets(w, update);
    }).catch((error: Error): void => { hilog.warn(0, 'SteamComponents', '%{public}s', error.message); });
  }
  aboutToDisappear(): void {
    ++this.lifecycle;
    if (this.disposeInsets) this.disposeInsets();
    this.disposeInsets = null;
    if (this.engineListener) WineEngineService.getInstance().unsubscribe(this.engineListener);
    this.engineListener = null;
  }
  private refreshWineStatus(): void {
    const engine = WineEngineService.getInstance();
    this.coldWineNeeded = !engine.isReady() && engine.isColdInitializationRequired();
  }
  private async warmUpWine(): Promise<void> {
    if (this.warmingWine) return;
    this.warmingWine = true;
    try {
      const ok = await WineEngineService.getInstance().ensureEngineReady();
      this.refreshWineStatus();
      promptAction.showToast({
        message: ok ? 'Wine 环境初始化完成，现在启动 Steam 会更快' : WineEngineService.getInstance().getMessage(),
        duration: 4000
      });
    } catch (error) {
      promptAction.showToast({ message: (error as Error).message || 'Wine 初始化未完成', duration: 4000 });
    } finally {
      this.warmingWine = false;
    }
  }
  build() {
    Stack() {
      Column({ space: 12 }) {
        Row({ space: 12 }) {
          Button('返回').height(40).fontColor('#F2F4F7').backgroundColor('#263343')
            .onClick((): void => router.back()).id('steam-components-back')
          Text('Steam 导入与设定').fontSize(20).fontWeight(FontWeight.Bold).fontColor('#F2F4F7').layoutWeight(1)
        }.width('100%')
        Scroll() {
          Column({ space: 16 }) {
            if (this.legacyLinux) Text('2.0 已结束 Linux Steam 支持。原有组件、游戏和存档均保留，未迁移或删除。Linux 游戏请使用保留的 1.5.8 环境或 HSL。')
              .fontSize(14).fontColor('#F5D28A').width('100%').id('steam-linux-retired')
            Text('通过 OHOS Wine 运行 Windows Steam，账号登录、游戏下载和更新由 Steam 客户端管理。')
              .fontSize(14).fontColor('#9AA3AF').width('100%')
            if (this.coldWineNeeded) {
              Column({ space: 8 }) {
                Text('首次启动提示：Wine 环境尚未初始化').fontSize(14).fontWeight(FontWeight.Medium).fontColor('#F5D28A').width('100%')
                Text('首次启动 Steam 时会先解压并初始化 Wine（约 1~3 分钟），等待时间较长属正常现象。你也可以先点击下方按钮提前初始化 Wine，完成后再启动 Steam。')
                  .fontSize(12).lineHeight(18).fontColor('#C6D0DC').width('100%')
                Button(this.warmingWine ? '正在初始化 Wine…' : '提前初始化 Wine 环境')
                  .width('100%').height(38).borderRadius(10)
                  .backgroundColor('#263343').fontColor('#8FD0FF')
                  .enabled(!this.warmingWine)
                  .onClick((): void => { void this.warmUpWine(); })
                  .id('steam-components-warmup-wine')
              }
              .width('100%').padding(14).borderRadius(14)
              .backgroundColor('#1A2230').border({ width: 1, color: '#38F5D28A', radius: 14 })
              .id('steam-components-cold-wine-banner')
            }
            SteamClientPanel({ dark: true, showManagement: false })
            Text('请选择包含 steam.exe 的 Windows Steam ZIP。旧版 Linux Steam／GNU Proton 组件包不适用于此版本。导入会保留现有游戏库、账号配置和存档。')
              .fontSize(12).fontColor('#9AA3AF').width('100%').id('steam-components-format')
          }.width('100%').alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: 680 })
        }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
      }.padding({ top: this.top, bottom: this.bottom, left: 16, right: 16 })
        .width('100%').height('100%').backgroundColor('#0F1115').id('steam-components-page')
      WineEngineBlockingOverlay({ launcher: true })
    }.width('100%').height('100%')
  }
}
