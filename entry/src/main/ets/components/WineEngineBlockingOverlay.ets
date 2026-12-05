import { HostWindowTasks } from '../service/HostWindowTasks';
import { skinColor } from '../service/SkinColors';
import { EngineState } from '../model/AppModels';
import { EngineStateListener, WineEngineService } from '../service/WineEngineService';
import { InputOverlayWindowCoordinator } from '../service/InputOverlayWindowCoordinator';
import { DeckLaunchFeedback, DeckLaunchFeedbackListener, DeckLaunchFeedbackService } from '../service/DeckLaunchFeedbackService';
import { DeckLaunchScreen } from './hmosdeck/DeckLaunchScreen';

/**
 * Blocks the actual Wine host window while the native runtime is preparing.
 * The application-library overlay cannot cover DesktopAbility because that
 * ability owns a separate window, so the blocker must live in both Wine pages.
 */
@Component
export struct WineEngineBlockingOverlay {
  @Prop launcher: boolean = false;
  @State private state: EngineState = WineEngineService.getInstance().getState();
  @State private message: string = WineEngineService.getInstance().getMessage();
  @State private phaseText: string = WineEngineService.getInstance().getPhaseText();
  @State private elapsedSec: number = 0;
  @State private launchElapsedSec: number = 0;
  @State private launch: DeckLaunchFeedback | null = DeckLaunchFeedbackService.getInstance().snapshot();
  @State private progressSweep: number = 0;
  @State private maxStage: number = 0;
  @StorageLink('hmosdeck.motion') private motion: boolean = true;
  private launchStartedAt: number = 0;
  private launchListener: DeckLaunchFeedbackListener | null = null;
  private listener: EngineStateListener | null = null;
  private phaseTicker: number = -1;
  private sweepTimer: number = -1;
  private sweepRunning: boolean = false;

  aboutToAppear(): void {
    if (this.launch !== null) this.launchStartedAt = Date.now();
    this.launchListener = (feedback: DeckLaunchFeedback | null): void => {
      const wasActive = this.launch !== null;
      this.launch = feedback;
      if (feedback && !wasActive) {
        this.launchStartedAt = Date.now();
        this.launchElapsedSec = 0;
      } else if (!feedback) {
        this.launchStartedAt = 0;
        this.launchElapsedSec = 0;
      }
      this.syncPhaseTicker();
    };
    DeckLaunchFeedbackService.getInstance().subscribe(this.launchListener);
    this.listener = (state: EngineState, message: string): void => {
      this.state = state;
      this.message = message;
      this.phaseText = WineEngineService.getInstance().getPhaseText();
      this.elapsedSec = Math.floor(WineEngineService.getInstance().getPreparationElapsedMs() / 1000);
      // The input page owns a separate child window above the native Wine
      // surface. Keep that window alive and switch its hit-test state while
      // the engine is preparing, so XComponent frames cannot bypass this UI.
      InputOverlayWindowCoordinator.getInstance().setEngineBusy(this.isBusy() || this.state === EngineState.ERROR).catch(() => {});
      this.syncPhaseTicker();
    };
    WineEngineService.getInstance().subscribe(this.listener);
    InputOverlayWindowCoordinator.getInstance().setEngineBusy(this.isBusy() || this.state === EngineState.ERROR).catch(() => {});
    this.syncPhaseTicker();
  }

  aboutToDisappear(): void {
    if (this.launchListener) DeckLaunchFeedbackService.getInstance().unsubscribe(this.launchListener);
    if (this.phaseTicker >= 0) {
      clearInterval(this.phaseTicker);
      this.phaseTicker = -1;
    }
    if (this.sweepTimer >= 0) {
      clearTimeout(this.sweepTimer);
      this.sweepTimer = -1;
    }
    this.sweepRunning = false;
    if (this.listener) WineEngineService.getInstance().unsubscribe(this.listener);
  }

  private isBusy(): boolean {
    return this.state === EngineState.PREPARING || this.state === EngineState.SWITCHING;
  }

  private rawStageIndex(): number {
    if (this.state === EngineState.READY && this.launch !== null) return 2;
    const phase = this.phaseText;
    if (phase.includes('启动桌面') || phase.includes('就绪')) return 2;
    if (phase.includes('Wine 服务') || phase.includes('初始化 Wine 环境')) return 1;
    if (phase.includes('准备运行组件') || phase.includes('准备图形栈')) return 0;
    const msg = this.message;
    if (msg.includes('窗口') || msg.includes('启动桌面') || msg.includes('就绪')) return 2;
    if (msg.includes('初始化 Wine 环境') || msg.includes('启动 Wine 服务')) return 1;
    return 0;
  }

  private updateStageProgress(): void {
    const active = (this.isBusy() || this.launch !== null) && this.state !== EngineState.ERROR;
    if (!active) {
      this.maxStage = 0;
      this.stopSweep();
      return;
    }
    const next = this.rawStageIndex();
    if (next > this.maxStage) {
      this.maxStage = next;
    }
    this.ensureSweep();
  }

  private stageIndex(): number {
    return this.maxStage;
  }

  private stopSweep(): void {
    if (this.sweepTimer >= 0) clearTimeout(this.sweepTimer);
    this.sweepTimer = -1;
    if (this.sweepRunning) {
      this.sweepRunning = false;
      this.getUIContext().animateTo({ duration: 0 }, (): void => { this.progressSweep = 0; });
    }
  }

  private ensureSweep(): void {
    if (!this.motion) {
      this.stopSweep();
      return;
    }
    if (this.sweepRunning || this.sweepTimer >= 0) return;
    this.getUIContext().animateTo({ duration: 0 }, (): void => { this.progressSweep = 0; });
    this.sweepTimer = setTimeout((): void => {
      this.sweepTimer = -1;
      const active = (this.isBusy() || this.launch !== null) && this.state !== EngineState.ERROR;
      if (!this.motion || !active) return;
      this.sweepRunning = true;
      this.getUIContext().animateTo({ duration: 2000, iterations: -1, curve: Curve.EaseInOut },
        (): void => { this.progressSweep = 1; });
    }, 40);
  }

  private syncPhaseTicker(): void {
    const active = this.isBusy() || this.launch !== null;
    if (active && this.phaseTicker < 0) {
      this.phaseTicker = setInterval(() => {
        if (this.isBusy()) {
          this.elapsedSec = Math.floor(WineEngineService.getInstance().getPreparationElapsedMs() / 1000);
        }
        if (this.launchStartedAt > 0) {
          this.launchElapsedSec = Math.floor((Date.now() - this.launchStartedAt) / 1000);
        }
      }, 1000);
    } else if (!active && this.phaseTicker >= 0) {
      clearInterval(this.phaseTicker);
      this.phaseTicker = -1;
    }
    this.updateStageProgress();
  }

  private deckHint(): string {
    if (this.isBusy()) {
      const phase = this.detail();
      return this.launch?.hint ? (phase + '\n' + this.launch.hint) : phase;
    }
    const base = this.launch?.hint ?? '';
    if (this.launchElapsedSec >= 8 && base.length > 0 && !base.includes('秒')) {
      return base + '（已等待 ' + this.launchElapsedSec + ' 秒）';
    }
    return base;
  }

  private title(): string {
    if (this.state === EngineState.ERROR) return 'Wine 启动未完成';
    return this.state === EngineState.SWITCHING ? '正在重建 Wine 桌面' : '正在初始化 Wine';
  }

  private detail(): string {
    const elapsed = '（已 ' + this.elapsedSec + ' 秒）';
    if (this.phaseText) return '当前阶段：' + this.phaseText + elapsed;
    if (this.state === EngineState.SWITCHING) return '正在关闭旧会话并重新建立 Wayland 显示' + elapsed;
    return '首次启动会准备运行组件并初始化 Windows' + elapsed;
  }

  private panelTitle(): string {
    if (this.isBusy()) return this.title();
    return this.launch && this.state !== EngineState.ERROR ? this.launch.title : this.title();
  }

  private panelMessage(): string {
    if (this.isBusy()) return this.message;
    return this.launch && this.state !== EngineState.ERROR ? this.launch.message : this.message;
  }

  private panelDetail(): string {
    if (this.state === EngineState.ERROR) return '可重新启动，或返回主页检查 Wine 设置';
    if (this.isBusy()) return this.detail();
    if (this.launch?.hint) {
      if (this.launchElapsedSec >= 8 && !this.launch.hint.includes('秒')) {
        return this.launch.hint + '（已等待 ' + this.launchElapsedSec + ' 秒）';
      }
      return this.launch.hint;
    }
    if (this.launch) return 'Wine 已就绪，正在等待程序创建窗口';
    return this.detail();
  }

  build() {
    if (this.launch && !this.launch.classic && this.state !== EngineState.ERROR) {
      DeckLaunchScreen({ title: this.launch.title, cover: this.launch.cover,
        builtin: this.launch.builtin, message: this.isBusy() ? this.message : this.launch.message,
        hint: this.deckHint(),
        animate: this.launcher, origin: this.launcher ? this.launch.origin : undefined,
        primaryActionLabel: this.isBusy() ? '' : (this.launch.primaryActionLabel ?? ''),
        onPrimaryAction: this.isBusy() ? undefined : this.launch.onPrimaryAction,
        secondaryActionLabel: this.isBusy() ? '' : (this.launch.secondaryActionLabel ?? ''),
        onSecondaryAction: this.isBusy() ? undefined : this.launch.onSecondaryAction })
        .width('100%').height('100%').zIndex(1000)
    } else if (this.launch || this.isBusy() || this.state === EngineState.ERROR) {
      Stack() {
        Column()
          .width('100%').height('100%')
          .backgroundColor('#E80B1220')
          .hitTestBehavior(HitTestMode.Block)
        Column({ space: 14 }) {
          if (this.isBusy() || (this.launch && this.state !== EngineState.ERROR)) {
            Stack({ alignContent: Alignment.Center }) {
              Circle().width(56).height(56).fill('#141A9FFF')
                .border({ width: 1, color: '#331A9FFF', radius: 28 })
              LoadingProgress().width(40).height(40).color(skinColor('accent'))
            }.width(56).height(56)
          }
          Text(this.panelTitle())
            .fontSize(21).fontWeight(FontWeight.Bold).fontColor(skinColor('text_primary'))
            .textAlign(TextAlign.Center)
            .id('wine-engine-blocking-title')
          Text(this.panelMessage())
            .fontSize(14).fontColor(skinColor('text_secondary')).textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 420 })
          Text(this.panelDetail())
            .fontSize(12).fontColor(skinColor('text_secondary')).textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 420 })
          if (this.isBusy() && this.launch?.hint) {
            Text(this.launch.hint).fontSize(12).fontColor(skinColor('text_secondary')).textAlign(TextAlign.Center)
              .constraintSize({ maxWidth: 420 })
          }
          if (this.state !== EngineState.ERROR) {
            Column({ space: 10 }) {
              Stack({ alignContent: Alignment.Start }) {
                Column().width('100%').height(5).borderRadius(3).backgroundColor('#248899AA')
                Column().width(this.stageIndex() === 0 ? '34%' : this.stageIndex() === 1 ? '68%' : '90%')
                  .height(5).borderRadius(3)
                  .linearGradient({ angle: 90, colors: [['#1A9FFF', 0], ['#5CC2FF', 1]] })
                  .animation({ duration: 360, curve: Curve.EaseOut })
                if (this.motion) {
                  Column().width(76).height(5).borderRadius(3)
                    .linearGradient({ angle: 90, colors: [['#00FFFFFF', 0], ['#88FFFFFF', 0.5], ['#00FFFFFF', 1]] })
                    .translate({ x: this.progressSweep * 340 - 76 })
                }
              }.width('100%').height(5).borderRadius(3).clip(true)
              Row() {
                ForEach(['准备组件', '初始化环境', '启动窗口'], (label: string, idx: number) => {
                  Text((idx < this.stageIndex() ? '✓ ' : idx === this.stageIndex() ? '● ' : '○ ') + label)
                    .fontSize(11)
                    .fontWeight(idx === this.stageIndex() ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(idx < this.stageIndex() ? '#34D399' : idx === this.stageIndex() ? skinColor('accent') : skinColor('text_secondary'))
                })
              }.width('100%').justifyContent(FlexAlign.SpaceBetween)
            }.width('100%').padding({ top: 4 })
          }
          if (this.state !== EngineState.ERROR && !this.isBusy() && this.launch &&
            (this.launch.primaryActionLabel || this.launch.secondaryActionLabel)) {
            Row({ space: 10 }) {
              if (this.launch.primaryActionLabel && this.launch.onPrimaryAction) {
                Button(this.launch.primaryActionLabel).height(40).borderRadius(12).fontSize(13)
                  .fontWeight(FontWeight.Medium).padding({ left: 16, right: 16 })
                  .backgroundColor(skinColor('accent')).fontColor('#FFFFFFFF')
                  .onClick((): void => { this.launch?.onPrimaryAction?.(); })
                  .id('wine-engine-launch-primary-action')
              }
              if (this.launch.secondaryActionLabel && this.launch.onSecondaryAction) {
                Button(this.launch.secondaryActionLabel).height(40).borderRadius(12).fontSize(13)
                  .padding({ left: 16, right: 16 })
                  .backgroundColor(skinColor('search_background')).fontColor(skinColor('text_primary'))
                  .onClick((): void => { this.launch?.onSecondaryAction?.(); })
                  .id('wine-engine-launch-secondary-action')
              }
            }.justifyContent(FlexAlign.Center).padding({ top: 4 })
          }
          if (this.state === EngineState.ERROR) {
            Row({ space: 12 }) {
              Button('返回主页').onClick(() => {
                HostWindowTasks.getInstance().showLauncher().catch(() => {});
              }).id('wine-engine-return-home')
              Button('重新启动').onClick(() => {
                WineEngineService.getInstance().ensureEngineReady().catch(() => {});
              }).id('wine-engine-retry')
            }
          }
        }
        .width('86%').constraintSize({ maxWidth: 460 })
        .padding({ left: 26, right: 26, top: 28, bottom: 26 })
        .backgroundColor(skinColor('card_glass_background'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
        .border({ width: 1, color: skinColor('card_border'), radius: 22 })
        .borderRadius(22)
        .shadow({ radius: 28, color: '#66000000', offsetX: 0, offsetY: 12 })
        .id('wine-engine-progress-panel')
      }
      .width('100%').height('100%')
      .alignContent(Alignment.Center)
      .zIndex(1000)
      .id('wine-engine-blocking-overlay')
    }
  }
}
