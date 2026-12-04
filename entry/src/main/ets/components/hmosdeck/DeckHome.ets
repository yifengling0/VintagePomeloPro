import { AppDescriptor, AppSource } from '../../model/AppModels';
import { builtinCoverResource } from '../../model/BuiltinArtwork';
import { SteamClientAction } from '../../model/SteamClientModels';
import { DeckSteamGame, windowsDeckSteamGames } from '../../model/DeckSteamLibrary';
import { SteamClientService } from '../../service/SteamClientService';
import { AppSettingsStore } from '../../service/AppSettingsStore';
import { SteamArtworkListener, SteamArtworkService } from '../../service/SteamArtworkService';
import { InputDispatcher } from '../../service/InputDispatcher';
import { GamepadConnectionListener, GamepadManager, GamepadNavigationListener } from '../../service/GamepadManager';
import { HostWindowTasks, HostWindowTask } from '../../service/HostWindowTasks';
import { promptAction, LengthMetrics } from '@kit.ArkUI';
import { DeckBackdrop } from './DeckBackdrop';
import { DeckArtwork } from './DeckArtwork';
import { DeckMotion } from './DeckMotion';
import { DeviceCapabilityPolicy } from '../../common/DeviceCapabilityPolicy';
import { deckLayout, DeckLayout } from '../../model/DeckLayout';
import { DeckCoverBounds, DeckLaunchArtwork } from '../../model/DeckLaunchArtwork';
import inputMethod from '@ohos.inputMethod';

// Native ArkUI shell; the official client continues to own Steam account and commerce UI.
@Component
export struct DeckHome {
  @Prop @Watch('visibilityChanged') active: boolean = false;
  @Prop localGames: AppDescriptor[] = [];
  @Prop @Watch('refresh') windowsSteamGames: AppDescriptor[] = [];
  @Prop startingSteamIds: string[] = [];
  onRefresh: () => Promise<void> = async (): Promise<void> => {};
  onClassic: () => void = (): void => {};
  onExitGameMode: () => void = (): void => {};
  onSettings: () => void = (): void => {};
  onResources: () => void = (): void => {};
  onBackHandler: (handler: (() => boolean) | null) => void = (_handler: (() => boolean) | null): void => {};
  onMembership: () => void = (): void => {};
  onSupport: () => void = (): void => {};
  onLocalLaunch: (game: AppDescriptor, artwork: DeckLaunchArtwork) => Promise<void> =
    async (_game: AppDescriptor, _artwork: DeckLaunchArtwork): Promise<void> => {};
  onLocalSettings: (game: AppDescriptor) => void = (_game: AppDescriptor): void => {};
  localArtwork: (game: AppDescriptor) => string = (game: AppDescriptor): string => game.backgroundPath ?? '';
  @Prop gameMode: boolean = false;
  @State private games: DeckSteamGame[] = [];
  @State private page: string = 'steam';
  @State private selected: string = '';
  @State private query: string = '';
  @State private libraryTab: string = 'steam';
  @State private widthVp: number = 1000;
  @State private heightVp: number = 650;
  @State private busy: boolean = false;
  @State private steamReady: boolean = SteamClientService.getInstance().installed();
  @State private error: string = '';
  @State private steamRunning: boolean = false;
  @State private tasks: HostWindowTask[] = [];
  @State private artRevision: number = 0;
  @State private sheet: boolean = false;
  @State private sheetLift: number = 0;
  @State private sheetSink: number = 0;
  @State private sheetPull: number = 0;
  @State private sheetOpen: boolean = false;
  @State private sheetPieces: boolean = false;
  @State private sheetKind: string = 'steam';
  @State private focus: string = '';
  @State private hovered: string = '';
  @State private pressed: string = '';
  @State private entered: boolean = false;
  @State private pulse: number = 0;
  @State private btnSheen: number = 0;
  @State private gamepadConnected: boolean = GamepadManager.getInstance().isConnected();
  @State private clockText: string = '';
  @State private libraryAccent: string = '#281A9FFF';
  @StorageLink('hmosdeck.motion') @Watch('motionChanged') private motion: boolean = true;
  @StorageLink('vpp.launcher.foreground') @Watch('launcherForegroundChanged') private launcherForeground: boolean = true;
  private timer: number = -1;
  private sheetTimers: number[] = [];
  private sheetGeneration: number = 0;
  private entryTimer: number = -1;
  private ambientTimer: number = -1;
  private focusTimer: number = -1;
  private returnFocus: string = '';
  private launchFocus: string = '';
  private restoreAfterLaunch: boolean = false;
  private artworkListener: SteamArtworkListener | null = null;
  private connectionListener: GamepadConnectionListener | null = null;
  private navigation: GamepadNavigationListener | null = null;
  private navigationActive: boolean = false;
  private lastNavigation: number = 0;
  private scroll: Scroller = new Scroller();

  aboutToAppear(): void {
    if (this.gameMode) { this.page = 'library'; this.libraryTab = 'all'; }
    this.onBackHandler((): boolean => this.handleBack());
    this.artworkListener = (): void => { this.artRevision++; };
    SteamArtworkService.getInstance().subscribe(this.artworkListener);
    this.connectionListener = (connected: boolean): void => { this.gamepadConnected = connected; };
    GamepadManager.getInstance().subscribeConnection(this.connectionListener);
    this.navigation = (code: number): boolean => this.navigate(code);
    this.visibilityChanged();
    this.timer = setInterval((): void => { if (this.active && !this.busy) this.refresh(); }, 5000);
  }
  aboutToDisappear(): void {
    this.onBackHandler(null);
    if (this.timer >= 0) clearInterval(this.timer);
    this.cancelFocusRestore();
    this.cancelMotion();
    if (this.artworkListener) SteamArtworkService.getInstance().unsubscribe(this.artworkListener);
    if (this.connectionListener) GamepadManager.getInstance().unsubscribeConnection(this.connectionListener);
    this.detachNavigation();
  }
  private formatClock(): string {
    const now = new Date();
    const hh = now.getHours().toString().padStart(2, '0');
    const mm = now.getMinutes().toString().padStart(2, '0');
    return hh + ':' + mm;
  }
  private accentForSeed(seed: string): string {
    const tones = ['#321A9FFF', '#32D4AF37', '#328B5CF6', '#322DD4BF', '#32F59E0B'];
    let hash = 0;
    for (let i = 0; i < seed.length; i++) hash = (hash * 31 + seed.charCodeAt(i)) >>> 0;
    return tones[hash % tones.length];
  }
  private setLibraryAccent(seed: string): void {
    const next = this.accentForSeed(seed);
    if (next === this.libraryAccent) return;
    if (!this.motion) { this.libraryAccent = next; return; }
    this.getUIContext().animateTo({ duration: 380, curve: DeckMotion.ease }, (): void => { this.libraryAccent = next; });
  }
  private startAmbientMotion(): void {
    if (this.ambientTimer >= 0) clearTimeout(this.ambientTimer);
    this.ambientTimer = -1;
    this.getUIContext().animateTo({ duration: 0 }, (): void => { this.pulse = 0; this.btnSheen = 0; });
    if (!this.active || !this.motion) return;
    this.ambientTimer = setTimeout((): void => {
      this.ambientTimer = -1;
      if (!this.active || !this.motion) return;
      this.getUIContext().animateTo({ duration: 2200, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut },
        (): void => { this.pulse = 1; });
      this.getUIContext().animateTo({ duration: 4800, iterations: -1, curve: Curve.EaseInOut },
        (): void => { this.btnSheen = 1; });
    }, 64);
  }
  private visibilityChanged(): void {
    this.cancelFocusRestore();
    if (this.active) {
      this.refresh();
      this.scheduleFocusRestore();
      if (this.navigation && !this.navigationActive) {
        GamepadManager.getInstance().releaseAll();
        GamepadManager.getInstance().subscribeNavigation(this.navigation); this.navigationActive = true;
      }
      if (this.entryTimer >= 0) clearTimeout(this.entryTimer);
      this.entered = !this.motion;
      if (this.motion) this.entryTimer = setTimeout((): void => {
        this.entryTimer = -1;
        if (this.active) this.getUIContext().animateTo({ duration: 200, curve: DeckMotion.ease }, (): void => { this.entered = true; });
      }, 16);
      this.startAmbientMotion();
    } else {
      if (this.focus) this.returnFocus = this.focus;
      this.detachNavigation(); this.pressed = ''; this.hovered = '';
      this.cancelMotion(); this.settleSheet(false);
    }
  }
  private launcherForegroundChanged(): void {
    if (this.launcherForeground && this.active) this.scheduleFocusRestore();
    else this.cancelFocusRestore();
  }

  private scheduleFocusRestore(): void {
    this.cancelFocusRestore();
    if (!this.active || !this.launcherForeground) return;
    // A native game can bring EntryAbility back without remounting the library.
    this.focusTimer = setTimeout((): void => {
      this.focusTimer = -1;
      if (!this.active || !this.launcherForeground || HostWindowTasks.getInstance().hasForegroundTask()) return;
      if (this.busy) { this.restoreAfterLaunch = true; return; }
      const ids = this.focusIds();
      const preferred = this.launchFocus || this.returnFocus;
      const target = ids.includes(preferred) ? preferred : 'deck-nav-' + (this.page === 'options' ? 'steam' : this.page);
      try {
        if (focusControl.requestFocus(this.scopeId(target)) ||
          focusControl.requestFocus(this.scopeId('deck-nav-' + (this.page === 'options' ? 'steam' : this.page)))) {
          // onFocus applies the highlight to the control that actually took focus.
          inputMethod.getController().stopInputSession();
        }
      } catch (_) {}
      this.launchFocus = '';
    }, 50);
  }

  private cancelFocusRestore(): void {
    if (this.focusTimer >= 0) clearTimeout(this.focusTimer);
    this.focusTimer = -1;
  }
  private handleBack(): boolean {
    if (!this.active) return false;
    if (this.busy) return true;
    if (this.sheetOpen) { this.closeSheet(); return true; }
    const home = this.gameMode ? 'library' : 'steam';
    if (this.page !== home) { this.choose(home); return true; }
    return false;
  }
  private detachNavigation(): void {
    if (this.navigationActive && this.navigation) GamepadManager.getInstance().unsubscribeNavigation(this.navigation);
    this.navigationActive = false;
  }
  private refresh(): void {
    this.steamReady = SteamClientService.getInstance().installed();
    this.steamRunning = SteamClientService.getInstance().isRunning();
    this.games = windowsDeckSteamGames(this.windowsSteamGames);
    SteamArtworkService.getInstance().ensure(this.games);
    if (!this.games.some((g: DeckSteamGame): boolean => g.key === this.selected)) this.selected = this.games[0]?.key ?? '';
    this.tasks = HostWindowTasks.getInstance().runningTasks();
    this.clockText = this.formatClock();
  }
  private async controlGame(key: string, force: boolean): Promise<void> {
    InputDispatcher.getInstance().releaseAll('launcher-game-close');
    try {
      const accepted = await HostWindowTasks.getInstance().controlGame(key, force);
      promptAction.showToast({ message: accepted ? (force ? '已请求强制结束游戏' : '已请求关闭游戏') : '游戏已结束，请刷新运行列表' });
    } catch (_) {
      promptAction.showToast({ message: '操作未完成，请稍后重试' });
    }
    this.refresh();
  }
  private async refreshLibrary(): Promise<void> {
    try {
      await this.onRefresh();
      this.refresh();
    } catch (_) {
      promptAction.showToast({ message: '游戏库刷新失败，请稍后重试' });
    }
  }
  private cover(game: DeckSteamGame): string {
    return this.artRevision >= 0 ? SteamArtworkService.getInstance().resolve(game.appId, game.cover) : '';
  }
  private filtered(): DeckSteamGame[] {
    if (this.libraryTab !== 'steam' && this.libraryTab !== 'all' && this.libraryTab !== 'recent') return [];
    const query = this.query.trim().toLocaleLowerCase();
    const recent = AppSettingsStore.getInstance().getRecentLaunches();
    return this.games.filter((g: DeckSteamGame): boolean =>
      (this.libraryTab !== 'recent' || recent.includes(g.windowsCard.id)) &&
      (!query || g.name.toLocaleLowerCase().includes(query)))
      .sort((a: DeckSteamGame, b: DeckSteamGame): number => this.libraryTab === 'recent' ?
        recent.indexOf(a.windowsCard.id) - recent.indexOf(b.windowsCard.id) : 0);
  }
  private filteredLocal(): AppDescriptor[] {
    const query = this.query.trim().toLocaleLowerCase();
    const recent = AppSettingsStore.getInstance().getRecentLaunches();
    return this.localGames.filter((g: AppDescriptor): boolean =>
      ((this.libraryTab === 'all' || this.libraryTab === 'recent') ?
        g.source !== AppSource.BUILTIN && (this.libraryTab !== 'recent' || recent.includes(g.id)) :
        this.libraryTab === 'tools' ? g.source === AppSource.BUILTIN :
        this.libraryTab === 'local' && g.source !== AppSource.BUILTIN) &&
      (!query || g.title.toLocaleLowerCase().includes(query))).sort((a: AppDescriptor, b: AppDescriptor): number =>
        this.libraryTab === 'recent' ? recent.indexOf(a.id) - recent.indexOf(b.id) : 0);
  }
  private chooseLibraryTab(tab: string): void {
    HostWindowTasks.getInstance().markLauncherForeground();
    this.launchFocus = '';
    this.libraryTab = tab; this.error = '';
    this.scroll.scrollTo({ xOffset: 0, yOffset: 0 });
  }
  private localCover(game: AppDescriptor): string {
    // Tools have theme-specific bundled art; local game covers remain user-owned.
    if (game.source === AppSource.BUILTIN) return '';
    const path = game.coverPath || this.localArtwork(game);
    return path && !path.includes('://') ? 'file://' + path : path;
  }
  private localBuiltin(game: AppDescriptor): Resource | undefined {
    return game.source === AppSource.BUILTIN ? builtinCoverResource(game.id, true) : undefined;
  }
  private layout(): DeckLayout { return deckLayout(this.widthVp, this.heightVp); }
  private portrait(): boolean { return this.layout().portrait; }
  private tall(): boolean { return this.heightVp > this.widthVp; }
  private columns(): number { return this.layout().columns; }
  private coverHeight(): number { return this.layout().coverHeight; }
  private railWidth(): number { return this.layout().railWidth; }
  private inset(): number { return this.layout().inset; }
  private contentHeight(): number { return this.layout().contentHeight; }
  private railSelected(id: string): boolean { return id === 'deck-nav-' + (this.page === 'options' ? 'steam' : this.page); }
  private scopeId(id: string): string { return this.gameMode ? 'game-' + id : id; }
  private hot(id: string): boolean { return this.focus === id || this.hovered === id; }
  private buttonScale(id: string): number { return this.pressed === id ? 0.955 : this.hot(id) ? 1.02 : 1; }
  private tileScale(id: string): number {
    if (!this.motion) return 1;
    return this.pressed === id ? 0.975 : this.hot(id) ? 1.025 : 1;
  }
  private touch(id: string, event: TouchEvent): void {
    if (event.type === TouchType.Down) { HostWindowTasks.getInstance().markLauncherForeground(); this.pressed = id; }
    else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (this.pressed === id) this.pressed = '';
    }
  }
  private choose(page: string): void {
    HostWindowTasks.getInstance().markLauncherForeground();
    this.closeSheet(); this.error = '';
    const navId = 'deck-nav-' + (page === 'options' ? 'steam' : page);
    this.focus = navId;
    try { focusControl.requestFocus(this.scopeId(navId)); } catch (_) {}
    if (page === this.page) return;
    this.launchFocus = '';
    this.getUIContext().animateTo({ duration: this.motion ? 240 : 0, curve: DeckMotion.ease }, (): void => { this.page = page; });
  }
  private cancelSheetSteps(): void {
    this.sheetGeneration++;
    this.sheetTimers.forEach((timer: number): void => clearTimeout(timer));
    this.sheetTimers = [];
  }
  private cancelMotion(): void {
    this.cancelSheetSteps();
    if (this.entryTimer >= 0) clearTimeout(this.entryTimer);
    this.entryTimer = -1;
    if (this.ambientTimer >= 0) clearTimeout(this.ambientTimer);
    this.ambientTimer = -1;
  }
  private sheetStep(delay: number, action: () => void): void {
    const generation = this.sheetGeneration;
    this.sheetTimers.push(setTimeout((): void => {
      if (this.active && this.sheetOpen && generation === this.sheetGeneration) action();
    }, delay));
  }
  private settleSheet(open: boolean): void {
    // Lifecycle cleanup must not start another animation on a disappearing page.
    this.sheetOpen = open; this.sheet = open; this.sheetPieces = open;
    this.sheetLift = open ? 1 : 0; this.sheetSink = open ? 1 : 0; this.sheetPull = 0;
  }
  private openSheet(kind: string = 'steam'): void {
    if (kind === 'steam') { this.choose('options'); return; }
    if (this.sheetOpen) return;
    this.cancelSheetSteps();
    const mounted = this.sheet;
    this.sheetKind = kind; this.sheet = true; this.sheetOpen = true; this.sheetPieces = false;
    this.focus = 'deck-more-options';
    if (!this.motion) { this.settleSheet(true); return; }
    // Mount at rest first; then pull/sink, spring upward, and reveal each piece.
    const firstFrame = mounted ? 0 : 50;
    this.sheetStep(firstFrame, (): void => {
      this.getUIContext().animateTo({ duration: 260, curve: DeckMotion.ease }, (): void => { this.sheetSink = 1; });
      this.getUIContext().animateTo({ curve: DeckMotion.sheet }, (): void => { this.sheetPull = 24; });
    });
    this.sheetStep(firstFrame + 120, (): void => {
      this.getUIContext().animateTo({ curve: DeckMotion.pullReturn }, (): void => { this.sheetPull = 0; });
      this.getUIContext().animateTo({ curve: DeckMotion.sheet }, (): void => { this.sheetLift = 1; });
    });
    this.sheetStep(firstFrame + 380, (): void => {
      this.sheetPieces = true;
      try { focusControl.requestFocus(this.scopeId(this.focus)); } catch (_) {}
    });
  }
  private closeSheet(): void {
    if (!this.sheetOpen) return;
    this.cancelSheetSteps(); this.sheetOpen = false; this.sheetPieces = false;
    if (!this.motion) { this.settleSheet(false); return; }
    const generation = this.sheetGeneration;
    this.getUIContext().animateTo({ duration: 300, curve: DeckMotion.ease }, (): void => { this.sheetSink = 0; });
    this.getUIContext().animateTo({ curve: DeckMotion.pullReturn }, (): void => { this.sheetPull = 0; });
    this.getUIContext().animateTo({ delay: 60, curve: DeckMotion.sheetClose, onFinish: (): void => {
      if (generation !== this.sheetGeneration || this.sheetOpen) return;
      this.sheet = false;
      this.focus = this.page === 'steam' ? 'deck-steam' : 'deck-nav-' + this.page;
      if (this.active) try { focusControl.requestFocus(this.scopeId(this.focus)); } catch (_) {}
    } }, (): void => { this.sheetLift = 0; });
  }
  private sheetHeight(): number { return Math.min(this.sheetKind === 'more' ? 430 : 500, this.heightVp - 30); }
  private focusIds(): string[] {
    if (this.sheet) return ['deck-sheet-close', ...(this.sheetKind === 'more' ?
      ['deck-more-options', 'deck-settings', this.gameMode ? 'deck-exit-game-mode' : 'deck-sheet-classic'] : [])];
    const ids = this.portrait() ? ['deck-nav-steam', 'deck-nav-library', 'deck-nav-running', 'deck-nav-more'] :
      ['deck-nav-steam', 'deck-nav-library', 'deck-nav-running'];
    if (!this.portrait() && DeviceCapabilityPolicy.supportsValueAddedFeatures()) ids.push('deck-membership', 'deck-support');
    if (!this.portrait()) ids.push('deck-nav-settings', this.gameMode ? 'deck-exit-game-mode' : 'deck-classic');
    if (this.page === 'steam') ids.push('deck-steam', 'deck-open-sheet');
    else if (this.page === 'options') ids.push('deck-options-back', 'deck-components', 'deck-big-picture', 'deck-desktop', 'deck-steam-downloads', 'deck-account');
    else if (this.page === 'library') {
      ids.push(...(this.gameMode ? ['deck-category-all', 'deck-category-recent'] : ['deck-category-tools']),
        'deck-category-steam', 'deck-category-local');
      for (const game of this.filtered()) ids.push('deck-game-' + game.key);
      for (const game of this.filteredLocal()) ids.push('deck-local-' + game.id, 'deck-local-settings-' + game.id);
    } else {
      for (const task of this.tasks) {
        ids.push('deck-task-' + task.key);
        if (HostWindowTasks.getInstance().canControlGame(task.key)) {
          ids.push('deck-task-close-' + task.key, 'deck-task-kill-' + task.key);
        }
      }
      if (this.steamRunning) ids.push('deck-running-steam');
    }
    return ids;
  }
  private navigate(code: number): boolean {
    if (!this.active || HostWindowTasks.getInstance().hasForegroundTask()) return false;
    if (this.busy) return true;
    if (code === 2302 || code === 2070) {
      if (!this.handleBack() && !this.gameMode) this.onClassic();
      return true;
    }
    const ids = this.focusIds();
    const delta = code === 2014 ? -1 : code === 2015 ? 1 : code === 2012 ? -1 : code === 2013 ? 1 : 0;
    if (delta) {
      if (Date.now() - this.lastNavigation < 120) return true;
      this.lastNavigation = Date.now();
      const next = Math.max(0, Math.min(ids.length - 1, Math.max(0, ids.indexOf(this.focus)) + delta));
      this.focus = ids[next];
      try { focusControl.requestFocus(this.scopeId(this.focus)); } catch (_) {}
      return true;
    }
    if ([2301, 2050, 2054, 2016].includes(code)) { this.activateFocus(); return true; }
    return false;
  }
  private activateFocus(): void {
    const id = this.focus;
    if (id === 'deck-classic' || id === 'deck-sheet-classic') this.onClassic();
    else if (id === 'deck-exit-game-mode') this.exitGameMode();
    else if (id === 'deck-settings' || id === 'deck-nav-settings') this.openSettings();
    else if (id === 'deck-membership') this.onMembership();
    else if (id === 'deck-support') this.onSupport();
    else if (id === 'deck-components') this.manageComponents();
    else if (id === 'deck-more-options') this.openSheet();
    else if (id === 'deck-options-back') this.choose('steam');
    else if (id === 'deck-nav-steam') this.choose('steam');
    else if (id === 'deck-nav-library') this.choose('library');
    else if (id === 'deck-nav-running') this.choose('running');
    else if (id === 'deck-open-sheet') this.openSheet();
    else if (id === 'deck-nav-more') this.openSheet('more');
    else if (id === 'deck-sheet-close') this.closeSheet();
    else if (id === 'deck-steam-downloads') void this.open('downloads');
    else if (id === 'deck-running-steam') void this.open('library', true);
    else if (id === 'deck-account') void this.open('account');
    else if (id === 'deck-big-picture') void this.open('bigPicture');
    else if (id === 'deck-desktop') void this.open('desktop');
    else if (id.startsWith('deck-category-')) this.chooseLibraryTab(id.substring(14));
    else if (id.startsWith('deck-local-settings-')) {
      const game = this.localGames.find((g: AppDescriptor): boolean => 'deck-local-settings-' + g.id === id);
      if (game) this.onLocalSettings(game);
    } else if (id.startsWith('deck-local-')) {
      const game = this.localGames.find((g: AppDescriptor): boolean => 'deck-local-' + g.id === id);
      if (game) void this.openLocal(game);
    } else if (id.startsWith('deck-game-')) {
      const game = this.games.find((g: DeckSteamGame): boolean => 'deck-game-' + g.key === id);
      if (game) void this.openGame(game);
    } else if (id.startsWith('deck-task-close-')) {
      void this.controlGame(id.substring('deck-task-close-'.length), false);
    } else if (id.startsWith('deck-task-kill-')) {
      void this.controlGame(id.substring('deck-task-kill-'.length), true);
    } else if (id.startsWith('deck-task-')) {
      const task = this.tasks.find((t: HostWindowTask): boolean => 'deck-task-' + t.key === id);
      if (task) void this.restoreTask(task.key);
    } else void this.open('library');
  }
  private dismissForRoute(): void {
    this.cancelSheetSteps(); this.settleSheet(false);
  }
  private manageComponents(): void { this.dismissForRoute(); this.onResources(); }
  private openSettings(): void { this.dismissForRoute(); this.onSettings(); }
  private exitGameMode(): void { this.dismissForRoute(); this.onExitGameMode(); }
  private motionChanged(): void {
    if (!this.motion) { this.cancelMotion(); this.settleSheet(this.sheetOpen); this.entered = true; this.pulse = 0; this.btnSheen = 0; }
    else if (this.active) { this.startAmbientMotion(); }
  }
  private async restoreTask(key: string): Promise<void> {
    if (!await HostWindowTasks.getInstance().activate(key)) promptAction.showToast({ message: '窗口已关闭，请刷新后重试' });
  }
  private async runLaunch(action: () => Promise<void>): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    this.dismissForRoute();
    try {
      await action();
    } catch (error) {
      this.error = (error as Error).message;
      promptAction.showToast({ message: this.error, duration: 5000 });
    } finally {
      this.busy = false; this.refresh();
      if (this.restoreAfterLaunch) {
        this.restoreAfterLaunch = false;
        this.scheduleFocusRestore();
      }
    }
  }
  private coverOrigin(id: string): DeckCoverBounds | undefined {
    if (!this.motion || !this.active || !this.launcherForeground) return undefined;
    try {
      const ui = this.getUIContext();
      const nodes = ui.getComponentUtils();
      const card = nodes.getRectangleById(this.scopeId(id));
      const library = nodes.getRectangleById(this.scopeId('deck-library-page'));
      const left = Math.max(card.windowOffset.x, library.windowOffset.x);
      const top = Math.max(card.windowOffset.y, library.windowOffset.y);
      const right = Math.min(card.windowOffset.x + card.size.width, library.windowOffset.x + library.size.width);
      const bottom = Math.min(card.windowOffset.y + card.size.height, library.windowOffset.y + library.size.height);
      // A clipped row or a disappearing tab cannot supply a reliable origin.
      if (left >= right || bottom - top < card.size.height * 0.8) return undefined;
      return { x: ui.px2vp(card.windowOffset.x), y: ui.px2vp(card.windowOffset.y),
        width: ui.px2vp(card.size.width), height: ui.px2vp(card.size.height) };
    } catch (_) { return undefined; }
  }

  private async launchCard(game: AppDescriptor, id: string, cover: string, builtin?: Resource): Promise<void> {
    if (this.busy) return;
    this.launchFocus = id;
    const artwork: DeckLaunchArtwork = { cover, builtin, origin: cover || builtin ? this.coverOrigin(id) : undefined };
    await this.runLaunch((): Promise<void> => this.onLocalLaunch(game, artwork));
  }

  private async openLocal(game: AppDescriptor): Promise<void> {
    if (this.busy) return;
    if (!game.available) { this.onLocalSettings(game); return; }
    await this.launchCard(game, 'deck-local-' + game.id, this.localCover(game), this.localBuiltin(game));
  }
  private async openGame(game: DeckSteamGame): Promise<void> {
    if (this.busy) return;
    if (!game.windowsCard.available) { this.onLocalSettings(game.windowsCard); return; }
    await this.launchCard(game.windowsCard, 'deck-game-' + game.key, this.cover(game));
  }
  private async open(action: SteamClientAction, restoreWindow: boolean = false): Promise<void> {
    if (this.busy) return;
    const service = SteamClientService.getInstance();
    if (!service.installed()) { this.manageComponents(); return; }
    await this.runLaunch((): Promise<void> => service.open(action, restoreWindow, false));
  }
  @Builder
  private RailItem(label: string, icon: Resource, id: string, selected: boolean, callback: () => void) {
    Button({ type: ButtonType.Normal }) {
      Stack({ alignContent: this.portrait() ? Alignment.Top : Alignment.Start }) {
        if (this.railSelected(id)) {
          Column()
            .width(this.portrait() ? 24 : 3)
            .height(this.portrait() ? 3 : 22)
            .borderRadius(3)
            .backgroundColor('#38B6FF')
            .shadow({ radius: 10, color: '#991A9FFF' })
            .margin(this.portrait() ? { top: 2 } : { left: 1 })
        }
        Column({ space: 5 }) {
          Stack({ alignContent: Alignment.Center }) {
            if (id === 'deck-membership') {
              Image($rawfile('ui/vip_crown.svg')).width(23).height(23)
                .fillColor(this.hot(id) ? '#FFE8A6' : '#E3C172')
                .shadow({ radius: this.hot(id) ? 12 : 5, color: this.hot(id) ? '#88E3C172' : '#40E3C172' })
            } else {
              SymbolGlyph(icon).fontSize(23).fontColor([this.railSelected(id) ? '#38B6FF' : this.hot(id) ? '#F2F4F7' : '#9AA3AF'])
            }
            if (id === 'deck-nav-running' && (this.tasks.length > 0 || this.steamRunning)) {
              Circle().width(7).height(7).fill('#34D399')
                .shadow({ radius: 6, color: '#AA34D399' })
                .opacity(0.65 + 0.35 * this.pulse)
                .position({ x: 20, y: 1 })
            }
          }.width(28).height(28)
          if (this.portrait() || this.heightVp >= 460) Text(label).fontSize(10).fontWeight(FontWeight.Medium)
            .fontColor(this.railSelected(id) ? '#D8EEFF' : id === 'deck-membership' ? '#CDB582' : '#9AA3AF')
        }.width('100%').height('100%').justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
      }.width('100%').height('100%')
    }.width(this.portrait() ? (this.widthVp - 32) / 4 : this.railWidth() - 16)
      .height(this.portrait() ? 56 : this.heightVp < 460 ? 44 : 64).padding(0).borderRadius(14)
      .backgroundColor(this.railSelected(id) ? '#261A9FFF' : this.hot(id) ? '#1F242D' : Color.Transparent)
      .border({
        width: this.railSelected(id) ? 1.2 : this.focus === id ? 1.2 : this.hovered === id ? 1 : 0,
        color: this.railSelected(id) ? '#7A1A9FFF' : this.focus === id ? '#66FFFFFF' : '#26FFFFFF',
        radius: 14
      })
      .shadow({ radius: this.railSelected(id) ? 12 : 0, color: this.railSelected(id) ? '#2E1A9FFF' : '#00000000' })
      .focusBox({ strokeWidth: LengthMetrics.vp(0) })
      .animation({ duration: this.motion ? 180 : 0, curve: DeckMotion.ease })
      .scale({ x: this.pressed === id ? 0.95 : 1, y: this.pressed === id ? 0.95 : 1 })
      .animation({ duration: 0, curve: this.motion ? DeckMotion.button : Curve.Linear })
      .onTouch((event: TouchEvent): void => this.touch(id, event))
      .onHover((value: boolean): void => { this.hovered = value ? id : ''; })
      .onFocus((): void => { this.focus = id; }).onBlur((): void => { if (this.focus === id) this.focus = ''; })
      .onClick((): void => {
        this.focus = id;
        try { focusControl.requestFocus(this.scopeId(id)); } catch (_) {}
        callback();
      }).id(this.scopeId(id)).accessibilityText(label)
  }
  @Builder
  private Rail() {
    Scroll() {
      Column({ space: 5 }) {
      if (this.heightVp >= 460) {
        Stack({ alignContent: Alignment.Center }) {
          Text('H').fontSize(20).fontWeight(FontWeight.Bold).fontColor('#F2F4F7')
        }.width(40).height(40).margin({ top: 6, bottom: 6 }).borderRadius(12)
          .linearGradient({ angle: 145, colors: [['#361A9FFF', 0], ['#14FFFFFF', 1]] })
          .border({ width: 1, color: '#26FFFFFF', radius: 12 })
      }
      this.RailItem('Steam', $r('sys.symbol.gamecontroller'), 'deck-nav-steam', this.page === 'steam', (): void => this.choose('steam'))
      this.RailItem('游戏库', $r('sys.symbol.square_grid_2x2'), 'deck-nav-library', this.page === 'library', (): void => this.choose('library'))
      this.RailItem('运行中', $r('sys.symbol.rectangle_on_rectangle'), 'deck-nav-running', this.page === 'running', (): void => this.choose('running'))
      Blank()
      if (DeviceCapabilityPolicy.supportsValueAddedFeatures()) {
        this.RailItem('会员', $r('sys.symbol.person'), 'deck-membership', false, this.onMembership)
        this.RailItem('赞助', $r('sys.symbol.heart'), 'deck-support', false, this.onSupport)
      }
      this.RailItem('设置', $r('sys.symbol.gearshape'), 'deck-nav-settings', false, (): void => this.openSettings())
      if (this.gameMode) {
        this.RailItem('退出模式', $r('sys.symbol.rectangle_grid_1x2'), 'deck-exit-game-mode', false, (): void => this.exitGameMode())
      } else {
        this.RailItem('经典界面', $r('sys.symbol.rectangle_grid_1x2'), 'deck-classic', false, this.onClassic)
      }
      }.width(this.railWidth()).constraintSize({ minHeight: this.heightVp }).padding({ left: 8, right: 8, top: 4, bottom: 12 })
    }.width(this.railWidth()).height('100%').scrollBar(BarState.Off)
      .backgroundColor('#121417').border({ width: { right: 1 }, color: '#242932' })
  }
  @Builder
  private BottomNav() {
    Row() {
      this.RailItem('Steam', $r('sys.symbol.gamecontroller'), 'deck-nav-steam', this.page === 'steam', (): void => this.choose('steam'))
      this.RailItem('游戏库', $r('sys.symbol.square_grid_2x2'), 'deck-nav-library', this.page === 'library', (): void => this.choose('library'))
      this.RailItem('运行中', $r('sys.symbol.rectangle_on_rectangle'), 'deck-nav-running', this.page === 'running', (): void => this.choose('running'))
      this.RailItem('更多', $r('sys.symbol.square_grid_2x2'), 'deck-nav-more', false, (): void => this.openSheet('more'))
    }.width('100%').height(this.layout().bottomHeight).padding({ left: 16, right: 16 })
      .justifyContent(FlexAlign.SpaceBetween).backgroundColor('#121417')
      .border({ width: { top: 1 }, color: '#262A31' }).id(this.scopeId('deck-bottom-nav'))
  }
  @Builder
  private Primary() {
    Button({ type: ButtonType.Normal }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.motion && !this.busy) {
          Column().width(56).height(84)
            .linearGradient({ angle: 90, colors: [['#00FFFFFF', 0], ['#52FFFFFF', 0.5], ['#00FFFFFF', 1]] })
            .rotate({ angle: 20 })
            .translate({ x: this.btnSheen * 360 - 170 })
            .hitTestBehavior(HitTestMode.None)
        }
        Row({ space: 10 }) {
          if (this.busy) LoadingProgress().width(21).height(21).color('#03111F')
          else SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor(['#03111F'])
          Text(this.busy ? '正在打开…' : this.steamReady ? '启动 Steam' : '安装 Steam')
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor('#03111F').letterSpacing(0.5)
        }.padding({ left: 24, right: 30 }).height(56)
      }.height(56).clip(true).borderRadius(14)
    }.height(56).padding(0).borderRadius(14).enabled(!this.busy)
      .linearGradient({ angle: 130, colors: [['#26A9FF', 0], ['#1281D8', 1]] })
      .border({ width: this.focus === 'deck-steam' ? 2 : 1, color: this.focus === 'deck-steam' ? '#F2FFFFFF' : '#4DFFFFFF', radius: 14 })
      .focusBox({ strokeWidth: LengthMetrics.vp(0) })
      .shadow({ radius: this.hot('deck-steam') ? 28 : 14, color: this.hot('deck-steam') ? '#701A9FFF' : '#4D1A9FFF', offsetY: 6 })
      .animation({ duration: this.motion ? 280 : 0, curve: DeckMotion.ease })
      .scale({ x: this.buttonScale('deck-steam'), y: this.buttonScale('deck-steam') })
      .animation({ duration: 0, curve: this.motion ? DeckMotion.button : Curve.Linear })
      .onHover((value: boolean): void => { this.hovered = value ? 'deck-steam' : ''; })
      .onFocus((): void => { this.focus = 'deck-steam'; }).onBlur((): void => { if (this.focus === 'deck-steam') this.focus = ''; })
      .onTouch((event: TouchEvent): void => this.touch('deck-steam', event))
      .onClick((): void => { void this.open('library'); }).id(this.scopeId('deck-steam'))
  }
  @Builder
  private KeycapHint(key: string, label: string) {
    Row({ space: 6 }) {
      Text(key).fontSize(10).fontWeight(FontWeight.Bold).fontColor('#E6EDF5').textAlign(TextAlign.Center)
        .width(20).height(20).borderRadius(10).backgroundColor('#1CFFFFFF')
        .border({ width: 1, color: '#33FFFFFF', radius: 10 })
      Text(label).fontSize(11).fontColor('#8C96A5')
    }
  }
  @Builder
  private SteamHome() {
    Stack({ alignContent: this.tall() ? Alignment.TopStart : Alignment.BottomStart }) {
      DeckBackdrop({ games: this.games, widthVp: this.layout().contentWidth, heightVp: this.contentHeight(), portrait: this.tall(),
        artRevision: this.artRevision, moving: this.active && this.page === 'steam' && this.motion })
        .scale({ x: 1 - 0.05 * this.sheetSink, y: 1 - 0.05 * this.sheetSink })
      Row({ space: 10 }) {
        Row({ space: 8 }) {
          Stack({ alignContent: Alignment.Center }) {
            Circle().width(8).height(8).fill('#34D399')
              .scale({ x: 1 + 1.15 * this.pulse, y: 1 + 1.15 * this.pulse })
              .opacity(0.6 * (1 - this.pulse))
            Circle().width(7).height(7).fill('#34D399')
          }.width(12).height(12)
          Text((this.steamRunning ? 'Steam 已打开' : '准备好，开始游玩') + ' · ' + this.games.length + ' 款已安装')
            .fontSize(12).fontColor('#D0D8E2').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.padding({ left: 12, right: 14, top: 6, bottom: 6 }).borderRadius(999)
          .backgroundColor('#16FFFFFF').border({ width: 1, color: '#1FFFFFFF', radius: 999 })
          .constraintSize({ maxWidth: Math.max(120, this.layout().contentWidth - 2 * this.inset() - (this.portrait() ? 0 : 140)) })
        Blank()
        if (!this.portrait()) {
          Row({ space: 10 }) {
            if (this.gamepadConnected) {
              Row({ space: 5 }) {
                SymbolGlyph($r('sys.symbol.gamecontroller')).fontSize(13).fontColor(['#34D399'])
                Text('手柄').fontSize(11).fontColor('#B8EBD4')
              }
            }
            if (this.clockText) {
              Text(this.clockText).fontSize(12).fontWeight(FontWeight.Medium).fontColor('#C6D0DC')
            }
          }.padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(999)
            .backgroundColor('#14FFFFFF').border({ width: 1, color: '#1CFFFFFF', radius: 999 })
            .margin({ right: 128 })
        }
      }.width(Math.max(100, this.layout().contentWidth - 2 * this.inset()))
        .position({ x: this.inset(), y: this.inset() })
      Column({ space: 0 }) {
        Text('你的游戏，随时继续').fontSize(13).fontColor('#9AA3AF').letterSpacing(1.2).margin({ bottom: 14 })
        Row({ space: 0 }) {
          Text('HMOS').fontSize(this.widthVp < 700 ? 34 : 46).fontWeight(FontWeight.Bold).fontColor('#F4F7FB').letterSpacing(-1.5)
          Text(this.gameMode ? 'Game' : 'Deck').fontSize(this.widthVp < 700 ? 34 : 46).fontWeight(FontWeight.Medium).fontColor('#8FD0FF').letterSpacing(-1.5)
        }.margin({ bottom: 24 })
        this.Primary()
        Button({ type: ButtonType.Normal }) {
          Row({ space: 7 }) {
            SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(10).fontColor([this.hot('deck-open-sheet') ? '#8FD0FF' : '#9AA3AF'])
            Text('Steam 选项').fontSize(12).fontColor(this.hot('deck-open-sheet') ? '#E6EDF5' : '#B4BECB')
          }.padding({ left: 16, right: 16 }).height(34)
        }.padding(0).margin({ top: 10 }).borderRadius(10)
          .backgroundColor(this.hot('deck-open-sheet') ? '#24FFFFFF' : '#14FFFFFF')
          .border({ width: 1, color: this.focus === 'deck-open-sheet' ? '#F2FFFFFF' : this.hot('deck-open-sheet') ? '#661A9FFF' : '#22FFFFFF', radius: 10 })
          .focusBox({ strokeWidth: LengthMetrics.vp(0) })
          .scale({ x: this.buttonScale('deck-open-sheet'), y: this.buttonScale('deck-open-sheet') })
          .animation({ duration: 0, curve: this.motion ? DeckMotion.button : Curve.Linear })
          .onHover((hot: boolean): void => { this.hovered = hot ? 'deck-open-sheet' : ''; })
          .onTouch((event: TouchEvent): void => this.touch('deck-open-sheet', event))
          .onFocus((): void => { this.focus = 'deck-open-sheet'; }).onBlur((): void => { if (this.focus === 'deck-open-sheet') this.focus = ''; })
          .onClick((): void => this.openSheet()).id(this.scopeId('deck-open-sheet'))
        if (this.busy) Text('正在准备 Windows 运行环境…').fontSize(12).fontColor('#9AA3AF').maxLines(2).width('100%').margin({ top: 14 }).id(this.scopeId('deck-busy'))
        if (this.error) Text(this.error).fontSize(12).fontColor('#FF8A80').maxLines(3).width('100%').margin({ top: 14 }).id(this.scopeId('deck-error'))
      }.width(Math.min(380, this.layout().contentWidth - this.inset() * 2)).alignItems(HorizontalAlign.Start)
        .margin({ left: this.inset(), top: this.tall() ? this.inset() + 56 : 0, bottom: this.tall() ? 0 : this.heightVp < 460 ? 28 : 56 })
        .translate({ y: this.sheetPull - this.sheetLift * 22 + (this.entered ? 0 : 6) })
        .opacity((this.entered ? 1 : 0.88) * (1 - this.sheetSink))
        .enabled(!this.sheet)
      if (!this.portrait()) Row({ space: 18 }) {
        this.KeycapHint('A', '确认')
        this.KeycapHint('B', '返回')
      }.position({ x: this.inset(), y: this.heightVp - 30 })
    }.width('100%').height('100%').id(this.scopeId('deck-steam-home'))
      .gesture(PanGesture({ direction: PanDirection.Up, distance: 60 }).onActionEnd((): void => this.openSheet()))
  }
  @Builder
  private OptionCard(label: string, detail: string, id: string, icon: Resource, callback: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 14 }) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph(icon).fontSize(22).fontColor(['#8BCBFF'])
        }.width(38).height(38).borderRadius(10).backgroundColor('#201A9FFF')
        Column({ space: 6 }) {
          Text(label).fontSize(16).fontWeight(FontWeight.Medium).fontColor('#F2F4F7').maxLines(1)
          Text(detail).fontSize(12).fontColor('#9AA3AF').maxLines(2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(11).fontColor(['#69727F'])
      }.width('100%').height('100%').padding(18)
    }.width('100%').height(104).padding(0).borderRadius(14)
      .backgroundColor(this.hot(id) ? '#1A1D22' : '#121417')
      .border({ width: 1, color: this.focus === id ? '#1A9FFF' : '#262A31', radius: 14 })
      .onHover((hot: boolean): void => { this.hovered = hot ? id : ''; })
      .onFocus((): void => { this.focus = id; }).onClick(callback).id(this.scopeId(id))
  }
  @Builder
  private SteamOptions() {
    Scroll() {
      Column({ space: 24 }) {
        Row({ space: 12 }) {
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor(['#F2F4F7'])
          }.width(44).height(44).padding(0).borderRadius(12).backgroundColor('#1A1D22')
            .onClick((): void => this.choose('steam')).id(this.scopeId('deck-options-back')).accessibilityText('返回 Steam 首页')
          Column({ space: 6 }) {
            Text('Steam 选项').fontSize(this.tall() ? 26 : 32).fontWeight(FontWeight.Bold).fontColor('#F2F4F7')
            Text('组件与客户端操作').fontSize(13).fontColor('#9AA3AF')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%')
        Column({ space: 12 }) {
          Text('运行组件').fontSize(13).fontColor('#9AA3AF').width('100%')
          this.OptionCard('Steam 组件', this.steamReady ?
            '已安装 · 导入、更新与维护' : '尚未安装 · 在线下载或本地导入',
            'deck-components', $r('sys.symbol.archivebox'), (): void => this.manageComponents())
          Text('管理组件不会自动启动 Steam；游戏库、账号与存档会保留。')
            .fontSize(12).fontColor('#69727F').width('100%')
        }.width('100%')
        Column({ space: 12 }) {
          Text('打开 Steam').fontSize(13).fontColor('#9AA3AF').width('100%')
          Grid() {
            GridItem() { this.OptionCard('大屏模式', '全屏展示，适合手柄操作', 'deck-big-picture',
              $r('sys.symbol.gamecontroller'), (): void => { void this.open('bigPicture'); }) }
            GridItem() { this.OptionCard('普通窗口', '使用桌面布局，退出 Steam 大屏', 'deck-desktop',
              $r('sys.symbol.rectangle_grid_1x2'), (): void => { void this.open('desktop'); }) }
            GridItem() { this.OptionCard('游戏下载', '查看游戏的下载与更新', 'deck-steam-downloads',
              $r('sys.symbol.arrow_down_circle'), (): void => { void this.open('downloads'); }) }
            GridItem() { this.OptionCard('Steam 账号', '客户端账号与偏好', 'deck-account',
              $r('sys.symbol.person'), (): void => { void this.open('account'); }) }
          }.columnsTemplate(this.tall() || this.widthVp < 850 ? '1fr' : '1fr 1fr')
            .rowsTemplate(this.tall() || this.widthVp < 850 ? '1fr 1fr 1fr 1fr' : '1fr 1fr')
            .rowsGap(12).columnsGap(12).width('100%').height(this.tall() || this.widthVp < 850 ? 452 : 220)
            .scrollBar(BarState.Off)
        }.width('100%')
        if (this.error) Text(this.error).fontSize(13).fontColor('#FF8A80').width('100%').id(this.scopeId('deck-options-error'))
      }.width('100%').padding(this.inset()).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.TopStart).id(this.scopeId('deck-options-page'))
  }
  @Builder
  private SectionHeading(title: string, subtitle: string) {
    Column({ space: 7 }) {
      Text(title).fontSize(this.portrait() ? 26 : 32).fontWeight(FontWeight.Bold).fontColor('#F2F4F7')
      if (subtitle) Text(subtitle).fontSize(13).fontColor('#9AA3AF')
    }.alignItems(HorizontalAlign.Start).width('100%').margin({ bottom: 24 })
  }
  private libraryCount(tab: string): number {
    const local = this.localGames.filter((g: AppDescriptor): boolean => g.source !== AppSource.BUILTIN);
    if (tab === 'all') return this.games.length + local.length;
    if (tab === 'local') return local.length;
    if (tab === 'steam') return this.games.length;
    if (tab === 'tools') return this.localGames.length - local.length;
    const recent = AppSettingsStore.getInstance().getRecentLaunches();
    return this.games.filter((g: DeckSteamGame): boolean => recent.includes(g.windowsCard.id)).length +
      local.filter((g: AppDescriptor): boolean => recent.includes(g.id)).length;
  }
  @Builder
  private LibraryTab(label: string, tab: string) {
    Button(label + '  ' + this.libraryCount(tab)).height(40).fontSize(this.portrait() ? 12 : 14).fontWeight(FontWeight.Medium).borderRadius(12)
      .padding({ left: this.portrait() ? 12 : 16, right: this.portrait() ? 12 : 16 }).flexShrink(0)
      .fontColor(this.libraryTab === tab ? '#E0F2FF' : '#9AA3AF')
      .backgroundColor(this.libraryTab === tab ? '#2B1A9FFF' : '#181C22')
      .border({ width: 1, color: this.focus === 'deck-category-' + tab ? '#F2FFFFFF' : this.libraryTab === tab ? '#881A9FFF' : '#262A31', radius: 12 })
      .shadow({ radius: this.libraryTab === tab ? 14 : 0, color: this.libraryTab === tab ? '#331A9FFF' : '#00000000' })
      .animation({ duration: this.motion ? 200 : 0, curve: DeckMotion.ease })
      .onFocus((): void => { this.focus = 'deck-category-' + tab; })
      .onClick((): void => this.chooseLibraryTab(tab)).id(this.scopeId('deck-category-' + tab))
  }
  @Builder
  private Library() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Subtle top ambient wash shifts gently with the hovered or focused game card.
      Column().width('100%').height(260)
        .radialGradient({ center: ['52%', '0%'], radius: '75%', colors: [[this.libraryAccent, 0], ['#000A0B0D', 1]] })
        .hitTestBehavior(HitTestMode.None)
      Scroll(this.scroll) {
        Column() {
          this.SectionHeading(this.gameMode ? '游戏模式' : '游戏库', '')
          Scroll() {
            Row({ space: this.portrait() ? 8 : 10 }) {
            if (this.gameMode) {
              this.LibraryTab('全部游戏', 'all')
              this.LibraryTab('最近游玩', 'recent')
            }
            this.LibraryTab('Steam 游戏', 'steam')
            if (!this.gameMode) this.LibraryTab('内建工具', 'tools')
            this.LibraryTab('本地游戏', 'local')
            }
          }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).align(Alignment.Start).margin({ bottom: 20 }).id(this.scopeId('deck-category-tabs'))
          Row({ space: 12 }) {
            TextInput({ placeholder: '搜索游戏', text: this.query }).height(42).fontSize(14).fontColor('#F2F4F7')
              .placeholderColor('#69727F').backgroundColor('#181C22').borderRadius(12)
              .border({ width: 1, color: '#262B34', radius: 12 }).layoutWeight(1)
              .onChange((text: string): void => { this.query = text; }).id(this.scopeId('deck-search'))
            Button('刷新').height(42).fontSize(13).fontColor('#CBD4DF').backgroundColor('#181C22')
              .border({ width: 1, color: '#262B34', radius: 12 }).borderRadius(12)
              .onClick((): void => { void this.refreshLibrary(); }).id(this.scopeId('deck-refresh'))
          }.margin({ bottom: 12 })
          if (this.filtered().length + this.filteredLocal().length > 0) {
            Grid() {
              ForEach(this.filtered(), (game: DeckSteamGame) => {
                GridItem() {
                  Column({ space: 10 }) {
                    Button({ type: ButtonType.Normal }) {
                      DeckArtwork({ name: game.name, source: this.cover(game), appId: this.gameMode ? 'game-' + game.key : game.key,
                        badge: 'Steam · Windows' })
                    }.width('100%').height(this.coverHeight()).padding(0).borderRadius(14).backgroundColor('#1A1D22')
                      .border({ width: this.hot('deck-game-' + game.key) ? 2 : 1, color: this.hot('deck-game-' + game.key) ? '#F2FFFFFF' : '#1AFFFFFF', radius: 14 })
                      .focusBox({ strokeWidth: LengthMetrics.vp(0) })
                      .shadow({ radius: this.hot('deck-game-' + game.key) ? 22 : 6, color: this.hot('deck-game-' + game.key) ? '#6B1A9FFF' : '#70000000', offsetY: this.hot('deck-game-' + game.key) ? 6 : 4 })
                      .animation({ duration: this.motion ? 240 : 0, curve: DeckMotion.ease })
                      .scale({ x: this.tileScale('deck-game-' + game.key), y: this.tileScale('deck-game-' + game.key) })
                      .animation({ duration: 0, curve: this.motion ? DeckMotion.tile : Curve.Linear })
                      .translate({ y: this.motion && this.hot('deck-game-' + game.key) ? -4 : 0 })
                      .animation({ duration: 0, curve: this.motion ? DeckMotion.tileLift : Curve.Linear })
                      .onTouch((event: TouchEvent): void => this.touch('deck-game-' + game.key, event))
                      .onHover((hot: boolean): void => { this.hovered = hot ? 'deck-game-' + game.key : ''; if (hot) this.setLibraryAccent(game.name); })
                      .onFocus((): void => { this.selected = game.key; this.focus = 'deck-game-' + game.key; this.setLibraryAccent(game.name); })
                      .onClick((): void => { void this.openGame(game); }).id(this.scopeId('deck-game-' + game.key))
                    Text(game.name).fontSize(13).fontWeight(this.hot('deck-game-' + game.key) ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor('#F2F4F7').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                    Row({ space: 6 }) {
                      if (this.startingSteamIds.includes(game.windowsCard.id)) {
                        Circle().width(6).height(6).fill('#34D399').opacity(0.55 + 0.45 * this.pulse)
                      }
                      Text(this.startingSteamIds.includes(game.windowsCard.id) ? '等待游戏窗口…' : '已安装')
                        .fontSize(11).fontColor(this.startingSteamIds.includes(game.windowsCard.id) ? '#34D399' : '#69727F').layoutWeight(1).maxLines(1)
                    }.width('100%')
                  }.width('100%').height('100%')
                }.height(this.coverHeight() + 54).clip(false)
              }, (game: DeckSteamGame): string => game.key)
              ForEach(this.filteredLocal(), (game: AppDescriptor) => {
                GridItem() {
                  Column({ space: 10 }) {
                    Button({ type: ButtonType.Normal }) {
                      DeckArtwork({ name: game.title, source: this.localCover(game), appId: 'local-' + game.id,
                        libraryLabel: 'LOCAL LIBRARY', builtin: this.localBuiltin(game),
                        badge: game.source === AppSource.BUILTIN ? '工具' : '本地' })
                    }.width('100%').height(this.coverHeight()).padding(0).borderRadius(14).backgroundColor('#1A1D22')
                      .border({ width: this.hot('deck-local-' + game.id) ? 2 : 1, color: this.hot('deck-local-' + game.id) ? '#F2FFFFFF' : '#1AFFFFFF', radius: 14 })
                      .focusBox({ strokeWidth: LengthMetrics.vp(0) })
                      .shadow({ radius: this.hot('deck-local-' + game.id) ? 22 : 6, color: this.hot('deck-local-' + game.id) ? '#6B1A9FFF' : '#70000000', offsetY: this.hot('deck-local-' + game.id) ? 6 : 4 })
                      .animation({ duration: this.motion ? 240 : 0, curve: DeckMotion.ease })
                      .scale({ x: this.tileScale('deck-local-' + game.id), y: this.tileScale('deck-local-' + game.id) })
                      .animation({ duration: 0, curve: this.motion ? DeckMotion.tile : Curve.Linear })
                      .translate({ y: this.motion && this.hot('deck-local-' + game.id) ? -4 : 0 })
                      .animation({ duration: 0, curve: this.motion ? DeckMotion.tileLift : Curve.Linear })
                      .onTouch((event: TouchEvent): void => this.touch('deck-local-' + game.id, event))
                      .onHover((hot: boolean): void => { this.hovered = hot ? 'deck-local-' + game.id : ''; if (hot) this.setLibraryAccent(game.title); })
                      .onFocus((): void => { this.focus = 'deck-local-' + game.id; this.setLibraryAccent(game.title); })
                      .onClick((): void => { void this.openLocal(game); }).id(this.scopeId('deck-local-' + game.id))
                    Text(game.title).fontSize(13).fontWeight(this.hot('deck-local-' + game.id) ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor('#F2F4F7').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                    Row() {
                      Text(game.available ? '已添加' : '需配置启动程序').fontSize(11)
                        .fontColor(game.available ? '#69727F' : '#FBBF24').layoutWeight(1).maxLines(1)
                      Button('设置').fontSize(11).height(24).padding({ left: 8, right: 8 }).fontColor('#B8C2CF')
                        .backgroundColor('#1E222B').border({ width: 1, color: '#2B313C', radius: 6 }).borderRadius(6)
                        .onFocus((): void => { this.focus = 'deck-local-settings-' + game.id; })
                        .onClick((): void => this.onLocalSettings(game)).id(this.scopeId('deck-local-settings-' + game.id))
                    }.width('100%').height(18)
                  }.width('100%').height('100%')
                }.height(this.coverHeight() + 54).clip(false)
              }, (game: AppDescriptor): string => 'local-' + game.id)
            }.columnsTemplate('1fr '.repeat(this.columns()).trim()).columnsGap(this.layout().gap).rowsGap(22)
              .padding({ top: 12, bottom: 16 })
              .width('100%').clip(false)
              .height(Math.ceil((this.filtered().length + this.filteredLocal().length) / this.columns()) * (this.coverHeight() + 76) + 28).scrollBar(BarState.Off)
          } else {
            Column({ space: 12 }) {
              SymbolGlyph($r('sys.symbol.gamecontroller')).fontSize(40).fontColor(['#343A43'])
              Text(this.query ? '未找到匹配的游戏' : '你的下一场冒险，从这里开始').fontSize(18).fontColor('#F2F4F7')
              Text(this.query ? '当前分类没有匹配项，请换个名称或切换分类。' : this.libraryTab === 'steam' ?
                '在 Steam 中下载后，会自动显示在这里。' : '将游戏放入 games 目录后刷新游戏库，也可从系统设置管理游戏。').fontSize(13).fontColor('#9AA3AF')
              if (this.libraryTab === 'steam') {
                Button('打开 Steam 游戏库').height(42).fontColor('#03111F').backgroundColor('#1A9FFF')
                  .onClick((): void => { void this.open('library'); }).id(this.scopeId('deck-empty-open'))
              } else {
                Button(this.gameMode ? '打开系统设置' : '打开经典界面').height(42).fontColor('#03111F').backgroundColor('#1A9FFF')
                  .onClick(this.gameMode ? this.onSettings : this.onClassic).id(this.scopeId('deck-empty-classic'))
              }
            }.width('100%').padding({ top: 50, bottom: 50 }).id(this.scopeId('deck-empty'))
          }
        }.width('100%').padding(this.inset()).alignItems(HorizontalAlign.Start)
      }.width('100%').height('100%').scrollBar(BarState.Auto).align(Alignment.TopStart).id(this.scopeId('deck-library-page'))
    }.width('100%').height('100%')
  }
  @Builder
  private Running() {
    Scroll() {
      Column({ space: 14 }) {
        this.SectionHeading('继续游玩', '回到正在运行的 Steam 或游戏。')
        if (!this.tasks.length) Text('还没有运行中的窗口。').fontSize(15).fontColor('#9AA3AF').padding({ top: 30 }).id(this.scopeId('deck-no-tasks'))
        ForEach(this.tasks, (task: HostWindowTask) => {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 16 }) {
              Column().width(3).height(34).borderRadius(2)
                .backgroundColor(task.phase === 'stopping' ? '#FBBF24' : '#34D399')
                .shadow({ radius: 8, color: task.phase === 'stopping' ? '#66FBBF24' : '#8034D399' })
              SymbolGlyph($r('sys.symbol.gamecontroller')).fontSize(26).fontColor(['#38B6FF'])
              Column({ space: 6 }) {
                Text(task.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor('#F2F4F7').maxLines(1)
                Row({ space: 6 }) {
                  Circle().width(6).height(6)
                    .fill(task.phase === 'stopping' ? '#FBBF24' : '#34D399')
                    .opacity(0.6 + 0.4 * this.pulse)
                  Text(task.phase === 'starting' ? '正在启动' : task.phase === 'stopping' ? '正在结束' : '正在运行')
                    .fontSize(12).fontColor(task.phase === 'stopping' ? '#FBBF24' : '#9FDDC3')
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Text('继续').fontSize(13).fontWeight(FontWeight.Medium).fontColor('#8FD0FF')
                .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(999)
                .backgroundColor('#241A9FFF')
            }.padding(18)
          }.width('100%').padding(0).borderRadius(14).backgroundColor(this.hot('deck-task-' + task.key) ? '#1B2029' : '#13161C')
            .border({ width: this.focus === 'deck-task-' + task.key ? 1.5 : 1, color: this.focus === 'deck-task-' + task.key ? '#F2FFFFFF' : '#24FFFFFF', radius: 14 })
            .focusBox({ strokeWidth: LengthMetrics.vp(0) })
            .onHover((hot: boolean): void => { this.hovered = hot ? 'deck-task-' + task.key : ''; })
            .onFocus((): void => { this.focus = 'deck-task-' + task.key; }).onClick((): void => { void this.restoreTask(task.key); }).id(this.scopeId('deck-task-' + task.key))
          if (HostWindowTasks.getInstance().canControlGame(task.key)) {
            Row({ space: 12 }) {
              Button(task.phase === 'starting' ? '取消启动' : '关闭游戏').fontSize(13).height(40).fontColor('#CBD2DC').backgroundColor('#1A1D22').borderRadius(10)
                .onClick((): void => { void this.controlGame(task.key, false); }).id(this.scopeId('deck-task-close-' + task.key))
              Button('强制结束').fontSize(13).height(40).fontColor('#FF9292').backgroundColor('#26191C').borderRadius(10)
                .onClick((): void => { void this.controlGame(task.key, true); }).id(this.scopeId('deck-task-kill-' + task.key))
            }.width('100%')
            Text('强制结束不会保存进度。').fontSize(11).fontColor('#69727F').width('100%')
          }
        }, (task: HostWindowTask): string => task.key)
        if (this.steamRunning) Button('显示 Steam').height(46).fontColor('#03111F').backgroundColor('#1A9FFF')
          .onClick((): void => { void this.open('library', true); }).id(this.scopeId('deck-running-steam'))
      }.padding(this.inset()).width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.TopStart).id(this.scopeId('deck-running-page'))
  }
  @Builder
  private SheetRow(label: string, detail: string, id: string, icon: Resource, callback: () => void, beat: number) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 14 }) {
        SymbolGlyph(icon).fontSize(21).fontColor([this.hot(id) ? '#1A9FFF' : '#9AA3AF'])
        Column({ space: 5 }) {
          Text(label).fontSize(15).fontWeight(FontWeight.Medium).fontColor('#F2F4F7')
          Text(detail).fontSize(12).fontColor('#9AA3AF')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(11).fontColor(['#69727F'])
      }.padding({ left: 18, right: 18, top: 16, bottom: 16 })
    }.width('100%').padding(0).borderRadius(12).backgroundColor(this.hot(id) ? '#1A1D22' : '#121417')
      .border({ width: 1, color: this.focus === id ? '#1A9FFF' : '#262A31', radius: 12 })
      .focusBox({ strokeWidth: LengthMetrics.vp(0) })
      .onHover((hot: boolean): void => { this.hovered = hot ? id : ''; }).onFocus((): void => { this.focus = id; })
      .scale({ x: this.buttonScale(id), y: this.buttonScale(id) })
      .animation({ duration: 0, curve: this.motion ? DeckMotion.button : Curve.Linear })
      .onTouch((event: TouchEvent): void => this.touch(id, event))
      .opacity(this.sheetPieces ? 1 : 0).translate({ y: this.sheetPieces ? 0 : 6 })
      .animation({ duration: this.motion ? (this.sheetOpen ? 220 : 90) : 0,
        delay: this.motion && this.sheetOpen ? beat * 55 : 0, curve: DeckMotion.ease })
      .enabled(this.sheetOpen && this.sheetPieces)
      .onClick(callback).id(this.scopeId(id))
  }
  @Builder
  private SettingsSheet() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column().width('100%').height('100%').backgroundColor('#6B000000').opacity(this.sheetSink)
        .onClick((): void => this.closeSheet()).id(this.scopeId('deck-sheet-scrim'))
      Column({ space: 20 }) {
        Row() {
          Column({ space: 6 }) {
            Text(this.sheetKind === 'more' ? '更多' : 'Steam 选项').fontSize(27).fontWeight(FontWeight.Bold).fontColor('#F2F4F7')
            Text(this.sheetKind === 'more' ? '组件管理与应用偏好' : '显示模式与 Steam 客户端操作').fontSize(13).fontColor('#9AA3AF')
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Button('关闭').height(38).fontSize(13).fontColor('#9AA3AF').backgroundColor('#1A1D22')
            .onClick((): void => this.closeSheet()).id(this.scopeId('deck-sheet-close'))
        }.width('100%')
          .gesture(PanGesture({ direction: PanDirection.Down, distance: 70 }).onActionEnd((): void => this.closeSheet()))
        Scroll() {
          Column({ space: 10 }) {
            if (this.sheetKind === 'more') {
              this.SheetRow('Steam 选项', '组件管理、显示模式与客户端操作', 'deck-more-options', $r('sys.symbol.archivebox'), (): void => this.openSheet(), 0)
              this.SheetRow('系统设置', '外观、输入、声音与运行配置', 'deck-settings', $r('sys.symbol.gearshape'), (): void => this.openSettings(), 1)
              if (this.gameMode) {
                this.SheetRow('退出游戏模式', '恢复先前的启动器界面', 'deck-exit-game-mode',
                  $r('sys.symbol.rectangle_on_rectangle'), (): void => this.exitGameMode(), 2)
              } else {
                this.SheetRow('返回经典界面', '保留当前 Steam 与游戏会话', 'deck-sheet-classic',
                  $r('sys.symbol.rectangle_on_rectangle'), this.onClassic, 2)
              }
            }
          }.width('100%').padding({ bottom: 8 })
        }.width('100%').layoutWeight(1).scrollBar(BarState.Auto).align(Alignment.Top)
      }.padding(this.portrait() ? 16 : this.widthVp < 700 ? 22 : 32).width(this.portrait() ? '100%' : this.widthVp < 700 ? '94%' : '70%')
        .height(this.sheetHeight()).borderRadius({ topLeft: 24, topRight: 24 })
        .backgroundColor('#0E1013').border({ width: 1, color: '#262A31', radius: { topLeft: 24, topRight: 24 } })
        .translate({ y: (1 - this.sheetLift) * this.sheetHeight() }).id(this.scopeId('deck-settings-sheet'))
    }.width('100%').height('100%')
  }
  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.portrait()) {
        Column({ space: 0 }) {
          this.PageContent()
          this.BottomNav()
        }.width('100%').height('100%').id(this.scopeId('deck-portrait-layout'))
      } else {
        Row() {
          this.Rail()
          this.PageContent()
        }.width('100%').height('100%').id(this.scopeId('deck-landscape-layout'))
      }
      if (this.sheet) this.SettingsSheet()
    }.width('100%').height('100%').backgroundColor('#0A0B0D')
      .onAreaChange((_old: Area, area: Area): void => { this.widthVp = Number(area.width); this.heightVp = Number(area.height); })
      .id(this.scopeId('hmosdeck-home'))
  }
  @Builder
  private PageContent() {
    Stack() {
      ForEach([this.page], (page: string) => {
        Stack() {
          if (page === 'steam') this.SteamHome()
          else if (page === 'options') this.SteamOptions()
          else if (page === 'library') this.Library()
          else this.Running()
        }.width('100%').height('100%')
          .transition(this.motion ? TransitionEffect.asymmetric(
            TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 10 })),
            TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 }))) : TransitionEffect.IDENTITY)
      }, (page: string): string => page)
    }.width(this.layout().contentWidth).height(this.contentHeight()).clip(true)
  }
}
