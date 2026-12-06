import { InputEventGate } from '../service/InputEventGate';
import { DECK_COLORS, skinColor } from '../service/SkinColors';

// Input-overlay subwindows use the same explicit touch/mouse path as VPP's
// toolbar. A synthetic click must not dispatch the action a second time.
@Component
export struct GameActionButton {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  @Prop fullWidth: boolean = false;
  @Prop controlId: string = '';
  @Prop darkPanel: boolean = false;
  @Prop disabled: boolean = false;
  @Prop compact: boolean = false;
  @Prop danger: boolean = false;
  @State private pressed: boolean = false;
  onAction: () => void = (): void => {};
  private gate: InputEventGate = new InputEventGate();
  private lastAction: number = 0;
  private invoke(): void {
    if (this.disabled) return;
    const now = Date.now();
    if (now - this.lastAction < 250) return;
    this.lastAction = now; this.onAction();
  }
  private textColor(): ResourceColor {
    if (this.danger) return '#FF9494';
    if (this.compact && this.selected && this.darkPanel) return '#03111F';
    if (this.selected) return this.darkPanel ? '#D8EEFF' : skinColor('accent');
    return this.darkPanel ? (this.compact ? '#A9B6C8' : DECK_COLORS.text_primary) : skinColor('text_primary');
  }
  private fillColor(): ResourceColor {
    if (this.danger) return '#2E181D';
    if (this.compact) {
      if (this.selected) return this.darkPanel ? '#1A9FFF' : skinColor('selected_background');
      return Color.Transparent;
    }
    if (this.selected) return this.darkPanel ? DECK_COLORS.selected_background : skinColor('selected_background');
    return this.darkPanel ? '#16FFFFFF' : skinColor('search_background');
  }
  private strokeColor(): ResourceColor {
    if (this.danger) return '#52FF6B6B';
    if (this.compact) return this.selected ? (this.darkPanel ? '#4DFFFFFF' : skinColor('accent')) : Color.Transparent;
    if (this.selected) return this.darkPanel ? '#881A9FFF' : skinColor('accent');
    return this.darkPanel ? '#1EFFFFFF' : skinColor('card_border');
  }
  build() {
    Button(this.label).height(this.compact ? 34 : 38).fontSize(this.compact ? 12 : 13)
      .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
      .width(this.fullWidth ? '100%' : undefined)
      .padding(this.compact ? { left: 8, right: 8 } : { left: 14, right: 14 })
      .borderRadius(this.compact ? 10 : 12)
      .fontColor(this.textColor())
      .backgroundColor(this.fillColor())
      .border({ width: 1, color: this.strokeColor(), radius: this.compact ? 10 : 12 })
      .shadow({ radius: this.compact && this.selected && this.darkPanel ? 10 : 0, color: '#4D1A9FFF', offsetY: 2 })
      .scale({ x: this.pressed ? 0.96 : 1, y: this.pressed ? 0.96 : 1 })
      .animation({ duration: 130, curve: Curve.EaseOut })
      .enabled(!this.disabled)
      .opacity(this.disabled ? 0.45 : 1)
      .hitTestBehavior(HitTestMode.Block).id(this.controlId)
      .onTouch((event: TouchEvent): void => {
        if (!this.gate.shouldHandleTouch(event.source, event.sourceTool, undefined, event.deviceId)) return;
        event.stopPropagation();
        if (event.type === TouchType.Down) this.pressed = true;
        else if (event.type === TouchType.Up || event.type === TouchType.Cancel) this.pressed = false;
        if (event.type === TouchType.Up) this.invoke();
      })
      .onMouse((event: MouseEvent): void => {
        if (!this.gate.shouldHandleMouse(event.source, event.sourceTool, undefined, event.deviceId)) return;
        event.stopPropagation();
        if (event.action === MouseAction.Press) this.pressed = true;
        else if (event.action === MouseAction.Release) this.pressed = false;
        if (event.action === MouseAction.Release) this.invoke();
      })
      .onClick((): void => this.invoke())
  }
}
