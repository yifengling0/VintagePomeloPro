import { GameActionButton } from './GameActionButton';
import { GameFrameGeneration, GameModeSettings, GameScaling, normalizeGameModeSettings, frameGenerationStateText } from '../model/GameModeSettings';
import testNapi from 'libentry.so';
import { DECK_COLORS, skinColor } from '../service/SkinColors';

@Component
export struct GamePresentationSettings {
  @Prop value: GameModeSettings = normalizeGameModeSettings();
  @Prop inGame: boolean = false;
  @Prop harmonyBlockReason: string = '';
  @State private fgStatus: string = '';
  @State private fgRates: string = '';
  @State private fgGpuTime: string = '';
  private fgTimer: number = -1;
  onChange: (value: GameModeSettings) => void = (_value: GameModeSettings): void => {};
  onHarmonyStatus: (state: number, generated: number) => void = (_state: number, _generated: number): void => {};

  private foreground(): ResourceColor { return this.inGame ? DECK_COLORS.text_primary : skinColor('text_primary'); }
  private secondary(): ResourceColor { return this.inGame ? DECK_COLORS.text_secondary : skinColor('text_secondary'); }

  private change(scaling: GameScaling, frameLimit: number, sharpness: number = this.value.sharpness ?? 10,
    frameGeneration: GameFrameGeneration = this.value.frameGeneration ?? 'off'): void {
    this.onChange(normalizeGameModeSettings({ scaling: scaling, frameLimit: frameLimit, sharpness: sharpness, frameGeneration: frameGeneration }));
  }
  aboutToAppear(): void {
    if (this.inGame) {
      this.readFgStatus();
      this.fgTimer = setInterval((): void => this.readFgStatus(), 500);
    }
  }
  aboutToDisappear(): void { if (this.fgTimer >= 0) clearInterval(this.fgTimer); this.fgTimer = -1; }
  private readFgStatus(): void {
    try {
      const fg = testNapi.getGameFrameGenerationStatus();
      if (this.value.frameGeneration === 'harmonyGpu') {
        this.onHarmonyStatus(fg.state, fg.generatedPresents);
        this.fgStatus = fg.state === 10 ? '当前画面缺少有效的深度或相机数据，正在呈现真实帧' :
          fg.state === 2 ? '鸿蒙 GPU 超帧运行中' : frameGenerationStateText(fg.state);
        this.fgRates = '呈现 ' + Math.round(fg.presentedFps) + ' FPS · 已提交 ' + fg.generatedPresents + ' 帧';
        this.fgGpuTime = '';
        return;
      }
      this.fgStatus = frameGenerationStateText(fg.state);
      this.fgRates = fg.state > 0 ? '真实 ' + Math.round(fg.realFps) + ' · 生成 ' +
        Math.round(fg.generatedFps) + ' · 呈现 ' + Math.round(fg.presentedFps) + ' FPS' : '';
      this.fgGpuTime = fg.generatedFps > 0 && fg.gpuMs > 0 ? '插帧 GPU 耗时 ' + fg.gpuMs.toFixed(1) + ' ms' : '';
    } catch (_) {
      this.fgStatus = '插帧状态暂不可用';
      this.fgRates = '';
      this.fgGpuTime = '';
    }
  }

  build() {
    Column({ space: 12 }) {
      Text('画面缩放').fontSize(13).fontWeight(FontWeight.Medium)
        .fontColor(this.foreground()).width('100%')
      Row({ space: 4 }) {
        ForEach(['linear', 'nearest', 'integer', 'fsr'], (mode: GameScaling) => {
          GameActionButton({ label: mode === 'linear' ? '线性' : mode === 'nearest' ? '最近邻' : mode === 'integer' ? '整数' : 'FSR',
            selected: this.value.scaling === mode, controlId: 'game-scaling-' + mode, darkPanel: this.inGame, compact: true, fullWidth: true,
            onAction: (): void => this.change(mode, this.value.frameLimit) }).layoutWeight(1)
        })
      }.width('100%').padding(4).borderRadius(14)
        .backgroundColor(this.inGame ? '#12FFFFFF' : skinColor('search_background'))
        .border({ width: 1, color: this.inGame ? '#18FFFFFF' : skinColor('card_border'), radius: 14 })
      if (this.value.scaling === 'fsr') {
        Column({ space: 4 }) {
          Row() {
            Text('FSR 锐化').fontSize(13).fontColor(this.foreground()).layoutWeight(1)
            Text((20 - (this.value.sharpness ?? 10)).toString()).fontSize(12).fontWeight(FontWeight.Medium).fontColor('#5CC2FF')
          }.width('100%')
          Slider({ value: 20 - (this.value.sharpness ?? 10), min: 0, max: 20, step: 1 })
            .selectedColor('#1A9FFF')
            .trackColor(this.inGame ? '#26FFFFFF' : skinColor('card_border'))
            .id('game-fsr-sharpness')
            .onChange((value: number): void => this.change(this.value.scaling, this.value.frameLimit, 20 - Math.round(value)))
        }.width('100%').padding({ left: 10, right: 10, top: 8, bottom: 4 }).borderRadius(12)
          .backgroundColor(this.inGame ? '#0EFFFFFF' : skinColor('search_background'))
          .border({ width: 1, color: this.inGame ? '#14FFFFFF' : skinColor('card_border'), radius: 12 })
      }
      Text('画面插帧').fontSize(13).fontWeight(FontWeight.Medium)
        .fontColor(this.foreground()).width('100%')
      Row({ space: 4 }) {
        GameActionButton({ label: '关闭', selected: this.value.frameGeneration === 'off', controlId: 'game-framegen-off', darkPanel: this.inGame, compact: true, fullWidth: true,
          onAction: (): void => this.change(this.value.scaling, this.value.frameLimit, this.value.sharpness ?? 10, 'off') })
          .layoutWeight(1)
        GameActionButton({ label: 'Win-FG 2×', selected: this.value.frameGeneration === 'x2', controlId: 'game-framegen-x2', darkPanel: this.inGame, compact: true, fullWidth: true,
          onAction: (): void => this.change(this.value.scaling, this.value.frameLimit, this.value.sharpness ?? 10, 'x2') })
          .layoutWeight(1)
        GameActionButton({ label: '鸿蒙超帧',
          selected: this.value.frameGeneration === 'harmonyGpu' && this.harmonyBlockReason.length === 0,
          disabled: this.harmonyBlockReason.length > 0,
          controlId: 'game-framegen-harmony', darkPanel: this.inGame, compact: true, fullWidth: true,
          onAction: (): void => this.change(this.value.scaling, this.value.frameLimit, this.value.sharpness ?? 10, 'harmonyGpu') })
          .layoutWeight(1)
      }.width('100%').padding(4).borderRadius(14)
        .backgroundColor(this.inGame ? '#12FFFFFF' : skinColor('search_background'))
        .border({ width: 1, color: this.inGame ? '#18FFFFFF' : skinColor('card_border'), radius: 14 })
      if (this.harmonyBlockReason.length > 0 || this.value.frameGeneration === 'harmonyGpu') {
        Text(this.harmonyBlockReason || '需要匹配的深度和相机数据')
          .fontSize(12).fontColor(this.secondary()).width('100%')
      }
      if (this.inGame && this.value.frameGeneration !== 'off') {
        Column({ space: 4 }) {
          if (this.harmonyBlockReason.length === 0 || this.value.frameGeneration !== 'harmonyGpu') {
            Text(this.fgStatus).fontSize(12).fontColor('#9BD5FF').width('100%').id('game-framegen-status')
          }
          if (this.fgRates.length > 0) {
            Text(this.fgRates).fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.foreground()).width('100%').id('game-framegen-rates')
          }
          if (this.fgGpuTime.length > 0) {
            Text(this.fgGpuTime).fontSize(12).fontColor(this.secondary()).width('100%').id('game-framegen-gpu-time')
          }
        }.width('100%').padding(10).borderRadius(12)
          .backgroundColor('#161A9FFF').border({ width: 1, color: '#331A9FFF', radius: 12 })
      }
      Text('改善画面流畅度，实际效果取决于设备和游戏；不改变游戏逻辑及输入帧率。')
        .fontSize(11).fontColor(this.secondary()).width('100%')
      Text('帧率上限').fontSize(13).fontWeight(FontWeight.Medium)
        .fontColor(this.foreground()).width('100%')
      Row({ space: 4 }) {
        ForEach([0, 30, 60], (fps: number) => {
          GameActionButton({ label: fps === 0 ? '跟随屏幕' : fps + ' FPS', selected: this.value.frameLimit === fps,
            controlId: 'game-limit-' + fps, darkPanel: this.inGame, compact: true, fullWidth: true,
            onAction: (): void => this.change(this.value.scaling, fps) }).layoutWeight(1)
        })
      }.width('100%').padding(4).borderRadius(14)
        .backgroundColor(this.inGame ? '#12FFFFFF' : skinColor('search_background'))
        .border({ width: 1, color: this.inGame ? '#18FFFFFF' : skinColor('card_border'), radius: 14 })
      Text(this.inGame ? '调整实时生效，画面设置按游戏保存。' :
        '默认设置在下次启动时使用。游戏运行时可在画面侧栏实时调整缩放、FSR 和限帧。')
        .fontSize(11).fontColor(this.secondary()).width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
