import { WineImeCoordinator } from '../service/WineImeCoordinator';
import { AppReviewService } from '../service/AppReviewService';
import { X11ClipboardService } from '../service/X11ClipboardService';
import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '../service/LogService';
import { window } from '@kit.ArkUI';
import testNapi from 'libentry.so';
import { WineWindowManager } from '../service/WineWindowManager';
import { PopupWindowManager } from '../service/PopupWindowManager';
import { AppSettingsStore } from '../service/AppSettingsStore';
import { DeviceCapabilityPolicy } from '../common/DeviceCapabilityPolicy';
import { InputRouter } from '../service/InputRouter';
import { InputDispatcher } from '../service/InputDispatcher';
import { GamepadManager } from '../service/GamepadManager';

const DOMAIN = 0x0000;
const TAG = 'WWA';

export default class WineWindowAbility extends UIAbility {
  private toplevelId: number = 0;
  private initialWidth: number = 0;
  private initialHeight: number = 0;
  private cleanedUp: boolean = false;
  private mainWindow: window.Window | null = null;
  private stage: window.WindowStage | null = null;
  private foreground: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      DeviceCapabilityPolicy.startPcModeMonitoring(this.context);
      const params = want.parameters ?? {};
      this.toplevelId = Number(params.toplevelId) || 0;
      this.initialWidth = Number(params.w);
      this.initialHeight = Number(params.h);
      const title = params.title as string ?? '';

      hilog.info(DOMAIN, TAG, '[WWA]  onCreate: tl=%{public}d title="%{public}s" launchReason=%{public}d params=%{public}s',
        this.toplevelId, title, launchParam.launchReason, JSON.stringify(params));

      if (this.toplevelId === 0) {
        hilog.error(DOMAIN, TAG, '[WWA] ERR no toplevelId, terminating self');
        this.context.terminateSelf();
        return;
      }

      // 检查是否在启动期间已经被销毁
      if (WineWindowManager.getInstance().isDestroyed(this.toplevelId)) {
        hilog.warn(DOMAIN, TAG, '[WWA] ERR #%{public}d already destroyed, terminating self', this.toplevelId);
        this.context.terminateSelf();
        return;
      }

      // 注册 context (供 WineWindowManager 调 terminateSelf)
      WineWindowManager.getInstance().registerAbility(this.toplevelId, this.context);

      hilog.info(DOMAIN, TAG, '[WWA] onCreate OK tl=%{public}d', this.toplevelId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[WWA] ERR onCreate EXCEPTION tl=%{public}d: %{public}s',
        this.toplevelId, JSON.stringify(e));
    }
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const id = Number(want.parameters?.toplevelId);
    if (id !== this.toplevelId || this.cleanedUp || WineWindowManager.getInstance().isDestroyed(id)) return;
    // AMS restores and foregrounds the specified instance. Do not call
    // Window.restore() here: Edge rejects it, and activating X again would
    // echo a restored event back into startAbility.
    hilog.info(DOMAIN, TAG, '[WWA] onNewWant reuse tl=%{public}d', this.toplevelId);
  }

  async onWindowStageCreate(windowStage: window.WindowStage): Promise<void> {
    this.stage = windowStage;
    hilog.info(DOMAIN, TAG, '[WWA]  onWindowStageCreate tl=%{public}d cleanedUp=%{public}s',
      this.toplevelId, this.cleanedUp ? 'yes' : 'no');

    // 检查是否已清理
    if (this.cleanedUp) {
      hilog.warn(DOMAIN, TAG, '[WWA] ERR #%{public}d already cleaned up, skipping onWindowStageCreate', this.toplevelId);
      return;
    }

    try {
      // Renderer identity is passed to loadContent in a scene-local storage below.
      hilog.info(DOMAIN, TAG, '[WWA] -> LocalStorage window identity(%{public}d)', this.toplevelId);

      let mainWindow = windowStage.getMainWindowSync();
      hilog.info(DOMAIN, TAG, '[WWA] mainWindow=%{public}s', mainWindow ? 'ok' : 'NULL');

      if (!mainWindow) {
        hilog.error(DOMAIN, TAG, '[WWA] ERR #%{public}d getMainWindowSync returned NULL!', this.toplevelId);
        return;
      }

      const manager = WineWindowManager.getInstance();
      await manager.prepareIndependentWindow(this.toplevelId, mainWindow, this.initialWidth, this.initialHeight);
      if (this.cleanedUp || this.stage !== windowStage || manager.isDestroyed(this.toplevelId)) return;

      // 注册 Window 引用
      WineWindowManager.getInstance().registerWindow(this.toplevelId, mainWindow);
      this.mainWindow = mainWindow;
      if (this.foreground) manager.setWineDisplayWindow(mainWindow);
      WineImeCoordinator.getInstance().observeWindow(this.toplevelId, mainWindow, true);
      if (this.foreground) WineImeCoordinator.getInstance().foreground(this.toplevelId, mainWindow, true);
      this.applyKeepScreenOn(mainWindow);
      testNapi.registerHostWindow(mainWindow.getWindowProperties().id);
      // 注册 WindowStage 引用 (popup 子窗口创建入口)
      WineWindowManager.getInstance().registerWindowStage(this.toplevelId, windowStage);

      // 父窗口移动/缩放 → 重新定位其 popup 子窗口
      mainWindow.on('windowRectChange', (change: window.RectChangeOptions) => {
        WineWindowManager.getInstance().onHostWindowRectChange(this.toplevelId, change);
        const mgr = WineWindowManager.getInstance();
        PopupWindowManager.getInstance().repositionPopups(
          this.toplevelId, mainWindow, mgr.getEffectiveScale());
      });

      // 应用 pending 事件
      WineWindowManager.getInstance().flushPendingEvents(this.toplevelId);

      // 禁止 OHOS 标题栏双击最大化 (与 Wine 内置最大化冲突),
      // 仍可通过 win.maximize() 程序调用最大化 (Wine 按钮)
      mainWindow.on('windowStatusChange', (statusType: number) => {
        hilog.info(DOMAIN, TAG, '[WWA] #%{public}d windowStatusChange status=%{public}d',
          this.toplevelId, statusType);
      });

      // 监听窗口事件 (关闭 / 最小化 / 恢复等)
      mainWindow.on('windowEvent', (eventType: number) => {
        hilog.info(DOMAIN, TAG, '[WWA] #%{public}d windowEvent type=%{public}d', this.toplevelId, eventType);
        if (eventType === window.WindowEventType.WINDOW_DESTROYED) {
          hilog.info(DOMAIN, TAG, '[WWA] #%{public}d  WINDOW_DESTROYED (user closed)', this.toplevelId);
          this.cleanup();
        } else if (eventType === window.WindowEventType.WINDOW_SHOWN) {

          WineWindowManager.getInstance().refreshPointerWindowFocus(this.toplevelId, mainWindow);
          hilog.info(DOMAIN, TAG, '[WWA] #%{public}d  WINDOW_SHOWN → resume input', this.toplevelId);
          try { testNapi.setToplevelVisible(this.toplevelId, true); } catch (_) {}
        } else if (eventType === window.WindowEventType.WINDOW_ACTIVE ||
          eventType === window.WindowEventType.WINDOW_INACTIVE) {
          const active = eventType === window.WindowEventType.WINDOW_ACTIVE;
          WineWindowManager.getInstance().notePointerWindowFocus(this.toplevelId, active);
          if (active) {
            try { testNapi.setToplevelVisible(this.toplevelId, true); } catch (_) {}
          } else {
            GamepadManager.getInstance().releaseAll();
            InputDispatcher.getInstance().releaseAll('wine-window-inactive');
            InputRouter.getInstance().releaseWindowSource(this.toplevelId, 'physical');
          }
        } else if (eventType === window.WindowEventType.WINDOW_HIDDEN) {
          // 2in1 融合: 失焦也会 HIDDEN, surface 仍可呈现。只关输入, 不停 GPU
          // (停渲染会出现任务栏两个图标、切过去黑屏)。对齐 master/main-ui。
          hilog.info(DOMAIN, TAG, '[WWA] #%{public}d  WINDOW_HIDDEN → suppress input', this.toplevelId);
          WineWindowManager.getInstance().notePointerWindowFocus(this.toplevelId, false);
          try { testNapi.setToplevelVisible(this.toplevelId, false); } catch (_) {}
        }
      });

      hilog.info(DOMAIN, TAG, '[WWA] -> loadContent pages/WineWindow...');
      const storage = new LocalStorage();
      storage.setOrCreate('wineToplevelId', this.toplevelId);
      windowStage.loadContent('pages/WineWindow', storage, (err) => {
        if (err.code) {
          hilog.error(DOMAIN, TAG, '[WWA] ERR #%{public}d loadContent FAILED: %{public}s',
            this.toplevelId, JSON.stringify(err));
          return;
        }
        hilog.info(DOMAIN, TAG, '[WWA] loadContent OK tl=%{public}d', this.toplevelId);
        //  窗口装饰配置 -- 必须在 loadContent 之后调用
        try {
          const mw = windowStage.getMainWindowSync();
          if (mw) {
            mw.setWindowTitleButtonVisible(false, false, false);
            mw.setWindowDecorVisible(false);
            mw.setWindowDecorHeight(40);
            // 禁止 OHOS 标题栏双击最大化 (与 Wine 内置最大化冲突),
            // maximize() 程序调用不受影响
            try { mw.setWindowTitleMoveEnabled(false); } catch (_) {}
            try { mw.setWindowBackgroundColor('#FF000000'); } catch (_) {}
            hilog.info(DOMAIN, TAG, '[WWA] window decor config OK');
          }
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '[WWA] window decor config failed: %{public}s', JSON.stringify(e));
        }
        //  loadContent 后窗口装饰已就绪, 可获取标题栏高度
        WineWindowManager.getInstance().onAfterLoadContent(this.toplevelId);
      });

      hilog.info(DOMAIN, TAG, '[WWA] onWindowStageCreate OK tl=%{public}d', this.toplevelId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[WWA] ERR onWindowStageCreate EXCEPTION tl=%{public}d: %{public}s',
        this.toplevelId, JSON.stringify(e));
    }
  }

  onWindowStageDestroy(): void {
    if (this.mainWindow) WineWindowManager.getInstance().clearWineDisplayWindow(this.mainWindow);
    this.mainWindow = null;
    this.stage = null;
  }

  onForeground(): void {
    AppReviewService.foreground(this.context);
    X11ClipboardService.foreground(this.context);
    this.foreground = true;
    if (this.mainWindow) WineWindowManager.getInstance().setWineDisplayWindow(this.mainWindow);
    if (this.mainWindow) WineImeCoordinator.getInstance().foreground(this.toplevelId, this.mainWindow, true);

    if (this.mainWindow) WineWindowManager.getInstance().refreshPointerWindowFocus(this.toplevelId, this.mainWindow);
    WineWindowManager.getInstance().noteAbilityForeground(this.toplevelId, true);
    hilog.info(DOMAIN, TAG, '[WWA] onForeground tl=%{public}d', this.toplevelId);
    try { testNapi.setToplevelVisible(this.toplevelId, true); } catch (_) {}
  }

  onBackground(): void {
    AppReviewService.background(this.context);
    X11ClipboardService.background(this.context);
    this.foreground = false;
    WineWindowManager.getInstance().notePointerWindowFocus(this.toplevelId, false);
    WineWindowManager.getInstance().noteAbilityForeground(this.toplevelId, false);
    WineImeCoordinator.getInstance().background(this.mainWindow);
    hilog.info(DOMAIN, TAG, '[WWA] onBackground tl=%{public}d', this.toplevelId);
    // 与 master 相同: 融合 Ability 失焦不等于 surface 不可呈现, 不停渲染。
    try { testNapi.setToplevelVisible(this.toplevelId, false); } catch (_) {}
  }

  onDestroy(): void {
    AppReviewService.background(this.context);
    DeviceCapabilityPolicy.stopPcModeMonitoring(this.context);
    hilog.info(DOMAIN, TAG, '[WWA]  onDestroy tl=%{public}d (cleanedUp=%{public}s)',
      this.toplevelId, this.cleanedUp ? 'yes' : 'no');
    try {
      if (!this.cleanedUp) {
        this.cleanup();
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[WWA] ERR onDestroy EXCEPTION tl=%{public}d: %{public}s',
        this.toplevelId, JSON.stringify(e));
    }
    hilog.info(DOMAIN, TAG, '[WWA] onDestroy OK tl=%{public}d', this.toplevelId);
  }

  private cleanup(): void {
    if (this.cleanedUp) {
      hilog.warn(DOMAIN, TAG, '[WWA] cleanup tl=%{public}d: already cleaned, skip', this.toplevelId);
      return;
    }
    this.cleanedUp = true;
    if (this.mainWindow) WineWindowManager.getInstance().clearWineDisplayWindow(this.mainWindow);
    WineImeCoordinator.getInstance().unobserveWindow(this.mainWindow);
    hilog.info(DOMAIN, TAG, '[WWA]  cleanup tl=%{public}d START: sendToplevelClose -> destroyToplevel -> unregisterAbility',
      this.toplevelId);
    try {
      if (this.mainWindow) {
        this.mainWindow.setWindowKeepScreenOn(false).catch(() => {});
      }
      testNapi.sendToplevelClose(this.toplevelId);
      hilog.info(DOMAIN, TAG, '[WWA] cleanup tl=%{public}d: sendToplevelClose done', this.toplevelId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[WWA] ERR cleanup sendToplevelClose EXCEPTION tl=%{public}d: %{public}s',
        this.toplevelId, JSON.stringify(e));
    }
    try {
      testNapi.destroyToplevel(this.toplevelId);
      hilog.info(DOMAIN, TAG, '[WWA] cleanup tl=%{public}d: destroyToplevel done', this.toplevelId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[WWA] ERR cleanup destroyToplevel EXCEPTION tl=%{public}d: %{public}s',
        this.toplevelId, JSON.stringify(e));
    }
    try {
      WineWindowManager.getInstance().unregisterAbility(this.toplevelId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[WWA] ERR cleanup unregisterAbility EXCEPTION tl=%{public}d: %{public}s',
        this.toplevelId, JSON.stringify(e));
    }
    hilog.info(DOMAIN, TAG, '[WWA] cleanup tl=%{public}d DONE', this.toplevelId);
  }

  /** 游戏窗口打开期间按全局设置保持屏幕常亮。 */
  private applyKeepScreenOn(target: window.Window): void {
    try {
      const keepScreenOn = AppSettingsStore.getInstance().getGlobalSettings().keepScreenOn;
      target.setWindowKeepScreenOn(keepScreenOn).catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, '[WWA] setWindowKeepScreenOn(%{public}s) failed: %{public}s',
          keepScreenOn ? 'on' : 'off', JSON.stringify(error));
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[WWA] applyKeepScreenOn ERR: %{public}s', JSON.stringify(e));
    }
  }
}
