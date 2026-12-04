import testNapi from 'libentry.so';
import { common } from '@kit.AbilityKit';
import { GlobalSettings } from '../model/AppModels';
import { PerformanceHudSettings, hasPerformanceHudContent, normalizePerformanceHud } from '../model/PerformanceHudSettings';
import { PerformanceListener, PerformanceMonitorService, PerformanceReading } from '../service/PerformanceMonitorService';
import { ThemeSettingsListener, ThemeSettingsService } from '../service/ThemeSettingsService';

const HUD_TEXT_SHADOW: ShadowOptions[] = [
  { radius: 2, color: '#F0000000', offsetX: 0, offsetY: 1 },
  { radius: 1, color: '#CC000000', offsetX: 0, offsetY: 0 }
];

@Component
export struct FpsHud {
  /** 0 selects the desktop root; other values address a managed Wine window. */
  @Prop toplevelId: number = 0;
  @Prop @Watch('onHideChanged') hide: boolean = false;
  @State private hudEnabled: boolean = false;
  @State private metrics: PerformanceHudSettings = normalizePerformanceHud();
  @State private fpsValue: string = '';
  @State private fpsTone: string = '#5CFF8A';
  @State private appCpuValue: string = '';
  @State private sysCpuValue: string = '';
  @State private batValue: string = '';
  @State private thermValue: string = '';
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
      if (!foreground) { this.clearValues(); return; }
      if (this.metrics.fps) {
        this.updateFps();
      } else {
        this.fpsValue = '';
      }
      this.appCpuValue = this.metrics.appCpu && reading.appCpu !== '不可用' ? this.shortValue(reading.appCpu) : '';
      this.sysCpuValue = this.metrics.systemCpu && reading.systemCpu !== '不可用' ? this.shortValue(reading.systemCpu) : '';
      this.batValue = this.metrics.batteryTemperature && reading.batteryTemperature !== '不可用' ?
        this.shortValue(reading.batteryTemperature) : '';
      this.thermValue = this.metrics.thermalLevel && reading.thermalLevel !== '不可用' ?
        this.shortValue(reading.thermalLevel) : '';
    };
    PerformanceMonitorService.getInstance().subscribe(
      getContext(this) as common.UIAbilityContext, this.performanceListener, this.metrics);
  }

  private clearValues(): void {
    this.fpsValue = '';
    this.appCpuValue = '';
    this.sysCpuValue = '';
    this.batValue = '';
    this.thermValue = '';
  }

  private stopMonitoring(): void {
    if (this.performanceListener) {
      PerformanceMonitorService.getInstance().unsubscribe(this.performanceListener);
      this.performanceListener = null;
    }
    this.clearValues();
  }

  private active(): boolean {
    return this.hudEnabled && !this.hide && hasPerformanceHudContent(this.metrics);
  }

  private hasVisibleContent(): boolean {
    return this.fpsValue.length > 0 || this.appCpuValue.length > 0 || this.sysCpuValue.length > 0 ||
      this.batValue.length > 0 || this.thermValue.length > 0;
  }

  private shortValue(value: string): string {
    return value === '采样中' ? '…' : value;
  }

  private fpsColor(value: number): string {
    if (value < 0) return '#FFFFFFFF';
    if (value >= 50) return '#5CFF8A';
    if (value >= 30) return '#FFE047';
    return '#FF6B6B';
  }

  private updateFps(): void {
    try {
      const fg = testNapi.getGameFrameGenerationStatus();
      if (fg.state > 0) {
        const value = Math.round(fg.presentedFps);
        const valid = Number.isFinite(value) && value >= 0;
        this.fpsValue = (valid ? value.toString() : '—') + (fg.generatedFps > 0 ? ' 插帧' : '');
        this.fpsTone = this.fpsColor(valid ? value : -1);
        return;
      }
      const id: number = this.toplevelId > 0 ? this.toplevelId : testNapi.getDesktopRootId() as number;
      const fps: number = testNapi.getDisplayFps(id) as number;
      if (Number.isFinite(fps) && fps >= 0 && fps <= 1000) {
        const rounded = Math.round(fps);
        this.fpsValue = rounded.toString();
        this.fpsTone = this.fpsColor(rounded);
        return;
      }
    } catch (_) {}
    this.fpsValue = '—';
    this.fpsTone = '#FFFFFFFF';
  }

  @Builder
  private Metric(label: string, value: string, labelColor: string, valueColor: string, emphasize: boolean) {
    Row({ space: 3 }) {
      Text(label)
        .fontSize(10)
        .lineHeight(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(labelColor)
        .textShadow(HUD_TEXT_SHADOW)
        .maxLines(1)
      Text(value)
        .fontSize(emphasize ? 12 : 11)
        .lineHeight(15)
        .fontWeight(emphasize ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(valueColor)
        .textShadow(HUD_TEXT_SHADOW)
        .maxLines(1)
    }.alignItems(VerticalAlign.Bottom)
  }

  build() {
    if (this.active() && this.hasVisibleContent()) {
      Row({ space: 8 }) {
        if (this.fpsValue.length > 0) {
          this.Metric('FPS', this.fpsValue, '#FFB74D', this.fpsTone, true)
        }
        if (this.appCpuValue.length > 0) {
          this.Metric('CPU', this.appCpuValue, '#67D5FF', '#FFFFFFFF', false)
        }
        if (this.sysCpuValue.length > 0) {
          this.Metric('SYS', this.sysCpuValue, '#67D5FF', '#FFFFFFFF', false)
        }
        if (this.batValue.length > 0) {
          this.Metric('BAT', this.batValue, '#FDBA74', '#FFFFFFFF', false)
        }
        if (this.thermValue.length > 0) {
          this.Metric('热', this.thermValue, '#FDBA74', '#FFFFFFFF', false)
        }
      }
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .backgroundColor('#33000000')
      .borderRadius(4)
      .hitTestBehavior(HitTestMode.None)
      .id('performance-hud')
    }
  }
}
