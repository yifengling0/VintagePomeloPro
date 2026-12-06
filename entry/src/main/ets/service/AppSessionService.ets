import { GameModeService } from './GameModeService';
import { common, Want } from '@kit.AbilityKit';
import fs from '@ohos.file.fs';
import { hilog } from './LogService';
import testNapi from 'libentry.so';
import {
  BOX64_PRESET_DEFAULT,
  WineTranslationEngine,
  resolveAppWineTranslationEngine,
  resolveWineCpuEnvironment,
  AppDescriptor,
  AppSource,
  DisplayMode,
  EngineState,
  GlobalSettings,
  LaunchKind,
  NativeLaunchResult,
  NativeProcessInfo,
  NativeWineSessionInfo,
  RuntimeSession,
  SessionState,
  UNITY_COMPAT_LAUNCH_ARGS,
  WinePresentationMode,
  isUnityCompatPreset,
  resolveGraphicsLaunchArguments,
  normalizeCatalogLaunchIdentity,
  normalizeLaunchPath,
  resolveLaunchDisplayMode,
  resolveMfCompatEnv,
  resolveFexCompatEnv,
  resolveWinePresentationMode
} from '../model/AppModels';
import { gpuBcUploadEnvironment, resolveAppOpenGLEnvironment,
  resolveGraphicsBackend, resolveZinkPresentationEnvironment,
  supportsGpuBcUpload } from '../model/GraphicsBackendSettings';
import { isWineInfrastructurePath } from '../model/AppCatalogRules';
import { WineEngineService } from './WineEngineService';
import { WineWindowManager } from './WineWindowManager';
import { HostWindowTask, HostWindowTasks } from './HostWindowTasks';
import { InputOverlayWindowCoordinator } from './InputOverlayWindowCoordinator';
import { AppSettingsStore } from './AppSettingsStore';
import { AppCatalogService } from './AppCatalogService';
import { SteamLocalService } from '../steam/SteamLocalService';
import { STEAM_CLIENT_ID, steamLaunchArguments } from '../steam/SteamLocalRules';
import { DEFAULT_GAME_CONTAINER_ID, wineDriveCForContainer } from './GameContainer';

const DOMAIN = 0x0000;

export enum LaunchConflictKind {
  NONE = 'none',
  DISPLAY_MODE = 'display-mode'
}

interface PendingToplevelAssociation {
  sessionId: string;
  clientPid: number;
  toplevelId: number;
}

const DESKTOP_SESSION_ID = 'desktop';
const DESKTOP_APP_ID = 'builtin-desktop';
const DESKTOP_EXECUTABLE = 'explorer.exe';
/* Guest Venus/virglrenderer 共用一条命令环 (no_multi_ring)。D3D11 cube 与
 * D3D12 gears/triangle 同时跑会把 Host queue 卡住（cube 掉到 0.4 FPS）。
 * 这些内建图形烟测互斥：启动其中一个时先停掉其余。 */
const VENUS_EXCLUSIVE_APP_IDS: string[] = [
  'builtin-dxvk-cube',
  'builtin-vkd3d-gears',
  'builtin-vkd3d-triangle'
];

export interface RunningAppSnapshot {
  appIds: Set<string>;
  paths: Set<string>;
  startingSteamIds: string[];
}

export interface SteamWindowWaitOptions {
  coldWineInit?: boolean;
  baseTimeoutMs?: number;
  aliveTimeoutMs?: number;
  maxTimeoutMs?: number;
  webHelperExtensionMs?: number;
  windowStabilizeExtensionMs?: number;
  isCancelled?: () => boolean;
  onHint?: (hint: string) => void;
}

export class AppSessionService {
  private static instance: AppSessionService | null = null;
  private context: common.UIAbilityContext | null = null;
  private sessions: Map<string, RuntimeSession> = new Map<string, RuntimeSession>();
  private steamLaunches: Map<string, Promise<RuntimeSession | null>> = new Map<string, Promise<RuntimeSession | null>>();
  private pendingSteamGames: Map<string, RuntimeSession> = new Map<string, RuntimeSession>();
  private pendingToplevels: PendingToplevelAssociation[] = [];
  private desktopRootWaiters: Array<(session: RuntimeSession | null) => void> = [];
  private promoteRetries: Map<string, number> = new Map<string, number>();
  private gameReturnTimer: number = -1;
  private gameReturnSession: RuntimeSession | null = null;

  static getInstance(): AppSessionService {
    if (!AppSessionService.instance) AppSessionService.instance = new AppSessionService();
    return AppSessionService.instance;
  }

  initialize(context: common.UIAbilityContext): void {
    this.context = context;
    HostWindowTasks.getInstance().setWineGameEligibility((sessionId: string): boolean => {
      const session = this.sessions.get(sessionId);
      return !!session && session.state !== SessionState.STOPPED && session.state !== SessionState.ERROR &&
        session.appId !== DESKTOP_APP_ID && session.appId !== STEAM_CLIENT_ID &&
        !isWineInfrastructurePath(session.executable);
    });
    WineWindowManager.getInstance().setSessionAssociationCallback(
      (sessionId: string, clientPid: number, toplevelId: number): void => {
        this.associateToplevel(sessionId, clientPid, toplevelId);
      });
    // 引擎明确失败/停止是桌面根等待的终止信号：条件被破坏，立即放行等待者。
    WineEngineService.getInstance().subscribe((state: EngineState): void => {
      if (state === EngineState.ERROR || state === EngineState.STOPPED) {
        this.stopGameReturnMonitor();
        GameModeService.reset();
        this.settleDesktopRootWaiters(null);
      }
    });
  }

  resolveMode(app: AppDescriptor, settings: GlobalSettings): DisplayMode {
    return resolveLaunchDisplayMode(app.launchTarget.kind, app.displayModeOverride,
      settings.defaultDisplayMode);
  }

  resolvePresentationMode(app: AppDescriptor, settings: GlobalSettings): WinePresentationMode {
    return resolveWinePresentationMode(app.launchTarget.kind, this.resolveMode(app, settings),
      !WineWindowManager.getInstance().isDesktopMode ||
        AppSettingsStore.getInstance().usesManagedWineWindows(),
      WineWindowManager.getInstance().isDesktopMode);
  }

  hasModeConflict(app: AppDescriptor, settings: GlobalSettings): boolean {
    return this.getLaunchConflict(app, settings) === LaunchConflictKind.DISPLAY_MODE;
  }

  getLaunchConflict(app: AppDescriptor, settings: GlobalSettings): LaunchConflictKind {
    if (app.launchTarget.kind !== LaunchKind.WINE_EXE &&
      app.launchTarget.kind !== LaunchKind.WINE_SYSTEM &&
      app.launchTarget.kind !== LaunchKind.WINE_DESKTOP) {
      return LaunchConflictKind.NONE;
    }
    const engine = WineEngineService.getInstance();
    const currentMode = engine.getMode();
    const currentPresentation = engine.getPresentationMode();
    if (!currentMode || !currentPresentation || engine.getState() === EngineState.STOPPED) {
      return LaunchConflictKind.NONE;
    }
    const requestedMode = this.resolveMode(app, settings);
    const requestedPresentation = this.resolvePresentationMode(app, settings);
    // 期望模式 = 当前设备+用户设置应处的模式 (applyModePolicy 的判定):
    // PC 虚拟桌面/平板 → DESKTOP; PC 融合 → MANAGED_WINDOWS。
    // 若请求与期望一致, 引擎状态不对会自动 ensureReady 切换, 不打扰用户弹窗
    // (修复: PC 虚拟桌面下每次点桌面卡片都弹"切换显示模式")。
    const expected = WineWindowManager.getInstance().isDesktopMode
      ? WinePresentationMode.DESKTOP : WinePresentationMode.MANAGED_WINDOWS;
    if (requestedPresentation === expected) {
      return LaunchConflictKind.NONE;
    }
    if ((currentMode !== requestedMode || currentPresentation !== requestedPresentation) &&
      engine.getState() !== EngineState.STOPPED) {
      return LaunchConflictKind.DISPLAY_MODE;
    }
    return LaunchConflictKind.NONE;
  }

  // Host graphics belongs to the Wine session. Serialize requests across the
  // awaits in startup/restart so another game's override cannot replace it.
  private static readonly STEAM_WINDOW_WAIT_MS: number = 120000;
  private launchTail: Promise<void> = Promise.resolve();

  launch(app: AppDescriptor, settings: GlobalSettings, homeDirectory: string): Promise<RuntimeSession | null> {
    const steamLaunchNavigation = app.steam?.appId ? HostWindowTasks.getInstance().navigationSerial() : undefined;
    const request = this.launchTail.then(async (): Promise<RuntimeSession | null> => {
      const state = WineEngineService.getInstance().getState();
      GameModeService.begin(app, settings, state !== EngineState.STOPPED && state !== EngineState.ERROR);
      let success = false;
      try {
        const result = await this.launchQueued(app, settings, homeDirectory, steamLaunchNavigation);
        success = result !== null;
        return result;
      } finally { GameModeService.finish(success); }
    });
    this.launchTail = request.then((): void => {}, (): void => {});
    return request;
  }

  private launchQueued(app: AppDescriptor, settings: GlobalSettings, homeDirectory: string,
    steamLaunchNavigation?: number): Promise<RuntimeSession | null> {
    if (!app.steam) return this.launchInternal(app, settings, homeDirectory);
    if (!SteamLocalService.getInstance().canLaunch()) return Promise.reject(new Error('Steam 正在更新，请稍候'));
    if (SteamLocalService.getInstance().hasForeignClient()) return Promise.reject(new Error('请先退出其他目录中的 Steam，再打开已导入的客户端'));
    this.reconcile();
    const pending = this.pendingSteamGames.get(app.id);
    if (pending && this.isSteamWindowWaitActive(pending)) {
      pending.steamLaunchNavigation = steamLaunchNavigation;
      return Promise.resolve(pending);
    }
    const existing = this.steamLaunches.get(app.id);
    if (existing) return existing;
    const task = this.launchInternal(app, settings, homeDirectory, steamLaunchNavigation);
    this.steamLaunches.set(app.id, task);
    return task.catch((error: Error): RuntimeSession | null => {
      hilog.error(DOMAIN, '[SESS]', 'Steam request failed: %{public}s', error.message);
      throw error;
    }).finally((): void => { this.steamLaunches.delete(app.id); });
  }

  private async launchInternal(app: AppDescriptor, settings: GlobalSettings, homeDirectory: string,
    steamLaunchNavigation?: number): Promise<RuntimeSession | null> {
    if (!app.available && !app.steam) return null;
    // PC/2-in-1 融合 或 平板多窗口: 每个 Wine 程序独立窗口, 桌面 root 目标不适用。
    // 虚拟桌面模式 (VIRTUAL, isDesktopMode=true) 与平板同逻辑 — 放行桌面。
    if (app.launchTarget.kind === LaunchKind.WINE_DESKTOP &&
      !WineWindowManager.getInstance().isDesktopMode) return null;
    if ((app.launchTarget.kind === LaunchKind.WINE_EXE ||
      app.launchTarget.kind === LaunchKind.WINE_SYSTEM ||
      app.launchTarget.kind === LaunchKind.WINE_DESKTOP) &&
      app.launchTarget.executable.trim().length === 0) return null;
    const mode = this.resolveMode(app, settings);
    const presentationMode = this.resolvePresentationMode(app, settings);

    // “Wine 桌面”不是普通可执行文件：先检查实际 desktop root 是否仍存在。
    // root 已被关闭时只补启 explorer desktop，不重置 prefix，也不结束其它窗口。
    if (app.launchTarget.kind === LaunchKind.WINE_DESKTOP &&
      presentationMode === WinePresentationMode.DESKTOP) {
      const engine = WineEngineService.getInstance();
      engine.selectHostGraphicsBackendForExecutable(app.launchTarget.executable,
        AppSettingsStore.getInstance().getAppSettings(app.id).graphicsBackend ?? 'default');
      const wasDesktopReady = engine.isReady() &&
        engine.getPresentationMode() === WinePresentationMode.DESKTOP;
      const ready = await engine.ensureReady(mode, presentationMode, homeDirectory);
      if (!ready) return null;
      const currentDesktop = this.syncDesktopSessionFromNative();
      if (currentDesktop && currentDesktop.toplevelId > 0) {
        // Explicit Desktop-card activation must raise the pinned carrier even
        // when PC reports it FOREGROUND underneath the home window. Root
        // events still use the deduplicated initial-creation path; this never
        // creates another Wine shell or changes the carrier root identity.
        await this.resume(currentDesktop);
        return currentDesktop;
      }
      // 首次启动时 native launch thread 正在创建 explorer，不能抢跑出第二个 shell。
      if (!wasDesktopReady) return this.ensureDesktopSession();
      // 已就绪引擎也给短暂的 surface 重建留出时间；稳定缺 root 才恢复 shell。
      const settlingDesktop = await this.waitForDesktopRoot();
      if (settlingDesktop && settlingDesktop.toplevelId > 0) return settlingDesktop;
      const restarted = engine.restartDesktopShell();
      if (!restarted || restarted.pid <= 0) return null;
      return this.ensureDesktopSession();
    }
    // Opening a silent/background Steam must send a new command to the client.
    let existing = app.steam && !app.steam.appId ? null : this.findByAppId(app.id);
    if (!existing && !app.steam) {
      existing = this.findByExecutable(app.launchTarget.executable);
      // The desktop shell is also explorer.exe, but it is not a File Explorer
      // window.  Do not let path-singleton reuse turn the system Explorer card
      // into a no-op that merely raises the desktop root.
      if (existing && existing.sessionId === DESKTOP_SESSION_ID && app.id !== DESKTOP_APP_ID) {
        existing = null;
      }
    }
    if (existing) {
      if (steamLaunchNavigation === undefined || HostWindowTasks.getInstance().navigationSerial() === steamLaunchNavigation) {
        await this.resume(existing);
      }
      return existing;
    }


    const engine = WineEngineService.getInstance();
    engine.selectHostGraphicsBackendForExecutable(app.launchTarget.executable,
      AppSettingsStore.getInstance().getAppSettings(app.id).graphicsBackend ?? 'default');
    if (!engine.isReady() || engine.getPresentationMode() !== presentationMode) {
      // A restart can emit STOPPED while it drains the old Wine session.
      // The readiness result belongs to this request and covers the new session.
      const ready = await engine.ensureReady(mode, presentationMode, homeDirectory,
        app.steam ? (): boolean => false : undefined);
      if (!ready) {
        if (app.steam) throw new Error(engine.getMessage());
        return null;
      }
    }
    return this.launchReady(app, settings, mode, presentationMode, homeDirectory, steamLaunchNavigation);
  }

  /** A stale portable default may point at the game root while the exe is nested. */
  private launchWorkingDirectory(app: AppDescriptor): string {
    const configured = app.launchTarget.workingDirectory;
    const executable = app.launchTarget.executable.replace(/\\/g, '/');
    const slash = executable.lastIndexOf('/');
    if (!app.directory || slash <= 0) return configured;
    const executableDir = executable.substring(0, slash);
    return configured === app.directory && executableDir !== app.directory ? executableDir : configured;
  }

  private async launchReady(app: AppDescriptor, settings: GlobalSettings,
    mode: DisplayMode, presentationMode: WinePresentationMode,
    homeDirectory: string, steamLaunchNavigation?: number): Promise<RuntimeSession | null> {
    const engine = WineEngineService.getInstance();
    if (engine.getState() !== EngineState.READY ||
      engine.getPresentationMode() !== presentationMode) {
      return null;
    }

    const hostGraphicsBackend =
      engine.selectHostGraphicsBackendForExecutable(app.launchTarget.executable,
        AppSettingsStore.getInstance().getAppSettings(app.id).graphicsBackend ?? 'default');
    if (engine.needsHostGraphicsRestart()) {
      hilog.info(DOMAIN, '[SESS]', 'launch: graphics host restart app=%{public}s backend=%{public}s',
        app.id, hostGraphicsBackend);
      this.pendingSteamGames.clear();
      this.sessions.clear();
      this.pendingToplevels = [];
      try {
        await InputOverlayWindowCoordinator.getInstance().setVisible(false);
      } catch (_) {
      }
      const hostReady = await engine.ensureReady(mode, presentationMode, homeDirectory,
        app.steam ? (): boolean => false : undefined);
      if (!hostReady) {
        hilog.error(DOMAIN, '[SESS]', 'launch: graphics host restart failed app=%{public}s',
          app.id);
        return null;
      }
    }

    if (presentationMode === WinePresentationMode.DESKTOP) {
      // 游戏/程序：前置条件是桌面根已注册（toplevelId > 0），不是仅 READY。
      // READY 事件可能先于 desktop_root/created 到达，此时直接 runWineExe
      // 会落在窗口链路未就绪的窗口期（表现为"点了没反应/进程没起来"）。
      // 这里只等注册，绝不 await resume()/startAbility——冷启动时
      // DesktopAbility 正由 desktop_root 事件启动，startAbility 可能阻塞
      // 导致启动永久挂起。
      const desktopSession = await this.waitForDesktopRootRegistered();
      if (!desktopSession || desktopSession.toplevelId <= 0) {
        hilog.warn(DOMAIN, '[SESS]', 'launch: desktop root unavailable, abort app=%{public}s',
          app.id);
        return null;
      }
      // 先跳到桌面再启动 exe：非阻塞地把桌面窗口（DWA）带到前台（不 await，
      // 冷启动时 startAbility 可能阻塞启动链）。exe 启动后其窗口出现在桌面
      // 合成里，窗口 created 后再自动切到该窗口（auto-promote）。
      if (!app.steam) {
        if (!WineWindowManager.getInstance().isDesktopAbilityForeground(desktopSession.toplevelId)) {
          this.resume(desktopSession).catch((err: Error) => {
            hilog.warn(DOMAIN, '[SESS]', 'launch: jump-to-desktop failed err=%{public}s',
              JSON.stringify(err));
          });
        } else {
          try { testNapi.activateWineSession(desktopSession.sessionId); } catch (_) {}
          try { testNapi.raiseToplevel(desktopSession.toplevelId); } catch (_) {}
        }
      }
    }

    await this.stopVenusExclusivePeers(app);

    // 每游戏兼容性预设优先于全局预设；'default' 表示跟随全局。
    const appSettings = AppSettingsStore.getInstance().getAppSettings(app.id);
    const presetId = appSettings.box64Preset !== BOX64_PRESET_DEFAULT
      ? appSettings.box64Preset : settings.box64Preset;
    const cpuEngine = resolveAppWineTranslationEngine(settings.wineTranslationEngine, appSettings.wineTranslationEngine);
    const useBox64 = cpuEngine === WineTranslationEngine.BOX64;
    const envOverrides = resolveWineCpuEnvironment(cpuEngine, presetId)
      .concat(resolveFexCompatEnv(cpuEngine, appSettings), resolveMfCompatEnv(appSettings),
        resolveZinkPresentationEnvironment(hostGraphicsBackend));
    if (!app.steam) {
      envOverrides.push(...resolveAppOpenGLEnvironment(appSettings.graphicsBackend ?? 'default'));
    }
    envOverrides.push(gpuBcUploadEnvironment(hostGraphicsBackend,
      AppSettingsStore.getInstance().hasGpuBcUpload() && appSettings.gpuBcUpload === true &&
      app.launchTarget.kind === LaunchKind.WINE_EXE && !app.steam &&
      supportsGpuBcUpload(resolveGraphicsBackend(AppSettingsStore.getInstance().getRenderMode(),
        appSettings.graphicsBackend ?? 'default'))));
    if (appSettings.dxvkFloatControls === false) {
      const documents = `${wineDriveCForContainer(DEFAULT_GAME_CONTAINER_ID)}/users/steamuser/Documents`;
      try {
        try { fs.mkdirSync(documents, true); } catch (_) {}
        const configPath = `${documents}/vpp-float-controls.conf`;
        const file = fs.openSync(configPath,
          fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, 'd3d11.floatControls = False\n');
        fs.closeSync(file);
        envOverrides.push('DXVK_CONFIG_FILE=C:\\users\\steamuser\\Documents\\vpp-float-controls.conf');
        hilog.info(DOMAIN, '[SESS]', 'launch: floatControls disabled app=%{public}s', app.id);
      } catch (err) {
        hilog.warn(DOMAIN, '[SESS]', 'launch: floatControls config failed app=%{public}s err=%{public}s',
          app.id, JSON.stringify(err));
      }
    }
    hilog.info(DOMAIN, '[SESS]', 'launch: app=%{public}s preset=%{public}s env=%{public}s',
      app.id, presetId, JSON.stringify(envOverrides));
    // 图形预设旗标不写进 settings.arguments，避免和设定页自定义框互相污染。
    // 本地卡片的 launchTarget.arguments 是扫描时的旧设置快照，必须被最新设置
    // 整体替换（包括清空）。内置工具的固定参数仍追加用户参数，不能逐词去重。
    let launchArguments = resolveGraphicsLaunchArguments(appSettings.graphicsLaunchPreset,
      app.launchTarget.arguments, appSettings.arguments, app.source === AppSource.DOWNLOAD);
    hilog.info(DOMAIN, '[SESS]', 'launch: argv=%{public}s gfx=%{public}s',
      JSON.stringify(launchArguments), appSettings.graphicsLaunchPreset);
    // Unity 兼容档：自动追加 -force-gfx-direct（跳过 GDI 间接渲染），
    // 已存在同名参数时不重复注入；只对选中 Unity 档的游戏生效。
    if (useBox64 && isUnityCompatPreset(presetId)) {
      for (const extra of UNITY_COMPAT_LAUNCH_ARGS) {
        if (!launchArguments.some((arg: string) => arg.toLowerCase() === extra.toLowerCase())) {
          launchArguments.push(extra);
        }
      }
    }
    let launchExecutable = app.launchTarget.executable;
    let pendingSteamClient: AppDescriptor | null = null;
    let existingSteamWindowKeys: Set<string> | undefined;
    if (app.steam) {
      const steam = SteamLocalService.getInstance();
      if (!steam.canLaunch()) throw new Error('Steam 正在更新，请稍候');
      const preparationStarted = Date.now();
      await steam.prepareLaunch();
      const action = app.steam.state === 'install-request' || app.steam.state === 'installing' ? 'install' :
        app.steam.appId ? 'play' : 'open';
      if (action === 'play' && app.steam.state === 'installed' && presentationMode === WinePresentationMode.DESKTOP) {
        pendingSteamClient = steam.clientCard();
        // A warm play request can create a confirmation window alongside the
        // library. Keep already mapped windows out of that handoff.
        existingSteamWindowKeys = new Set<string>(HostWindowTasks.getInstance().snapshot().map(
          (task: HostWindowTask): string => task.key));
      }
      launchArguments = steamLaunchArguments(action, app.steam.appId,
        steam.isCompatibility(), action === 'play' ? launchArguments : [],
        app.steam.clientAction ?? 'library', steam.isAmd64Client());
      if (action === 'open') {
        // Keep cold and warm launches on the same managed argument policy.
        // Imported batch files can discard the library URI and leave startup
        // waiting on the remote store instead of opening the local library.
        // Re-resolve the executable so cached cards cannot restore that path.
        launchExecutable = steam.getClientDirectory() + '/steam.exe';
      }
      // Do not let old per-process diagnostics reintroduce conflicting GPU flags.
      envOverrides.push('WINEHUA_CEF_FORCE_GPU=0', 'WINEHUA_CEF_FORCE_SOFTWARE=0', 'WINEHUA_CEF_STEAM_DISABLE_GPU=0');
      hilog.info(DOMAIN, '[SESS]', 'Steam prepared action=%{public}s ms=%{public}d', action, Date.now() - preparationStarted);
    }
    if (app.steam && !SteamLocalService.getInstance().canLaunch()) throw new Error('Steam 正在更新，请稍候');
    const openGLEnvironment = await engine.resolveOpenGLLaunchEnvironment(
      launchExecutable, app.steam ? undefined : appSettings.openGLBackend);
    const result = engine.launchExecutable(
      launchExecutable, launchArguments,
      this.launchWorkingDirectory(app), openGLEnvironment.concat(envOverrides)) as NativeLaunchResult;
    if (!result || result.pid <= 0) {
      hilog.error(DOMAIN, '[SESS]', 'launch: runWineExe FAILED app=%{public}s exe=%{public}s state=%{public}s',
        app.id, launchExecutable, engine.getState());
      return null;
    }
    hilog.info(DOMAIN, '[SESS]', 'launch: spawned app=%{public}s pid=%{public}d session=%{public}s',
      app.id, result.pid, result.sessionId);
    const session: RuntimeSession = {
      sessionId: result.sessionId || 'wine-' + result.pid,
      appId: app.id,
      executable: launchExecutable,
      pid: result.pid,
      displayMode: mode,
      presentationMode: presentationMode,
      state: SessionState.RUNNING,
      toplevelId: 0,
      startedAt: Date.now(),
      automaticForeground: !(app.steam && !app.steam.appId)
    };
    if (app.steam?.appId) {
      // This PID is a command sender, not the game. The real child may be
      // spawned by an already running Steam and have a different process tree.
      session.state = SessionState.STARTING;
      session.pid = 0;
      if (app.steam.state === 'installed') {
        session.steamLaunchNavigation = steamLaunchNavigation;
        this.pendingSteamGames.set(app.id, session);
        if (pendingSteamClient && steamLaunchNavigation !== undefined) {
          // Sign-in, updates and play confirmations may appear before the game.
          void this.waitForSteamClientWindow(pendingSteamClient, session, steamLaunchNavigation, session,
            existingSteamWindowKeys)
            .catch((error: Error): void => {
              hilog.info(DOMAIN, '[SESS]', 'Steam game startup window: %{public}s', error.message);
            });
        }
      }
      return session;
    }
    if (result.reused) {
      const nativeSession = testNapi.getWineSession(result.sessionId) as NativeWineSessionInfo | null;
      if (nativeSession) session.toplevelId = nativeSession.toplevelId;
      testNapi.activateWineSession(result.sessionId);
    }
    this.sessions.set(session.sessionId, session);
    this.resolvePendingToplevel(session);
    // 记录最近启动 (供"最近"分类, 最新在前, 持久化)
    AppSettingsStore.getInstance().recordRecentLaunch(app.id).catch(() => {});
    // created 事件可能早于会话入表到达；若关联仍缺失，直接从 native 会话补
    // toplevelId，保证二次点击 resume 能唤起窗口而不是静默 no-op。
    if (session.toplevelId <= 0) {
      try {
        const nativeSession = testNapi.getWineSession(session.sessionId) as NativeWineSessionInfo | null;
        if (nativeSession && nativeSession.toplevelId > 0) {
          session.toplevelId = nativeSession.toplevelId;
          hilog.info(DOMAIN, '[SESS]', 'launch: native toplevel fallback sid=%{public}s tl=%{public}d',
            session.sessionId, session.toplevelId);
        }
      } catch (_) {
      }
    }
    return session;
  }

  steamClientWindowKey(app: AppDescriptor): string {
    if (app.id !== STEAM_CLIENT_ID || !WineEngineService.getInstance().isReady()) return '';
    const processes = this.getNativeProcesses();
    const steam = SteamLocalService.getInstance();
    if (steam.hasForeignClient(processes)) return '';
    const clients = steam.processesFor(app, processes);
    if (clients.length === 0) return '';
    const session = Array.from(this.sessions.values()).find((item: RuntimeSession): boolean =>
      item.appId === app.id && clients.some((client: NativeProcessInfo): boolean =>
        client.pid === item.pid && (!client.sessionId || client.sessionId === item.sessionId)));

    const owners = steam.processesFor(app, processes, true);
    const windows = HostWindowTasks.getInstance().snapshot().filter((task): boolean =>
      task.toplevelId > 0 && owners.some((owner: NativeProcessInfo): boolean =>
        task.clientPid === owner.pid && (!task.sessionId || !owner.sessionId || task.sessionId === owner.sessionId)));
    const window = windows.find((task): boolean => task.toplevelId === session?.toplevelId) ??
      windows.find((task): boolean => !task.minimized) ?? windows[0];
    return window?.key ?? '';
  }

  async waitForSteamClientWindow(app: AppDescriptor, launched: RuntimeSession,
    navigation: number, pendingGame?: RuntimeSession, existingWindowKeys?: Set<string>,
    onStatus?: (message: string) => void, options?: SteamWindowWaitOptions): Promise<RuntimeSession | null> {
    // On translated ARM64 cold starts (especially right after a fresh Wine
    // prefix initialization), Steam bootstrap + CEF can easily exceed 90s.
    // Keep the wait bounded, extend while Steam/WebHelper is actively running,
    // and let the user cancel/jump to desktop cleanly if desired.
    const coldWineInit = options?.coldWineInit === true;
    const startMs = Date.now();
    const baseTimeoutMs = options?.baseTimeoutMs ?? (coldWineInit ? 150000 : 90000);
    const aliveTimeoutMs = options?.aliveTimeoutMs ?? (coldWineInit ? 240000 : 150000);
    const maxTimeoutMs = options?.maxTimeoutMs ?? (coldWineInit ? 300000 : 210000);
    const webHelperExtensionMs = options?.webHelperExtensionMs ?? 90000;
    const windowStabilizeExtensionMs = options?.windowStabilizeExtensionMs ?? 15000;
    let deadline = startMs + baseTimeoutMs;
    const tasks = HostWindowTasks.getInstance();
    const steam = SteamLocalService.getInstance();
    let webHelperSeen = false;
    let steamProcessAlive = false;
    let extendedForAlive = false;
    let windowKey = '';
    let windowSeenAt = 0;
    while (Date.now() < deadline) {
      if (options?.isCancelled?.()) return null;
      if (pendingGame && (this.pendingSteamGames.get(pendingGame.appId) !== pendingGame ||
        tasks.navigationSerial() !== navigation)) return null;
      let ready: RuntimeSession | null = null;
      let currentWindowKey = '';
      let hasClients = false;
      const state = WineEngineService.getInstance().getState();
      if (state === EngineState.ERROR || state === EngineState.STOPPED) {
        throw new Error('Windows 会话已停止，Steam 未能启动，请重试');
      }
      // Bootstrap and URI command senders may exit before the real client
      // creates its window. Match the managed installation and live session,
      // never a window title, recycled PID, or the desktop carrier.
      try {
        const processes = testNapi.getProcessList() as NativeProcessInfo[];
        if (Array.isArray(processes)) {
          this.reconcile(processes);
          const clients = steam.processesFor(app, processes);
          // CEF owns the actual client windows and has its own native process
          // session. It is a window owner, not a replacement Steam client/game.
          const owners = steam.processesFor(app, processes, true);
          hasClients = clients.length > 0;
          const hasWebHelper = owners.length > clients.length;
          steamProcessAlive = hasClients || hasWebHelper;
          if (!webHelperSeen && hasWebHelper) {
            webHelperSeen = true;
            const now = Date.now();
            const extended = Math.min(startMs + maxTimeoutMs, Math.max(deadline, now + webHelperExtensionMs));
            if (extended > deadline) deadline = extended;
            hilog.info(DOMAIN, '[SESS]', 'Steam WebHelper observed after dispatch ms=%{public}d remainingMs=%{public}d',
              now - launched.startedAt, deadline - now);
          }
          const window = tasks.snapshot().find((task): boolean => !task.minimized &&
            task.toplevelId > 0 && !existingWindowKeys?.has(task.key) && owners.some((process: NativeProcessInfo): boolean =>
              (task.clientPid === process.pid && (!task.sessionId || !process.sessionId || task.sessionId === process.sessionId)) ||
              (!!task.sessionId && task.sessionId === process.sessionId) ||
              (!!task.sessionId && task.sessionId === launched.sessionId && process.pid === launched.pid &&
                (!process.sessionId || process.sessionId === launched.sessionId))));
          if (window) {
            const client = Array.from(this.sessions.values()).find((item: RuntimeSession): boolean =>
              item.appId === app.id && clients.some((process: NativeProcessInfo): boolean =>
                item.pid === process.pid && (!process.sessionId || item.sessionId === process.sessionId)));
            if (client) {
              currentWindowKey = window.key;
              // A restarting WebHelper can publish a login window and destroy
              // it before the desktop carrier reaches the foreground.
              if (pendingGame || (windowKey === currentWindowKey && Date.now() - windowSeenAt >= 2000)) {
                client.toplevelId = window.toplevelId;
                ready = client;
              }
            }
          }
        }
      } catch (error) {
        // Query failures are not proof of process exit.
        hilog.warn(DOMAIN, '[SESS]', 'Steam window pending: %{public}s', (error as Error).message);
      }
      if (windowKey !== currentWindowKey) {
        windowKey = currentWindowKey;
        windowSeenAt = Date.now();
      }
      if (windowKey) {
        const stabilizeDeadline = Math.min(startMs + maxTimeoutMs, Date.now() + windowStabilizeExtensionMs);
        if (stabilizeDeadline > deadline) deadline = stabilizeDeadline;
      }
      if (ready) {
        hilog.info(DOMAIN, '[SESS]', 'Steam window observed after dispatch ms=%{public}d',
          Date.now() - launched.startedAt);
        // A deliberate navigation while loading wins over auto-focus.
        if (tasks.navigationSerial() === navigation &&
          (!pendingGame || this.pendingSteamGames.get(pendingGame.appId) === pendingGame)) await this.resume(ready);
        if (!pendingGame) ready.automaticForeground = true;
        return ready;
      }
      const now = Date.now();
      if (steamProcessAlive && !extendedForAlive && now + 10000 >= deadline && deadline < startMs + aliveTimeoutMs) {
        extendedForAlive = true;
        deadline = Math.min(startMs + maxTimeoutMs, Math.max(deadline, startMs + aliveTimeoutMs));
        options?.onHint?.('Steam 仍在后台加载或检查更新，已自动延长等待时间；你也可以前往桌面查看进度。');
      }
      const waitSec = Math.floor((now - startMs) / 1000);
      onStatus?.(windowKey ? '正在确认 Steam 窗口…' : webHelperSeen ?
        (waitSec >= 20 ? 'Steam 界面正在加载（已 ' + waitSec + ' 秒），请稍候…' : 'Steam 界面正在加载，请稍候…') :
        (hasClients && waitSec >= 20 ? 'Steam 正在初始化或检查更新（已 ' + waitSec + ' 秒）…' : '正在等待 Steam 客户端窗口…'));
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 250); });
    }
    if (options?.isCancelled?.()) return null;
    if (steamProcessAlive) {
      throw new Error('等待 Steam 窗口超时（Steam 仍在后台运行，可切到 Wine 桌面查看更新或登录弹窗，或检查网络后再试）。');
    }
    throw new Error('等待 Steam 窗口超时。请检查网络或代理设置，切换到稳定的网络后再试。');
  }

  /**
   * Register a process launched by the diagnostics Want path with the normal
   * desktop session lifecycle.  The launcher intentionally accepts extra
   * per-process environment variables, so it cannot call launch() directly;
   * without this registration, however, a newly-created Wine toplevel remains
   * behind the desktop root and visual A/B tests capture a black desktop.
   */
  registerDiagnosticLaunch(executable: string, result: NativeLaunchResult,
    mode: DisplayMode, presentationMode: WinePresentationMode): RuntimeSession | null {
    if (!result || result.pid <= 0) return null;
    return this.registerExternalLaunch('diagnostic-' + result.pid, executable, result, mode, presentationMode);
  }

  registerExternalLaunch(appId: string, executable: string, result: NativeLaunchResult,
    mode: DisplayMode, presentationMode: WinePresentationMode, automaticForeground: boolean = true): RuntimeSession | null {
    if (!result || result.pid <= 0 || !result.sessionId) return null;
    const existing = this.sessions.get(result.sessionId);
    if (existing) return existing;
    const session: RuntimeSession = {
      sessionId: result.sessionId,
      appId: appId,
      executable: executable,
      pid: result.pid,
      displayMode: mode,
      presentationMode: presentationMode,
      state: SessionState.RUNNING,
      toplevelId: 0,
      startedAt: Date.now(), automaticForeground
    };
    this.sessions.set(session.sessionId, session);
    this.resolvePendingToplevel(session);
    if (session.toplevelId <= 0) {
      try {
        const nativeSession = testNapi.getWineSession(session.sessionId) as NativeWineSessionInfo | null;
        if (nativeSession && nativeSession.toplevelId > 0) session.toplevelId = nativeSession.toplevelId;
      } catch (_) {
      }
    }
    if (session.toplevelId > 0) {
      HostWindowTasks.getInstance().associateSession(session.toplevelId, session.sessionId);
      this.promoteDesktopSession(session);
    }
    hilog.info(DOMAIN, '[SESS]',
      'external launch registered sid=%{public}s pid=%{public}d tl=%{public}d',
      session.sessionId, session.pid, session.toplevelId);
    return session;
  }

  async switchModeAndLaunch(app: AppDescriptor, settings: GlobalSettings, homeDirectory: string): Promise<RuntimeSession | null> {
    this.pendingSteamGames.clear();
    this.sessions.clear();
    this.pendingToplevels = [];
    await WineEngineService.getInstance().switchDisplaySession();
    return this.launch(app, settings, homeDirectory);
  }

  async resume(session: RuntimeSession): Promise<void> {
    if (!this.context) return;
    const tasks = HostWindowTasks.getInstance();
    let steamWindow: HostWindowTask | undefined;
    if (session.appId === STEAM_CLIENT_ID) {
      // Login, the library and Big Picture can replace CEF windows while the
      // real steam.exe keeps running. Resolve live ownership again on return.
      const steam = SteamLocalService.getInstance();
      const owners = steam.processesFor(steam.clientCard(), this.getNativeProcesses(), true);
      const windows = tasks.snapshot().filter((task): boolean =>
        !task.minimized && task.toplevelId > 0 && owners.some((process: NativeProcessInfo): boolean =>
          task.clientPid === process.pid && (!task.sessionId || !process.sessionId || task.sessionId === process.sessionId)));
      steamWindow = windows.find((task): boolean => task.toplevelId === session.toplevelId) ?? windows[0];
      if (steamWindow) session.toplevelId = steamWindow.toplevelId;
    }
    if (session.presentationMode === WinePresentationMode.MANAGED_WINDOWS) {
      const task = steamWindow ?? tasks.snapshot().find((item): boolean => item.sessionId === session.sessionId);
      if (task) {
        const activation = tasks.activate(task.key);
        const navigation = tasks.navigationSerial();
        if (await activation || tasks.navigationSerial() !== navigation) return;
      }
    }
    try { testNapi.activateWineSession(session.sessionId); } catch (_) {}
    if (session.toplevelId <= 0) {
      // ArkTS 侧关联可能因 created 事件缺 sessionId 而丢失，从 native 会话补回。
      try {
        const nativeSession = testNapi.getWineSession(session.sessionId) as NativeWineSessionInfo | null;
        if (nativeSession && nativeSession.toplevelId > 0) {
          session.toplevelId = nativeSession.toplevelId;
          hilog.info(DOMAIN, '[SESS]', 'resume: native toplevel fallback sid=%{public}s tl=%{public}d',
            session.sessionId, session.toplevelId);
        }
      } catch (_) {
      }
    }
    if (session.toplevelId > 0) {
      if (session.appId !== DESKTOP_APP_ID &&
        !isWineInfrastructurePath(session.executable)) {
        this.presentGameSession(session);
      }
      try { testNapi.raiseToplevel(session.toplevelId); } catch (_) {}
    }
    if (session.presentationMode === WinePresentationMode.DESKTOP) {
      // The root's pinned carrier owns presentation. FLOATING on PC/Edge
      // still uses DesktopAbility; a game child is never its host identity.
      await WineWindowManager.getInstance().resumeDesktopHost();
    } else if (session.presentationMode === WinePresentationMode.MANAGED_WINDOWS) {
      if (session.toplevelId <= 0) return;
      const managedWindow = WineWindowManager.getInstance().getWindow(session.toplevelId);
      if (managedWindow) {
        await managedWindow.showWindow();
        return;
      }
      const want: Want = {
        bundleName: 'com.vintage.pomelopro',
        abilityName: 'WineWindowAbility',
        parameters: { toplevelId: session.toplevelId }
      };
      await this.context.startAbility(want);
    }
  }

  stop(session: RuntimeSession): boolean {
    let accepted = false;
    const steamGame = SteamLocalService.getInstance().getCards().find((card: AppDescriptor): boolean =>
      card.id === session.appId && !!card.steam?.appId);
    try {
      if (steamGame) accepted = this.stopApp(steamGame);
      else if (session.appId.startsWith('steam-default-')) {
        if (session.pid > 0) accepted = testNapi.killProcess(session.pid);
      } else if (session.pid > 0) {
        // A session handle is an exact process incarnation. Falling back to a
        // recycled PID could terminate another launch after a stale stop.
        accepted = testNapi.stopWineSession(session.sessionId);
      }
    } catch (_) { accepted = false; }
    // The normal native process/window reconciliation publishes STOPPED only
    // after authoritative exit. A rejected request keeps the running card.
    return accepted;
  }

  /** Stop a card even when its ArkTS session was lost but native Wine still
   * reports the process. This is also the fallback used by the running filter. */
  stopApp(app: AppDescriptor): boolean {
    if (app.steam?.appId) {
      let stopped = false;
      SteamLocalService.getInstance().processesFor(app, this.getNativeProcesses()).forEach((process: NativeProcessInfo): void => {
        // Never stopWineSession here: the client and other games share it.
        try { stopped = testNapi.killProcess(process.pid) || stopped; } catch (_) {}
      });
      this.pendingSteamGames.delete(app.id);
      return stopped;
    }
    const session = this.findByAppId(app.id);
    if (session) {
      return this.stop(session);
    }
    const expectedPath = normalizeCatalogLaunchIdentity(app.launchTarget.executable);
    if (expectedPath.length === 0) return false;
    let stopped = false;
    this.getNativeProcesses().forEach((process: NativeProcessInfo): void => {
      if (process.state !== 'running' ||
        normalizeCatalogLaunchIdentity(process.path) !== expectedPath) return;
      let processStopped = false;
      try {
        if (process.sessionId && process.sessionId.length > 0) {
          processStopped = testNapi.stopWineSession(process.sessionId);
        }
      } catch (_) {
        processStopped = false;
      }
      if (!process.sessionId || process.sessionId.length === 0) {
        try { processStopped = testNapi.killProcess(process.pid); } catch (_) { processStopped = false; }
      }
      stopped = processStopped || stopped;
    });
    return stopped;
  }

  async stopAll(): Promise<void> {
    this.pendingSteamGames.clear();
    this.sessions.clear();
    this.pendingToplevels = [];
    await InputOverlayWindowCoordinator.getInstance().setVisible(false);
    await WineEngineService.getInstance().stopAll();
  }

  async restartEngine(mode: DisplayMode, homeDirectory: string): Promise<boolean> {
    this.pendingSteamGames.clear();
    this.sessions.clear();
    this.pendingToplevels = [];
    await InputOverlayWindowCoordinator.getInstance().setVisible(false);
    const presentationMode = resolveWinePresentationMode(LaunchKind.WINE_EXE, mode,
      AppSettingsStore.getInstance().usesManagedWineWindows());
    return WineEngineService.getInstance().restart(mode, presentationMode, homeDirectory);
  }

  async resetPrefix(): Promise<void> {
    this.pendingSteamGames.clear();
    this.sessions.clear();
    this.pendingToplevels = [];
    await InputOverlayWindowCoordinator.getInstance().setVisible(false);
    const preserve = AppSettingsStore.getInstance().getGlobalSettings().preserveUserDataOnReset;
    const home = AppCatalogService.getInstance().getWineHomeDirectory();
    await WineEngineService.getInstance().resetPrefix(preserve, home);
  }

  getSessions(): RuntimeSession[] {
    this.reconcile();
    const result: RuntimeSession[] = [];
    this.sessions.forEach((session: RuntimeSession) => result.push(session));
    return result;
  }

  getSession(sessionId: string): RuntimeSession | null {
    this.reconcile();
    return this.sessions.get(sessionId) ?? null;
  }

  getRunningPaths(): Set<string> {
    return this.getRunningSnapshot().paths;
  }

  getRunningAppIds(): Set<string> {
    return this.getRunningSnapshot().appIds;
  }

  private isSteamWindowWaitActive(request: RuntimeSession): boolean {
    return Date.now() - request.startedAt < AppSessionService.STEAM_WINDOW_WAIT_MS;
  }

  isSteamGameStarting(appId: string, requestId: string): boolean {
    this.reconcile();
    const request = this.pendingSteamGames.get(appId);
    return request !== undefined && request.sessionId === requestId && this.isSteamWindowWaitActive(request);
  }

  // Reconcile and resolve both views from the same fresh process list. No TTL
  // cache: exits and desktop-root lifecycle changes are visible on every call.
  getRunningSnapshot(): RunningAppSnapshot {
    const processes = this.getNativeProcesses();
    this.reconcile(processes);
    const appIds: Set<string> = new Set<string>();
    const paths: Set<string> = new Set<string>();
    this.sessions.forEach((session: RuntimeSession) => {
      if (session.state !== SessionState.STOPPED && session.state !== SessionState.ERROR) {
        appIds.add(session.appId);
        paths.add(normalizeLaunchPath(session.executable));
      }
    });
    processes.forEach((process: NativeProcessInfo) => {
      if (process.state === 'running' && !isWineInfrastructurePath(process.path)) {
        paths.add(normalizeLaunchPath(process.path));
      }
    });
    const startingSteamIds: string[] = [];
    this.pendingSteamGames.forEach((request: RuntimeSession, appId: string): void => {
      if (this.isSteamWindowWaitActive(request)) startingSteamIds.push(appId);
    });
    return { appIds, paths, startingSteamIds };
  }

  findByAppId(appId: string): RuntimeSession | null {
    this.reconcile();
    let found: RuntimeSession | null = null;
    this.sessions.forEach((session: RuntimeSession) => {
      if (session.appId === appId && session.state !== SessionState.STOPPED) found = session;
    });
    return found;
  }

  findByExecutable(path: string): RuntimeSession | null {
    const normalized = normalizeLaunchPath(path);
    this.reconcile();
    let found: RuntimeSession | null = null;
    this.sessions.forEach((session: RuntimeSession) => {
      if (normalizeLaunchPath(session.executable) === normalized && session.state !== SessionState.STOPPED) found = session;
    });
    return found;
  }

  associateToplevel(sessionId: string, clientPid: number, toplevelId: number): void {
    if (!sessionId && clientPid <= 0) {
      hilog.warn(DOMAIN, '[SESS]', 'associateToplevel with empty sessionId/clientPid tl=%{public}d (created event lacks identity)',
        toplevelId);
    }
    let matched: RuntimeSession | null = sessionId ? this.sessions.get(sessionId) ?? null : null;
    if (!matched && clientPid > 0) {
      this.sessions.forEach((session: RuntimeSession) => {
        if (session.pid === clientPid) matched = session;
      });
    }
    if (!matched && sessionId === DESKTOP_SESSION_ID &&
      WineEngineService.getInstance().getPresentationMode() === WinePresentationMode.DESKTOP) {
      matched = this.upsertDesktopSession(toplevelId, clientPid);
    }
    if (matched) {
      HostWindowTasks.getInstance().associateSession(toplevelId, matched.sessionId);
      const wasUnmapped = matched.toplevelId <= 0;
      if (matched.pid <= 0 && clientPid > 0) matched.pid = clientPid;
      if (sessionId === DESKTOP_SESSION_ID || matched.toplevelId === 0) matched.toplevelId = toplevelId;
      matched.state = SessionState.RUNNING;
      if (wasUnmapped && matched.toplevelId > 0) {
        this.onSteamGameWindow(matched);
      }
      if (sessionId === DESKTOP_SESSION_ID && matched.toplevelId > 0) {
        this.settleDesktopRootWaiters(matched);
      }
      // 程序窗口首次映射：非阻塞地把桌面窗口（DWA）切到该窗口，恢复
      // "点卡片 → 自动跳到桌面/程序视图"。created 事件晚于 runWineExe，
      // 此时 fire-and-forget startAbility 不会阻塞启动链（冷启动卡死
      // 只在 launch 路径 await startAbility 时发生）。
      if (sessionId !== DESKTOP_SESSION_ID && wasUnmapped && matched.toplevelId > 0)
        this.promoteDesktopSession(matched);
    } else if (toplevelId > 0) {
      this.pendingToplevels.push({ sessionId: sessionId, clientPid: clientPid, toplevelId: toplevelId });
      if (this.pendingToplevels.length > 16) this.pendingToplevels.shift();
    }
  }

  private resolvePendingToplevel(session: RuntimeSession): void {
    let matchIndex = -1;
    for (let index = 0; index < this.pendingToplevels.length; index++) {
      const pending = this.pendingToplevels[index];
      if ((pending.sessionId && pending.sessionId === session.sessionId) ||
        (pending.clientPid > 0 && pending.clientPid === session.pid)) {
        session.toplevelId = pending.toplevelId;
        matchIndex = index;
        break;
      }
    }
    if (matchIndex >= 0) this.pendingToplevels.splice(matchIndex, 1);
  }

  private promoteDesktopSession(session: RuntimeSession): void {
    if (session.automaticForeground === false || session.presentationMode !== WinePresentationMode.DESKTOP ||
      !WineEngineService.getInstance().isReady() || session.toplevelId <= 0) return;
    if (session.steamLaunchNavigation !== undefined &&
        HostWindowTasks.getInstance().navigationSerial() !== session.steamLaunchNavigation) return;
    hilog.info(DOMAIN, '[SESS]', 'auto-promote session=%{public}s tl=%{public}d',
      session.sessionId, session.toplevelId);
    if (session.appId !== DESKTOP_APP_ID &&
      !isWineInfrastructurePath(session.executable)) {
      this.presentGameSession(session);
    }
    const tl = session.toplevelId;
    const sid = session.sessionId;
    // DWA 已在前台显示桌面时，程序窗口会直接出现在桌面合成里，无需再
    // startAbility（引擎就绪瞬间重复 startAbility 偶发 201 被拒），只做轻量激活。
    const rootId = WineWindowManager.getInstance().getDesktopRootId();
    if (rootId > 0 && WineWindowManager.getInstance().isDesktopAbilityForeground(rootId)) {
      try { testNapi.activateWineSession(sid); } catch (_) {}
      try { testNapi.raiseToplevel(tl); } catch (_) {}
      return;
    }
    this.resume(session).catch((err: Error) => {
      hilog.warn(DOMAIN, '[SESS]',
        'auto-promote resume failed sid=%{public}s name=%{public}s msg=%{public}s',
        sid, err.name, err.message);
    });
    this.schedulePromoteRetry(sid, tl, 0);
  }

  private presentGameSession(session: RuntimeSession): void {
    try {
      // Steam is the launcher shell: keep its desktop coordinate space and
      // multiwindow UI intact. Only the actual game's canvas is magnified.
      const presented = session.appId === STEAM_CLIENT_ID ? GameModeService.presentDesktop() :
        GameModeService.present(session.toplevelId);
      if (!presented) return;
    } catch (_) { return; }
    GameModeService.noteActiveApp(session.appId);
    this.gameReturnSession = session;
    if (this.gameReturnTimer < 0) {
      this.gameReturnTimer = setInterval((): void => this.checkGameReturn(), 750);
    }
  }

  private stopGameReturnMonitor(): void {
    if (this.gameReturnTimer >= 0) clearInterval(this.gameReturnTimer);
    this.gameReturnTimer = -1;
    this.gameReturnSession = null;
  }

  private checkGameReturn(): void {
    const session = this.gameReturnSession;
    if (!session || !GameModeService.enabled()) { this.stopGameReturnMonitor(); return; }
    const tasks = HostWindowTasks.getInstance();
    // Splash/replacement windows and a surviving process are not game exit.
    // Failed native queries retain the session; never infer exit from an error.
    try {
      const native = testNapi.getWineSession(session.sessionId) as NativeWineSessionInfo | null;
      if (native && native.state !== 'stopped' && native.state !== 'error') return;
      const processes = testNapi.getProcessList() as NativeProcessInfo[];
      if (!Array.isArray(processes) || processes.some((process: NativeProcessInfo): boolean =>
        process.state === 'running' && (process.sessionId === session.sessionId || process.pid === session.pid))) return;
    } catch (_) { return; }
    if (tasks.snapshot().some((task): boolean => task.sessionId === session.sessionId)) return;
    this.stopGameReturnMonitor();
    // Returning to the library or another window explicitly wins over auto return.
    if (tasks.isLauncherForeground() || tasks.hasForegroundTask()) return;
    const card = SteamLocalService.getInstance().getCards().find((item: AppDescriptor): boolean => item.id === session.appId);
    const steamGame = !!card?.steam?.appId || session.appId.startsWith('steam-default-');
    const client = steamGame && session.steamLaunchNavigation === undefined ?
      Array.from(this.sessions.values()).find((item: RuntimeSession): boolean =>
      item.appId === STEAM_CLIENT_ID && item.state === SessionState.RUNNING) : undefined;
    if (client) {
      // Reuse the current Windows Steam session; do not relaunch its client.
      this.resume(client).catch((error: Error): void => {
        hilog.warn(DOMAIN, '[SESS]', 'Game return to Steam failed: %{public}s', error.message);
      });
    } else {
      tasks.showLauncher().catch((error: Error): void => {
        hilog.warn(DOMAIN, '[SESS]', 'Game return to library failed: %{public}s', error.message);
      });
    }
  }

  private isVenusExclusiveSmoke(appId: string): boolean {
    return VENUS_EXCLUSIVE_APP_IDS.indexOf(appId) >= 0;
  }

  private isVenusExclusiveExecutable(path: string): boolean {
    const normalized = normalizeLaunchPath(path).toLowerCase();
    return normalized.endsWith('/builtin-tests/winehua_d3d_switch_cube.exe') ||
      normalized.endsWith('/vpp-builtin-tests/winehua_d3d_switch_cube.exe') ||
      /\/(?:vkd3d\/demos|vpp-builtin-tests)\/(?:gears|triangle)\.exe$/.test(normalized) ||
      /\/smoke\/(?:x64\/|x86\/)?(?:winehua_d3d_switch_cube|gears|triangle)\.exe$/.test(normalized);
  }

  private async stopVenusExclusivePeers(app: AppDescriptor): Promise<void> {
    if (!this.isVenusExclusiveSmoke(app.id)) return;
    const target = normalizeLaunchPath(app.launchTarget.executable).toLowerCase().split('/').pop();
    const peerSessions = new Set<string>();
    this.sessions.forEach((session: RuntimeSession): void => {
      if (session.appId !== app.id && this.isVenusExclusiveSmoke(session.appId)) peerSessions.add(session.sessionId);
    });
    const isPeer = (process: NativeProcessInfo): boolean =>
      process.state === 'running' && (peerSessions.has(process.sessionId ?? '') ||
        (this.isVenusExclusiveExecutable(process.path) &&
          normalizeLaunchPath(process.path).toLowerCase().split('/').pop() !== target));
    const peers = this.getNativeProcesses().filter(isPeer);
    if (peers.length === 0) return;
    for (const process of peers) {
      try {
        if (process.sessionId && process.sessionId.length > 0) {
          testNapi.stopWineSession(process.sessionId);
        } else {
          testNapi.killProcess(process.pid);
        }
      } catch (_) {}
    }
    const deadline = Date.now() + 3000;
    while (this.getNativeProcesses().some(isPeer)) {
      if (Date.now() >= deadline) throw new Error('上一项图形测试仍在退出，请关闭它后重试');
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 100); });
    }
  }

  private getNativeProcesses(): NativeProcessInfo[] {
    try {
      return testNapi.getProcessList() as NativeProcessInfo[];
    } catch (_) {
      return [];
    }
  }

  private async ensureDesktopSession(): Promise<RuntimeSession | null> {
    // 桌面根注册事件或引擎失败信号是唯二的终止条件；首次 prefix 初始化慢
    // 只会让等待更久，不会把“还在正常初始化”误判成失败。
    return this.waitForDesktopRoot();
  }

  /** 事件驱动地等待桌面根注册（toplevelId > 0），不做 resume/startAbility。
   *  root 注册（created/desktop_root 事件或状态同步发现）即成功放行，引擎
   *  ERROR/STOPPED 即明确失败；不依赖固定秒数轮询。 */
  private async waitForDesktopRootRegistered(): Promise<RuntimeSession | null> {
    const existing = this.sessions.get(DESKTOP_SESSION_ID) ?? null;
    if (existing && existing.toplevelId > 0) return existing;
    let session = this.syncDesktopSessionFromNative();
    if (session && session.toplevelId > 0) return session;
    return new Promise<RuntimeSession | null>((resolve: (result: RuntimeSession | null) => void): void => {
      let completed = false;
      let poll = -1;
      let timeout = -1;
      const finish = (result: RuntimeSession | null): void => {
        if (completed) return;
        completed = true;
        if (poll >= 0) clearInterval(poll);
        if (timeout >= 0) clearTimeout(timeout);
        const index = this.desktopRootWaiters.indexOf(finish);
        if (index >= 0) this.desktopRootWaiters.splice(index, 1);
        resolve(result);
      };
      this.desktopRootWaiters.push(finish);
      timeout = setTimeout(() => finish(null), 20000);
      poll = setInterval(() => {
        const current = this.syncDesktopSessionFromNative();
        if (current && current.toplevelId > 0) finish(current);
      }, 250);
      // 订阅后再查一次，避免 root 在“检查”与“订阅”之间注册而漏掉事件。
      const recheck = this.syncDesktopSessionFromNative();
      if (recheck && recheck.toplevelId > 0) {
        finish(recheck);
        return;
      }
      const engineState = WineEngineService.getInstance().getState();
      if (engineState !== EngineState.READY &&
        engineState !== EngineState.PREPARING &&
        engineState !== EngineState.SWITCHING) {
        finish(null);
      }
    });
  }

  /** 等待 explorer surface 关联为 desktop root；不创建或重置任何 Wine 资源。
   *  在注册等待之上补一次前台激活（仅当 DesktopAbility 未在前台时）。 */
  private async waitForDesktopRoot(): Promise<RuntimeSession | null> {
    const session = await this.waitForDesktopRootRegistered();
    if (!session || session.toplevelId <= 0) return null;
    if (!WineWindowManager.getInstance().isDesktopAbilityForeground(session.toplevelId)) {
      await this.resume(session);
    }
    return session;
  }

  private syncDesktopSessionFromNative(): RuntimeSession | null {
    let nativeSession: NativeWineSessionInfo | null = null;
    try {
      nativeSession = testNapi.getWineSession(DESKTOP_SESSION_ID) as NativeWineSessionInfo | null;
    } catch (_) {
      nativeSession = null;
    }
    if (!nativeSession || nativeSession.pid <= 0) {
      const existing = this.sessions.get(DESKTOP_SESSION_ID) ?? null;
      if (existing && existing.toplevelId > 0 &&
        WineEngineService.getInstance().getState() === EngineState.READY) {
        return existing;
      }
      this.sessions.delete(DESKTOP_SESSION_ID);
      return null;
    }
    const session = this.upsertDesktopSession(nativeSession.toplevelId, nativeSession.pid);
    if (session.toplevelId > 0) this.settleDesktopRootWaiters(session);
    return session;
  }

  private settleDesktopRootWaiters(session: RuntimeSession | null): void {
    const waiters = this.desktopRootWaiters;
    this.desktopRootWaiters = [];
    waiters.forEach((resolve: (result: RuntimeSession | null) => void): void => resolve(session));
  }

  /** 自动拉起兜底：startAbility 在引擎就绪瞬间偶发被 AMS 拒绝，1.2s 后若
   *  DWA 仍未切到目标窗口则重试，最多 2 次；会话/窗口已变化则放弃。 */
  private schedulePromoteRetry(sessionId: string, tl: number, attempt: number): void {
    if (attempt >= 2) return;
    setTimeout((): void => {
      const session = this.sessions.get(sessionId);
      if (!session || session.toplevelId !== tl) return;
      if (session.steamLaunchNavigation !== undefined &&
          HostWindowTasks.getInstance().navigationSerial() !== session.steamLaunchNavigation) return;
      const windows = WineWindowManager.getInstance();
      const rootId = windows.getDesktopRootId();
      if (rootId <= 0 || windows.usesEmbeddedDesktopHost() || windows.isDesktopAbilityForeground(rootId)) return;
      hilog.info(DOMAIN, '[SESS]', 'auto-promote retry #%{public}d sid=%{public}s tl=%{public}d',
        attempt + 1, sessionId, tl);
      this.resume(session).catch((err: Error) => {
        hilog.warn(DOMAIN, '[SESS]', 'auto-promote retry failed sid=%{public}s err=%{public}s',
          sessionId, JSON.stringify(err));
      });
      this.schedulePromoteRetry(sessionId, tl, attempt + 1);
    }, 1200);
  }

  private upsertDesktopSession(toplevelId: number, pid: number): RuntimeSession {
    const existing = this.sessions.get(DESKTOP_SESSION_ID);
    if (existing) {
      if (pid > 0) existing.pid = pid;
      if (toplevelId > 0) existing.toplevelId = toplevelId;
      existing.state = SessionState.RUNNING;
      return existing;
    }
    const session: RuntimeSession = {
      sessionId: DESKTOP_SESSION_ID,
      appId: DESKTOP_APP_ID,
      executable: DESKTOP_EXECUTABLE,
      pid: pid > 0 ? pid : 0,
      displayMode: DisplayMode.DESKTOP,
      presentationMode: WinePresentationMode.DESKTOP,
      state: SessionState.RUNNING,
      toplevelId: toplevelId > 0 ? toplevelId : 0,
      startedAt: Date.now()
    };
    this.sessions.set(DESKTOP_SESSION_ID, session);
    this.resolvePendingToplevel(session);
    return session;
  }

  private reconcile(processes: NativeProcessInfo[] = this.getNativeProcesses()): void {
    const steam = SteamLocalService.getInstance();
    // The waiting indicator expires independently. Retain launch ownership
    // until the first window, an explicit stop or the Wine session ends.
    steam.getCards().forEach((card: AppDescriptor): void => {
      steam.processesFor(card, processes).forEach((process: NativeProcessInfo): void => {
        const id = process.sessionId || 'steam-process-' + process.pid;
        if (this.sessions.has(id) || Array.from(this.sessions.values()).some((item: RuntimeSession): boolean => item.pid === process.pid)) return;
        const request = this.pendingSteamGames.get(card.id);
        const sibling = request || !card.steam?.appId ? undefined : Array.from(this.sessions.values()).find((item: RuntimeSession): boolean =>
          item.appId === card.id && item.steamLaunchNavigation !== undefined &&
          processes.some((peer: NativeProcessInfo): boolean => peer.pid === item.pid && peer.state === 'running' &&
            (!peer.sessionId || peer.sessionId === item.sessionId)));
        const session: RuntimeSession = { sessionId: id, appId: card.id, executable: process.path,
          pid: process.pid, displayMode: DisplayMode.DESKTOP,
          presentationMode: WineEngineService.getInstance().getPresentationMode() ?? WinePresentationMode.DESKTOP,
          state: SessionState.RUNNING, toplevelId: 0, startedAt: Date.now(),
          automaticForeground: !!card.steam?.appId,
          steamLaunchNavigation: request?.steamLaunchNavigation ?? sibling?.steamLaunchNavigation };
        this.sessions.set(id, session);
        this.resolvePendingToplevel(session);
        if (session.toplevelId > 0) {
          this.onSteamGameWindow(session);
          this.promoteDesktopSession(session);
        }
        if (card.steam?.appId) void AppSettingsStore.getInstance().recordRecentLaunch(card.id);
      });
    });
    const engineState = WineEngineService.getInstance().getState();
    if (engineState === EngineState.READY &&
      WineEngineService.getInstance().getPresentationMode() === WinePresentationMode.DESKTOP) {
      this.syncDesktopSessionFromNative();
    }
    // desktop_root can arrive before READY. Explorer belongs to @engine/explorer,
    // so this UI session may legitimately have pid=0. Preserve it only while
    // preparing and only when Native still reports this exact live root.
    let preparingRootId = 0;
    if (engineState === EngineState.PREPARING) {
      try { preparingRootId = testNapi.getDesktopRootId() as number; } catch (_) {}
    }
    const activePids: Set<number> = new Set<number>();
    processes.forEach((process: NativeProcessInfo): void => { if (process.state === 'running') activePids.add(process.pid); });
    const removed: string[] = [];
    this.sessions.forEach((session: RuntimeSession, id: string) => {
      if (session.pid > 0 && !activePids.has(session.pid)) removed.push(id);
      if (session.sessionId.startsWith('wine-')) {
        const native = processes.find((process: NativeProcessInfo): boolean => process.pid === session.pid);
        if (native?.sessionId && native.sessionId !== session.sessionId) removed.push(id);
      }
      const awaitingReadyWithRoot = id === DESKTOP_SESSION_ID && preparingRootId > 0 &&
        session.toplevelId === preparingRootId;
      if (session.pid === 0 && engineState !== EngineState.READY && !awaitingReadyWithRoot) removed.push(id);
    });
    removed.forEach((id: string) => {
      const stale = this.sessions.get(id);
      hilog.info(DOMAIN, '[SESS]', 'reconcile removes session=%{public}s pid=%{public}d state=%{public}s',
        id, stale ? stale.pid : -1, stale ? stale.state : 'gone');
      this.sessions.delete(id);
    });
  }

  private onSteamGameWindow(session: RuntimeSession): void {
    const request = this.pendingSteamGames.get(session.appId);
    if (!request) return;
    session.steamLaunchNavigation = request.steamLaunchNavigation;
    this.pendingSteamGames.delete(session.appId);
    hilog.info(DOMAIN, '[SESS]', 'Steam game window app=%{public}s after dispatch ms=%{public}d',
      session.appId, Date.now() - request.startedAt);
  }
}
