import testNapi from 'libentry.so';
import { common } from '@kit.AbilityKit';
import { GlobalSettings } from '../model/AppModels';
import { PerformanceHudSettings, hasPerformanceHudContent, normalizePerformanceHud } from '../model/PerformanceHudSettings';
import { PerformanceListener, PerformanceMonitorService, PerformanceReading } from '../service/PerformanceMonitorService';
import { ThemeSettingsListener, ThemeSettingsService } from '../service/ThemeSettingsService';

@Component
export struct FpsHud {
  /** 0 selects the desktop root; other values address a managed Wine window. */
  @Prop toplevelId: number = 0;
  @Prop @Watch('onHideChanged') hide: boolean = false;
  @State private hudEnabled: boolean = false;
  @State private metrics: PerformanceHudSettings = normalizePerformanceHud();
  @State private text: string = '';
  @State private fpsNumber: number = -1;
  private appeared: boolean = false;
  private settingsListener: ThemeSettingsListener | null = null;
  private performanceListener: PerformanceListener | null = null;

  aboutToAppear(): void {
    this.appeared = true;
    this.applySettings(ThemeSettingsService.getInstance().getSettings());
    this.settingsListener = (settings: GlobalSettings): void => { this.applySettings(settings); };
    ThemeSettingsService.getInstance().subscribe(this.settingsListener);
  }

  aboutToDisappear(): void {
    this.appeared = false;
    this.stopMonitoring();
    if (this.settingsListener) {
      ThemeSettingsService.getInstance().unsubscribe(this.settingsListener);
      this.settingsListener = null;
    }
  }

  private applySettings(settings: GlobalSettings): void {
    this.hudEnabled = settings.showFpsHud;
    this.metrics = normalizePerformanceHud(settings.performanceHud);
    this.onHideChanged();
  }

  onHideChanged(): void {
    this.stopMonitoring();
    if (!this.appeared || !this.active()) return;
    this.performanceListener = (reading: PerformanceReading, foreground: boolean): void => {
      if (!foreground) { this.text = ''; return; }
      const lines: string[] = [];
      if (this.metrics.fps) lines.push(this.readFps());
      if (this.metrics.appCpu && reading.appCpu !== '不可用') lines.push('应用CPU ' + this.shortValue(reading.appCpu));
      if (this.metrics.systemCpu && reading.systemCpu !== '不可用') lines.push('系统CPU ' + this.shortValue(reading.systemCpu));
      if (this.metrics.batteryTemperature && reading.batteryTemperature !== '不可用') {
        lines.push('电池 ' + this.shortValue(reading.batteryTemperature));
      }
      if (this.metrics.thermalLevel && reading.thermalLevel !== '不可用') {
        lines.push('热 ' + this.shortValue(reading.thermalLevel));
      }
      this.text = lines.join('  ·  ');
    };
    PerformanceMonitorService.getInstance().subscribe(
      getContext(this) as common.UIAbilityContext, this.performanceListener, this.metrics);
  }

  private stopMonitoring(): void {
    if (this.performanceListener) {
      PerformanceMonitorService.getInstance().unsubscribe(this.performanceListener);
      this.performanceListener = null;
    }
    this.text = '';
  }

  private active(): boolean {
    return this.hudEnabled && !this.hide && hasPerformanceHudContent(this.metrics);
  }

  private shortValue(value: string): string {
    return value === '采样中' ? '…' : value;
  }

  private readFps(): string {
    try {
      const fg = testNapi.getGameFrameGenerationStatus();
      if (fg.state > 0) {
        const value = Math.round(fg.presentedFps);
        this.fpsNumber = Number.isFinite(value) && value >= 0 ? value : -1;
        return value + ' FPS' + (fg.generatedFps > 0 ? ' · 插帧' : '');
      }
      const id: number = this.toplevelId > 0 ? this.toplevelId : testNapi.getDesktopRootId() as number;
      const fps: number = testNapi.getDisplayFps(id) as number;
      if (Number.isFinite(fps) && fps >= 0 && fps <= 1000) {
        this.fpsNumber = Math.round(fps);
        return this.fpsNumber.toString() + ' FPS';
      }
      this.fpsNumber = -1;
      return '— FPS';
    } catch (_) {
      this.fpsNumber = -1;
      return '— FPS';
    }
  }

  private statusDotColor(): string {
    if (this.fpsNumber < 0) return '#5CC2FF';
    if (this.fpsNumber >= 50) return '#34D399';
    if (this.fpsNumber >= 30) return '#FBBF24';
    return '#FF6B6B';
  }

  build() {
    if (this.active() && this.text.length > 0) {
      Row({ space: 6 }) {
        Circle().width(6).height(6).fill(this.statusDotColor())
          .shadow({ radius: 5, color: this.statusDotColor() })
        Text(this.text)
          .fontSize(11)
          .maxLines(1)
          .lineHeight(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#EEF4FA')
      }
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .backgroundColor('#B80D1118')
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .borderRadius(999)
      .border({ width: 1, color: '#28FFFFFF', radius: 999 })
      .shadow({ radius: 10, color: '#55000000', offsetY: 2 })
      .hitTestBehavior(HitTestMode.None)
      .id('performance-hud')
    }
  }
}
