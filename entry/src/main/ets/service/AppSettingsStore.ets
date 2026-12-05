import { normalizeGameModeOverride, normalizeGameModeSettings } from '../model/GameModeSettings';
import preferences from '@ohos.data.preferences';
import { normalizePerformanceHud } from '../model/PerformanceHudSettings';
import { normalizeAppGraphicsBackend, normalizeAppOpenGLBackend, normalizeGraphicsBackend,
  normalizeOpenGLBackend, DEFAULT_GRAPHICS_BACKEND, OPENGL_BACKEND_AUTO } from '../model/GraphicsBackendSettings';
import { common } from '@kit.AbilityKit';
import { DeviceCapabilityPolicy } from '../common/DeviceCapabilityPolicy';
import {
  AppSettings,
  AppDescriptor,
  ConsoleCardLayout,
  ConsolePalette,
  ControlBarDirection,
  D3DRendererPreference,
  DesktopWindowMode,
  DisplayMode,
  GlobalSettings,
  GameBackgroundMode,
  HostCursorMode,
  SortMode,
  UiSkin,
  WineLanguage,
  ViewMode,
  cloneVirtualMouseConfig,
  createDefaultAppSettings,
  createDefaultGlobalSettings,
  normalizeGraphicsLaunchPreset,
  normalizeHostCursorMode,
  normalizeAppWineTranslationEngine,
  normalizeWineLanguage,
  normalizeWineTranslationEngine
} from '../model/AppModels';

const STORE_NAME = 'vintage_pomelo_pro';
const GLOBAL_KEY = 'global_settings_v1';
const APP_SETTINGS_KEY = 'app_settings_v1';
const LIBRARY_PATH_KEY = 'library_path_v1';
const CATALOG_CACHE_KEY = 'catalog_cache_v1';
const RECENT_LAUNCHES_KEY = 'recent_launches_v1';
const RECENT_LAUNCHES_V2_KEY = 'recent_launches_v2';
const PLAY_TIME_KEY = 'play_time_v1';
const SGDB_KEY = 'sgdb_api_key_v1';
const DECK_MOTION_KEY = 'deck_motion_v1';
const BENTO_STATE_KEY = 'console_bento_state_v1';
const DXVK_DEPTH_STORAGE_KEY = 'winehua_dxvk_depth_d32_v1';
const RENDER_MODE_KEY = 'winehua_render_mode_v1';
const OPENGL_BACKEND_KEY = 'winehua_opengl_backend_v1';
const ONBOARDING_COMPLETED_KEY = 'onboarding_completed_v1';
// v6 briefly selected single-app on tablets.  Keep the product's desktop
// workflow as the default and migrate only those tablet installations back.
const PLATFORM_DEFAULTS_KEY = 'platform_defaults_v7';

interface BentoState {
  sort?: SortMode;
  order?: string[];
}

export class AppSettingsStore {
  private static instance: AppSettingsStore | null = null;
  private store: preferences.Preferences | null = null;
  private globalListeners: Set<() => void> = new Set<() => void>();
  private portableWriter: ((value: AppSettings) => Promise<void>) | null = null;
  setPortableWriter(writer: (value: AppSettings) => Promise<void>): void { this.portableWriter = writer; }
  reloadConfiguration(): void {
    this.appSettings.clear(); this.lastPlayedAt.clear(); this.playMinutes.clear();
    this.loadGlobal(); this.loadApps(); this.loadRecentLaunches(); this.loadBentoState(); this.loadRenderMode(); this.loadDeckMotion();
    this.libraryPath = this.store?.getSync(LIBRARY_PATH_KEY, '') as string || '';
  }
  async remapAppId(oldId: string, newId: string): Promise<void> {
    if (oldId === newId || !this.store) return;
    const old = this.appSettings.get(oldId);
    if (old && !this.appSettings.has(newId)) {
      const value = this.normalizeAppSettings(old); value.appId = newId;
      await this.saveAppSettings(value, 'portable');
    }
    if (this.appSettings.has(oldId)) await this.removeAppSettings(oldId);
    this.recentLaunches = Array.from(new Set<string>(this.recentLaunches.map((id: string): string => id === oldId ? newId : id)));
    if (this.lastPlayedAt.has(oldId)) this.lastPlayedAt.set(newId, Math.max(this.lastPlayedAt.get(newId) ?? 0, this.lastPlayedAt.get(oldId) ?? 0));
    if (this.playMinutes.has(oldId)) this.playMinutes.set(newId, Math.max(this.playMinutes.get(newId) ?? 0, this.playMinutes.get(oldId) ?? 0));
    this.lastPlayedAt.delete(oldId); this.playMinutes.delete(oldId);
    this.bentoOrder = Array.from(new Set<string>(this.bentoOrder.map((id: string): string => id === oldId ? newId : id)));
    await this.store.put(RECENT_LAUNCHES_KEY, JSON.stringify(this.recentLaunches));
    await this.store.put(RECENT_LAUNCHES_V2_KEY, JSON.stringify(this.mapToRecord(this.lastPlayedAt)));
    await this.store.put(PLAY_TIME_KEY, JSON.stringify(this.mapToRecord(this.playMinutes)));
    await this.setBentoState(this.bentoSort, this.bentoOrder);
  }
  subscribeGlobalChanges(listener: () => void): void { this.globalListeners.add(listener); }
  unsubscribeGlobalChanges(listener: () => void): void { this.globalListeners.delete(listener); }

  private appSettings: Map<string, AppSettings> = new Map<string, AppSettings>();
  private globalSettings: GlobalSettings = createDefaultGlobalSettings();
  // 最近启动的 appId 列表 (最新在前), 持久化, 供"最近"分类使用
  private recentLaunches: string[] = [];
  private lastPlayedAt: Map<string, number> = new Map<string, number>();
  private playMinutes: Map<string, number> = new Map<string, number>();
  private sgdbApiKey: string = '';
  private bentoSort: SortMode = SortMode.RECENT;
  private bentoOrder: string[] = [];
  private bentoWriteChain: Promise<void> = Promise.resolve();
  private libraryPath: string = '';
  private renderMode: string = DEFAULT_GRAPHICS_BACKEND;
  private openGLBackend: string = OPENGL_BACKEND_AUTO;
  private dxvkDepthD32: boolean = false;
  private gpuBcUploadBuilt: boolean = false;
  private onboardingCompleted: boolean = false;

  static getInstance(): AppSettingsStore {
    if (!AppSettingsStore.instance) AppSettingsStore.instance = new AppSettingsStore();
    return AppSettingsStore.instance;
  }

  async initialize(context: common.UIAbilityContext): Promise<void> {
    if (this.store) return;
    this.store = await preferences.getPreferences(context, STORE_NAME);
    try {
      const marker = context.resourceManager.getRawFileContentSync('gpu-bc-upload.flag');
      this.gpuBcUploadBuilt = marker.length === 1 && marker[0] === 49;
    } catch (_) {
      this.gpuBcUploadBuilt = false;
    }
    const hadSavedGlobal = (this.store.getSync(GLOBAL_KEY, '') as string).length > 0;
    this.loadGlobal();
    await this.applyPlatformDefaults();
    this.loadApps();
    this.libraryPath = this.store.getSync(LIBRARY_PATH_KEY, '') as string;
    this.loadRecentLaunches();
    this.loadOnboardingState(hadSavedGlobal);
    this.sgdbApiKey = this.store.getSync(SGDB_KEY, '') as string;
    this.loadBentoState();
    this.loadRenderMode();
    this.dxvkDepthD32 = this.store.getSync(DXVK_DEPTH_STORAGE_KEY, false) === true;
    this.loadDeckMotion();
  }

  private loadBentoState(): void {
    if (!this.store) return;
    try {
      const parsed = JSON.parse(this.store.getSync(BENTO_STATE_KEY, '{}') as string) as BentoState;
      const sort = parsed.sort;
      this.bentoSort = sort === SortMode.NAME || sort === SortMode.PLAY_TIME ||
        sort === SortMode.CUSTOM ? sort : SortMode.RECENT;
      const seen = new Set<string>();
      this.bentoOrder = Array.isArray(parsed.order) ? parsed.order.filter((id: string): boolean => {
        if (typeof id !== 'string' || id.length === 0 || seen.has(id)) return false;
        seen.add(id);
        return true;
      }) : [];
    } catch (_) {
      this.bentoSort = SortMode.RECENT;
      this.bentoOrder = [];
    }
  }

  getBentoSort(): SortMode { return this.bentoSort; }
  getBentoOrder(): string[] { return this.bentoOrder.slice(); }

  async setBentoState(sort: SortMode, order: string[]): Promise<void> {
    this.bentoSort = sort;
    this.bentoOrder = order.slice();
    if (!this.store) return;
    const serialized = JSON.stringify({ sort: sort, order: this.bentoOrder });
    const store = this.store;
    this.bentoWriteChain = this.bentoWriteChain.catch((): void => {}).then(async (): Promise<void> => {
      await store.put(BENTO_STATE_KEY, serialized);
      await store.flush();
    });
    await this.bentoWriteChain;
  }

  private loadDeckMotion(): void {
    const previous = AppStorage.get<boolean>('hmosdeck.motion') ?? true;
    const value = this.store?.getSync(DECK_MOTION_KEY, previous);
    AppStorage.setOrCreate<boolean>('hmosdeck.motion', typeof value === 'boolean' ? value : true);
  }
  async setDeckMotion(enabled: boolean): Promise<void> {
    if (!this.store) return;
    await this.store.put(DECK_MOTION_KEY, enabled);
    await this.store.flush();
    AppStorage.setOrCreate<boolean>('hmosdeck.motion', enabled);
  }

  getSgdbApiKey(): string { return this.sgdbApiKey; }

  async setSgdbApiKey(key: string): Promise<void> {
    this.sgdbApiKey = key.trim();
    if (!this.store) return;
    await this.store.put(SGDB_KEY, this.sgdbApiKey);
    await this.store.flush();
  }

  private normalizeRenderMode(value: string): string {
    if (value === 'dxvk_modern_2_6') {
      return 'dxvk_2_6';
    }
    if (value === 'dxvk_legacy') {
      return 'dxvk_1_10';
    }
    return normalizeGraphicsBackend(value);
  }

  private dxvkPreferenceOf(mode: string): string {
    if (mode === 'dxvk_2_6') {
      return 'dxvk_modern_2_6';
    }
    if (mode === 'dxvk9') return 'dxvk_legacy_d3d9';
    if (mode === 'zink') return 'wined3d_zink';
    if (mode === 'virgl') {
      return 'wined3d';
    }
    return 'dxvk_legacy';
  }

  private publishRenderMode(mode: string): void {
    AppStorage.setOrCreate<string>('winehua.render.mode', mode);
    const preference = this.dxvkPreferenceOf(mode);
    AppStorage.setOrCreate<string>('winehua.dxvk.preference', preference);
    AppStorage.setOrCreate<string>('winehua.dxvk.backend', preference);
  }

  private loadRenderMode(): void {
    if (!this.store) {
      this.publishRenderMode(this.renderMode);
      return;
    }
    this.openGLBackend = normalizeOpenGLBackend(this.store.getSync(OPENGL_BACKEND_KEY, OPENGL_BACKEND_AUTO) as string);
    const raw = this.store.getSync(RENDER_MODE_KEY, DEFAULT_GRAPHICS_BACKEND) as string;
    this.renderMode = this.normalizeRenderMode(raw);
    this.publishRenderMode(this.renderMode);
    if (raw !== this.renderMode) {
      void this.store.put(RENDER_MODE_KEY, this.renderMode).then((): void => {
        void this.store?.flush();
      });
    }
  }

  getDxvkDepthD32(): boolean { return this.dxvkDepthD32; }

  async setDxvkDepthD32(enabled: boolean): Promise<void> {
    if (!this.store) throw new Error('设置尚未加载，请稍后重试');
    await this.store.put(DXVK_DEPTH_STORAGE_KEY, enabled);
    await this.store.flush();
    this.dxvkDepthD32 = enabled;
  }

  getRenderMode(): string {
    return this.renderMode;
  }

  async setRenderMode(mode: string): Promise<void> {
    const selected = this.normalizeRenderMode(mode);
    this.renderMode = selected;
    this.publishRenderMode(selected);
    if (!this.store) return;
    await this.store.put(RENDER_MODE_KEY, selected);
    await this.store.flush();
  }

  getOpenGLBackend(): string {
    return this.openGLBackend;
  }

  async setOpenGLBackend(value: string): Promise<void> {
    const selected = normalizeOpenGLBackend(value);
    if (!this.store) throw new Error('设置尚未加载，请稍后重试');
    await this.store.put(OPENGL_BACKEND_KEY, selected);
    await this.store.flush();
    this.openGLBackend = selected;
  }

  /** Restore the v6 tablet default without overwriting other device preferences. */
  private async applyPlatformDefaults(): Promise<void> {
    if (!this.store) return;
    const applied = this.store.getSync(PLATFORM_DEFAULTS_KEY, '') as string;
    if (applied === '1') return;
    if (!DeviceCapabilityPolicy.isTabletDevice()) {
      await this.store.put(PLATFORM_DEFAULTS_KEY, '1');
      await this.store.flush();
      return;
    }
    const current = this.globalSettings;
    this.globalSettings = {
      defaultDisplayMode: DisplayMode.DESKTOP,
      wineLanguage: normalizeWineLanguage(current.wineLanguage),
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode ?? DesktopWindowMode.FULLSCREEN,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: current.box64Preset,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: current.viewMode,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: current.showVirtualControls,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: current.controlBarPositionX,
      controlBarPositionY: current.controlBarPositionY,
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalizeHostCursorMode(current.hostCursorMode),
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    };
    await this.store.put(GLOBAL_KEY, JSON.stringify(this.globalSettings));
    await this.store.put(PLATFORM_DEFAULTS_KEY, '1');
    await this.store.flush();
  }

  private detectManagedWineWindowsHost(): boolean {
    // Device model is commonly just "emulator" for both tablet and PC HVDs.
    // Follow the runtime PC setting as well as the static device class;
    // Edge reports tablet even while running a freeform PC workspace.
    return DeviceCapabilityPolicy.usesManagedWineWindows();
  }

  /** PC/2-in-1 exposes every Wine toplevel through a multiton ArkUI window. */
  usesManagedWineWindows(): boolean {
    // WineWindowManager is created by EntryAbility before the settings store
    // finishes its asynchronous preference load. Detect the host on demand so
    // the first native callback never observes the temporary tablet default.
    return this.detectManagedWineWindowsHost();
  }

  private loadGlobal(): void {
    if (!this.store) return;
    const raw = this.store.getSync(GLOBAL_KEY, '') as string;
    if (!raw) {
      // 全新安装: 无任何存储值时也要应用设备默认 —— 平板默认切边
      // (圆角屏避让), 否则桌面会以全屏出生, 圆角遮挡开始菜单。
      this.globalSettings.desktopWindowMode =
        this.resolveDesktopWindowModeDefault(this.globalSettings.desktopWindowMode);
      return;
    }
    try {
      const stored = JSON.parse(raw) as GlobalSettings;
      const defaults = createDefaultGlobalSettings();
      this.globalSettings = {
        defaultDisplayMode: stored.defaultDisplayMode ?? defaults.defaultDisplayMode,
        wineLanguage: normalizeWineLanguage(stored.wineLanguage),
        desktopOrientation: stored.desktopOrientation ?? defaults.desktopOrientation,
        desktopWindowMode: stored.desktopWindowMode ??
          this.resolveDesktopWindowModeDefault(defaults.desktopWindowMode),
        keepScreenOn: stored.keepScreenOn ?? defaults.keepScreenOn,
        wineTranslationEngine: normalizeWineTranslationEngine(stored.wineTranslationEngine),
        wineDisplayRoute: stored.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
        systemOpenEnabled: stored.systemOpenEnabled === true,
        box64Preset: stored.box64Preset ?? defaults.box64Preset,
        desktopInputProfileId: stored.desktopInputProfileId ?? defaults.desktopInputProfileId,
        gameModeEnabled: stored.gameModeEnabled === true,
        gameMode: normalizeGameModeSettings(stored.gameMode),
        viewMode: stored.viewMode ?? defaults.viewMode,
        uiSkin: stored.uiSkin === UiSkin.CONSOLE || stored.uiSkin === UiSkin.DECK ? UiSkin.DECK : UiSkin.CLASSIC,
        consoleCardLayout: stored.consoleCardLayout === ConsoleCardLayout.BENTO_TILES ?
          ConsoleCardLayout.BENTO_TILES : ConsoleCardLayout.FOCUS_3D,
        consolePalette: stored.consolePalette === ConsolePalette.BLUE ||
          stored.consolePalette === ConsolePalette.PEARL ? stored.consolePalette : ConsolePalette.VIOLET,
        themeMode: stored.themeMode ?? defaults.themeMode,
        useGlassEffect: stored.useGlassEffect ?? defaults.useGlassEffect,
        usePageBackground: stored.usePageBackground ?? defaults.usePageBackground,
        pageBackgroundUri: stored.pageBackgroundUri ?? defaults.pageBackgroundUri,
        virtualInputEnabled: stored.virtualInputEnabled ?? defaults.virtualInputEnabled,
        showVirtualControls: stored.showVirtualControls ?? defaults.showVirtualControls,
        autoHideVirtualControls: stored.autoHideVirtualControls ?? defaults.autoHideVirtualControls,
        controlBarDirection: stored.controlBarDirection ?? ControlBarDirection.AUTO,
        controlBarPositionX: Math.max(0, Math.min(1,
          stored.controlBarPositionX ?? defaults.controlBarPositionX)),
        controlBarPositionY: Math.max(0, Math.min(1,
          stored.controlBarPositionY ?? defaults.controlBarPositionY)),
        virtualMouseConfig: cloneVirtualMouseConfig(stored.virtualMouseConfig ?? defaults.virtualMouseConfig),
        hostCursorMode: normalizeHostCursorMode(stored.hostCursorMode),
        controlOpacity: stored.controlOpacity ?? defaults.controlOpacity,
        gamepadDeadzone: stored.gamepadDeadzone ?? defaults.gamepadDeadzone,
        controllerOutputMode: (stored.controllerOutputMode === 'keyboard_legacy')
          ? 'keyboard_legacy' : 'dinput',
        outputScale: stored.outputScale ?? defaults.outputScale,
        d3dRendererPreference: stored.d3dRendererPreference ?? D3DRendererPreference.DXVK,
        preserveUserDataOnReset: stored.preserveUserDataOnReset ?? defaults.preserveUserDataOnReset,
        showFpsHud: stored.showFpsHud ?? false,
        performanceHud: normalizePerformanceHud(stored.performanceHud)
      };
    } catch (_) {
      this.globalSettings = createDefaultGlobalSettings();
    }
  }

  /** Rounded-screen tablets keep the desktop inside the safe area by default so
   * the start menu is never clipped; other device classes stay immersive. */
  private resolveDesktopWindowModeDefault(fallback: DesktopWindowMode): DesktopWindowMode {
    if (DeviceCapabilityPolicy.usesManagedWineWindows()) {
      return DeviceCapabilityPolicy.isTabletPcMode() ? DesktopWindowMode.FULLSCREEN : DesktopWindowMode.FLOATING;
    }
    return DeviceCapabilityPolicy.isTabletDevice() ? DesktopWindowMode.SAFE_AREA : fallback;
  }

  private loadApps(): void {
    if (!this.store) return;
    const raw = this.store.getSync(APP_SETTINGS_KEY, '') as string;
    if (!raw) return;
    try {
      const values = JSON.parse(raw) as AppSettings[];
      values.forEach((value: AppSettings) => this.appSettings.set(value.appId, this.normalizeAppSettings(value)));
    } catch (_) {
      this.appSettings.clear();
    }
  }

  private normalizeAppSettings(value: AppSettings): AppSettings {
    const defaults = createDefaultAppSettings(value.appId);
    return {
      appId: value.appId,
      customTitle: value.customTitle ?? defaults.customTitle,
      customCover: value.customCover ?? defaults.customCover,
      backgroundMode: value.backgroundMode === GameBackgroundMode.MANUAL ?
        GameBackgroundMode.MANUAL : GameBackgroundMode.AUTO,
      manualBackgroundPath: value.manualBackgroundPath ?? '',
      favorite: value.favorite ?? defaults.favorite,
      wineTranslationEngine: normalizeAppWineTranslationEngine(value.wineTranslationEngine),
      box64Preset: value.box64Preset ?? defaults.box64Preset,
      graphicsLaunchPreset: normalizeGraphicsLaunchPreset(
        value.graphicsLaunchPreset ?? defaults.graphicsLaunchPreset),
      graphicsBackend: normalizeAppGraphicsBackend(value.graphicsBackend ?? 'default'),
      openGLBackend: normalizeAppOpenGLBackend(value.openGLBackend),
      steamOpenGL33: value.steamOpenGL33 === true,
      gpuBcUpload: value.gpuBcUpload === true,
      gameModeOverride: normalizeGameModeOverride(value.gameModeOverride),
      gameModeSettings: value.gameModeSettings ? normalizeGameModeSettings(value.gameModeSettings) : undefined,
      dxvkFloatControls: value.dxvkFloatControls !== false,
      fexStrictPrecision: value.fexStrictPrecision === true,
      disableMfDxgiDeviceManager: value.disableMfDxgiDeviceManager ?? defaults.disableMfDxgiDeviceManager,
      preferMfMpeg4Handler: value.preferMfMpeg4Handler ?? defaults.preferMfMpeg4Handler,
      executable: value.executable ?? defaults.executable,
      arguments: value.arguments ?? defaults.arguments,
      workingDirectory: value.workingDirectory ?? defaults.workingDirectory,
      displayModeOverride: value.displayModeOverride ?? defaults.displayModeOverride,
      inputProfileId: value.inputProfileId ?? defaults.inputProfileId,
      prefixId: value.prefixId ?? defaults.prefixId
    };
  }

  getGlobalSettings(): GlobalSettings {
    return this.globalSettings;
  }

  hasGpuBcUpload(): boolean {
    return this.gpuBcUploadBuilt;
  }

  async saveGlobalSettings(value: GlobalSettings): Promise<void> {
    this.globalSettings = value;
    if (!this.store) return;
    const raw = this.store.getSync(GLOBAL_KEY, '') as string;
    const preserved = JSON.parse(raw || '{}') as Record<string, string>;
    const changed = JSON.parse(JSON.stringify(value)) as Record<string, string>;
    Object.keys(changed).forEach((key: string): void => { preserved[key] = changed[key]; });
    await this.store.put(GLOBAL_KEY, JSON.stringify(preserved));
    await this.store.flush();
    this.globalListeners.forEach((listener: () => void): void => listener());
  }

  async setViewMode(value: ViewMode): Promise<void> {
    const current = this.globalSettings;
    await this.saveGlobalSettings({
      defaultDisplayMode: current.defaultDisplayMode,
      wineLanguage: current.wineLanguage,
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: current.box64Preset,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: value,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: current.showVirtualControls,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: current.controlBarPositionX,
      controlBarPositionY: current.controlBarPositionY,
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalizeHostCursorMode(current.hostCursorMode),
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    });
  }

  async setDefaultDisplayMode(value: DisplayMode): Promise<void> {
    const current = this.globalSettings;
    await this.saveGlobalSettings({
      defaultDisplayMode: value,
      wineLanguage: current.wineLanguage,
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: current.box64Preset,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: current.viewMode,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: current.showVirtualControls,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: current.controlBarPositionX,
      controlBarPositionY: current.controlBarPositionY,
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalizeHostCursorMode(current.hostCursorMode),
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    });
  }

  async setControlBarPosition(x: number, y: number): Promise<void> {
    const current = this.globalSettings;
    await this.saveGlobalSettings({
      defaultDisplayMode: current.defaultDisplayMode,
      wineLanguage: current.wineLanguage,
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: current.box64Preset,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: current.viewMode,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: current.showVirtualControls,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: Math.max(0, Math.min(1, x)),
      controlBarPositionY: Math.max(0, Math.min(1, y)),
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalizeHostCursorMode(current.hostCursorMode),
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    });
  }

  /** 持久化虚拟按键开关: 桌面重开时按用户最后设定恢复, 不再每次自动弹出。 */
  async setShowVirtualControls(value: boolean): Promise<void> {
    const current = this.globalSettings;
    await this.saveGlobalSettings({
      defaultDisplayMode: current.defaultDisplayMode,
      wineLanguage: current.wineLanguage,
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: current.box64Preset,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: current.viewMode,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: value,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: current.controlBarPositionX,
      controlBarPositionY: current.controlBarPositionY,
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalizeHostCursorMode(current.hostCursorMode),
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    });
  }

  async setBox64Preset(value: string): Promise<void> {
    const current = this.globalSettings;
    await this.saveGlobalSettings({
      defaultDisplayMode: current.defaultDisplayMode,
      wineLanguage: current.wineLanguage,
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: value,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: current.viewMode,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: current.showVirtualControls,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: current.controlBarPositionX,
      controlBarPositionY: current.controlBarPositionY,
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalizeHostCursorMode(current.hostCursorMode),
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    });
  }

  async setHostCursorMode(value: HostCursorMode): Promise<void> {
    const normalized = normalizeHostCursorMode(value);
    const current = this.globalSettings;
    if (normalizeHostCursorMode(current.hostCursorMode) === normalized &&
      current.hostCursorMode === normalized) {
      return;
    }
    await this.saveGlobalSettings({
      defaultDisplayMode: current.defaultDisplayMode,
      wineLanguage: current.wineLanguage,
      desktopOrientation: current.desktopOrientation,
      desktopWindowMode: current.desktopWindowMode,
      gameModeEnabled: current.gameModeEnabled === true,
      gameMode: normalizeGameModeSettings(current.gameMode),
      keepScreenOn: current.keepScreenOn,
      wineTranslationEngine: normalizeWineTranslationEngine(current.wineTranslationEngine),
      wineDisplayRoute: current.wineDisplayRoute === 'x11' ? 'x11' : 'wayland',
      systemOpenEnabled: current.systemOpenEnabled === true,
      box64Preset: current.box64Preset,
      desktopInputProfileId: current.desktopInputProfileId,
      viewMode: current.viewMode,
      uiSkin: current.uiSkin,
      consoleCardLayout: current.consoleCardLayout,
      consolePalette: current.consolePalette,
      themeMode: current.themeMode,
      useGlassEffect: current.useGlassEffect,
      usePageBackground: current.usePageBackground,
      pageBackgroundUri: current.pageBackgroundUri,
      virtualInputEnabled: current.virtualInputEnabled,
      showVirtualControls: current.showVirtualControls,
      autoHideVirtualControls: current.autoHideVirtualControls,
      controlBarDirection: current.controlBarDirection,
      controlBarPositionX: current.controlBarPositionX,
      controlBarPositionY: current.controlBarPositionY,
      virtualMouseConfig: cloneVirtualMouseConfig(current.virtualMouseConfig),
      hostCursorMode: normalized,
      controlOpacity: current.controlOpacity,
      gamepadDeadzone: current.gamepadDeadzone,
      controllerOutputMode: current.controllerOutputMode ?? 'dinput',
      outputScale: current.outputScale,
      d3dRendererPreference: current.d3dRendererPreference,
      preserveUserDataOnReset: current.preserveUserDataOnReset,
      showFpsHud: current.showFpsHud,
      performanceHud: normalizePerformanceHud(current.performanceHud)
    });
  }

  getAppSettings(appId: string): AppSettings {
    return this.appSettings.get(appId) ?? createDefaultAppSettings(appId);
  }

  async saveAppSettings(value: AppSettings, source: string = 'local'): Promise<void> {
    this.appSettings.set(value.appId, this.normalizeAppSettings(value));
    if (!this.store) return;
    const values: AppSettings[] = [];
    this.appSettings.forEach((item: AppSettings) => values.push(item));
    await this.store.put(APP_SETTINGS_KEY, JSON.stringify(values));
    await this.store.flush();
    if (source === 'local' && this.portableWriter) await this.portableWriter(value);
  }

  async removeAppSettings(appId: string): Promise<void> {
    this.appSettings.delete(appId);
    if (!this.store) return;
    const values: AppSettings[] = [];
    this.appSettings.forEach((item: AppSettings) => values.push(item));
    await this.store.put(APP_SETTINGS_KEY, JSON.stringify(values));
    await this.store.flush();
  }

  getLibraryPath(): string {
    return this.libraryPath;
  }

  getCatalogCache(): AppDescriptor[] {
    if (!this.store) return [];
    const raw = this.store.getSync(CATALOG_CACHE_KEY, '') as string;
    if (!raw) return [];
    try {
      return JSON.parse(raw) as AppDescriptor[];
    } catch (_) {
      return [];
    }
  }

  async saveCatalogCache(apps: AppDescriptor[]): Promise<void> {
    if (!this.store) return;
    await this.store.put(CATALOG_CACHE_KEY, JSON.stringify(apps));
    await this.store.flush();
  }

  async removeCachedApp(appId: string): Promise<void> {
    const apps = this.getCatalogCache().filter((item: AppDescriptor) => item.id !== appId);
    await this.saveCatalogCache(apps);
    await this.removeAppSettings(appId);
  }

  async saveLibraryPath(path: string): Promise<void> {
    this.libraryPath = path;
    if (!this.store) return;
    await this.store.put(LIBRARY_PATH_KEY, path);
    await this.store.flush();
  }

  // ── 最近启动 (供"最近"分类, 最新在前, 持久化) ──

  private loadRecentLaunches(): void {
    if (!this.store) return;
    const raw = this.store.getSync(RECENT_LAUNCHES_KEY, '[]') as string;
    try {
      const values = JSON.parse(raw) as string[];
      this.recentLaunches = Array.isArray(values) ? values.filter((v) => typeof v === 'string') : [];
    } catch (_) {
      this.recentLaunches = [];
    }
    try {
      const last = JSON.parse(this.store.getSync(RECENT_LAUNCHES_V2_KEY, '{}') as string) as Record<string, number>;
      Object.keys(last).forEach((id: string): void => {
        if (typeof last[id] === 'number' && isFinite(last[id])) this.lastPlayedAt.set(id, last[id]);
      });
      const played = JSON.parse(this.store.getSync(PLAY_TIME_KEY, '{}') as string) as Record<string, number>;
      Object.keys(played).forEach((id: string): void => {
        if (typeof played[id] === 'number' && isFinite(played[id])) this.playMinutes.set(id, played[id]);
      });
    } catch (_) {
      this.lastPlayedAt.clear();
      this.playMinutes.clear();
    }
  }

  /** 记录一次程序启动: 插入最前 (最近), 去重, 上限 20 条, 持久化。 */
  async recordRecentLaunch(appId: string): Promise<void> {
    if (!appId) return;
    this.recentLaunches = this.recentLaunches.filter((id: string) => id !== appId);
    this.recentLaunches.unshift(appId);
    if (this.recentLaunches.length > 20) {
      this.recentLaunches = this.recentLaunches.slice(0, 20);
    }
    this.lastPlayedAt.set(appId, Date.now());
    if (!this.store) return;
    await this.store.put(RECENT_LAUNCHES_KEY, JSON.stringify(this.recentLaunches));
    await this.store.put(RECENT_LAUNCHES_V2_KEY, JSON.stringify(this.mapToRecord(this.lastPlayedAt)));
    await this.store.flush();
  }

  private mapToRecord(values: Map<string, number>): Record<string, number> {
    const result: Record<string, number> = {};
    values.forEach((value: number, key: string): void => { result[key] = value; });
    return result;
  }

  getLastPlayedAt(appId: string): number { return this.lastPlayedAt.get(appId) ?? 0; }
  getPlayMinutes(appId: string): number { return this.playMinutes.get(appId) ?? 0; }

  async addPlayMinutes(appId: string, minutes: number): Promise<void> {
    if (!appId || minutes <= 0) return;
    this.playMinutes.set(appId, (this.playMinutes.get(appId) ?? 0) + minutes);
    if (!this.store) return;
    await this.store.put(PLAY_TIME_KEY, JSON.stringify(this.mapToRecord(this.playMinutes)));
    await this.store.flush();
  }

  /** 绝对值覆盖 (Steam 库匹配用, 避免重复匹配时累加)。 */
  async setPlayMinutes(appId: string, minutes: number): Promise<void> {
    if (!appId || minutes < 0) return;
    this.playMinutes.set(appId, Math.round(minutes));
    if (!this.store) return;
    await this.store.put(PLAY_TIME_KEY, JSON.stringify(this.mapToRecord(this.playMinutes)));
    await this.store.flush();
  }

  /** 最近启动的 appId 列表 (最新在前)。 */
  getRecentLaunches(): string[] {
    return this.recentLaunches.slice();
  }

  private loadOnboardingState(hadSavedGlobal: boolean): void {
    if (!this.store) return;
    const raw = this.store.getSync(ONBOARDING_COMPLETED_KEY, '') as string;
    if (raw === '1') {
      this.onboardingCompleted = true;
    } else if (raw === '0') {
      this.onboardingCompleted = false;
    } else {
      // 全新安装（无历史全局设置与启动记录）默认展示新手指引；老用户升级不打扰。
      this.onboardingCompleted = hadSavedGlobal || this.recentLaunches.length > 0;
    }
  }

  hasCompletedOnboarding(): boolean {
    return this.onboardingCompleted;
  }

  async setOnboardingCompleted(completed: boolean): Promise<void> {
    this.onboardingCompleted = completed;
    if (!this.store) return;
    await this.store.put(ONBOARDING_COMPLETED_KEY, completed ? '1' : '0');
    await this.store.flush();
  }
}
