import { WineImeCoordinator } from '../service/WineImeCoordinator';
import { AppReviewService } from '../service/AppReviewService';
import { X11ClipboardService } from '../service/X11ClipboardService';
import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '../service/LogService';
import { window } from '@kit.ArkUI';
import testNapi from 'libentry.so';
import { BusinessError } from '@kit.BasicServicesKit';
import { WineWindowManager } from '../service/WineWindowManager';
import { GamepadManager } from '../service/GamepadManager';
import { InputRouter } from '../service/InputRouter';
import { InputDispatcher } from '../service/InputDispatcher';
import { InputOverlayWindowCoordinator } from '../service/InputOverlayWindowCoordinator';
import { AppSettingsStore } from '../service/AppSettingsStore';
import { DesktopWindowMode, DisplayMode, ScreenOrientationSetting } from '../model/AppModels';
import { EngineState } from '../model/AppModels';
import { WineEngineService } from '../service/WineEngineService';
import { DeviceCapabilityPolicy } from '../common/DeviceCapabilityPolicy';

const DOMAIN = 0x0000;
const TAG = 'DWA';

export default class DesktopAbility extends UIAbility {
  private toplevelId: number = 0;
  private stage: window.WindowStage | null = null;
  private mainWindow: window.Window | null = null;
  private foreground: boolean = false;
  private windowActive: boolean = false;
  private windowEventCallback: ((eventType: number) => void) | null = null;
  private windowSizeCallback: ((size: window.Size) => void) | null = null;
  private windowResizeGeneration: number = 0;
  private desktopOrientation: ScreenOrientationSetting = ScreenOrientationSetting.SENSOR_LANDSCAPE;
  private lastAppliedWindowMode: string = '';
  private fullscreenRequestPending: boolean = false;
  private vdStatusAttached: boolean = false;
  private floatingBoundsApplied: boolean = false;
  private pcModeListener: () => void = () => {
    if (!this.mainWindow || !this.lastAppliedWindowMode) return;
    WineWindowManager.getInstance().refreshManagedDisplay();
    void this.applyDesktopWindowMode(this.mainWindow).then((): void => {
      if (this.foreground && this.windowActive) this.attachInputOverlay();
    }).catch((error: Error) => {
      hilog.warn(DOMAIN, TAG, 'PC mode window update failed: %{public}s', JSON.stringify(error));
    });
  };

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      DeviceCapabilityPolicy.startPcModeMonitoring(this.context);
      DeviceCapabilityPolicy.addPcModeListener(this.pcModeListener);
      const params = want.parameters ?? {};
      this.toplevelId = Number(params.toplevelId) || 0;
      const requestedOrientation = String(params.desktopOrientation ?? '');
      if (requestedOrientation === ScreenOrientationSetting.LANDSCAPE ||
        requestedOrientation === ScreenOrientationSetting.PORTRAIT ||
        requestedOrientation === ScreenOrientationSetting.SENSOR_LANDSCAPE) {
        this.desktopOrientation = requestedOrientation as ScreenOrientationSetting;
      } else {
        // Ability launches can come from an older caller without the new
        // parameter. Read persisted settings only as a compatibility fallback.
        this.desktopOrientation = AppSettingsStore.getInstance().getGlobalSettings().desktopOrientation
          ?? ScreenOrientationSetting.SENSOR_LANDSCAPE;
      }
      AppStorage.setOrCreate('desktopToplevelId', this.toplevelId);
      WineWindowManager.getInstance().registerDesktopAbility(this.context, (): void => {
        void this.toggleDesktopFullscreen();
      });
      hilog.info(DOMAIN, TAG, '[DWA] onCreate: tl=%{public}d orientation=%{public}s',
        this.toplevelId, this.desktopOrientation);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[DWA] ERR onCreate: %{public}s', JSON.stringify(e));
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.stage = windowStage;
    hilog.info(DOMAIN, TAG, '[DWA] onWindowStageCreate tl=%{public}d', this.toplevelId);
    let initialWindow: window.Window | null = null;
    try {
      initialWindow = windowStage.getMainWindowSync();
      if (initialWindow) {
        this.mainWindow = initialWindow;
        WineWindowManager.getInstance().setWineDisplayWindow(initialWindow);
        // Wait for the orientation transaction before constructing the ArkUI
        // scene. Otherwise the scene and native Wine output are born with the
        // default portrait rectangle and can remain a white, stale surface.
        DeviceCapabilityPolicy.applyDesktopOrientation(initialWindow, this.desktopOrientation, TAG)
          .then(() => this.loadDesktopContent(windowStage))
          .catch((error: Error) => {
            hilog.warn(DOMAIN, TAG, '[DWA] orientation failed, loading content: %{public}s', JSON.stringify(error));
            this.loadDesktopContent(windowStage);
          });
        return;
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[DWA] pre-load window setup failed: %{public}s', JSON.stringify(e));
    }
    this.loadDesktopContent(windowStage);
  }

  private async loadDesktopContent(windowStage: window.WindowStage): Promise<void> {
    windowStage.loadContent('pages/DesktopWindow', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, '[DWA] loadContent FAILED: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, '[DWA] loadContent OK tl=%{public}d', this.toplevelId);

      this.fullscreenRequestPending = false;
      this.vdStatusAttached = false;
      AppStorage.setOrCreate('vdImmersive', false);

      // 沉浸模式: 全屏 + 隐藏状态栏和导航栏
      void this.finishDesktopWindowSetup(windowStage);
    });
  }

  private async finishDesktopWindowSetup(windowStage: window.WindowStage): Promise<void> {
    try {
        const mw = windowStage.getMainWindowSync();
        if (mw) {
          this.mainWindow = mw;
          this.observeDesktopWindowEvents(mw);
          WineImeCoordinator.getInstance().observeWindow(0, mw, true);
          if (this.foreground) WineImeCoordinator.getInstance().foreground(0, mw, true);
          testNapi.registerHostWindow(mw.getWindowProperties().id);
          // The orientation request and the immersive layout are asynchronous.
          // Measuring windowRect before both transactions settle can feed the
          // old portrait rectangle into Wayland and leave a white strip after
          // a landscape launch. Apply the window chrome first, then wait for
          // the final rectangle before the first compositor resize.
          await this.applyDesktopWindowMode(mw);
          await DeviceCapabilityPolicy.waitForRequestedOrientation(mw, this.desktopOrientation, TAG);
          this.applyKeepScreenOn(mw);

          // 输出尺寸以 XComponent surface 为唯一权威 (onSurfaceChanged → 
          // syncOutputSize/notifyToplevelResize)。窗口 rect 在非全屏布局下
          // 仍是完整窗口尺寸, 且不包含底部手势导航区, 用来同步输出会与
          // surface 错配 → 桌面被压缩/白边/触摸错位。
          if (DeviceCapabilityPolicy.usesForkNativeChildProcess()) {
            this.windowSizeCallback = (size: window.Size): void => {
              this.synchronizeDesktopWindow(size.width, size.height);
            };
            mw.on('windowSizeChange', this.windowSizeCallback);
            const initialRect = mw.getWindowProperties().windowRect;
            this.synchronizeDesktopWindow(initialRect.width, initialRect.height);
          }
          mw.on('windowRectChange', () => {
            WineWindowManager.getInstance().refreshManagedDisplay();
            if (this.foreground && this.windowActive) {
              InputOverlayWindowCoordinator.getInstance().syncBounds().catch(() => {});
            }
          });
          if (this.foreground && this.windowActive) {
            this.attachInputOverlay();
          }
        }
      } catch (e) {
        hilog.error(DOMAIN, TAG, '[DWA] immersive ERR: %{public}s', JSON.stringify(e));
      }
  }

  /**
   * Fullscreen stretches the Wine desktop edge-to-edge and hides the system
   * bars; on rounded-screen tablets that clips the start menu. Safe-area mode
   * keeps the window inside the system inset so corners and bars stay visible.
   */
  private async applyDesktopWindowMode(target: window.Window): Promise<void> {
    const mode = AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode
      ?? DesktopWindowMode.FULLSCREEN;
    const requestedMode = this.requestedWindowMode();
    if (this.isPcVirtualDesktop()) {
      try {
        await target.setWindowLayoutFullScreen(false);
        try {
          target.setWindowTitle('Wine 桌面');
        } catch (_) {
        }
        try { target.setWindowDecorVisible(true); } catch (_) {}
        try { target.setWindowTitleButtonVisible(true, true, true); } catch (_) {}
        await Promise.all([
          target.setSpecificSystemBarEnabled('status', false),
          target.setSpecificSystemBarEnabled('navigationIndicator', false)
        ]);
        await target.setWindowBackgroundColor('#000000');
        this.attachVirtualDesktopStatus(target);
        if (this.isPcVirtualDesktop() &&
          (DeviceCapabilityPolicy.isTabletPcMode() || mode === DesktopWindowMode.FULLSCREEN)) {
          await this.requestImmersive(target);
        } else if (AppStorage.get<boolean>('vdImmersive')) {
          await WineWindowManager.getInstance().exitImmersiveFullscreen(target, true);
          await this.ensurePcFloatingWindowConfigured(target);
        } else if (!this.floatingBoundsApplied &&
          typeof target.getWindowStatus === 'function' &&
          target.getWindowStatus() === window.WindowStatusType.FLOATING) {
          await this.ensurePcFloatingWindowConfigured(target);
        }
        hilog.info(DOMAIN, TAG, '[DWA] pc-virtual window mode=%{public}s', mode);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, '[DWA] pc-virtual immersive setup partial: %{public}s',
          JSON.stringify(e));
      }
      this.lastAppliedWindowMode = requestedMode;
      hilog.info(DOMAIN, TAG, '[DWA] pc virtual desktop host configured');
      return;
    }
    AppStorage.setOrCreate('vdImmersive', false);
    this.lastAppliedWindowMode = mode;
    if (mode === DesktopWindowMode.SAFE_AREA) {
      // 切边模式同样隐藏系统标题栏并让桌面铺满: 保留系统栏会把可见区
      // 压到 2560x1430, 而 Wine 桌面按 1280x800 布局 (任务栏在 y=780),
      // 底部 85px (start 栏) 会被切掉, 且内容整体偏移导致鼠标位置错位。
      // 圆角裁剪如需规避, 后续可加小幅内边距 (corner inset), 不再显示系统栏。
      await target.setWindowLayoutFullScreen(true);
      await Promise.all([
        target.setSpecificSystemBarEnabled('status', false),
        target.setSpecificSystemBarEnabled('navigationIndicator', false)
      ]);
      // 系统栏区域保持黑色，避免安全区模式出现白色边条。
      try {
        await target.setWindowBackgroundColor('#000000');
      } catch (_) {
      }
      const rect = target.getWindowProperties().windowRect;
      hilog.info(DOMAIN, TAG,
        '[DWA] safe-area layout applied rect=%{public}dx%{public}d@(%{public}d,%{public}d)',
        rect.width, rect.height, rect.left, rect.top);
    } else {
      await target.setWindowLayoutFullScreen(true);
      await Promise.all([
        target.setSpecificSystemBarEnabled('status', false),
        target.setSpecificSystemBarEnabled('navigationIndicator', false)
      ]);
      try {
        await target.setWindowBackgroundColor('#000000');
      } catch (_) {
      }
      hilog.info(DOMAIN, TAG, '[DWA] desktop window fullscreen layout applied');
    }
  }

  private observeDesktopWindowEvents(target: window.Window): void {
    if (this.windowEventCallback) return;
    this.windowEventCallback = (eventType: number): void => {
      if (eventType === window.WindowEventType.WINDOW_ACTIVE) {
        this.windowActive = true;
        hilog.info(DOMAIN, TAG, '[DWA] windowEvent WINDOW_ACTIVE tl=%{public}d', this.toplevelId);
        WineWindowManager.getInstance().noteDesktopWindowFocus(true);
        if (this.foreground) {
          const rootId = WineWindowManager.getInstance().getDesktopRootId();
          if (rootId > 0) {
            try { testNapi.setToplevelVisible(rootId, true); } catch (_) {}
          }
          this.attachInputOverlay();
        }
      } else if (eventType === window.WindowEventType.WINDOW_INACTIVE ||
        eventType === window.WindowEventType.WINDOW_HIDDEN) {
        this.windowActive = false;
        hilog.info(DOMAIN, TAG, '[DWA] windowEvent %{public}s tl=%{public}d -> release pointer & overlay',
          eventType === window.WindowEventType.WINDOW_INACTIVE ? 'WINDOW_INACTIVE' : 'WINDOW_HIDDEN',
          this.toplevelId);
        WineWindowManager.getInstance().noteDesktopWindowFocus(false);
        GamepadManager.getInstance().releaseAll();
        InputDispatcher.getInstance().releaseAll('desktop-inactive');
        InputRouter.getInstance().releaseAllKeys();
        if (!WineWindowManager.getInstance().isHostCursorMenuOpen()) {
          InputOverlayWindowCoordinator.getInstance().setVisible(false).catch(() => {});
        }
      }
    };
    try {
      target.on('windowEvent', this.windowEventCallback);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[DWA] observe windowEvent failed: %{public}s', JSON.stringify(e));
    }
  }

  onForeground(): void {
    AppReviewService.foreground(this.context);
    X11ClipboardService.foreground(this.context);
    this.foreground = true;
    this.windowActive = true;
    if (this.mainWindow) WineImeCoordinator.getInstance().foreground(0, this.mainWindow, true);
    DeviceCapabilityPolicy.refreshPcMode(this.context);
    if (this.mainWindow) WineWindowManager.getInstance().setWineDisplayWindow(this.mainWindow);
    hilog.info(DOMAIN, TAG, '[DWA] onForeground tl=%{public}d', this.toplevelId);
    const rootId = this.toplevelId || WineWindowManager.getInstance().getDesktopRootId();
    WineWindowManager.getInstance().markDesktopAbilityForeground(rootId);
    InputRouter.getInstance().setActiveToplevel(rootId);
    // 虚拟桌面宿主进后台后 surface 不可呈现, 才暂停 GPU; 回前台再画。
    if (rootId > 0) {
      try { testNapi.setToplevelVisible(rootId, true); } catch (_) {}
      try { testNapi.setRendererPaused(rootId, false); } catch (_) {}
      try { testNapi.refreshRenderer(rootId); } catch (_) {}
    }
    this.attachInputOverlay();
    if (this.mainWindow) {
      this.applyKeepScreenOn(this.mainWindow);
    }
  }

  onNewWant(want: Want): void {
    const newId = Number(want.parameters?.toplevelId) || 0;
    hilog.info(DOMAIN, TAG, '[DWA] onNewWant tl: %{public}d -> %{public}d', this.toplevelId, newId);
    // 无参数的 activate 只是把 singleton Ability 带回前台，不能覆盖已知 root。
    if (newId > 0) {
      this.toplevelId = newId;
      AppStorage.setOrCreate('desktopToplevelId', newId);
    }
    // A settings change while the singleton desktop ability stays alive must
    // still reach the window; re-apply only when the mode actually differs.
    const currentMode = AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode
      ?? DesktopWindowMode.FULLSCREEN;
    AppStorage.setOrCreate('desktopWindowMode', currentMode);
    if (this.requestedWindowMode() !== this.lastAppliedWindowMode && this.mainWindow) {
      this.applyDesktopWindowMode(this.mainWindow).then((): void => {
        if (this.foreground && this.windowActive) this.attachInputOverlay();
      }).catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, '[DWA] re-apply window mode failed: %{public}s', JSON.stringify(error));
      });
    }
    if (this.mainWindow) {
      this.applyKeepScreenOn(this.mainWindow);
    }
    if (this.foreground && this.windowActive) {
      this.attachInputOverlay();
    }
  }

  onBackground(): void {
    AppReviewService.background(this.context);
    X11ClipboardService.background(this.context);
    this.foreground = false;
    this.windowActive = false;
    WineImeCoordinator.getInstance().background(this.mainWindow);
    hilog.info(DOMAIN, TAG, '[DWA] onBackground tl=%{public}d', this.toplevelId);
    WineWindowManager.getInstance().markDesktopAbilityBackground(this.toplevelId);
    GamepadManager.getInstance().releaseAll();
    InputDispatcher.getInstance().releaseAll('desktop-background');
    InputRouter.getInstance().releaseAllKeys();
    InputOverlayWindowCoordinator.getInstance().setVisible(false).catch(() => {});
    // 后台: 桌面窗口 surface 不可呈现, 暂停 GPU, 避免 vsync/swap 阻塞。
    const rootId = WineWindowManager.getInstance().getDesktopRootId();
    if (rootId > 0) {
      try { testNapi.setToplevelVisible(rootId, false); } catch (_) {}
      try { testNapi.setRendererPaused(rootId, true); } catch (_) {}
    }
  }

  onDestroy(): void {
    AppReviewService.background(this.context);
    WineImeCoordinator.getInstance().unobserveWindow(this.mainWindow);
    if (this.mainWindow) WineWindowManager.getInstance().clearWineDisplayWindow(this.mainWindow);
    DeviceCapabilityPolicy.removePcModeListener(this.pcModeListener);
    DeviceCapabilityPolicy.stopPcModeMonitoring(this.context);
    hilog.info(DOMAIN, TAG, '[DWA] onDestroy tl=%{public}d', this.toplevelId);
    try {
      if (this.mainWindow && this.windowSizeCallback) {
        this.mainWindow.off('windowSizeChange', this.windowSizeCallback);
      }
      if (this.mainWindow && this.windowEventCallback) {
        try { this.mainWindow.off('windowEvent', this.windowEventCallback); } catch (_) {}
      }
      this.windowResizeGeneration++;
      this.windowSizeCallback = null;
      this.windowEventCallback = null;
      this.floatingBoundsApplied = false;
      GamepadManager.getInstance().releaseAll();
      InputDispatcher.getInstance().releaseAll('desktop-destroy');
      InputRouter.getInstance().releaseAllKeys();
      WineWindowManager.getInstance().markDesktopAbilityStopped(this.toplevelId);
      WineWindowManager.getInstance().unregisterDesktopAbility();
      AppStorage.setOrCreate('pcDesktopWindowControls', false);
      // 关闭 ArkTS 宿主并不等于关闭 Wine explorer。保留 desktop root 后，
      // 应用库中的“Wine 桌面”卡片可以重新拉起同一会话和渲染 surface。
      WineWindowManager.getInstance().unregisterAbility(this.toplevelId);
      InputOverlayWindowCoordinator.getInstance().detach('desktop-ability-destroy').catch(() => {});
      if (this.mainWindow) {
        this.mainWindow.setWindowKeepScreenOn(false).catch(() => {});
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[DWA] ERR onDestroy: %{public}s', JSON.stringify(e));
    }
  }

  /**
   * 系统窗口状态驱动工具栏全屏图标。
   * WindowStatusType: 1=FULL_SCREEN 2=MAXIMIZE 4=FLOATING。
   */
  private attachVirtualDesktopStatus(target: window.Window): void {
    if (this.vdStatusAttached) return;
    this.vdStatusAttached = true;
    const onStatus = (statusType: number): void => {
      const fullscreen = this.isPcVirtualDesktop() && statusType === window.WindowStatusType.FULL_SCREEN;
      if (fullscreen) {
        // The desktop toolbar provides restore. Keep both screen edges available to Wine.
        try { target.setTitleAndDockHoverShown(false, false).catch(() => {}); } catch (_) {}
      }
      AppStorage.setOrCreate('vdImmersive', fullscreen);
      if (this.foreground && this.windowActive) {
        InputOverlayWindowCoordinator.getInstance().syncBounds().catch(() => {});
      }
      hilog.info(DOMAIN, TAG, '[DWA] windowStatusChange status=%{public}d immersive=%{public}s',
        statusType, fullscreen ? 'yes' : 'no');
    };
    target.on('windowStatusChange', onStatus);
    try { onStatus(target.getWindowStatus()); } catch (_) {}
  }

  private requestedWindowMode(): string {
    const mode = AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode
      ?? DesktopWindowMode.FULLSCREEN;
    if (!DeviceCapabilityPolicy.usesManagedWineWindows()) return mode;
    return 'pc-' + (DeviceCapabilityPolicy.isTabletPcMode() ? DesktopWindowMode.FULLSCREEN : mode);
  }

  private async requestImmersive(target: window.Window): Promise<void> {
    if (this.fullscreenRequestPending || AppStorage.get<boolean>('vdImmersive')) return;
    this.fullscreenRequestPending = true;
    try {
      await WineWindowManager.getInstance().enterImmersiveFullscreen(target);
    } finally {
      this.fullscreenRequestPending = false;
    }
  }

  private isPcVirtualDesktop(): boolean {
    return DeviceCapabilityPolicy.usesManagedWineWindows() && WineWindowManager.getInstance().isDesktopMode;
  }

  private async toggleDesktopFullscreen(): Promise<void> {
    const target = this.mainWindow;
    if (!target || !this.foreground || !this.isPcVirtualDesktop() ||
      !AppStorage.get<boolean>('pcDesktopWindowControls') ||
      AppStorage.get<boolean>('vdRestoring')) return;
    if (!AppStorage.get<boolean>('vdImmersive')) {
      await this.requestImmersive(target);
      return;
    }
    AppStorage.setOrCreate('vdRestoring', true);
    try {
      await WineWindowManager.getInstance().exitImmersiveFullscreen(target, true);
      if (!this.floatingBoundsApplied) {
        await this.ensurePcFloatingWindowConfigured(target);
      }
    } finally {
      AppStorage.setOrCreate('vdRestoring', false);
    }
  }

  private async ensurePcFloatingWindowConfigured(target: window.Window): Promise<void> {
    this.floatingBoundsApplied = true;
    await WineWindowManager.getInstance().applyProportionalFloatingBounds(target);
  }

  /** 桌面打开期间按设置保持屏幕常亮，避免游玩中自动锁屏。 */
  private applyKeepScreenOn(target: window.Window): void {
    try {
      const keepScreenOn = AppSettingsStore.getInstance().getGlobalSettings().keepScreenOn;
      target.setWindowKeepScreenOn(keepScreenOn).catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, '[DWA] setWindowKeepScreenOn(%{public}s) failed: %{public}s',
          keepScreenOn ? 'on' : 'off', JSON.stringify(error));
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[DWA] applyKeepScreenOn ERR: %{public}s', JSON.stringify(e));
    }
  }

  private attachInputOverlay(): void {
    const pcVirtualDesktop = this.isPcVirtualDesktop();
    AppStorage.setOrCreate('pcDesktopWindowControls', pcVirtualDesktop);
    // 独立 Wine 窗口继续由各自的窗口宿主处理输入。
    if (DeviceCapabilityPolicy.usesManagedWineWindows() && !pcVirtualDesktop) {
      InputOverlayWindowCoordinator.getInstance().detach('pc-desktop-uses-physical-input').catch(() => {});
      return;
    }
    if (!this.stage || !this.mainWindow) return;
    if (pcVirtualDesktop && !this.lastAppliedWindowMode.startsWith('pc-')) return;
    const settings = AppSettingsStore.getInstance().getGlobalSettings();
    const rootId = WineWindowManager.getInstance().getDesktopRootId() || this.toplevelId;
    InputOverlayWindowCoordinator.getInstance().attach(
      this.stage, this.mainWindow, 'desktop-' + rootId, DisplayMode.DESKTOP, rootId,
      settings.desktopInputProfileId || 'default', settings.showVirtualControls, settings.controlOpacity,
      settings.virtualInputEnabled,
      true, 'desktop', pcVirtualDesktop).catch(() => {});
  }

  private synchronizeDesktopWindow(width: number, height: number): void {
    if (width <= 0 || height <= 0) return;
    WineWindowManager.getInstance().syncOutputSize(width, height);
    InputOverlayWindowCoordinator.getInstance().syncBounds().catch(() => {});
    const generation = ++this.windowResizeGeneration;
    // Rotation delivers several transient sizes. Re-sample the real window
    // after layout and animation settle so both the Wine root and overlay use
    // the final landscape/portrait rectangle.
    [160, 480].forEach((delay: number): void => {
      setTimeout((): void => {
        if (generation !== this.windowResizeGeneration || !this.mainWindow) return;
        const rect = this.mainWindow.getWindowProperties().windowRect;
        WineWindowManager.getInstance().syncOutputSize(rect.width, rect.height);
        InputOverlayWindowCoordinator.getInstance().syncBounds().catch(() => {});
      }, delay);
    });
  }
}
