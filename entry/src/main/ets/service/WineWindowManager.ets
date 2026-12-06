import { DEFAULT_WINE_DPI, resolveOutputScale, resolveWineDpi } from '../model/DisplayScalePolicy';
import { InputRouter } from './InputRouter';
import { common, StartOptions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { window, display } from '@kit.ArkUI';
import { hilog } from './LogService';
import { pointer } from '@kit.InputKit';
import testNapi from 'libentry.so';
import { HostWindowTasks, HostWindowTask } from './HostWindowTasks';
import { InputDispatcher } from './InputDispatcher';
import {
  DesktopWindowMode,
  HostCursorMode,
  ScreenOrientationSetting,
  normalizeHostCursorMode,
  resolveCornerSafeMarginPx,
  WinePresentationMode
} from '../model/AppModels';
import { PopupWindowManager } from './PopupWindowManager';
import { ModalWindowManager } from './ModalWindowManager';
import { FusionWindowManager } from './FusionWindowManager';
import { AppSettingsStore } from './AppSettingsStore';
import { DesktopModeService, MODE_VIRTUAL, MODE_FUSION } from './DesktopModeService';
import { DeviceCapabilityPolicy } from '../common/DeviceCapabilityPolicy';

const DOMAIN = 0x0000;
const TAG = 'WineWM';
const DESKTOP_SESSION_ID = 'desktop';
const CURSOR_HIDE_SETTLE_MS = 40;
const CURSOR_DRAWN_RELEASE_MS = 80;
export type SessionAssociationCallback = (sessionId: string, clientPid: number, toplevelId: number) => void;
export { HostCursorMode } from '../model/AppModels';

class RequestedHostGeometry {
  x: number = 0;
  y: number = 0;
  w: number = 1;
  h: number = 1;
}

class HostResizeState {
  width: number = 0;
  height: number = 0;
  ending: boolean = false;
  timer: number = -1;
}

export class WineWindowManager {
  private static instance: WineWindowManager | null = null;
  private hostResizes: Map<number, HostResizeState> = new Map();
  private requestedGeometry: Map<number, RequestedHostGeometry> = new Map();
  private applyingGeometry: Set<number> = new Set();
  private foregroundAbilities: Set<number> = new Set();
  private restoringAbilities: Map<number, Promise<void>> = new Map();
  private windowStage: window.WindowStage | null = null;
  private mainWindow: window.Window | null = null;
  private uiAbilityContext: common.UIAbilityContext | null = null;
  // 设备显示密度 + 屏幕尺寸 (用于缩放)
  private displayScale: number = 1.0;
  private scaleBoost: number = 1.0;  // 放大系数, 使 effectiveScale = displayScale × boost = outputScalePercent / 100
  private outputScalePercent: number = 100;
  // Accepted desktop geometry, independent of the library window/display.
  // Index finishes loading settings asynchronously, often before the desktop
  // Ability has rotated. Re-reading that portrait display must not overwrite
  // the landscape output used by Explorer's fixed-resolution /desktop shell.
  private outputHostWidth: number = 0;
  private outputHostHeight: number = 0;
  private wineDisplayWindow: window.Window | null = null;
  private outputHostDisplayId: number = -1;
  // 标题栏 + 边框总高度 (VP), 用于窗口 resize
  // = getWindowDecorHeight() + decorBorderOffset
  private measuredTitleBarH: number = 56;
  // API 返回的纯标题栏高度 (loadContent 后获取)
  private apiTitleBarH: number = 37;
  // 边框/阴影等 API 不涵盖的额外装饰 (VP), surface 校准自动测量
  private decorBorderOffset: number = 19;  // 56 - 37
  // 校准计数: 前几轮不做 EMA 平滑, 快速收敛
  private barCalibrationCount: number = 0;

  // -- Desktop 模式 (Tablet / PC 虚拟桌面) --
  // 公开: WineEngineService 镜像给 ArkTS 上层
  isDesktopMode: boolean = true;
  // 公开: 由 applyModePolicy 统一判定 (phone 强制虚拟; tablet 默虚拟可切多窗口; PC 按设置)
  presentationMode: WinePresentationMode = WinePresentationMode.DESKTOP;
  // Relative capture and explicit hiding have independent lifetimes.
  private pointerLockToplevel: number = 0;
  private cursorHiddenToplevel: number = 0;
  private cursorDrawnToplevel: number = 0;
  private cursorHideTimer: number = -1;
  private cursorDrawnReleaseTimer: number = -1;
  private pointerFocusLossListeners: Set<(id: number) => void> = new Set();
  private inactivePointerWindows: Set<number> = new Set();
  private effectiveHidden: boolean = false;
  private nativeCaptureBlocked: boolean | null = null;
  private nativeHostCursorForcedVisible: boolean | null = null;
  private gamePointerPanelOpen: boolean = false;
  private hostCursorMode: HostCursorMode = 'show';
  private hostCursorMenuOpen: boolean = false;
  private desktopWindowFocused: boolean = true;
  private entryPointerHostForeground: boolean = true;
  private entryPointerHostFocused: boolean = true;
  private desktopRootId: number = 0;
  private desktopEmbeddedHost: boolean | null = null;

  usesEmbeddedDesktopHost(): boolean {
    return this.desktopEmbeddedHost ?? (!DeviceCapabilityPolicy.usesManagedWineWindows() &&
      AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode === DesktopWindowMode.FLOATING);
  }
  private startupForegroundGuard: (() => boolean) | null = null;
  // 桌面启动器/悬浮窗可见性 (浮窗模式): Index 悬浮窗态=true → DesktopLayer
  // 跳过 root resize (桌面分辨率保持全屏, 缩略显示靠 letterbox); 全屏态=false
  desktopLauncherVisible: boolean = true;
  /** Index 浮窗放大/缩小动画进行中: 跳过 Wine 桌面 resize，避免 explorer root switch。 */
  floatingLayoutAnimating: boolean = false;
  private desktopAbilityRunning: boolean = false;
  private desktopAbilityForeground: boolean = false;
  private desktopAbilityRootId: number = 0;
  private desktopAbilityRequest: Promise<void> | null = null;
  private desktopAbilityCtx: common.UIAbilityContext | null = null;
  private desktopFullscreenToggle: (() => void) | null = null;
  // 主窗口 windowStage (ARGB 异型子窗口/popup 回退宿主)
  private mainWindowStage: window.WindowStage | null = null;

  /**
   * 桌面模式统一判定:
   * - phone 恒走虚拟桌面 (isDesktopMode=true), 无设置项
   * - tablet 默认虚拟桌面, 设置可切多窗口 (Fusion subWindow, 不 startAbility)
   * - PC/2in1 按 DesktopModeService (MODE_FUSION=独立 Ability / MODE_VIRTUAL=虚拟桌面)
   * 显式 want 覆盖 (winehua.desktopMode) 优先于持久化值, 不落盘。
   * 调用点: app 启动 (init) + 引擎每次启动前 (WineEngineService)。
   */
  applyModePolicy(): void {
    const wasDesktop = this.isDesktopMode;
    const isPhone = DeviceCapabilityPolicy.isPhoneDevice();
    const explicitMode = DesktopModeService.getInstance().getOverrideMode();
    const savedMode = DesktopModeService.getInstance().mode;
    const effectiveMode = (explicitMode === MODE_FUSION || explicitMode === MODE_VIRTUAL) ?
      explicitMode : savedMode;
    if (isPhone) {
      this.isDesktopMode = true;
      this.presentationMode = WinePresentationMode.DESKTOP;
    } else {
      this.isDesktopMode = (effectiveMode === MODE_VIRTUAL);
      this.presentationMode = this.isDesktopMode ?
        WinePresentationMode.DESKTOP : WinePresentationMode.MANAGED_WINDOWS;
    }
    if (wasDesktop !== this.isDesktopMode) this.desktopRootId = 0;
    testNapi.setDesktopMode(this.isDesktopMode);
    hilog.info(DOMAIN, TAG,
      '[MW] applyModePolicy=%{public}s nativeDesktop=%{public}s explicit=%{public}s',
      this.presentationMode, this.isDesktopMode ? 'yes' : 'no', explicitMode || 'none');
    // 模式判定变了必须刷新镜像, 否则「设置切多窗口 → 重启引擎」后
    // AppSessionService 仍按旧虚拟桌面走 ensureDesktop。
    AppStorage.setOrCreate('winehua.desktopMode', this.isDesktopMode);
    AppStorage.setOrCreate('winehua.presentationMode', this.presentationMode);
  }

  // -- Pad 多窗口承载判定: 非 desktop 模式下, 每窗口是独立 UIAbility 主窗口
  //    (PC/2in1 现状) 还是主窗口 stage 下的 subWindow (Pad 多窗口)。
  //    调试键 winehua.fusionHost 可跨设备强制 (subwindow|ability)。
  private fusionSubWindowHost: boolean | null = null;

  private resolveFusionSubWindowHost(): boolean {
    const forced = AppStorage.get<string>('winehua.fusionHost') ?? '';
    if (forced === 'subwindow' || forced === 'ability') return forced === 'subwindow';
    return DeviceCapabilityPolicy.isTabletDevice() && !DeviceCapabilityPolicy.usesManagedWineWindows();
  }

  fusionUsesSubWindow(): boolean {
    if (this.isDesktopMode) return false;
    // Keep a live session's carrier stable across PC/tablet mode changes.
    // A new session picks up the current mode without rebuilding live surfaces.
    return this.fusionSubWindowHost ?? this.resolveFusionSubWindowHost();
  }

  // toplevelId -> UIAbilityContext (用于 terminateSelf)
  private abilityContexts: Map<number, common.UIAbilityContext> = new Map();
  // toplevelId -> window.Window (用于直接操作 resize/title)
  private windows: Map<number, window.Window> = new Map();
  // toplevelId -> window.WindowStage (用于创建 popup 子窗口)
  private windowStages: Map<number, window.WindowStage> = new Map();
  // toplevelId -> 已销毁标记 (用于竞态检测)
  private destroyed: Set<number> = new Set();
  // 正在启动中的 toplevel (防止重复 startAbility)
  private pendingStarts: Set<number> = new Set();
  // PC 融合模式 modal 对话框 (无独立 Ability, 子窗口承载在 ModalWindowManager)
  private modalToplevelIds: Set<number> = new Set();
  // 系统窗口加载状态与 Wine 全屏状态分开记录。fullscreen 事件经常早于
  // Ability/loadContent 到达，不能在 onAfterLoadContent 时猜测窗口模式。
  private loadedWindows: Set<number> = new Set();
  private fullscreenWindows: Set<number> = new Set();
  private pendingRaises: Set<number> = new Set();
  private deferredRaiseTimers: Map<number, number> = new Map();
  // 窗口就绪前到达的 pending 事件
  private pendingEvents: Map<number, Array<[string, string]>> = new Map();
  // toplevelId -> surface 物理尺寸 (用于标题栏高度校准)
  private surfaceSizes: Map<number, [number, number]> = new Map();
  // toplevelId -> 最近一次 resize 的目标 VP 高度 (用于校准 titleBarH)
  private lastResizeTargetH: Map<number, number> = new Map();
  // toplevelId -> 最近一次 resize 的 wine 原始尺寸 (用于校准后重新 resize)
  private lastResizeWineDim: Map<number, [number, number]> = new Map();
  // toplevelId -> 最大化前的尺寸 (recover 后手动恢复)
  private lastPreMaximizeDim: Map<number, [number, number]> = new Map();
  // toplevelId -> maximize 操作进行中 (诊断 OHOS 状态机冲突)
  private maximizeInFlight: Set<number> = new Set();
  // toplevelId -> 最近一次设置的标题 (loadContent 后会重置, 需要重新 apply)
  private lastTitles: Map<number, string> = new Map();
  // toplevelId -> 是否 ARGB (layered/shaped 异型) 窗口, 仅记录 (后续子窗口方案使用)
  private lastArgb: Map<number, boolean> = new Map();
  // Wine move_grab 等待 startMoving() — 标记哪些 toplevel 在等待拖拽
  private moveGrabPending: Set<number> = new Set();
  private sessionAssociationCallback: SessionAssociationCallback | null = null;

  static getInstance(): WineWindowManager {
    if (!WineWindowManager.instance) {
      WineWindowManager.instance = new WineWindowManager();
    }
    return WineWindowManager.instance;
  }

  getMainWindow(): window.Window | null {
    return this.mainWindow;
  }

  setSessionAssociationCallback(callback: SessionAssociationCallback): void {
    this.sessionAssociationCallback = callback;
  }

  // -- dump 当前状态 (诊断用) --
  dumpState(): void {
    hilog.info(DOMAIN, TAG, '[MW-DUMP] state: abilityCtx=%{public}d windows=%{public}d pendingStarts=%{public}d pendingEvents=%{public}d destroyed=%{public}d',
      this.abilityContexts.size, this.windows.size, this.pendingStarts.size,
      this.pendingEvents.size, this.destroyed.size);
    this.pendingStarts.forEach(id => {
      hilog.info(DOMAIN, TAG, '[MW-DUMP]   pendingStart: #%{public}d', id);
    });
    this.pendingEvents.forEach((events, id) => {
      hilog.info(DOMAIN, TAG, '[MW-DUMP]   pendingEvents #%{public}d: %{public}d items', id, events.length);
    });
    this.windows.forEach((_, id) => {
      hilog.info(DOMAIN, TAG, '[MW-DUMP]   active window: #%{public}d', id);
    });
  }

  async init(windowStage: window.WindowStage, abilityContext: common.UIAbilityContext): Promise<void> {
    this.windowStage = windowStage;
    this.mainWindowStage = windowStage;
    this.mainWindow = windowStage.getMainWindowSync();
    this.uiAbilityContext = abilityContext;

    hilog.info(DOMAIN, TAG, '[MW] init: mainWindow=%{public}s ctx=%{public}s',
      this.mainWindow ? 'ok' : 'NULL', this.uiAbilityContext ? 'ok' : 'NULL');

    // 桌面模式统一判定: phone 恒虚拟桌面; tablet 默认虚拟、可切多窗口;
    // PC/2in1 按 DesktopModeService。同步 native setDesktopMode。
    try {
      DesktopModeService.getInstance().init(this.uiAbilityContext);
    } catch (_) {
      hilog.warn(DOMAIN, TAG, '[MW] DesktopModeService init failed, fallback policy');
    }
    this.applyModePolicy();
    hilog.info(DOMAIN, TAG, '[MW] configured presentation mode=%{public}s', this.presentationMode);

    // 获取设备显示密度 + 主窗口可用区域
    try {
      const d = this.getWineLaunchDisplay();
      const safe = this.desktopDisplaySafeSize(d.width, d.height);
      this.syncOutputSize(safe.width, safe.height);
    } catch (_) {
      this.displayScale = 1.0;
      this.scaleBoost = this.outputScalePercent / 100;
      hilog.warn(DOMAIN, TAG, '[MW] display query failed, using output scale without density metadata');
      testNapi.setDisplayScale(this.displayScale * this.scaleBoost);
    }

    HostWindowTasks.getInstance().setActivator(async (task: HostWindowTask,
      current: () => boolean): Promise<boolean> => this.restoreTask(task, current));
    HostWindowTasks.getInstance().setWineCloser(async (task: HostWindowTask, force: boolean): Promise<boolean> => {
      const session = testNapi.getWineSession(task.sessionId);
      if (!session || session.state === 'stopped') return false;
      if (force) testNapi.stopWineSession(task.sessionId);
      else testNapi.sendToplevelClose(task.toplevelId);
      return true;
    });
    HostWindowTasks.getInstance().setLauncher(async (): Promise<void> => {
      await this.startHostAbility({
        bundleName: 'com.vintage.pomelopro', abilityName: 'EntryAbility'
      });
    });
    hilog.info(DOMAIN, TAG, '[MW] registering toplevel callback...');
    testNapi.setToplevelCallback((id: number, event: string, data: string) => {
      hilog.info(DOMAIN, TAG, '[MW]  cb toplevel #%{public}d event=%{public}s data=%{public}s',
        id, event, data);
      this.onToplevelEvent(id, event, data);
    });
    hilog.info(DOMAIN, TAG, '[MW] toplevel callback registered OK');

    // Register the host window for relative capture.
    if (this.mainWindow) {
      testNapi.registerHostWindow(this.mainWindow.getWindowProperties().id);
    }
    testNapi.setPointerLockCallback((active: boolean, fromToplevel: number, relative: boolean, drawn: boolean) =>
      this.onPointerCursor(active, fromToplevel, relative, drawn));
    this.setHostCursorMode(
      normalizeHostCursorMode(AppSettingsStore.getInstance().getGlobalSettings().hostCursorMode), false);

    // Returning to the launcher is an explicit foreground choice. Existing
    // desktop windows are restored through the task activator, never by init.

  }

  setPresentationMode(mode: WinePresentationMode): void {
    HostWindowTasks.getInstance().reset();
    this.fusionSubWindowHost = null;
    this.desktopEmbeddedHost = null;
    AppStorage.setOrCreate('desktopEmbeddedHost', false);
    this.startupForegroundGuard = null;
    this.presentationMode = mode;
    this.isDesktopMode = mode === WinePresentationMode.DESKTOP;
    this.desktopRootId = 0;
    this.desktopAbilityRunning = false;
    this.desktopAbilityForeground = false;
    this.desktopAbilityRootId = 0;
    this.desktopAbilityRequest = null;
    this.destroyed.clear();
    this.deferredRaiseTimers.forEach((timer: number): void => clearTimeout(timer));
    this.deferredRaiseTimers.clear();
    this.loadedWindows.clear();
    this.fullscreenWindows.clear();
    this.pendingRaises.clear();
    this.modalToplevelIds.clear();
    testNapi.setDesktopMode(this.isDesktopMode);
    hilog.info(DOMAIN, TAG, '[MW] setPresentationMode=%{public}s nativeDesktop=%{public}s',
      mode, this.isDesktopMode ? 'yes' : 'no');
  }

  private getWineLaunchDisplay(): display.Display {
    const host = AppSettingsStore.getInstance().usesManagedWineWindows()
      ? this.wineDisplayWindow ?? this.mainWindow : this.mainWindow;
    const displayId = host?.getWindowProperties().displayId;
    if (displayId !== undefined) {
      try {
        return display.getDisplayByIdSync(displayId);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, '[MW] display %{public}d unavailable: %{public}s',
          displayId, JSON.stringify(error));
        if (host && host === this.wineDisplayWindow) throw new Error('Wine window display is unavailable');
      }
    }
    return display.getDefaultDisplaySync();
  }

  prepareWineDpi(outputScale: number): void {
    let dpi = DEFAULT_WINE_DPI;
    try {
      const current = this.getWineLaunchDisplay();
      const hasDesktopGeometry = this.isDesktopMode && this.outputHostDisplayId === current.id &&
        this.outputHostWidth > 0 && this.outputHostHeight > 0;
      const width = hasDesktopGeometry ? this.outputHostWidth : current.width;
      const height = hasDesktopGeometry ? this.outputHostHeight : current.height;
      const geometry = resolveOutputScale(outputScale, width, height, current.densityPixels);
      const settings = AppSettingsStore.getInstance();
      const floating = this.isDesktopMode && settings.getGlobalSettings().desktopWindowMode === DesktopWindowMode.FLOATING;
      const compactDesktop = !settings.usesManagedWineWindows() && !floating;
      dpi = resolveWineDpi(current.densityPixels, geometry, compactDesktop);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '[MW] display DPI query failed: %{public}s', JSON.stringify(error));
    }
    if (testNapi.setWineLogPixels(dpi)) {
      hilog.info(DOMAIN, TAG, '[MW] Wine session DPI=%{public}d', dpi);
    } else {
      hilog.warn(DOMAIN, TAG, '[MW] Wine DPI %{public}d deferred because Wine is still running', dpi);
    }
  }

  private displayChanged = (): void => this.refreshManagedDisplay();

  setWineDisplayWindow(host: window.Window): void {
    if (this.wineDisplayWindow !== host) {
      if (this.wineDisplayWindow) this.clearWineDisplayWindow(this.wineDisplayWindow);
      this.wineDisplayWindow = host;
      try { display.on('change', this.displayChanged); } catch (_) {}
      try { host.on('displayIdChange', this.displayChanged); } catch (_) {}
    }
    this.refreshManagedDisplay();
  }

  clearWineDisplayWindow(host: window.Window): void {
    if (this.wineDisplayWindow !== host) return;
    this.wineDisplayWindow = null;
    try { display.off('change', this.displayChanged); } catch (_) {}
    try { host.off('displayIdChange', this.displayChanged); } catch (_) {}
  }

  refreshManagedDisplay(): void {
    if (AppSettingsStore.getInstance().usesManagedWineWindows()) this.setOutputScalePercent(this.outputScalePercent);
  }

  setOutputScalePercent(value: number): void {
    const nextScale = Math.max(75, Math.min(150, value));
    try {
      const currentDisplay = this.getWineLaunchDisplay();
      if (AppSettingsStore.getInstance().usesManagedWineWindows()) {
        const safe = this.desktopDisplaySafeSize(currentDisplay.width, currentDisplay.height);
        if (currentDisplay.width <= 0 || currentDisplay.height <= 0 || currentDisplay.densityPixels <= 0) return;
        if (this.outputHostDisplayId === currentDisplay.id && this.outputHostWidth === safe.width &&
          this.outputHostHeight === safe.height && this.displayScale === currentDisplay.densityPixels &&
          this.outputScalePercent === nextScale) return;
        this.outputScalePercent = nextScale;
        this.syncOutputSize(safe.width, safe.height, true, currentDisplay);
        return;
      }
      const hasGeometry = this.outputHostDisplayId === currentDisplay.id &&
        this.outputHostWidth > 0 && this.outputHostHeight > 0;
      if (nextScale === this.outputScalePercent && hasGeometry) return;
      this.outputScalePercent = nextScale;
      if (this.presentationMode === WinePresentationMode.DESKTOP && hasGeometry) {
        this.syncOutputSize(this.outputHostWidth, this.outputHostHeight);
        return;
      }
      const safe = this.desktopDisplaySafeSize(currentDisplay.width, currentDisplay.height);
      this.syncOutputSize(safe.width, safe.height);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '[MW] setOutputScalePercent failed: %{public}s', JSON.stringify(error));
    }
  }

  syncExpandedFloatingSurface(width: number, height: number): void {
    if (this.desktopLauncherVisible || this.floatingLayoutAnimating || this.desktopRootId <= 0 ||
        AppSettingsStore.getInstance().usesManagedWineWindows()) return;
    try {
      const current = this.getWineLaunchDisplay();
      if (width === this.outputHostWidth && height === this.outputHostHeight &&
          current.id === this.outputHostDisplayId && current.densityPixels === this.displayScale) return;
      this.syncOutputSize(width, height, true, current);
    } catch (_) {}
  }

  syncOutputSize(widthPx: number, heightPx: number, forceToplevelResize: boolean = false,
    managedDisplay?: display.Display): boolean {
    if (widthPx <= 0 || heightPx <= 0) return false;
    try {
      // Phone orientation transactions can first expose the old rectangle.
      // Keep renderer sizing separate: a transient host surface can resize,
      // but must not redefine the Wine desktop's resolution or configure it.
      if (DeviceCapabilityPolicy.isPhoneDevice() && !DeviceCapabilityPolicy.usesExpandedFoldDisplay() &&
        this.presentationMode === WinePresentationMode.DESKTOP) {
        const orientation = AppSettingsStore.getInstance().getGlobalSettings().desktopOrientation
          ?? ScreenOrientationSetting.SENSOR_LANDSCAPE;
        const wantsLandscape = orientation !== ScreenOrientationSetting.PORTRAIT;
        if (wantsLandscape ? widthPx < heightPx : heightPx < widthPx) {
          hilog.info(DOMAIN, TAG, '[MW] skip transient output %{public}dx%{public}d requested=%{public}s',
            widthPx, heightPx, orientation);
          return false;
        }
      }
      const currentDisplay = managedDisplay ?? this.getWineLaunchDisplay();
      this.displayScale = Math.max(0.1, currentDisplay.densityPixels);
      const geometry = resolveOutputScale(this.outputScalePercent, widthPx, heightPx, this.displayScale);
      const effectiveScale = geometry.scale;
      this.scaleBoost = geometry.boost;
      const outW = geometry.width;
      const outH = geometry.height;
      testNapi.setDisplayScale(effectiveScale);
      testNapi.setOutputSize(outW, outH);
      this.outputHostWidth = widthPx;
      this.outputHostHeight = heightPx;
      this.outputHostDisplayId = currentDisplay.id;
      // setOutputSize updates compositor bookkeeping, but an existing Wine
      // Explorer desktop also needs an xdg configure. Some phone rotations do
      // not deliver a reliable XComponent surface-change callback, leaving the
      // old portrait desktop as a narrow strip in a landscape Ability.
      // PC 虚拟桌面浮窗: 桌面分辨率固定 (init setOutputSize = 屏幕/scale), 窗口
      // 只是显示口 (letterbox 等比完整呈现) — 跳过 notifyToplevelResize, 否则
      // 浮窗尺寸/标题栏偏差触发 Wine 桌面重排, 底部任务栏/开始菜单被裁。
      // Index 浮窗: 缩略/缩放动画中 letterbox, 只在 prepareOutputForOrientation
      // (force) 时改 Wine 桌面尺寸, 避免 explorer 再提交一个 desktop-shell。
      if (this.presentationMode === WinePresentationMode.DESKTOP && this.desktopRootId > 0 &&
        (managedDisplay !== undefined || !AppSettingsStore.getInstance().usesManagedWineWindows()) &&
        this.shouldNotifyDesktopToplevelResize(forceToplevelResize)) {
        testNapi.notifyToplevelResize(this.desktopRootId, outW, outH);
      }
      hilog.info(DOMAIN, TAG,
        '[MW] host size=%{public}dx%{public}d output=%{public}dx%{public}d scale=%{public}s',
        widthPx, heightPx, outW, outH, effectiveScale.toFixed(2));
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '[MW] syncOutputSize failed: %{public}s', JSON.stringify(error));
      return false;
    }
  }

  /**
   * Set the compositor's first output rectangle before Wine/Wayland starts.
   * The host display can still be in the previous sensor orientation when a
   * new DesktopAbility is launched, so normalize the dimensions explicitly
   * instead of waiting for the later window-size callback.
   */
  prepareOutputForOrientation(setting: ScreenOrientationSetting): void {
    try {
      const d = this.getWineLaunchDisplay();
      if (AppSettingsStore.getInstance().usesManagedWineWindows()) {
        this.setOutputScalePercent(this.outputScalePercent);
        return;
      }
      let width = d.width;
      let height = d.height;
      const isLandscape = width >= height;
      // SENSOR_LANDSCAPE still means the desktop must start in a landscape
      // rectangle; the sensor only chooses between the two landscape sides.
      // Treating it as neither landscape nor portrait created a 640x1416
      // Wayland output while the Ability rotated to 2832x1280 afterwards.
      const wantsLandscape = setting !== ScreenOrientationSetting.PORTRAIT;
      if (!DeviceCapabilityPolicy.usesExpandedFoldDisplay() && wantsLandscape !== isLandscape) {
        const swapped = width;
        width = height;
        height = swapped;
      }
      const safe = this.desktopDisplaySafeSize(width, height);
      this.syncOutputSize(safe.width, safe.height, true);
      hilog.info(DOMAIN, TAG, '[MW] prepared output orientation=%{public}s size=%{public}dx%{public}d',
        setting, width, height);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '[MW] prepare output orientation failed: %{public}s', JSON.stringify(error));
    }
  }

  /**
   * 切边模式: 只缩宽度让出左右圆角避让边距, 高度保持充满。
   * 桌面矩形 (margin..W-margin, 0..H) 完全避开四角圆角, 且上下满屏;
   * 使 explorer 桌面壳出生时就按正确分辨率布局。全屏模式返回原尺寸。
   */
  desktopDisplaySafeSize(width: number, height: number): window.Size {
    const mode = AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode
      ?? DesktopWindowMode.FULLSCREEN;
    if (mode !== DesktopWindowMode.SAFE_AREA) {
      return { width: width, height: height };
    }
    const margin = resolveCornerSafeMarginPx(width, height);
    return {
      width: Math.max(1, width - margin * 2),
      height: height
    };
  }

  // -- WineWindowAbility 调用: 注册 / 注销 --

  registerAbility(toplevelId: number, ctx: common.UIAbilityContext): void {
    this.abilityContexts.set(toplevelId, ctx);
    hilog.info(DOMAIN, TAG, '[MW]  registerAbility #%{public}d (total=%{public}d)',
      toplevelId, this.abilityContexts.size);
  }

  isHostWindowResizing(id: number): boolean {
    return this.hostResizes.has(id);
  }

  onHostWindowRectChange(id: number, change: window.RectChangeOptions): void {
    if (this.desktopOwns(id) || !this.windows.has(id)) return;
    const reason = change.reason;
    const drag = reason === window.RectChangeReason.DRAG_START || reason === window.RectChangeReason.DRAG;
    const end = reason === window.RectChangeReason.DRAG_END;
    if (!drag && !end) return;
    let state = this.hostResizes.get(id);
    if (!state) {
      if (!drag) return;
      state = new HostResizeState();
      this.hostResizes.set(id, state);
    }
    if (state.timer >= 0) clearTimeout(state.timer);
    const scale = this.getEffectiveScale();
    state.width = Math.max(1, Math.round(change.rect.width / scale));
    state.height = Math.max(1, Math.round(change.rect.height / scale));
    state.ending = end;
    testNapi.notifyToplevelResize(id, state.width, state.height, true);
    if (end) {
      // Normally finish after Wine acknowledges this exact content size. The
      // bound also ends size-move when an unresponsive client never commits.
      state.timer = setTimeout((): void => this.finishHostResize(id), 500);
      const accepted = this.lastResizeWineDim.get(id);
      if (accepted && accepted[0] === state.width && accepted[1] === state.height) this.finishHostResize(id);
    }
  }

  private finishHostResize(id: number): void {
    const state = this.hostResizes.get(id);
    if (!state) return;
    if (state.timer >= 0) clearTimeout(state.timer);
    this.hostResizes.delete(id);
    testNapi.notifyToplevelResizeEnd(id);
  }

  async prepareIndependentWindow(id: number, win: window.Window, width: number, height: number): Promise<void> {
    // Some window managers ignore initial StartOptions. Request the size once
    // before creating the Surface, leaving system limits and later Wine events authoritative.
    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0 ||
      this.destroyed.has(id) || this.fullscreenWindows.has(id)) return;
    if (this.pendingEvents.get(id)?.some((item: [string, string]) =>
      item[0] === 'geometry' || item[0] === 'resize' || item[0] === 'maximized' || item[0] === 'fullscreen')) return;
    try {
      if (win.getWindowStatus() !== window.WindowStatusType.FLOATING) return;
      const rect = win.getWindowProperties().windowRect;
      const scale = this.getEffectiveScale();
      const w = Math.max(1, Math.round(width * scale));
      const h = Math.max(1, Math.round(height * scale));
      if (rect.width !== w || rect.height !== h) await win.resize(w, h);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '[MW] initial size #%{public}d: %{public}s', id, JSON.stringify(error));
    }
  }

  registerWindow(toplevelId: number, win: window.Window): void {
    this.windows.set(toplevelId, win);
    this.pendingStarts.delete(toplevelId);
    hilog.info(DOMAIN, TAG, '[MW]  registerWindow #%{public}d (total=%{public}d, pendingStarts=%{public}s)',
      toplevelId, this.windows.size, this.pendingStarts.has(toplevelId) ? 'yes' : 'no');
  }

  registerWindowStage(toplevelId: number, stage: window.WindowStage): void {
    this.windowStages.set(toplevelId, stage);
    hilog.info(DOMAIN, TAG, '[MW]  registerWindowStage #%{public}d (total=%{public}d)',
      toplevelId, this.windowStages.size);
  }

  getWindowStage(toplevelId: number): window.WindowStage | null {
    return this.windowStages.get(toplevelId) ?? null;
  }

  /** 主窗口 windowStage (浮窗模式 Index 承载桌面时创建虚拟输入 overlay 用)。 */
  getMainWindowStage(): window.WindowStage | null {
    return this.mainWindowStage;
  }

  // effectiveScale = displayScale × scaleBoost (Wine 逻辑坐标 → 物理像素)
  getEffectiveScale(): number {
    return this.displayScale * this.scaleBoost;
  }

  getDesktopMode(): boolean {
    return this.isDesktopMode;
  }

  // 最近通过 resize 事件报告给 ArkTS 的 Wine 内容尺寸 (PC 模式防环用:
  // onSurfaceChanged 反馈 configure 前比对, 一致说明窗口尺寸由我们按
  // 内容尺寸设置, 不必再通知 Wine, 避免反馈环把窗口模式游戏推到
  // 非内容尺寸)
  getLastResizeWineDim(toplevelId: number): [number, number] | null {
    return this.lastResizeWineDim.get(toplevelId) ?? null;
  }

  unregisterAbility(toplevelId: number): void {
    const hadCtx = this.abilityContexts.has(toplevelId);
    const hadWin = this.windows.has(toplevelId);
    const hadStage = this.windowStages.has(toplevelId);
    const hadPend = this.pendingEvents.has(toplevelId);
    const hadStart = this.pendingStarts.has(toplevelId);
    const hadSurf = this.surfaceSizes.has(toplevelId);
    const hadResizeTarget = this.lastResizeTargetH.has(toplevelId);
    const hadWineDim = this.lastResizeWineDim.has(toplevelId);
    const hadTitle = this.lastTitles.has(toplevelId);
    const hadMaxFlight = this.maximizeInFlight.has(toplevelId);
    // 级联销毁该窗口的全部 popup 子窗口
    PopupWindowManager.getInstance().destroyPopupsForToplevel(toplevelId);
    ModalWindowManager.getInstance().destroyForOwner(toplevelId);
    FusionWindowManager.getInstance().destroy(toplevelId);
    this.moveGrabPending.delete(toplevelId);
    this.foregroundAbilities.delete(toplevelId);
    this.clearPointerLockFor(toplevelId);
    this.abilityContexts.delete(toplevelId);
    this.windows.delete(toplevelId);
    this.windowStages.delete(toplevelId);
    this.loadedWindows.delete(toplevelId);
    this.fullscreenWindows.delete(toplevelId);
    this.pendingRaises.delete(toplevelId);
    this.cancelDeferredRaise(toplevelId);
    this.pendingEvents.delete(toplevelId);
    this.pendingStarts.delete(toplevelId);
    this.surfaceSizes.delete(toplevelId);
    this.lastResizeTargetH.delete(toplevelId);
    this.lastResizeWineDim.delete(toplevelId);
    const hostResize = this.hostResizes.get(toplevelId);
    if (hostResize && hostResize.timer >= 0) clearTimeout(hostResize.timer);
    this.hostResizes.delete(toplevelId);
    this.lastPreMaximizeDim.delete(toplevelId);
    this.lastTitles.delete(toplevelId);
    this.lastArgb.delete(toplevelId);
    this.maximizeInFlight.delete(toplevelId);
    hilog.info(DOMAIN, TAG, '[MW]  unregisterAbility #%{public}d (hadCtx=%{public}s hadWin=%{public}s hadStage=%{public}s hadPend=%{public}s hadStart=%{public}s hadSurf=%{public}s hadResizeTarget=%{public}s hadWineDim=%{public}s hadTitle=%{public}s hadMaxFlight=%{public}s)',
      toplevelId, hadCtx ? 'yes' : 'no', hadWin ? 'yes' : 'no', hadStage ? 'yes' : 'no',
      hadPend ? 'yes' : 'no', hadStart ? 'yes' : 'no', hadSurf ? 'yes' : 'no',
      hadResizeTarget ? 'yes' : 'no', hadWineDim ? 'yes' : 'no',
      hadTitle ? 'yes' : 'no', hadMaxFlight ? 'yes' : 'no');
  }

  isDestroyed(toplevelId: number): boolean {
    const result = this.destroyed.has(toplevelId);
    if (result) {
      hilog.warn(DOMAIN, TAG, '[MW] isDestroyed #%{public}d = true', toplevelId);
    }
    return result;
  }

  // Wine xdg_toplevel.move 触发 → 标记等待 startMoving()
  // WineWindow 的 onMouse 在下一帧 MOVE 时检查此标记并调用 startMoving()
  shouldStartMoving(toplevelId: number): boolean {
    return this.moveGrabPending.has(toplevelId);
  }

  // startMoving() 已发起 → 消费 pending: 拖拽期间触摸/鼠标每帧 Move 都会查
  // shouldStartMoving, 不清会每帧重复 startMoving()。
  clearMovePending(toplevelId: number): void {
    this.moveGrabPending.delete(toplevelId);
  }

  // 点击置顶整组: 主窗 raise 后其 popup 子窗口再 raise (子窗口恒在主窗之上)。
  // 仅 subWindow 承载的多窗口模式需要 (PC/独立 Ability 由系统管理层序)。
  raiseWindowGroup(toplevelId: number): void {
    if (!this.fusionUsesSubWindow()) return;
    FusionWindowManager.getInstance().raise(toplevelId);
    PopupWindowManager.getInstance().raisePopups(toplevelId);
  }

  private desktopOwns(_id: number): boolean { return this.isDesktopMode; }

  private async restoreTask(task: HostWindowTask, current: () => boolean): Promise<boolean> {
    if (!current() || this.destroyed.has(task.toplevelId)) return false;
    if (this.desktopOwns(task.toplevelId)) {
      const root = this.desktopRootId || testNapi.getDesktopRootId();
      if (root <= 0) return false;
      InputDispatcher.getInstance().releaseAll('host-task-switch');
      if (AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode === DesktopWindowMode.FLOATING) {
        AppStorage.setOrCreate('desktopLauncherVisible', false);
        await this.startHostAbility({ bundleName: 'com.vintage.pomelopro', abilityName: 'EntryAbility' });
      } else if (!this.desktopAbilityForeground) {
        // startAbility foregrounds the existing singleton without restarting Wine.
        await this.startHostAbility({ bundleName: 'com.vintage.pomelopro', abilityName: 'DesktopAbility',
          parameters: { toplevelId: root } });
      }
      if (!current()) return false;
      const target = HostWindowTasks.getInstance().focusTarget(task.toplevelId);
      testNapi.activateToplevel(target);
      InputDispatcher.getInstance().setActiveToplevel(target);
      return true;
    }
    const win = this.windows.get(task.toplevelId);
    if (!win) return false;
    InputDispatcher.getInstance().releaseAll('host-task-switch');
    try {
      if (this.fusionUsesSubWindow()) {
        await win.showWindow();
        if (!current()) return false;
        await win.raiseToAppTop();
      } else {
        // Window.restore() requires its Ability to be foreground. startAbility
        // reuses the specified instance instead of creating a second window.
        await this.foregroundWineWindow(task.toplevelId, win);
      }
      if (!current() || this.windows.get(task.toplevelId) !== win || this.destroyed.has(task.toplevelId)) return false;
      this.raiseWindowGroup(task.toplevelId);
      const target = HostWindowTasks.getInstance().focusTarget(task.toplevelId);
      if (target !== task.toplevelId) testNapi.activateToplevel(task.toplevelId);
      testNapi.activateToplevel(target);
      InputDispatcher.getInstance().setActiveToplevel(target);
      hilog.info(DOMAIN, TAG, '[TASK] restored tl=%{public}d focus=%{public}d', task.toplevelId, target);
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '[TASK] restore failed tl=%{public}d: %{public}s', task.toplevelId, JSON.stringify(error));
      return false;
    }
  }

  noteAbilityForeground(id: number, foreground: boolean): void {
    // Set insertion order tracks the latest foreground event on multiwindow PCs.
    this.foregroundAbilities.delete(id);
    if (foreground && !this.destroyed.has(id)) this.foregroundAbilities.add(id);
    this.applyPointerVisibility();
  }

  observePointerFocusLoss(listener: (id: number) => void, subscribe: boolean): void {
    if (subscribe) this.pointerFocusLossListeners.add(listener);
    else this.pointerFocusLossListeners.delete(listener);
  }

  private releasePointerHost(id: number): void {
    if (id <= 0) return;
    this.pointerFocusLossListeners.forEach((listener: (id: number) => void) => listener(id));
    try { testNapi.clearGuestCursorPosition(id); } catch (_) {}
  }

  refreshFocusOnPointerPress(id: number): void {
    if (id <= 0 || this.isPointerWindowFocused(id)) return;
    if (!this.desktopOwns(id)) {
      const host = this.windows.get(id);
      if (host) this.refreshPointerWindowFocus(id, host);
    } else if (this.desktopAbilityRunning) {
      try { if (this.wineDisplayWindow?.isFocused()) this.noteDesktopWindowFocus(true); } catch (_) {}
    } else {
      try { if (this.mainWindow?.isFocused()) this.setEntryPointerHostFocused(true); } catch (_) {}
    }
  }

  refreshPointerWindowFocus(id: number, host: window.Window): void {
    try { this.notePointerWindowFocus(id, host.isFocused()); } catch (_) {}
  }

  notePointerWindowFocus(id: number, focused: boolean): void {
    if (focused) {
      this.inactivePointerWindows.delete(id);
    } else {
      this.inactivePointerWindows.add(id);
      this.releasePointerHost(id);
    }
    this.applyPointerVisibility();
  }

  noteDesktopWindowFocus(focused: boolean): void {
    this.desktopWindowFocused = focused;
    if (!focused) this.releasePointerHost(this.desktopRootId);
    this.applyPointerVisibility();
  }

  setEntryPointerHostFocused(focused: boolean): void {
    this.entryPointerHostFocused = focused;
    if (!focused && !this.desktopAbilityRunning) this.releasePointerHost(this.desktopRootId);
    this.applyPointerVisibility();
  }

  isPointerWindowFocused(toplevelId: number): boolean {
    if (toplevelId <= 0) return false;
    if (this.desktopOwns(toplevelId)) {
      if (this.desktopAbilityRunning || DeviceCapabilityPolicy.usesManagedWineWindows()) {
        return this.desktopAbilityForeground && this.desktopWindowFocused;
      }
      return !this.desktopLauncherVisible && this.entryPointerHostForeground && this.entryPointerHostFocused;
    }
    return this.foregroundAbilities.has(toplevelId) && !this.inactivePointerWindows.has(toplevelId) &&
      (!FusionWindowManager.getInstance().getWindow(toplevelId) || this.entryPointerHostForeground);
  }

  notePointerHoverLeave(outputId: number): void {
    if (outputId > 0) {
      try { testNapi.clearGuestCursorPosition(outputId); } catch (_) {}
    }
    if (this.cursorDrawnToplevel > 0 &&
      (this.cursorDrawnToplevel === outputId || (outputId === this.desktopRootId && this.desktopOwns(this.cursorDrawnToplevel)))) {
      this.clearDrawnCursorRelease();
      this.cursorDrawnToplevel = 0;
      this.applyPointerVisibility();
    }
  }

  isHostCursorMenuOpen(): boolean {
    return this.hostCursorMenuOpen;
  }

  private hostAbilityContext(): common.UIAbilityContext | null {
    let context = (this.desktopAbilityForeground && this.desktopAbilityCtx) ? this.desktopAbilityCtx : this.uiAbilityContext;
    let source = this.desktopAbilityForeground && this.desktopAbilityCtx ? 'desktop' : 'entry';
    this.foregroundAbilities.forEach((id: number): void => {
      const candidate = this.abilityContexts.get(id);
      if (candidate && !this.destroyed.has(id)) {
        context = candidate;
        source = `window:${id}`;
      }
    });
    hilog.info(DOMAIN, TAG, '[MW] host context from=%{public}s', source);
    return context;
  }

  private startHostAbility(want: Want, options?: StartOptions): Promise<void> {
    const context = this.hostAbilityContext();
    if (!context) return Promise.reject(new Error('Foreground host context unavailable'));
    try {
      return options ? context.startAbility(want, options) : context.startAbility(want);
    } catch (error) {
      return Promise.reject(error);
    }
  }

  openSystemTarget(uri: string, flags: number): Promise<void> {
    // EntryAbility can be backgrounded while the desktop or a Wine window is
    // foreground. Use the same live context selection as host-window launches.
    const context = this.hostAbilityContext();
    if (!context) return Promise.reject(new Error('Foreground host context unavailable'));
    try {
      return /^https?:/i.test(uri) ? context.openLink(uri, { appLinkingOnly: false }) :
        context.startAbility({ action: 'ohos.want.action.viewData', uri, flags });
    } catch (error) {
      return Promise.reject(error);
    }
  }

  private async foregroundWineWindow(id: number, win: window.Window): Promise<void> {
    if (this.windows.get(id) !== win || this.destroyed.has(id)) return;
    const pending = this.restoringAbilities.get(id);
    if (pending) return pending;
    if (!this.abilityContexts.has(id)) throw new Error('Wine window Ability is unavailable');
    const request = this.startHostAbility({
      bundleName: 'com.vintage.pomelopro', moduleName: 'entry', abilityName: 'WineWindowAbility',
      parameters: { toplevelId: id, restoreWineWindow: true }
    });
    this.restoringAbilities.set(id, request);
    try {
      await request;
    } finally {
      if (this.restoringAbilities.get(id) === request) this.restoringAbilities.delete(id);
    }
  }

  getWindow(toplevelId: number): window.Window | undefined {
    return this.windows.get(toplevelId);
  }

  private cancelDeferredRaise(id: number): void {
    const timer = this.deferredRaiseTimers.get(id);
    if (timer !== undefined) {
      clearTimeout(timer);
      this.deferredRaiseTimers.delete(id);
    }
  }

  /**
   * Wine fullscreen 通常先于 Ability 注册到达。新窗口的系统层级提升延迟一
   * 小段时间，并在执行前重新检查 fullscreen，避免 loadContent 与
   * set_fullscreen 竞态造成窗口几何突变和鼠标坐标漂移。
   */
  private scheduleManagedRaise(id: number, reason: string): void {
    this.cancelDeferredRaise(id);
    const timer = setTimeout((): void => {
      this.deferredRaiseTimers.delete(id);
      if (this.desktopOwns(id) || this.destroyed.has(id) || !this.loadedWindows.has(id) ||
          this.fullscreenWindows.has(id)) {
        hilog.info(DOMAIN, TAG,
          '[MW] deferred raise #%{public}d skipped reason=%{public}s fullscreen=%{public}s loaded=%{public}s',
          id, reason, this.fullscreenWindows.has(id) ? 'yes' : 'no',
          this.loadedWindows.has(id) ? 'yes' : 'no');
        return;
      }
      hilog.info(DOMAIN, TAG, '[MW] deferred raise #%{public}d apply reason=%{public}s', id, reason);
      this.raiseManagedWindow(id);
    }, 250);
    this.deferredRaiseTimers.set(id, timer);
  }

  private raiseManagedWindow(id: number): void {
    if (this.fullscreenWindows.has(id)) return;
    const win = this.getWindow(id);
    if (!win) return;
    win.raiseToAppTop().catch((err: Error) => {
      hilog.warn(DOMAIN, TAG, '[MW] raise window #%{public}d failed: %{public}s', id, JSON.stringify(err));
    });
  }

  // -- loadContent 回调: 窗口装饰就绪后校准标题栏高度 + 重设标题 --
  onAfterLoadContent(toplevelId: number): void {
    const win = this.windows.get(toplevelId);
    if (!win) return;
    this.loadedWindows.add(toplevelId);

    if (this.fullscreenWindows.has(toplevelId)) {
      this.pendingRaises.delete(toplevelId);
      hilog.info(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: fullscreen, skip system raise', toplevelId);
    } else if (this.pendingRaises.delete(toplevelId)) {
      this.scheduleManagedRaise(toplevelId, 'pending-wine-raise');
    } else if (!this.desktopOwns(toplevelId)) {
      // 第二次打开窗口时 Wine 可能不再发 raise；延迟补一次，并让随后到达的
      // fullscreen 事件有机会取消它。
      this.scheduleManagedRaise(toplevelId, 'new-window-focus');
    }

    // 1. 通过 API 获取标题栏高度 (必须在 loadContent 之后)
    //    getWindowDecorHeight 只返回标题栏文本区, 不含窗口边框。
    //    实际总装饰 = apiTitleBarH + decorBorderOffset
    try {
      const decorH = win.getWindowDecorHeight();
      hilog.info(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: getWindowDecorHeight = %{public}d', toplevelId, decorH);
      if (decorH >= 37 && decorH <= 112) {
        this.apiTitleBarH = decorH;
        const newBarH = decorH + this.decorBorderOffset;
        if (Math.abs(newBarH - this.measuredTitleBarH) >= 2) {
          this.measuredTitleBarH = newBarH;
          hilog.info(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: barH=%{public}d (API=%{public}d + offset=%{public}d)',
            toplevelId, newBarH, decorH, this.decorBorderOffset);
          const wd = this.lastResizeWineDim.get(toplevelId);
          if (wd) {
            this.applyEvent(toplevelId, 'resize', JSON.stringify({ w: wd[0], h: wd[1] }));
          }
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: getWindowDecorHeight failed', toplevelId);
    }

    // 2.  方形窗口 (必须在 loadContent 之后, API 23 需要 FLOATING 模式)
    try {
      win.setWindowCornerRadius(0);
      hilog.info(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: setWindowCornerRadius(0) done', toplevelId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: setWindowCornerRadius failed: %{public}s',
        toplevelId, JSON.stringify(e));
    }

    // 2. loadContent 会把窗口标题重置为默认值, 需重新应用 Wine 标题
    const title = this.lastTitles.get(toplevelId);
    if (title) {
      hilog.info(DOMAIN, TAG, '[MW] onAfterLoadContent #%{public}d: reapply title "%{public}s"', toplevelId, title);
      win.setWindowTitle(title);
    }
  }

  // -- 兼容旧接口 --
  reapplyTitle(toplevelId: number): void {
    this.onAfterLoadContent(toplevelId);
  }

  // -- WineWindowAbility 在 onWindowStageCreate 中调用: 应用积压的事件 --
  flushPendingEvents(toplevelId: number): void {
    // popup 积压事件 (windowStage 就绪后补建)
    const stage = this.getWindowStage(toplevelId) ?? this.mainWindowStage;
    const win = this.getWindow(toplevelId);
    if (stage && win) {
      PopupWindowManager.getInstance().flushPending(toplevelId, stage, win, this.getEffectiveScale());
      ModalWindowManager.getInstance().flushForOwner(toplevelId, stage, win, this.getEffectiveScale());
    }

    const pending = this.pendingEvents.get(toplevelId);
    if (!pending || pending.length === 0) {
      hilog.info(DOMAIN, TAG, '[MW] flushPendingEvents #%{public}d: none', toplevelId);
      return;
    }
    this.pendingEvents.delete(toplevelId);

    hilog.info(DOMAIN, TAG, '[MW]  flushPendingEvents #%{public}d: %{public}d items', toplevelId, pending.length);
    for (let i = 0; i < pending.length; i++) {
      hilog.info(DOMAIN, TAG, '[MW]   flush[%{public}d/%{public}d] event=%{public}s data=%{public}s',
        i + 1, pending.length, pending[i][0], pending[i][1]);
      this.applyEvent(toplevelId, pending[i][0], pending[i][1]);
    }
    hilog.info(DOMAIN, TAG, '[MW] flushPendingEvents #%{public}d done', toplevelId);
  }

  // -- toplevel 事件分发 --
  private onToplevelEvent(id: number, event: string, data: string): void {
    HostWindowTasks.getInstance().onEvent(id, event, data);
    if (event === 'minimized') InputDispatcher.getInstance().releaseAll('window-minimized');
    hilog.info(DOMAIN, TAG, '[MW] onToplevelEvent #%{public}d event=%{public}s hasWindow=%{public}s',
      id, event, this.windows.has(id) ? 'yes' : 'no');

    // PC 融合模式 modal: 不建 Ability。桌面模式由 compositor 组员化+输入拦截处理。
    if (!this.desktopOwns(id) && (event === 'modal' || this.modalToplevelIds.has(id))) {
      if (event === 'modal') {
        try {
          const obj: Record<string, number> = JSON.parse(data) as Record<string, number>;
          if (obj.modal === 1) {
            this.modalToplevelIds.add(id);
            this.pendingStarts.delete(id);
            const ownerId = Number(obj.owner ?? 0);
            ModalWindowManager.getInstance().show(id, obj,
              this.windowStages.get(ownerId) ?? this.mainWindowStage,
              this.getWindow(ownerId) ?? null,
              this.getEffectiveScale());
          } else {
            this.modalToplevelIds.delete(id);
            ModalWindowManager.getInstance().hide(id);
          }
        } catch (err) {
          hilog.error(DOMAIN, TAG, '[MW] modal event bad data #%{public}d: %{public}s',
            id, JSON.stringify(err));
        }
        return;
      }
      if (event === 'resize') {
        ModalWindowManager.getInstance().onResize(id, data, this.getEffectiveScale());
        return;
      }
      if (event === 'destroyed') {
        this.modalToplevelIds.delete(id);
        ModalWindowManager.getInstance().hide(id);
        return;
      }
      if (event === 'created') {
        hilog.info(DOMAIN, TAG, '[MW] skip Ability for modal toplevel #%{public}d', id);
        return;
      }
      return;
    }

    switch (event) {
      case 'created':
        try {
          const initial = JSON.parse(data) as Record<string, string | number>;
          if (this.sessionAssociationCallback) {
            this.sessionAssociationCallback(initial.sessionId as string ?? '', initial.clientPid as number ?? 0, id);
          }
        } catch (_) {
        }
        if (this.desktopOwns(id)) {
          hilog.info(DOMAIN, TAG, '[MW] Desktop mode: toplevel #%{public}d created, skipping Ability', id);
        } else {
          hilog.info(DOMAIN, TAG, '[MW] managed windows -> startWineWindowAbility(#%{public}d)', id);
          this.startWineWindowAbility(id, data);
        }
        break;
      case 'desktop_root':
        if (this.presentationMode === WinePresentationMode.DESKTOP) {
          hilog.info(DOMAIN, TAG, '[MW] desktop_root #%{public}d -> start DesktopAbility', id);
          if (this.sessionAssociationCallback) this.sessionAssociationCallback(DESKTOP_SESSION_ID, 0, id);
          if (this.desktopRootId !== id || this.desktopEmbeddedHost === null) {
            this.desktopEmbeddedHost = !DeviceCapabilityPolicy.usesManagedWineWindows() &&
              AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode === DesktopWindowMode.FLOATING;
          }
          this.desktopRootId = id;
          AppStorage.setOrCreate('desktopEmbeddedHost', this.desktopEmbeddedHost);
          // 浮窗模式: Index 承载桌面 (desktopActive 驱动 @StorageProp)
          AppStorage.setOrCreate('desktopActive', true);
          // The user may have navigated elsewhere while the engine booted.
          // Keep the root registered; a later explicit task restore can show it.
          if (!this.startupForegroundGuard || this.startupForegroundGuard()) this.startDesktopAbility(id);
        } else {
          // A stale explorer root may arrive while changing from an older PC
          // desktop session. Managed-window hosts expose only actual program
          // toplevels and must never promote that root to an ArkUI Ability.
          hilog.warn(DOMAIN, TAG, '[MW] suppress desktop_root #%{public}d in managed-window mode', id);
        }
        break;
      case 'destroyed':
        hilog.info(DOMAIN, TAG, '[MW] -> onToplevelDestroyed(#%{public}d)', id);
        this.onToplevelDestroyed(id);
        break;
      case 'fullscreen':
        this.fullscreenWindows.add(id);
        this.pendingRaises.delete(id);
        this.cancelDeferredRaise(id);
        hilog.info(DOMAIN, TAG, '[MW] fullscreen #%{public}d: cancel managed raise', id);
        // 桌面模式: 全屏由 C++ 合成器直接处理 (缩放绘制 + 输入映射), ArkTS 无需动作
        if (this.desktopOwns(id) && id !== this.desktopRootId) return;
        // PC 模式: 游戏 xdg fullscreen → OHOS 沉浸式全屏 (盖住 dock/任务栏)。
        // 游戏画面由 popup (全屏拉伸) 承载, 主窗口最大化保证无系统 UI 露出。
        if (this.windows.has(id)) {
          this.applyEvent(id, event, data);
        } else {
          let q = this.pendingEvents.get(id);
          if (!q) { q = []; this.pendingEvents.set(id, q); }
          q.push([event, data]);
        }
        break;
      case 'unfullscreen':
        this.fullscreenWindows.delete(id);
        hilog.info(DOMAIN, TAG, '[MW] unfullscreen #%{public}d', id);
        if (this.desktopOwns(id) && id !== this.desktopRootId) return;
        if (this.windows.has(id)) {
          this.applyEvent(id, event, data);
        } else {
          let q = this.pendingEvents.get(id);
          if (!q) { q = []; this.pendingEvents.set(id, q); }
          q.push([event, data]);
        }
        break;
      case 'raise':
        if (!this.desktopOwns(id) && !this.fullscreenWindows.has(id)) {
          if (this.fusionUsesSubWindow()) {
            this.raiseWindowGroup(id);
          } else if (this.loadedWindows.has(id)) {
            this.scheduleManagedRaise(id, 'wine-z-order');
          } else {
            this.pendingRaises.add(id);
            hilog.info(DOMAIN, TAG, '[MW] raise #%{public}d before loadContent -> queued', id);
          }
        }
        break;
      case 'surface':
        // Desktop 模式: 非 root toplevel 事件跳过
        if (this.desktopOwns(id) && id !== this.desktopRootId) return;
        // C++ 回报 XComponent surface 的物理像素尺寸, 用于动态校准标题栏高度
        try {
          const obj: Record<string, string | number> = JSON.parse(data) as Record<string, string | number>;
          const sw = obj.w as number;
          const sh = obj.h as number;
          if (sw && sh && this.displayScale > 0) {
            // 总是保存最新的 surface 物理尺寸
            this.surfaceSizes.set(id, [sw, sh]);
            hilog.info(DOMAIN, TAG, '[MW] surface #%{public}d: physical=%{public}dx%{public}d scale=%{public}s',
              id, sw, sh, this.displayScale.toFixed(2));

            //  动态校准 decorBorderOffset:
            //    totalBarH = lastResizeTargetH - surfacePhysicalH/scale
            //    decorBorderOffset = totalBarH - apiTitleBarH
            const lastH = this.lastResizeTargetH.get(id);
            let calibrated = false;
            if (lastH) {
              const contentVPH = Math.round(sh / this.displayScale);
              const totalBarH = lastH - contentVPH;
              if (totalBarH > 0 && totalBarH < 200) {
                // 用 API 值计算边框偏移量
                const newOffset = totalBarH - this.apiTitleBarH;
                const oldOffset = this.decorBorderOffset;
                const oldBarH = this.measuredTitleBarH;
                // 前两轮直接用, 之后 EMA 平滑
                this.barCalibrationCount++;
                if (this.barCalibrationCount <= 2) {
                  this.decorBorderOffset = newOffset;
                } else {
                  this.decorBorderOffset = Math.round(oldOffset * 0.7 + newOffset * 0.3);
                }
                this.measuredTitleBarH = this.apiTitleBarH + this.decorBorderOffset;
                calibrated = (Math.abs(this.measuredTitleBarH - oldBarH) >= 1);
                hilog.info(DOMAIN, TAG, '[MW] surface #%{public}d: calibrate round#%{public}d totalBar=%{public}d offset=%{public}d->%{public}d barH=%{public}d (lastH=%{public}d contentVPH=%{public}d API=%{public}d)',
                  id, this.barCalibrationCount, totalBarH, oldOffset, this.decorBorderOffset,
                  this.measuredTitleBarH, lastH, contentVPH, this.apiTitleBarH);
              }
            }
            // 如果校准后 titleBarH 变了, 用保存的 wine 尺寸重新 resize
            if (calibrated && this.windows.has(id)) {
              const wd = this.lastResizeWineDim.get(id);
              if (wd) {
                const newData = JSON.stringify({ w: wd[0], h: wd[1] });
                hilog.info(DOMAIN, TAG, '[MW] surface #%{public}d: re-resize with calibrated bar=%{public}d', id, this.measuredTitleBarH);
                this.applyEvent(id, 'resize', newData);
              }
            }
          }
        } catch (_) { /* ignore parse error */ }
        break;
      case 'move_start':
        this.moveGrabPending.add(id);
        hilog.info(DOMAIN, TAG, '[MW] move_grab_start #%{public}d → pending startMoving()', id);
        break;
      case 'move_end':
        this.moveGrabPending.delete(id);
        hilog.info(DOMAIN, TAG, '[MW] move_grab_end #%{public}d', id);
        break;
      case 'title':
      case 'resize':
      case 'geometry':
        if (this.desktopOwns(id) && id !== this.desktopRootId) return;
        if (this.windows.has(id)) {
          hilog.info(DOMAIN, TAG, '[MW] -> applyEvent directly #%{public}d %{public}s', id, event);
          this.applyEvent(id, event, data);
        } else {
          hilog.info(DOMAIN, TAG, '[MW] -> queue pending #%{public}d %{public}s (window not ready)', id, event);
          let q = this.pendingEvents.get(id);
          if (!q) { q = []; this.pendingEvents.set(id, q); }
          q.push([event, data]);
          hilog.info(DOMAIN, TAG, '[MW]   pending queue size now: %{public}d', q.length);
        }
        break;
      case 'minimized':
      case 'restored':
      case 'maximized':
      case 'unmaximized':
      case 'limits':
      case 'argb':
        if (this.desktopOwns(id) && id !== this.desktopRootId) return;
        if (this.windows.has(id)) {
          this.applyEvent(id, event, data);
        } else {
          let q = this.pendingEvents.get(id);
          if (!q) { q = []; this.pendingEvents.set(id, q); }
          q.push([event, data]);
        }
        break;
      case 'popup_show':
      case 'popup_move':
      case 'popup_resize':
      case 'popup_hide':
        // PC 模式 popup 子窗口 (desktop 模式 C++ 不会发这些事件)
        if (this.desktopOwns(id)) return;
        // 父窗口 Wine 尺寸传给 PopupWindowManager: 全屏游戏把渲染 surface 放
        // popup (popup 尺寸==模拟分辨率==父窗口尺寸), 需判定并拉伸到宿主屏幕;
        // 普通菜单 popup 不受影响。
        PopupWindowManager.getInstance().onPopupEvent(
          id, event, data,
          this.getWindowStage(id) ?? this.mainWindowStage,
          this.getWindow(id) ?? null,
          this.getEffectiveScale(),
          this.lastResizeWineDim.get(id) ?? null);
        break;
      default:
        hilog.warn(DOMAIN, TAG, '[MW] unknown event #%{public}d %{public}s', id, event);
        break;
    }
  }

  /**
   * PC 沉浸全屏: 铺满屏幕并禁用顶/底边 hover 标题栏、关闭条和 Dock。
   * 默认无参 maximize() 是 ENTER_IMMERSIVE, 会弹出关闭条抢走边缘鼠标。
   */
  async enterImmersiveFullscreen(win: window.Window, logId: number = 0): Promise<boolean> {
    const label = logId > 0 ? '#' + logId.toString() : 'desktop';
    const presentation = window.MaximizePresentation.ENTER_IMMERSIVE_DISABLE_TITLE_AND_DOCK_HOVER;
    try {
      await win.maximize(presentation);
      hilog.info(DOMAIN, TAG, '[MW] fullscreen %{public}s accepted presentation=%{public}d', label, presentation);
      return true;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '[MW] fullscreen %{public}s presentation=%{public}d failed, fallback: %{public}s',
        label, presentation, JSON.stringify(err));
    }
    try {
      await win.maximize();
      hilog.info(DOMAIN, TAG, '[MW] fullscreen %{public}s accepted (fallback)', label);
      return true;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '[MW] fullscreen %{public}s failed: %{public}s', label, JSON.stringify(err));
      return false;
    }
  }

  /**
   * PC 退出沉浸全屏。手机/平板只需藏/恢复系统栏；PC 必须先 EXIT_IMMERSIVE
   * 才能让标题栏和关闭/最小化回来，否则 recover() 会停在无标题的沉浸态。
   */
  async exitImmersiveFullscreen(win: window.Window, recoverWindowed: boolean = false,
    logId: number = 0): Promise<void> {
    const label = logId > 0 ? '#' + logId.toString() : 'desktop';
    try {
      hilog.info(DOMAIN, TAG, '[MW] exit immersive %{public}s → EXIT_IMMERSIVE', label);
      await win.maximize(window.MaximizePresentation.EXIT_IMMERSIVE);
      hilog.info(DOMAIN, TAG, '[MW] exit immersive %{public}s OK', label);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '[MW] exit immersive %{public}s failed: %{public}s',
        label, JSON.stringify(err));
    }
    if (recoverWindowed) {
      try {
        await win.recover();
        hilog.info(DOMAIN, TAG, '[MW] recover after exit immersive %{public}s OK', label);
      } catch (err) {
        hilog.warn(DOMAIN, TAG, '[MW] recover after exit immersive %{public}s failed: %{public}s',
          label, JSON.stringify(err));
      }
    }
  }

  // One in-flight native operation, one latest request per live host. Dragging
  // must not enqueue an unbounded chain or move a replacement window after await.
  private async applyRequestedGeometry(id: number, win: window.Window): Promise<void> {
    if (this.applyingGeometry.has(id)) return;
    this.applyingGeometry.add(id);
    try {
      while (this.windows.get(id) === win && !this.destroyed.has(id)) {
        const request = this.requestedGeometry.get(id);
        if (!request) break;
        this.requestedGeometry.delete(id);
        const scale = this.getEffectiveScale();
        const w = Math.max(1, Math.round(request.w * scale));
        const h = Math.max(1, Math.round(request.h * scale));
        const rect = win.getGlobalRect();
        if (rect.width !== w || rect.height !== h) await win.resize(w, h);
        if (this.windows.get(id) !== win || this.destroyed.has(id)) break;
        const x = Math.round(request.x * scale), y = Math.round(request.y * scale);
        if (rect.left !== x || rect.top !== y) await win.moveWindowToGlobal(x, y);
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '[MW] requested geometry #%{public}d: %{public}s', id, JSON.stringify(err));
    } finally {
      this.requestedGeometry.delete(id);
      this.applyingGeometry.delete(id);
    }
  }

  // -- apply 单个事件到 window.Window --
  private applyEvent(toplevelId: number, event: string, data: string): void {
    const win = this.windows.get(toplevelId);
    if (!win) {
      hilog.warn(DOMAIN, TAG, '[MW] applyEvent #%{public}d: window NOT FOUND (unregistered?)', toplevelId);
      return;
    }


    // Pad 多窗口 (subWindow 承载): 系统接口差异适配 —
    //   title     → subWindow decorEnabled:false 时 setWindowTitle 报 1300002,
    //               标题由 Wine 像素自带, 只记录不改
    //   minimized → 独立于任务栏, 最小化近似为隐藏 (restored 恢复显示)
    //   maximized/unmaximized/fullscreen/unfullscreen → subWindow 无系统最大化,
    //               全屏化 = resize 到显示尺寸 + 定位 0,0
    if (this.fusionUsesSubWindow() && FusionWindowManager.getInstance().has(toplevelId)) {
      switch (event) {
        case 'title':
          hilog.info(DOMAIN, TAG, '[MW] fusion #%{public}d title (record only, subwindow no decor)', toplevelId);
          return;
        case 'minimized':
          FusionWindowManager.getInstance().hide(toplevelId);
          return;
        case 'restored':
          FusionWindowManager.getInstance().show(toplevelId);
          return;
        case 'maximized':
        case 'fullscreen':
          FusionWindowManager.getInstance().fullscreen(toplevelId);
          return;
        case 'unmaximized':
        case 'unfullscreen':
          FusionWindowManager.getInstance().restore(toplevelId);
          return;
        default:
          break; // resize/limits 等走通用 win 接口
      }
    }

    switch (event) {
      case 'title':
        try {
          const obj: Record<string, string | number> = JSON.parse(data) as Record<string, string | number>;
          if (obj.title) {
            const titleStr = obj.title as string;
            this.lastTitles.set(toplevelId, titleStr);
            hilog.info(DOMAIN, TAG, '[MW] setWindowTitle #%{public}d -> "%{public}s"', toplevelId, titleStr);
            win.setWindowTitle(titleStr);
          }
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '[MW] applyEvent title parse error: %{public}s', JSON.stringify(e));
        }
        break;
      case 'geometry':
        try {
          const obj: Record<string, number> = JSON.parse(data) as Record<string, number>;
          if (![obj.x, obj.y, obj.w, obj.h].every((v: number) => Number.isFinite(v)) || obj.w <= 0 || obj.h <= 0) break;
          const request = new RequestedHostGeometry();
          request.x = obj.x; request.y = obj.y; request.w = obj.w; request.h = obj.h;
          this.requestedGeometry.set(toplevelId, request);
          this.applyRequestedGeometry(toplevelId, win);
        } catch (err) {
          hilog.warn(DOMAIN, TAG, '[MW] geometry parse failed: %{public}s', JSON.stringify(err));
        }
        break;
      case 'resize':
        try {
          const obj: Record<string, string | number> = JSON.parse(data) as Record<string, string | number>;
          const w = obj.w as number;
          const h = obj.h as number;
          if (w && h) {
            const barH = 0; //  标题栏已通过 setWindowDecorVisible(false) 隐藏
            const s = this.displayScale * this.scaleBoost;  // effective scale = outputScalePercent / 100
            const winW = Math.round(w * s);
            const winH = Math.round(h * s + barH);
            //  保存目标尺寸, 供 surface 事件校准 titleBarH + 重新 resize
            this.lastResizeTargetH.set(toplevelId, winH);
            this.lastResizeWineDim.set(toplevelId, [w, h]);
            const hostResize = this.hostResizes.get(toplevelId);
            if (hostResize) {
              // Intermediate Wine buffers cannot resize the WMS window back
              // underneath the user's pointer. Wait for the requested frame.
              if (hostResize.ending && w === hostResize.width && h === hostResize.height) this.finishHostResize(toplevelId);
              break;
            }
            hilog.info(DOMAIN, TAG, '[MW-RESIZE] tl=%{public}d wine=%{public}dx%{public}d window=%{public}dx%{public}d scale=%{public}s',
              toplevelId, w, h, winW, winH, s.toFixed(1));
            win.resize(winW, winH);
          }
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '[MW] applyEvent resize parse error: %{public}s', JSON.stringify(e));
        }
        break;
      case 'limits':
        try {
          const obj: Record<string, string | number> = JSON.parse(data) as Record<string, string | number>;
          const minW = obj.minW as number;
          const minH = obj.minH as number;
          const maxW = obj.maxW as number;
          const maxH = obj.maxH as number;
          const s = this.displayScale * this.scaleBoost;
          const limits: window.WindowLimits = {};
          if (minW > 0) limits.minWidth = Math.round(minW * s);
          if (minH > 0) limits.minHeight = Math.round(minH * s);
          if (maxW > 0) limits.maxWidth = Math.round(maxW * s);
          if (maxH > 0) limits.maxHeight = Math.round(maxH * s);
          const maxInFlight = this.maximizeInFlight.has(toplevelId);
          hilog.info(DOMAIN, TAG, '[MW-LIMITS] tl=%{public}d wine=[%{public}d,%{public}d-%{public}d,%{public}d] → ohos=[%{public}d,%{public}d-%{public}d,%{public}d] maxInFlight=%{public}s',
            toplevelId, minW, minH, maxW, maxH,
            limits.minWidth ?? 0, limits.minHeight ?? 0,
            limits.maxWidth ?? 0, limits.maxHeight ?? 0,
            maxInFlight ? 'yes' : 'no');
          win.setWindowLimits(limits).then(() => {
            hilog.info(DOMAIN, TAG, '[MW-LIMITS] setWindowLimits OK tl=%{public}d', toplevelId);
          }).catch((e: Error) => {
            hilog.warn(DOMAIN, TAG, '[MW] setWindowLimits #%{public}d failed: %{public}s',
              toplevelId, JSON.stringify(e));
          });
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '[MW] applyEvent limits parse error: %{public}s', JSON.stringify(e));
        }
        break;
      case 'minimized':
        hilog.info(DOMAIN, TAG, '[MW] minimizeWindow #%{public}d', toplevelId);
        win.minimize().catch((e: Error) => {
          hilog.warn(DOMAIN, TAG, '[MW] minimize #%{public}d failed: %{public}s', toplevelId, JSON.stringify(e));
        });
        break;
      case 'restored':
        hilog.info(DOMAIN, TAG, '[MW] showWindow #%{public}d', toplevelId);
        if (this.foregroundAbilities.has(toplevelId)) break;
        this.foregroundWineWindow(toplevelId, win).catch((e: Error) => {
          hilog.warn(DOMAIN, TAG, '[MW] showWindow #%{public}d failed: %{public}s', toplevelId, JSON.stringify(e));
        });
        break;
      case 'maximized':
        {
          const alreadyInFlight = this.maximizeInFlight.has(toplevelId);
          const preDim = this.lastResizeWineDim.get(toplevelId);
          hilog.info(DOMAIN, TAG, '[MW] maximize #%{public}d alreadyInFlight=%{public}s preMax=%{public}s',
            toplevelId, alreadyInFlight ? 'yes' : 'no', JSON.stringify(preDim));
          this.maximizeInFlight.add(toplevelId);
          if (preDim) {
            this.lastPreMaximizeDim.set(toplevelId, [preDim[0], preDim[1]]);
          }
          hilog.info(DOMAIN, TAG, '[MW] → win.maximize() START #%{public}d', toplevelId);
          win.maximize().then(() => {
            hilog.info(DOMAIN, TAG, '[MW] win.maximize() OK #%{public}d', toplevelId);
          }).catch((e: Error) => {
            hilog.warn(DOMAIN, TAG, '[MW] maximize #%{public}d failed: %{public}s', toplevelId, JSON.stringify(e));
          });
        }
        break;
      case 'unmaximized':
        hilog.info(DOMAIN, TAG, '[MW] recover #%{public}d (unmaximize)', toplevelId);
        win.recover().catch((e: Error) => {
          hilog.warn(DOMAIN, TAG, '[MW] unmaximize #%{public}d failed: %{public}s', toplevelId, JSON.stringify(e));
        });
        break;
      case 'fullscreen':
        // PC 模式游戏 xdg fullscreen: OHOS 沉浸式全屏 (铺满屏幕、盖住 dock)。
        // ENTER_IMMERSIVE_DISABLE_TITLE_AND_DOCK_HOVER (API 14+): 进入沉浸
        // 全屏且鼠标悬停屏幕边缘热区时不唤出标题栏/关闭条/Dock — 默认
        // ENTER_IMMERSIVE 会 hover 弹出关闭条, 抢走游戏边缘鼠标事件。
        this.enterImmersiveFullscreen(win, toplevelId);
        break;
      case 'unfullscreen':
        // 退出沉浸式全屏, 恢复普通窗口; 尺寸由 C++ 侧 configure(preFs)
        // → resize 事件恢复 (tl_unset_fullscreen 用 preFs 尺寸)
        this.exitImmersiveFullscreen(win, false, toplevelId).catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, '[MW] unfullscreen #%{public}d failed: %{public}s',
            toplevelId, JSON.stringify(err));
        });
        break;
      case 'argb':
        /*
         * layered/shaped (异型) 窗口标记, 仅记录状态 (后续子窗口方案使用)。
         * 已验证 2in1 主窗口无法做到透视:
         * - XComponent surface 无 alpha 通道 (EGL_ALPHA_SIZE=0, SET_FORMAT 无效)
         * - 窗口背景色 alpha 被系统钳制 ('#80FF0000' 显示为不透明红)
         * - setWindowMask 仅限子窗/全局悬浮窗 (主窗口 1300004)
         * 故不做窗口背景色设置 (无效操作)。
         */
        try {
          const obj: Record<string, number> = JSON.parse(data) as Record<string, number>;
          const isArgb = obj.argb === 1;
          this.lastArgb.set(toplevelId, isArgb);
          hilog.info(DOMAIN, TAG, '[MW] argb state #%{public}d = %{public}s (record only)',
            toplevelId, isArgb ? 'ARGB' : 'XRGB');
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '[MW] applyEvent argb parse error: %{public}s', JSON.stringify(e));
        }
        break;
    }
  }

  // -- startAbility 启动 specified 实例 (Pad 多窗口模式经 startFusionSubWindow 分叉) --
  private startWineWindowAbility(id: number, data: string): Promise<void> {
    if (this.modalToplevelIds.has(id)) {
      hilog.info(DOMAIN, TAG, '[MW] startWineWindowAbility #%{public}d: modal, skip Ability', id);
      return Promise.resolve();
    }
    if (this.fusionSubWindowHost === null) this.fusionSubWindowHost = this.resolveFusionSubWindowHost();
    if (this.fusionUsesSubWindow()) {
      this.startFusionSubWindow(id, data);
      return Promise.resolve();
    }
    if (this.pendingStarts.has(id) || this.windows.has(id) || this.abilityContexts.has(id)) {
      hilog.warn(DOMAIN, TAG, '[MW] startWineWindowAbility #%{public}d: already in flight, skip', id);
      return Promise.resolve();
    }
    this.pendingStarts.add(id);
    hilog.info(DOMAIN, TAG, '[MW] startWineWindowAbility #%{public}d: pendingStarts now %{public}d',
      id, this.pendingStarts.size);

    // 解析初始参数
    let title = '';
    let initW = 0;
    let initH = 0;
    try {
      const obj: Record<string, string | number> = JSON.parse(data) as Record<string, string | number>;
      if (obj.title) title = obj.title as string;
      // created 事件的 Wine 内容尺寸 (w/h): 传入 Ability 设置窗口初始尺寸,
      // 避免 OHOS 默认窗口尺寸 → onSurfaceChanged 反馈 → 窗口模式游戏
      // 接受 configure resize → 内容不缩放 (画面缩在左上角 + 反馈环)
      initW = Number(obj.w) || 0;
      initH = Number(obj.h) || 0;
    } catch (_) { /* use defaults */ }

    hilog.info(DOMAIN, TAG, '[MW]  startAbility(WineWindowAbility) #%{public}d title="%{public}s"',
      id, title);

    const want: Want = {
      bundleName: 'com.vintage.pomelopro',
      abilityName: 'WineWindowAbility',
      parameters: { toplevelId: id, title: title, w: initW, h: initH }
    };

    hilog.info(DOMAIN, TAG, '[MW] startAbility want: bundle=%{public}s ability=%{public}s params=%{public}s',
      want.bundleName ?? '', want.abilityName ?? '', JSON.stringify(want.parameters));

    // WMS applies these pixel dimensions only to a freeform window, before its
    // first Surface. Its accepted size (including system limits) drives Wine.
    const scale = this.getEffectiveScale();
    let options: StartOptions | undefined = undefined;
    if (Number.isFinite(initW) && Number.isFinite(initH) && initW > 0 && initH > 0) {
      options = { windowWidth: Math.max(1, Math.round(initW * scale)),
        windowHeight: Math.max(1, Math.round(initH * scale)) };
    }
    const started = this.startHostAbility(want, options).catch((error: BusinessError) => {
      if (options && (error.code === 401 || error.code === 801) &&
        this.pendingStarts.has(id) && !this.destroyed.has(id)) return this.startHostAbility(want);
      return Promise.reject(error);
    });
    return started.then(() => {
      hilog.info(DOMAIN, TAG, '[MW] OK startAbility #%{public}d resolved (AMS accepted)', id);
      // AMS acknowledgement precedes onWindowStageCreate. Keep the reservation
      // until registerWindow/destroy so native ownership polling cannot launch
      // a duplicate Ability and close the live surface on its rejected request.
    }).catch((err: Error) => {
      if (this.destroyed.has(id)) return;
      hilog.error(DOMAIN, TAG, '[MW] ERR startAbility #%{public}d REJECTED: %{public}s',
        id, JSON.stringify(err));
      this.pendingStarts.delete(id);
      // 通知 Wine 窗口创建失败
      hilog.info(DOMAIN, TAG, '[MW] -> sendToplevelClose #%{public}d (fail recovery)', id);
      testNapi.sendToplevelClose(id);
    });
  }

  // -- Pad 多窗口承载: 子窗口创建 (FusionWindowManager) + product maps 回填 --
  // 与 WineWindowAbility 三步回填对齐: 子窗口就绪即 registerWindow,
  // flushPendingEvents 应用积压的 title/resize/limits 事件。subWindow 无独立
  // WindowStage, popup/modal 宿主回退 mainWindowStage。
  private startFusionSubWindow(id: number, data: string): void {
    if (this.pendingStarts.has(id) || this.windows.has(id)) {
      hilog.warn(DOMAIN, TAG, '[MW] startFusionSubWindow #%{public}d: already in flight/alive, skip', id);
      return;
    }
    this.pendingStarts.add(id);

    let initW = 0;
    let initH = 0;
    try {
      const obj: Record<string, string | number> = JSON.parse(data) as Record<string, string | number>;
      initW = Number(obj.w) || 0;
      initH = Number(obj.h) || 0;
    } catch (_) { /* use defaults */ }

    if (!this.mainWindowStage) {
      hilog.error(DOMAIN, TAG, '[MW] FATAL: no mainWindowStage, cannot start fusion subwindow #%{public}d', id);
      this.pendingStarts.delete(id);
      testNapi.sendToplevelClose(id);
      return;
    }

    hilog.info(DOMAIN, TAG, '[MW] startFusionSubWindow #%{public}d wine=%{public}dx%{public}d',
      id, initW, initH);
    FusionWindowManager.getInstance().initIfNeeded(this.mainWindowStage, () => this.getEffectiveScale());
    FusionWindowManager.getInstance().ensure(id, initW, initH,
      (winId: number, subWin: window.Window) => {
      this.pendingStarts.delete(winId);
      this.registerWindow(winId, subWin);
      this.refreshPointerWindowFocus(winId, subWin);
      this.noteAbilityForeground(winId, true);
      try { testNapi.registerHostWindow(subWin.getWindowProperties().id); } catch (_) { /* ignore */ }
      try {
        subWin.on('windowRectChange', (change: window.RectChangeOptions) => {
            this.onHostWindowRectChange(winId, change);
          PopupWindowManager.getInstance().repositionPopups(winId, subWin, this.getEffectiveScale());
        });
      } catch (_) { /* ignore */ }
      try {
        subWin.on('windowEvent', (eventType: number) => {
          if (eventType === window.WindowEventType.WINDOW_ACTIVE ||
            eventType === window.WindowEventType.WINDOW_INACTIVE) {
            this.notePointerWindowFocus(winId, eventType === window.WindowEventType.WINDOW_ACTIVE);
          }
          if (eventType === window.WindowEventType.WINDOW_INACTIVE) {
            InputRouter.getInstance().releaseWindowSource(id, 'physical');
          }
          if (eventType === window.WindowEventType.WINDOW_DESTROYED) {
            hilog.info(DOMAIN, TAG, '[MW] fusion subwindow #%{public}d WINDOW_DESTROYED (fallback)', winId);
            this.onToplevelDestroyed(winId);
          }
        });
      } catch (_) { /* ignore */ }
      this.flushPendingEvents(winId);
      this.onFusionWindowReady(winId);
    }, () => {
      this.pendingStarts.delete(id);
      hilog.info(DOMAIN, TAG, '[MW] startFusionSubWindow #%{public}d failed → sendToplevelClose', id);
      testNapi.sendToplevelClose(id);
    });
  }

  private onFusionWindowReady(toplevelId: number): void {
    const win = FusionWindowManager.getInstance().getWindow(toplevelId);
    if (!win) return;
    this.loadedWindows.add(toplevelId);
    try {
      win.setWindowCornerRadius(0);
      hilog.info(DOMAIN, TAG, '[MW] onFusionWindowReady #%{public}d: cornerRadius(0) done', toplevelId);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] onFusionWindowReady #%{public}d: setWindowCornerRadius: %{public}s',
        toplevelId, JSON.stringify(e));
    }
  }

  // -- Wine toplevel destroyed -> terminateSelf --
  private onToplevelDestroyed(id: number): void {
    hilog.info(DOMAIN, TAG, '[MW] onToplevelDestroyed #%{public}d', id);
    this.destroyed.add(id);
    this.clearPointerLockFor(id);

    // Desktop 模式: root 销毁 → 关闭 DesktopAbility, 回到主页面。
    if (this.isDesktopMode && id === this.desktopRootId) {
      hilog.info(DOMAIN, TAG, '[MW] desktop root #%{public}d destroyed, closing DesktopAbility', id);
      this.desktopRootId = 0;
      // 浮窗模式: 桌面 root 销毁 → Index 桌面层隐藏 (desktopActive 驱动 @StorageProp)
      AppStorage.setOrCreate('desktopActive', false);
      if (this.desktopAbilityCtx) {
        this.desktopAbilityCtx.terminateSelf().catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, '[MW] ERR terminateSelf DesktopAbility: %{public}s', JSON.stringify(err));
        });
        this.desktopAbilityCtx = null;
      }
      this.desktopAbilityRunning = false;
      this.desktopAbilityForeground = false;
      this.desktopAbilityRootId = 0;
      this.desktopAbilityRequest = null;
      return;
    }
    // Desktop 模式: 非 root toplevel 销毁, C++ 自动停止合成
    if (this.desktopOwns(id)) {
      this.unregisterAbility(id);
      return;
    }

    // Pad 多窗口 (subWindow 承载): 无 Ability 可 terminateSelf, 销毁子窗口即可
    if (this.fusionUsesSubWindow() &&
      (FusionWindowManager.getInstance().has(id) || this.pendingStarts.has(id))) {
      hilog.info(DOMAIN, TAG, '[MW] onToplevelDestroyed #%{public}d: destroy fusion subwindow', id);
      FusionWindowManager.getInstance().destroy(id);
      testNapi.destroyToplevel(id);
      this.pendingStarts.delete(id);
      this.unregisterAbility(id);
      return;
    }


    // Managed-window compatibility path
    if (!this.abilityContexts.has(id) && !this.pendingStarts.has(id)) {
      hilog.info(DOMAIN, TAG, '[MW] onToplevelDestroyed #%{public}d: already cleaned up by ability, skip', id);
      return;
    }
    hilog.info(DOMAIN, TAG, '[MW] -> destroyToplevel #%{public}d', id);
    testNapi.destroyToplevel(id);
    const ctx = this.abilityContexts.get(id);
    if (ctx) {
      hilog.info(DOMAIN, TAG, '[MW] -> terminateSelf #%{public}d', id);
      ctx.terminateSelf().catch((err: Error) => {
        hilog.warn(DOMAIN, TAG, '[MW] ERR terminateSelf #%{public}d failed: %{public}s',
          id, JSON.stringify(err));
      });
    }
    this.unregisterAbility(id);
    hilog.info(DOMAIN, TAG, '[MW] onToplevelDestroyed #%{public}d done', id);
  }

  // Desktop 模式: 打开 DesktopAbility
  setStartupForegroundGuard(guard: (() => boolean) | null): void { this.startupForegroundGuard = guard; }

  private startDesktopAbility(rootId: number): void {
    this.requestDesktopAbility(rootId, false).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, '[MW] startAbility(DesktopAbility) failed: %{public}s', JSON.stringify(err));
    });
  }

  private requestDesktopAbility(rootId: number, restore: boolean): Promise<void> {
    if (!this.isDesktopMode || rootId <= 0 || rootId !== this.desktopRootId || this.usesEmbeddedDesktopHost()) {
      return Promise.resolve();
    }
    if (this.desktopAbilityRootId === rootId) {
      // PC windows can all remain FOREGROUND while another window covers the
      // carrier. An explicit card click must still raise the singleton host.
      if (!restore && this.desktopAbilityRunning) return Promise.resolve();
      if (this.desktopAbilityRequest) return this.desktopAbilityRequest;
    }
    // A root event creates the carrier once. Explicit restore also raises a
    // covered carrier; concurrent root/game/card requests share one call.
    this.desktopAbilityRunning = true;
    if (this.desktopAbilityRootId !== rootId) this.desktopAbilityForeground = false;
    this.desktopAbilityRootId = rootId;
    AppStorage.setOrCreate('desktopWindowActive', true);
    const want: Want = {
      bundleName: 'com.vintage.pomelopro',
      abilityName: 'DesktopAbility',
      parameters: {
        toplevelId: rootId,
        desktopOrientation: AppSettingsStore.getInstance().getGlobalSettings().desktopOrientation
          ?? ScreenOrientationSetting.SENSOR_LANDSCAPE
      }
    };
    let started: Promise<void>;
    try {
      started = this.startHostAbility(want);
    } catch (e) {
      started = Promise.reject(e);
    }
    const request: Promise<void> = started.catch((err: Error): void => {
      if (this.desktopAbilityRequest === request && this.desktopAbilityRootId === rootId &&
        !this.desktopAbilityForeground) {
        this.desktopAbilityRunning = false;
        AppStorage.setOrCreate('desktopWindowActive', false);
      }
      throw err;
    }).finally((): void => {
      if (this.desktopAbilityRequest === request) this.desktopAbilityRequest = null;
    });
    this.desktopAbilityRequest = request;
    return request;
  }

  /** Restore the pinned carrier, preserving the existing Wine root/processes. */
  resumeDesktopHost(): Promise<void> {
    const rootId = this.desktopRootId;
    if (!this.isDesktopMode || rootId <= 0) return Promise.resolve();
    if (this.usesEmbeddedDesktopHost()) {
      AppStorage.setOrCreate('desktopEnterFullscreen', true);
      return Promise.resolve();
    }
    return this.requestDesktopAbility(rootId, true);
  }

  openDesktopWindow(): void {
    // Ensure the initial carrier only; foreground restoration uses resumeDesktopHost().
    this.startDesktopAbility(this.desktopRootId);
  }

  /**
   * 浮窗模式: 收回桌面窗口 (控制栏 home 按钮)。关闭 DesktopAbility 窗口但
   * 不杀 root (DesktopAbility.onDestroy 保留引擎会话), Index 小浮窗重现。
   */
  closeDesktopWindow(): void {
    if (this.desktopAbilityCtx) {
      this.desktopAbilityCtx.terminateSelf().catch((err: Error) => {
        hilog.warn(DOMAIN, TAG, '[MW] closeDesktopWindow terminateSelf failed: %{public}s',
          JSON.stringify(err));
      });
    } else {
      hilog.warn(DOMAIN, TAG, '[MW] closeDesktopWindow: no desktop ctx');
    }
  }

  /** PC 虚拟桌面 hover 菜单: 最小化桌面窗口 (经 DesktopAbility ctx 取主窗口)。 */
  async minimizeDesktopWindow(): Promise<void> {
    if (!this.desktopAbilityCtx) {
      hilog.warn(DOMAIN, TAG, '[MW] minimizeDesktopWindow: no desktop ctx');
      return;
    }
    try {
      const win = await window.getLastWindow(this.desktopAbilityCtx);
      if (win) {
        await win.minimize();
        hilog.info(DOMAIN, TAG, '[MW] minimizeDesktopWindow OK');
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] minimizeDesktopWindow failed: %{public}s', JSON.stringify(e));
    }
  }

  /** PC 虚拟桌面: 先 EXIT_IMMERSIVE 再 recover，标题栏才能回来。 */
  async recoverDesktopWindow(): Promise<void> {
    if (!this.desktopAbilityCtx) {
      hilog.warn(DOMAIN, TAG, '[MW] recoverDesktopWindow: no desktop ctx');
      return;
    }
    try {
      const win = await window.getLastWindow(this.desktopAbilityCtx);
      if (win) {
        AppStorage.setOrCreate('vdRestoring', true);
        try { await this.exitImmersiveFullscreen(win, true, 0); }
        finally { AppStorage.setOrCreate('vdRestoring', false); }
        await this.applyProportionalFloatingBounds(win);
        AppStorage.setOrCreate('vdImmersive', false);
        hilog.info(DOMAIN, TAG, '[MW] recoverDesktopWindow OK');
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] recoverDesktopWindow failed: %{public}s', JSON.stringify(e));
    }
  }

  /**
   * PC 虚拟桌面窗口模式固定分辨率适配：
   * Wine 虚拟桌面按屏幕原生比例固定分辨率运行，窗口按约 80% 屏高居中对齐精确内容比例
   * （去除黑边），并锁定内容宽高比与拖拽改尺寸，避免拉歪或缩小后文字发虚。
   */
  async applyProportionalFloatingBounds(win: window.Window): Promise<void> {
    try {
      const d = this.getWineLaunchDisplay();
      if (!d || d.width <= 0 || d.height <= 0) return;
      const density = Math.max(1, d.densityPixels || 1);
      let decorPx = Math.round(37 * density);
      try {
        const decorVp = win.getWindowDecorHeight();
        if (decorVp >= 24 && decorVp <= 120) decorPx = Math.round(decorVp * density);
      } catch (_) {}
      const dockReservePx = Math.round(72 * density);
      const maxWindowH = Math.max(480, d.height - dockReservePx - Math.round(24 * density));
      const maxWindowW = Math.max(640, d.width - Math.round(48 * density));
      const aspect = d.width / d.height;
      let contentH = Math.min(Math.round(d.height * 0.80), Math.max(360, maxWindowH - decorPx));
      let contentW = Math.round(contentH * aspect);
      if (contentW > maxWindowW) {
        contentW = maxWindowW;
        contentH = Math.max(360, Math.round(contentW / aspect));
      }
      const winW = Math.max(640, contentW);
      const winH = Math.max(480, contentH + decorPx);
      const left = Math.max(0, Math.round((d.width - winW) / 2));
      const top = Math.max(0, Math.round((d.height - dockReservePx - winH) / 2));
      await win.resize(winW, winH);
      await win.moveWindowTo(left, top);
      let aspectLocked = false;
      try {
        await win.setContentAspectRatio(aspect, false, false);
        aspectLocked = true;
      } catch (err) {
        hilog.warn(DOMAIN, TAG, '[MW] setContentAspectRatio skipped: %{public}s', JSON.stringify(err));
      }
      let dragResizeLocked = false;
      try {
        await win.setResizeByDragEnabled(false);
        dragResizeLocked = true;
      } catch (err) {
        hilog.warn(DOMAIN, TAG, '[MW] setResizeByDragEnabled(false) skipped: %{public}s', JSON.stringify(err));
      }
      hilog.info(DOMAIN, TAG,
        '[MW] floating desktop sized %{public}dx%{public}d (content=%{public}dx%{public}d decor=%{public}d aspect=%{public}s aspectLock=%{public}s dragLock=%{public}s) at (%{public}d,%{public}d)',
        winW, winH, contentW, contentH, decorPx, aspect.toFixed(4),
        aspectLocked ? 'yes' : 'no', dragResizeLocked ? 'yes' : 'no', left, top);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] applyProportionalFloatingBounds skipped: %{public}s', JSON.stringify(e));
    }
  }

  /** PC 虚拟桌面 hover 菜单: 全屏 → 等比舒适浮窗 (进入可缩放窗口模式)。 */
  async restoreDesktopWindow(): Promise<void> {
    if (!this.desktopAbilityCtx) {
      hilog.warn(DOMAIN, TAG, '[MW] restoreDesktopWindow: no desktop ctx');
      return;
    }
    try {
      const win = await window.getLastWindow(this.desktopAbilityCtx);
      if (win) {
        await this.exitImmersiveFullscreen(win, false, 0);
        await this.applyProportionalFloatingBounds(win);
        AppStorage.setOrCreate('vdImmersive', false);
        hilog.info(DOMAIN, TAG, '[MW] restoreDesktopWindow OK');
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] restoreDesktopWindow failed: %{public}s', JSON.stringify(e));
    }
  }

  isDesktopAbilityRunning(rootId: number): boolean {
    return this.desktopAbilityRunning && this.desktopAbilityRootId === rootId;
  }

  isDesktopAbilityForeground(rootId: number): boolean {
    return this.desktopAbilityForeground && this.desktopAbilityRootId === rootId;
  }

  markDesktopAbilityForeground(rootId: number): void {
    if (rootId <= 0) return;
    this.desktopAbilityRootId = rootId;
    this.desktopAbilityRunning = true;
    this.desktopAbilityForeground = true;
    this.desktopWindowFocused = true;
    // Lifecycle confirmation supersedes an OS request still awaiting completion.
    this.desktopAbilityRequest = null;
    HostWindowTasks.getInstance().markDesktopForeground();
    hilog.info(DOMAIN, TAG, '[MW] DesktopAbility foreground for root #%{public}d', rootId);
    // 完整桌面窗口前台: 若 wine 已相对模式, 从悬浮禁止隐藏重算为允许隐藏
    this.applyPointerVisibility();
  }

  markDesktopAbilityBackground(rootId: number): void {
    if (this.desktopAbilityRootId !== rootId) return;
    this.desktopAbilityForeground = false;
    this.noteDesktopWindowFocus(false);
    hilog.info(DOMAIN, TAG, '[MW] DesktopAbility background for root #%{public}d', rootId);
    // 回到悬浮/后台: 即使 wine 相对模式仍存活也禁止隐藏 → 恢复系统光标
    this.applyPointerVisibility();
  }

  markDesktopAbilityStopped(rootId: number): void {
    if (this.desktopAbilityRootId !== rootId) return;
    this.desktopAbilityRunning = false;
    this.desktopAbilityForeground = false;
    this.desktopWindowFocused = false;
    this.desktopAbilityRequest = null;
    // 浮窗模式: 桌面窗口关闭/缩小 → Index 小浮窗重现 (AppStorage 驱动 @StorageProp)
    AppStorage.setOrCreate('desktopWindowActive', false);
    hilog.info(DOMAIN, TAG, '[MW] DesktopAbility stopped for root #%{public}d', rootId);
    this.applyPointerVisibility();
  }

  getDesktopRootId(): number { return this.desktopRootId; }

  /** 浮窗模式: 同步桌面启动器/悬浮窗可见性 (DesktopLayer.onSurfaceChanged 门控)。 */
  setDesktopLauncherVisible(visible: boolean): void {
    this.desktopLauncherVisible = visible;
    hilog.info(DOMAIN, TAG, '[MW] setDesktopLauncherVisible=%{public}s',
      visible ? 'true' : 'false');
    // Pad 悬浮↔完整桌面切换: 光标隐藏意图可能因形态翻转而改变
    this.applyPointerVisibility();
  }

  setFloatingLayoutAnimating(animating: boolean): void {
    this.floatingLayoutAnimating = animating;
    hilog.info(DOMAIN, TAG, '[MW] setFloatingLayoutAnimating=%{public}s',
      animating ? 'true' : 'false');
  }

  private shouldNotifyDesktopToplevelResize(forceToplevelResize: boolean): boolean {
    if (forceToplevelResize) return true;
    if (AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode !==
      DesktopWindowMode.FLOATING) {
      return true;
    }
    return false;
  }

  // InputKit visibility is process-wide. Restrict it to active game hosts.
  private canHideCursor(fromToplevel: number, drawn: boolean = false): boolean {
    if (fromToplevel <= 0 || this.destroyed.has(fromToplevel)) return false;
    if (!this.desktopOwns(fromToplevel)) {
      return this.isPointerWindowFocused(fromToplevel);
    }
    if (this.desktopAbilityRunning || DeviceCapabilityPolicy.usesManagedWineWindows()) {
      if (!this.desktopAbilityForeground || !this.desktopWindowFocused) return false;
    } else if (this.desktopLauncherVisible || !this.entryPointerHostForeground || !this.entryPointerHostFocused) {
      return false;
    }
    return drawn || fromToplevel !== this.desktopRootId;
  }

  private onPointerCursor(active: boolean, fromToplevel: number, relative: boolean, drawn: boolean): void {
    if (drawn) {
      if (active) {
        this.clearDrawnCursorRelease();
        this.cursorDrawnToplevel = fromToplevel;
      } else if (this.cursorDrawnToplevel === fromToplevel) {
        this.clearDrawnCursorRelease();
        if (this.canHideCursor(fromToplevel, true)) {
          // Avoid synchronous PtrVis SHOW/HIDE thrashing when moving across
          // adjacent Wine surfaces inside the same focused host window.
          this.cursorDrawnReleaseTimer = setTimeout((): void => {
            this.cursorDrawnReleaseTimer = -1;
            if (this.cursorDrawnToplevel === fromToplevel) {
              this.cursorDrawnToplevel = 0;
              this.applyPointerVisibility();
            }
          }, CURSOR_DRAWN_RELEASE_MS) as number;
          return;
        }
        this.cursorDrawnToplevel = 0;
      }
    } else if (relative) {
      this.pointerLockToplevel = active ? fromToplevel : 0;
    } else if (active && this.cursorHiddenToplevel !== fromToplevel) {
      this.clearExplicitCursorHide();
      this.cursorHiddenToplevel = fromToplevel;
      // Some absolute-pointer clients replace a null cursor within one frame.
      // Wait for a lasting hide before changing the process-wide host cursor.
      this.cursorHideTimer = setTimeout((): void => {
        this.cursorHideTimer = -1;
        this.applyPointerVisibility();
      }, CURSOR_HIDE_SETTLE_MS) as number;
    } else if (!active && this.cursorHiddenToplevel === fromToplevel) {
      this.clearExplicitCursorHide();
    }
    this.applyPointerVisibility();
  }

  private clearExplicitCursorHide(): void {
    this.cursorHiddenToplevel = 0;
    if (this.cursorHideTimer !== -1) {
      clearTimeout(this.cursorHideTimer);
      this.cursorHideTimer = -1;
    }
  }

  private clearDrawnCursorRelease(): void {
    if (this.cursorDrawnReleaseTimer !== -1) {
      clearTimeout(this.cursorDrawnReleaseTimer);
      this.cursorDrawnReleaseTimer = -1;
    }
  }

  setGamePointerPanelOpen(open: boolean): void {
    this.gamePointerPanelOpen = open;
    this.applyPointerVisibility();
  }

  setHostCursorMode(mode: HostCursorMode, persist: boolean = true): void {
    const normalized = normalizeHostCursorMode(mode);
    this.hostCursorMode = normalized;
    AppStorage.setOrCreate('vpp.hostCursorMode', normalized);
    this.applyPointerVisibility();
    if (persist) {
      void AppSettingsStore.getInstance().setHostCursorMode(normalized).catch((): void => {});
    }
  }

  setHostCursorMenuOpen(open: boolean): void {
    this.hostCursorMenuOpen = open;
    this.applyPointerVisibility();
  }

  setEntryPointerHostForeground(foreground: boolean): void {
    this.entryPointerHostForeground = foreground;
    this.setEntryPointerHostFocused(foreground);
  }

  private clearPointerLockFor(id: number): void {
    this.inactivePointerWindows.delete(id);
    if (this.pointerLockToplevel === id) this.pointerLockToplevel = 0;
    if (this.cursorDrawnToplevel === id) {
      this.clearDrawnCursorRelease();
      this.cursorDrawnToplevel = 0;
    }
    if (this.cursorHiddenToplevel === id) this.clearExplicitCursorHide();
    this.applyPointerVisibility();
  }

  private applyPointerVisibility(): void {
    const explicitlyHidden = this.cursorHideTimer === -1 && this.canHideCursor(this.cursorHiddenToplevel);
    let activeHost = this.canHideCursor(this.desktopRootId, true);
    this.foregroundAbilities.forEach((id: number): void => {
      activeHost = activeHost || this.canHideCursor(id, true);
    });
    if (!activeHost) {
      this.clearDrawnCursorRelease();
    }
    const blockCapture = this.hostCursorMenuOpen || this.gamePointerPanelOpen || !activeHost;
    const forceHostCursor = this.hostCursorMode === 'show' || blockCapture;
    if (forceHostCursor !== this.nativeHostCursorForcedVisible || blockCapture !== this.nativeCaptureBlocked) {
      try {
        testNapi.setHostCursorForcedVisible(forceHostCursor, blockCapture);
        this.nativeHostCursorForcedVisible = forceHostCursor;
        this.nativeCaptureBlocked = blockCapture;
      } catch (_) {}
    }
    const captured = this.canHideCursor(this.pointerLockToplevel);
    const automaticHide = explicitlyHidden ||
      this.canHideCursor(this.cursorDrawnToplevel, true);
    const shouldHide = !this.gamePointerPanelOpen && !this.hostCursorMenuOpen &&
      (captured || (this.hostCursorMode === 'hide' ? activeHost : this.hostCursorMode === 'auto' && automaticHide));
    if (shouldHide === this.effectiveHidden) return;
    try {
      pointer.setPointerVisibleSync(!shouldHide);
      this.effectiveHidden = shouldHide;
      hilog.info(DOMAIN, TAG, '[MW]PtrVis → %{public}s (relative=%{public}d explicit=%{public}d drawn=%{public}d hostActive=%{public}d)',
        shouldHide ? 'HIDE' : 'SHOW', this.pointerLockToplevel, this.cursorHiddenToplevel,
        this.cursorDrawnToplevel, activeHost ? 1 : 0);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[MW] setPointerVisible failed: %{public}s', JSON.stringify(e));
    }
  }

  registerDesktopAbility(ctx: common.UIAbilityContext, toggleFullscreen: () => void): void {
    hilog.info(DOMAIN, TAG, '[MW] registerDesktopAbility');
    this.desktopAbilityCtx = ctx;
    this.desktopFullscreenToggle = toggleFullscreen;
  }

  unregisterDesktopAbility(): void {
    hilog.info(DOMAIN, TAG, '[MW] unregisterDesktopAbility');
    this.desktopAbilityCtx = null;
    this.desktopFullscreenToggle = null;
  }

  toggleDesktopFullscreen(): void {
    this.desktopFullscreenToggle?.();
  }
  /** 与 native 启动路径相同的 Wine 逻辑尺寸，用于重建 explorer desktop shell。 */
  getDesktopShellArgument(): string {
    try {
      const currentDisplay = display.getDefaultDisplaySync();
      const effectiveScale = this.displayScale * this.scaleBoost;
      const width = Math.max(1, Math.round(currentDisplay.width / effectiveScale));
      const height = Math.max(1, Math.round(currentDisplay.height / effectiveScale));
      return '/desktop=shell,' + width + 'x' + height;
    } catch (_) {
      return '/desktop=shell,1280x720';
    }
  }
}
