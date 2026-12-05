import { SteamClientAction } from '../model/SteamClientModels';
import { SteamLocalService } from '../steam/SteamLocalService';
import { AppCatalogService } from './AppCatalogService';
import { AppSettingsStore } from './AppSettingsStore';
import { AppSessionService, SteamWindowWaitOptions } from './AppSessionService';
import { HostWindowTasks } from './HostWindowTasks';
import { DeckLaunchFeedbackService } from './DeckLaunchFeedbackService';
import { WineEngineService } from './WineEngineService';
import { WineWindowManager } from './WineWindowManager';

const STARTUP_HINT = '首次启动或更新可能较慢，请耐心等待。';
const COLD_WINE_STARTUP_HINT = '首次使用正在初始化 Wine 环境（约 1~3 分钟），完成后会自动启动 Steam，后续启动会明显加快。';
const COLD_STEAM_POST_WINE_HINT = 'Wine 已初始化完成，首次加载 Steam 客户端界面较慢，请耐心等待。';
const SLOW_STARTUP_HINT = 'Steam 首次启动或自更新可能需要更久。你可继续等待，或前往桌面查看 Steam 状态；若长时间无进展请检查网络。';

/** Both launcher skins share the Windows client and its existing session owner. */
export class SteamClientService {
  private static instance: SteamClientService | null = null;
  private opening: boolean = false;
  static getInstance(): SteamClientService {
    if (!SteamClientService.instance) SteamClientService.instance = new SteamClientService();
    return SteamClientService.instance;
  }
  installed(): boolean { return SteamLocalService.getInstance().isInstalled(); }
  isRunning(): boolean { return SteamLocalService.getInstance().hasRunningProcesses(); }
  assertCanOpen(): void {
    const windows = SteamLocalService.getInstance();
    if (windows.isImporting()) throw new Error('Steam 正在导入或更新，请完成后再启动');
    if (!windows.isInstalled()) throw new Error('Windows Steam 尚未安装，请先导入 Windows Steam ZIP');
    if (this.opening) throw new Error('Steam 正在启动，请稍候');
  }
  async open(action: SteamClientAction = 'library', restoreWindow: boolean = false,
    classicFeedback: boolean = true): Promise<void> {
    // Recheck at dispatch time, including callers resumed after an import dialog.
    if (!['library', 'downloads', 'store', 'account', 'desktop', 'bigPicture'].includes(action)) {
      throw new Error('Steam 客户端操作无效，请从游戏或会话入口启动和结束游戏');
    }
    this.assertCanOpen();
    this.opening = true;
    const tasks = HostWindowTasks.getInstance();
    const feedback = DeckLaunchFeedbackService.getInstance();
    let navigation = tasks.navigationSerial();
    let ticket = 0;
    let slowTimer = -1;
    let userDismissed = false;
    try {
      const app = SteamLocalService.getInstance().clientCard();
      if (app.steam) app.steam.clientAction = action;
      const sessions = AppSessionService.getInstance();
      if (restoreWindow && action === 'library') {
        const key = sessions.steamClientWindowKey(app);
        if (key) {
          const activation = tasks.activate(key);
          navigation = tasks.navigationSerial();
          if (await activation || tasks.navigationSerial() !== navigation) return;
        }
      }
      const coldWineInit = WineEngineService.getInstance().isColdInitializationRequired();
      let status = coldWineInit ? '首次启动正在初始化 Wine 环境…' : '正在准备 Steam…';
      let hint = coldWineInit ? COLD_WINE_STARTUP_HINT : STARTUP_HINT;
      ticket = feedback.begin({ title: 'Steam', cover: '', message: status, hint, classic: classicFeedback });
      // Give the launch surface a frame before starting the native engine.
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 48); });
      const result = await sessions.launch(app,
        AppSettingsStore.getInstance().getGlobalSettings(), AppCatalogService.getInstance().getWineHomeDirectory());
      if (!result) throw new Error('Windows Steam 启动失败，请重试或查看运行日志');
      status = 'Wine 已就绪，正在等待 Steam 客户端窗口…';
      hint = coldWineInit ? COLD_STEAM_POST_WINE_HINT : STARTUP_HINT;
      feedback.update(ticket, status, hint);
      let actionsAttached = false;
      const attachLongWaitActions = (): void => {
        if (actionsAttached || userDismissed) return;
        actionsAttached = true;
        const wm = WineWindowManager.getInstance();
        const canOpenDesktop = wm.isDesktopMode && wm.getDesktopRootId() > 0;
        feedback.setActions(
          ticket,
          canOpenDesktop ? '前往桌面查看' : undefined,
          canOpenDesktop ? (): void => {
            userDismissed = true;
            feedback.finish(ticket);
            void wm.resumeDesktopHost();
          } : undefined,
          '后台继续',
          (): void => {
            userDismissed = true;
            feedback.finish(ticket);
          }
        );
      };
      // Only start counting Steam's slow-startup timer AFTER Wine is ready and
      // steam.exe has actually been launched, never during Wine first-boot init.
      slowTimer = setTimeout((): void => {
        hint = SLOW_STARTUP_HINT;
        feedback.update(ticket, status, hint);
        attachLongWaitActions();
      }, 45000);
      const waitOptions: SteamWindowWaitOptions = {
        coldWineInit,
        isCancelled: (): boolean => userDismissed,
        onHint: (nextHint: string): void => {
          hint = nextHint;
          feedback.update(ticket, status, hint);
          attachLongWaitActions();
        }
      };
      // A command-sender PID or the Wine desktop is not a ready Steam client.
      await sessions.waitForSteamClientWindow(app, result, navigation, undefined, undefined,
        (message: string): void => {
          status = message;
          feedback.update(ticket, status, hint);
        }, waitOptions);
    } catch (error) {
      if (!userDismissed && tasks.navigationSerial() === navigation) {
        try { await tasks.showLauncher(); } catch (_) {}
      }
      if (!userDismissed) throw new Error((error as Error).message);
    } finally {
      if (slowTimer >= 0) clearTimeout(slowTimer);
      feedback.finish(ticket);
      this.opening = false;
    }
  }
}
