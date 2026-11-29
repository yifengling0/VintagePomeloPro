import { GamePresentationSettings } from '../components/GamePresentationSettings';
import { GameModeSettings, GameModeOverride, normalizeGameModeSettings } from '../model/GameModeSettings';
import { skinColor } from '../service/SkinColors';
import { SettingsSectionTitle } from '../components/SettingsSectionTitle';
import { PortableGameConfigurationService } from '../service/PortableGameConfigurationService';
import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import fs from '@ohos.file.fs';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { fileUri, picker } from '@kit.CoreFileKit';
import { hilog } from '../service/LogService';
import {
  BOX64_APP_PRESET_IDS,
  BOX64_PRESET_DEFAULT,
  WineTranslationEngine,
  APP_WINE_TRANSLATION_ENGINES,
  normalizeAppWineTranslationEngine,
  resolveAppWineTranslationEngine,
  appWineTranslationEngineLabel,
  GRAPHICS_LAUNCH_PRESET_IDS,
  AppDescriptor,
  AppSettings as StoredAppSettings,
  AppSource,
  LaunchKind,
  GameBackgroundMode,
  DisplayMode,
  box64PresetLabel,
  cloneAppSettings,
  harmonyGpuLaunchBlockReason,
  createDefaultAppSettings,
  formatLaunchArgumentText,
  graphicsLaunchPresetDescription,
  graphicsLaunchPresetLabel,
  parseLaunchArgumentText
} from '../model/AppModels';
import { AppCatalogService } from '../service/AppCatalogService';
import { SteamLocalService, supportsSteamGameOpenGL } from '../steam/SteamLocalService';
import { AppSettingsStore } from '../service/AppSettingsStore';
import { WineEngineService } from '../service/WineEngineService';
import testNapi from 'libentry.so';
import { APP_GRAPHICS_BACKEND_IDS, APP_OPENGL_BACKEND_CHOICES, APP_OPENGL_VIRGL_COMPAT, APP_OPENGL_VIRGL_33, normalizeAppGraphicsBackend,
  isVirglOpenGLCompatibility, resolveGraphicsBackend, graphicsBackendLabel, graphicsProfileButton,
  showVirglOpenGLCompatibility,
  normalizeAppOpenGLBackend, openGLBackendLabel, OPENGL_BACKEND_MOBILEGL, supportsGpuBcUpload } from '../model/GraphicsBackendSettings';
import { InputProfileService } from '../service/InputProfileService';
import { GameArtworkService } from '../service/GameArtworkService';
import { BreakpointSystem, BreakpointType, isWideBreakpoint } from '../common/BreakpointSystem';
import { LengthMetrics, window } from '@kit.ArkUI';
import deviceInfo from '@ohos.deviceInfo';
import {
  applyStatusOnlyImmersiveShell,
  getMiniTitleContentTopInset,
  getStatusOnlyWindowInsets,
  observeStatusOnlyWindowInsets
} from '../common/StatusOnlyImmersiveShell';
import {
  DividerShowType,
  HdsNavigation,
  HdsNavigationAttribute,
  HdsNavigationMenuContentOptions,
  HdsNavigationTitleMode,
  ScrollEffectType
} from '@kit.UIDesignKit';

const DEVICE_SDK_API_VERSION: number = (() => {
  try {
    return deviceInfo.sdkApiVersion as number;
  } catch (_) {
    return 0;
  }
})();
const DOMAIN = 0x0000;
const TAG = 'AppSet';
const SUPPORTS_HDS_FLOATING: boolean =
  canIUse('SystemCapability.UIDesign.HDSComponent.Core') && DEVICE_SDK_API_VERSION >= 23;
const HDS_MATERIAL_TYPE_IMMERSIVE: number = 101;
const HDS_MATERIAL_LEVEL_EXQUISITE: number = 0;

class ExecutableChoice {
  path: string;
  relativePath: string;

  constructor(path: string, relativePath: string) {
    this.path = path;
    this.relativePath = relativePath;
  }
}

class ExecutableFolderChoice {
  prefix: string;
  name: string;
  fileCount: number;

  constructor(prefix: string, name: string, fileCount: number) {
    this.prefix = prefix;
    this.name = name;
    this.fileCount = fileCount;
  }
}

@CustomDialog
struct WindowsExecutablePickerDialog {
  controller?: CustomDialogController;
  choices: ExecutableChoice[] = [];
  selectedPath: string = '';
  initialPrefix: string = '';
  @State browsePrefix: string = '';
  onSelect: (path: string) => void = (_path: string): void => {};

  aboutToAppear(): void {
    this.browsePrefix = this.initialPrefix;
  }

  private restPath(relativePath: string): string {
    if (!this.browsePrefix) {
      return relativePath;
    }
    if (relativePath.startsWith(this.browsePrefix + '/')) {
      return relativePath.substring(this.browsePrefix.length + 1);
    }
    return '';
  }

  private locationLabel(): string {
    if (!this.browsePrefix) {
      return '游戏目录';
    }
    return '游戏目录 / ' + this.browsePrefix.replace(/\//g, ' / ');
  }

  private foldersHere(): ExecutableFolderChoice[] {
    const counts = new Map<string, number>();
    for (let index = 0; index < this.choices.length; index++) {
      const rest = this.restPath(this.choices[index].relativePath);
      const slash = rest.indexOf('/');
      if (slash <= 0) {
        continue;
      }
      const name = rest.substring(0, slash);
      counts.set(name, (counts.get(name) ?? 0) + 1);
    }
    const folders: ExecutableFolderChoice[] = [];
    counts.forEach((fileCount: number, name: string) => {
      const prefix = this.browsePrefix ? `${this.browsePrefix}/${name}` : name;
      folders.push(new ExecutableFolderChoice(prefix, name, fileCount));
    });
    folders.sort((left: ExecutableFolderChoice, right: ExecutableFolderChoice) =>
      left.name.toLowerCase().localeCompare(right.name.toLowerCase()));
    return folders;
  }

  private filesHere(): ExecutableChoice[] {
    const files: ExecutableChoice[] = [];
    for (let index = 0; index < this.choices.length; index++) {
      const choice = this.choices[index];
      const rest = this.restPath(choice.relativePath);
      if (rest.length > 0 && rest.indexOf('/') < 0) {
        files.push(choice);
      }
    }
    files.sort((left: ExecutableChoice, right: ExecutableChoice) =>
      left.relativePath.toLowerCase().localeCompare(right.relativePath.toLowerCase()));
    return files;
  }

  private fileName(relativePath: string): string {
    const slash = relativePath.lastIndexOf('/');
    return slash >= 0 ? relativePath.substring(slash + 1) : relativePath;
  }

  private goUp(): void {
    const slash = this.browsePrefix.lastIndexOf('/');
    this.browsePrefix = slash >= 0 ? this.browsePrefix.substring(0, slash) : '';
  }

  build() {
    Column({ space: 14 }) {
      Column({ space: 5 }) {
        Text('选择 Windows 主程序').fontSize(20).fontWeight(FontWeight.Medium)
          .fontColor(skinColor('text_primary')).width('100%')
        Text('按目录进入子文件夹，点 EXE / COM / BAT / CMD 设为主程序。')
          .fontSize(12).fontColor(skinColor('text_secondary')).width('100%')
        Text(this.locationLabel())
          .fontSize(12).fontColor(skinColor('accent')).width('100%').maxLines(2)
      }.width('100%').alignItems(HorizontalAlign.Start)

      if (this.browsePrefix.length > 0) {
        Button() {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(16)
              .fontColor([skinColor('text_primary')])
            Text('返回上级目录').fontSize(14).fontColor(skinColor('text_primary'))
          }
        }
        .width('100%')
        .height(44)
        .backgroundColor(skinColor('search_background'))
        .onClick((): void => this.goUp())
      }

      Scroll() {
        Column({ space: 8 }) {
          ForEach(this.foldersHere(), (folder: ExecutableFolderChoice) => {
            Button() {
              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.folder')).fontSize(20)
                  .fontColor([skinColor('accent')])
                Column({ space: 2 }) {
                  Text(folder.name).fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(skinColor('text_primary')).width('100%').maxLines(1)
                  Text(folder.fileCount + ' 个可执行文件')
                    .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16)
                  .fontColor([skinColor('text_secondary')])
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .borderRadius(14)
            .backgroundColor(skinColor('search_background'))
            .onClick((): void => {
              this.browsePrefix = folder.prefix;
            })
          }, (folder: ExecutableFolderChoice): string => 'dir:' + folder.prefix)

          ForEach(this.filesHere(), (choice: ExecutableChoice) => {
            Button() {
              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.square_grid_2x2')).fontSize(20)
                  .fontColor([choice.path === this.selectedPath ?
                    skinColor('accent') : skinColor('text_secondary')])
                Column({ space: 2 }) {
                  Text(this.fileName(choice.relativePath)).fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(skinColor('text_primary')).width('100%').maxLines(1)
                  Text(choice.path === this.selectedPath ? '当前已关联' : '选择为此卡片的主程序')
                    .fontSize(11)
                    .fontColor(choice.path === this.selectedPath ?
                      skinColor('accent') : skinColor('text_secondary'))
                    .width('100%')
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .borderRadius(14)
            .backgroundColor(choice.path === this.selectedPath ? '#1F246BFD' : skinColor('search_background'))
            .onClick((): void => {
              if (this.controller) this.controller.close();
              this.onSelect(choice.path);
            })
          }, (choice: ExecutableChoice): string => 'file:' + choice.path)
        }.width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: 380 })
      .scrollBar(BarState.Auto)

      Button('取消').width('100%').height(46).backgroundColor(skinColor('search_background'))
        .fontColor(skinColor('text_primary')).onClick((): void => {
          if (this.controller) this.controller.close();
        })
    }
    .width('92%')
    .constraintSize({ maxWidth: 620 })
    .padding(20)
    .backgroundColor(skinColor('card_background'))
    .borderRadius(20)
  }
}

@Entry
@Component
struct AppSettingsPage {
  @StorageLink('libraryTitleButtonInsetVp') private titleButtonInsetVp: number = 0;
  @State private app: AppDescriptor | null = null;
  @State private value: StoredAppSettings = createDefaultAppSettings('');
  @State private mobileGLAvailable: boolean = false;
  @State private breakpoint: BreakpointType = 'lg';
  @State private titleContentTopInsetVp: number = 40;
  @State private navBarInsetVp: number = 0;
  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private breakpointCallback: ((value: BreakpointType) => void) | null = null;
  private appSettingsScroller: Scroller = new Scroller();
  private disposeWindowInsetObserver: (() => void) | null = null;
  private executablePickerController: CustomDialogController | null = null;
  private openExecutablePickerOnShow: boolean = false;

  private isCompact(): boolean {
    return !isWideBreakpoint(this.breakpoint);
  }

  private isNarrowPhone(): boolean {
    return this.breakpoint === 'xs';
  }

  private usesDarkAppearance(): boolean {
    try {
      return this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (_) {
      return false;
    }
  }

  private navigationTitleBackground(scrolled: boolean): string {
    if (this.usesDarkAppearance()) return scrolled ? '#80121821' : '#26121821';
    return scrolled ? '#99FFFFFF' : '#18FFFFFF';
  }

  private navigationControlBackground(): string {
    return this.usesDarkAppearance() ? '#30FFFFFF' : '#28FFFFFF';
  }

  private navigationTitleColor(): string {
    return this.usesDarkAppearance() ? '#F4F7FB' : '#182431';
  }

  private cardPadding(): number {
    return this.isCompact() ? 12 : 20;
  }

  private contentTopInset(): number {
    // Keep the HDS title clearance inside Scroll content so it moves away
    // together with the first settings card.
    return this.titleContentTopInsetVp;
  }

  private contentSidePadding(): number {
    if (this.isNarrowPhone()) return 10;
    if (this.breakpoint === 'sm') return 16;
    if (this.breakpoint === 'md') return 20;
    return 28;
  }

  private contentMaxWidth(): number {
    return this.breakpoint === 'xl' ? 1040 : 920;
  }

  private titleButtonMargin(): number {
    return this.titleButtonInsetVp > 0 ? this.titleButtonInsetVp + 44 : 0;
  }

  private currentProfileId(): string {
    return this.value.inputProfileId || 'default';
  }

  private profileEditorId(): string {
    return this.currentProfileId().startsWith('app-') ? this.currentProfileId() :
      PortableGameConfigurationService.getInstance().dedicatedProfileId(this.value.appId);
  }

  private profileEditorName(): string {
    const title = this.value.customTitle || this.app?.title || '应用';
    return title + ' 键鼠手柄布局';
  }

  private globalProfileId(): string {
    return AppSettingsStore.getInstance().getGlobalSettings().desktopInputProfileId || 'default';
  }

  aboutToAppear(): void {
    BreakpointSystem.initialize();
    this.breakpointCallback = (value: BreakpointType): void => { this.breakpoint = value; };
    BreakpointSystem.subscribe(this.breakpointCallback);
    const params = (router.getParams() as Record<string, string> | undefined) ?? {};
    const appId = params.appId ?? '';
    this.openExecutablePickerOnShow = params.selectExecutable === 'true';
    this.app = AppCatalogService.getInstance().getApps().find((item: AppDescriptor) => item.id === appId) ?? null;
    this.value = AppSettingsStore.getInstance().getAppSettings(appId);
    if (AppSettingsStore.getInstance().getGlobalSettings().wineDisplayRoute === 'x11') {
      this.mobileGLAvailable = false;
    } else {
      void WineEngineService.getInstance().canSelectMobileGL(true).then((available: boolean): void => {
        this.mobileGLAvailable = available;
      });
    }
    if (this.app) {
      const next = cloneAppSettings(this.value);
      next.appId = appId;
      next.customTitle = this.value.customTitle || this.app.title;
      next.executable = this.value.executable || this.app.launchTarget.executable;
      next.workingDirectory = this.value.workingDirectory || this.app.launchTarget.workingDirectory;
      next.displayModeOverride = this.value.displayModeOverride ?? this.app.displayModeOverride;
      this.value = next;
    }
  }

  aboutToDisappear(): void {
    if (this.breakpointCallback) BreakpointSystem.unsubscribe(this.breakpointCallback);
    this.stopWindowInsetObserver();
    if (this.executablePickerController) this.executablePickerController.close();
    this.executablePickerController = null;
    // 修改即保存：离开页面时兜底持久化，确保直接返回也不丢失任何修改。
    void this.persist();
  }

  onPageShow(): void {
    void this.applyPageWindowShell();
    if (this.openExecutablePickerOnShow) {
      this.openExecutablePickerOnShow = false;
      this.openExecutablePicker();
    }
  }

  onPageHide(): void {
    this.stopWindowInsetObserver();
  }

  private async applyPageWindowShell(): Promise<void> {
    try {
      const pageWindow = await window.getLastWindow(this.context);
      await applyStatusOnlyImmersiveShell(pageWindow);
      this.startWindowInsetObserver(pageWindow);
    } catch (_) {
    }
  }

  private refreshTitleContentInset(pageWindow: window.Window): void {
    this.titleContentTopInsetVp = getMiniTitleContentTopInset(pageWindow);
    this.navBarInsetVp = getStatusOnlyWindowInsets(pageWindow).bottom;
  }

  private startWindowInsetObserver(pageWindow: window.Window): void {
    this.stopWindowInsetObserver();
    this.disposeWindowInsetObserver = observeStatusOnlyWindowInsets(pageWindow, () => {
      this.refreshTitleContentInset(pageWindow);
    });
  }

  private stopWindowInsetObserver(): void {
    if (this.disposeWindowInsetObserver) {
      this.disposeWindowInsetObserver();
      this.disposeWindowInsetObserver = null;
    }
  }

  private replace(title: string, cover: string, executable: string, workingDirectory: string,
    displayMode: DisplayMode | null): void {
    const next = cloneAppSettings(this.value);
    next.customTitle = title;
    next.customCover = cover;
    next.executable = executable;
    next.workingDirectory = workingDirectory;
    next.displayModeOverride = displayMode;
    this.value = next;
  }

  /** 修改即保存：仅持久化设置，目录卡片在返回主页面时自动刷新。 */
  private async persist(): Promise<void> {
    await AppSettingsStore.getInstance().saveAppSettings(this.value);
  }

  /** 持久化并刷新目录缓存（封面、主程序等需要立即反映到卡片）。 */
  private async persistAndScan(message: string): Promise<void> {
    await AppSettingsStore.getInstance().saveAppSettings(this.value);
    await AppCatalogService.getInstance().scan();
    if (message.length > 0) promptAction.showToast({ message: message });
  }

  private relativeExecutablePath(directory: string, executable: string): string {
    const root = directory.replace(/\\/g, '/').replace(/\/+$/, '');
    const target = executable.replace(/\\/g, '/');
    if (root && target.startsWith(root + '/')) return target.substring(root.length + 1);
    return target;
  }

  private async selectExecutableCandidate(executable: string): Promise<void> {
    const separator = executable.lastIndexOf('/');
    const workingDirectory = separator > 0 ? executable.substring(0, separator) : this.value.workingDirectory;
    this.replace(this.value.customTitle, this.value.customCover, executable,
      workingDirectory, this.value.displayModeOverride);
    this.executablePickerController = null;
    await this.persistAndScan('已选择主程序');
  }

  private async openExecutablePicker(): Promise<void> {
    if (!this.app || this.app.source !== AppSource.DOWNLOAD) return;
    const candidates = await AppCatalogService.getInstance().getGameLaunchTargetCandidates(this.app.directory);
    if (candidates.length === 0) {
      AlertDialog.show({
        title: '未找到可启动的主程序',
        message: '已扫描当前游戏目录及全部子目录，未发现 EXE、COM、BAT 或 CMD。请确认游戏文件已完整放入此目录。',
        primaryButton: { value: '知道了', action: (): void => {} }
      });
      return;
    }
    const directory = this.app.directory;
    const choices: ExecutableChoice[] = candidates.map((path: string) =>
      new ExecutableChoice(path, this.relativeExecutablePath(directory, path)));
    const selectedRelative = this.relativeExecutablePath(directory, this.value.executable);
    const selectedSlash = selectedRelative.lastIndexOf('/');
    this.executablePickerController = new CustomDialogController({
      builder: WindowsExecutablePickerDialog({
        choices: choices,
        selectedPath: this.value.executable,
        initialPrefix: selectedSlash > 0 ? selectedRelative.substring(0, selectedSlash) : '',
        onSelect: (path: string): void => { void this.selectExecutableCandidate(path); }
      }),
      cancel: (): void => { this.executablePickerController = null; },
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true
    });
    try {
      this.executablePickerController.open();
    } catch (_) {
      this.executablePickerController = null;
      promptAction.showToast({ message: '无法打开主程序选择器' });
    }
  }

  private async selectCover(): Promise<void> {
    try {
      // 用图片选择器（相册）而非文件选择器：直接浏览图片，体验更符合"选择封面"。
      const photoPicker = new picker.PhotoViewPicker();
      const photoSelectOptions = new picker.PhotoSelectOptions();
      photoSelectOptions.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      photoSelectOptions.maxSelectNumber = 1;
      const result = await photoPicker.select(photoSelectOptions);
      if (!result || result.photoUris.length === 0) return;
      const cover = await this.importCover(result.photoUris[0]);
      if (cover.length === 0) {
        promptAction.showToast({ message: '封面复制失败，请重试' });
        return;
      }
      this.replace(this.value.customTitle, cover, this.value.executable,
        this.value.workingDirectory, this.value.displayModeOverride);
      await this.persistAndScan('封面已更新');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'selectCover failed: %{public}s', JSON.stringify(e));
      promptAction.showToast({ message: '未选择封面' });
    }
  }

  private async selectGameBackground(): Promise<void> {
    if (!this.app) return;
    try {
      const photoPicker = new picker.PhotoViewPicker();
      const options = new picker.PhotoSelectOptions();
      options.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const result = await photoPicker.select(options);
      if (!result || result.photoUris.length === 0) return;
      const saved = await GameArtworkService.getInstance().importManual(this.app, result.photoUris[0]);
      if (!saved) {
        promptAction.showToast({ message: '背景图片导入失败' });
        return;
      }
      this.value = AppSettingsStore.getInstance().getAppSettings(this.app.id);
      promptAction.showToast({ message: '已使用手动背景，自动获取已暂停' });
    } catch (_) { promptAction.showToast({ message: '未选择背景图片' }); }
  }

  private async restoreAutomaticBackground(): Promise<void> {
    if (!this.app) return;
    await GameArtworkService.getInstance().restoreAutomatic(this.app);
    this.value = AppSettingsStore.getInstance().getAppSettings(this.app.id);
    promptAction.showToast({ message: '已恢复自动背景' });
  }

  private retryGameBackground(): void {
    if (!this.app) return;
    GameArtworkService.getInstance().retryNow(this.app);
    promptAction.showToast({ message: '正在重新获取背景' });
  }

  /**
   * 把选择器授权的封面图片复制到该游戏自己的目录（<gameDir>/cover.<ext>）后
   * 返回本地路径。
   * - 每个游戏存各自目录: 不同游戏互不干扰, 不会有共享目录的覆盖/串用问题;
   *   固定名 cover.png/jpg/jpeg/webp — scan 的 findCover/chooseCoverFileName
   *   自动发现, 游戏目录迁移/备份时封面跟随, 不依赖 Preferences 里的绝对路径。
   * - 同一游戏换封面时目标已存在 (cover.<ext>), 先删旧再拷避免覆盖失败。
   */
  private async importCover(uri: string): Promise<string> {
    let srcFd: number = -1;
    try {
      const dir = this.app?.directory ?? '';
      if (!dir) return '';
      // 媒体库 URI 可能带缩略图 query（?timestampApp=...&path=...），
      // 取文件名前先剥离，避免 query 里的分隔符污染扩展名。
      const cleanUri = uri.split('?')[0];
      const coverName = new fileUri.FileUri(cleanUri).name;
      const dot = coverName.lastIndexOf('.');
      const ext = dot > 0 ? coverName.substring(dot).toLowerCase() : '.png';
      const dest = dir + '/cover' + ext;
      // 同游戏换封面: 先删旧封面再拷（目标已存在时防 copyFile 覆盖失败）
      await this.removeCoverFiles(dir, dest);
      srcFd = fs.openSync(uri, fs.OpenMode.READ_ONLY).fd;
      await fs.copyFile(srcFd, dest);
      hilog.info(DOMAIN, TAG, 'cover imported: %{public}s', dest);
      return dest;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'cover import failed: %{public}s', JSON.stringify(e));
      return '';
    } finally {
      if (srcFd >= 0) {
        try { fs.closeSync(srcFd); } catch (_) {}
      }
    }
  }

  /**
   * 删除游戏目录内的旧封面文件（cover.* / folder.* 旧格式），保留 keep
   * （keep 传 '' 表示全部删除，用于"移除封面"）。
   */
  private async removeCoverFiles(dir: string, keep: string): Promise<void> {
    try {
      const keepName = keep.length > 0 ? keep.substring(keep.lastIndexOf('/') + 1) : '';
      const names: string[] = await fs.listFile(dir);
      for (let index = 0; index < names.length; index++) {
        const name = names[index];
        if (keepName.length > 0 && name === keepName) continue;
        if (/^cover\.(png|jpe?g|webp|bmp)$/i.test(name) ||
          /^folder\.(png|jpe?g|webp|bmp)$/i.test(name)) {
          try { fs.unlinkSync(dir + '/' + name); } catch (_) {}
        }
      }
    } catch (_) {
    }
  }

  /** 移除封面: 删该游戏目录的封面文件 + 清 customCover，卡片立即恢复默认封面。 */
  private async removeCover(): Promise<void> {
    try {
      if (this.app?.directory) {
        await this.removeCoverFiles(this.app.directory, '');
      }
      this.replace(this.value.customTitle, '', this.value.executable,
        this.value.workingDirectory, this.value.displayModeOverride);
      await this.persistAndScan('已移除封面');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'removeCover failed: %{public}s', JSON.stringify(e));
      promptAction.showToast({ message: '移除封面失败，请重试' });
    }
  }

  private removeUnavailable(): void {
    if (!this.app || this.app.available) return;
    AlertDialog.show({
      title: '删除不可用卡片',
      message: '仅删除应用库记录，不会删除磁盘中的文件。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '删除', fontColor: '#D94848', action: (): void => {
          AppSettingsStore.getInstance().removeCachedApp(this.value.appId).then(() => router.back());
        }
      }
    });
  }

  private async editInputProfile(): Promise<void> {
    const profileId = this.profileEditorId();
    const baseProfileId = this.currentProfileId() === 'default' ? this.globalProfileId() : this.currentProfileId();
    const service = InputProfileService.getInstance();
    if (!service.hasProfile(profileId)) {
      const independent = service.ensureProfile(profileId, this.profileEditorName(), baseProfileId);
      await service.saveProfile(independent);
    }
    const next = cloneAppSettings(this.value);
    next.inputProfileId = profileId;
    this.value = next;
    // Entering a child editor is an explicit choice to create a dedicated
    // profile. Persist it first so returning from the editor cannot restore
    // stale app settings and silently lose the association.
    await AppSettingsStore.getInstance().saveAppSettings(this.value);
    router.pushUrl({
      url: 'pages/InputLayoutEditor',
      params: {
        appId: this.value.appId,
        profileId: profileId,
        profileName: this.profileEditorName(),
        baseProfileId: baseProfileId
      }
    });
  }

  private async useGlobalInputProfile(): Promise<void> {
    const next = cloneAppSettings(this.value);
    next.inputProfileId = 'default';
    this.value = next;
    await AppSettingsStore.getInstance().saveAppSettings(this.value);
    promptAction.showToast({ message: '此应用已恢复使用全局输入方案' });
  }

  private setFavorite(value: boolean): void {
    const next = cloneAppSettings(this.value);
    next.favorite = value;
    this.value = next;
    void this.persist();
  }

  private selectedTranslationEngine(): WineTranslationEngine {
    return resolveAppWineTranslationEngine(AppSettingsStore.getInstance().getGlobalSettings().wineTranslationEngine,
      this.value.wineTranslationEngine);
  }

  private setTranslationEngine(engine: string): void {
    const selected = normalizeAppWineTranslationEngine(engine);
    if (selected === this.value.wineTranslationEngine) return;
    const next = cloneAppSettings(this.value);
    next.wineTranslationEngine = selected;
    this.value = next;
    void this.persist();
  }

  private setBox64Preset(preset: string): void {
    if (preset === this.value.box64Preset) return;
    const next = cloneAppSettings(this.value);
    next.box64Preset = preset;
    this.value = next;
    void this.persist();
  }

  private setGraphicsLaunchPreset(preset: string): void {
    if (preset === this.value.graphicsLaunchPreset) return;
    const next = cloneAppSettings(this.value);
    next.graphicsLaunchPreset = preset;
    this.value = next;
    void this.persist();
  }

  private setGameOverride(mode: GameModeOverride): void {
    const next = cloneAppSettings(this.value); next.gameModeOverride = mode;
    this.value = next; void this.persist();
  }

  private setGameSettings(settings: GameModeSettings | undefined): void {
    const next = cloneAppSettings(this.value); next.gameModeSettings = settings;
    this.value = next; void this.persist();
  }

  private setGraphicsBackend(backend: string): void {
    const selected = normalizeAppGraphicsBackend(backend);
    if (selected === this.value.graphicsBackend) return;
    const next = cloneAppSettings(this.value);
    next.graphicsBackend = selected;
    this.value = next;
    void this.persist();
  }

  private setOpenGLBackend(value: string): void {
    if (value === this.value.openGLBackend) return;
    const next = cloneAppSettings(this.value);
    next.openGLBackend = value;
    this.value = next;
    void this.persist();
  }

  private async setSteamOpenGL33(enabled: boolean): Promise<void> {
    if (enabled === (this.value.steamOpenGL33 === true)) return;
    const next = cloneAppSettings(this.value);
    next.steamOpenGL33 = enabled;
    this.value = next;
    const saving = this.persist();
    // saveAppSettings updates its in-memory value before flushing to disk.
    SteamLocalService.getInstance().syncGameOpenGLSettings();
    await saving;
  }

  private graphicsBackendChoices(): string[] {
    let gpu = '';
    try { gpu = (testNapi.getHostGpuName() as string) ?? ''; } catch (_) {}
    const showCompat = showVirglOpenGLCompatibility(gpu, this.value.graphicsBackend ?? 'default',
      this.mobileGLAvailable);
    return APP_GRAPHICS_BACKEND_IDS.filter((backend: string): boolean =>
      backend !== APP_OPENGL_VIRGL_COMPAT || showCompat);
  }

  private selectedGraphicsBackendButton(): string {
    const backend = this.value.graphicsBackend ?? 'default';
    return graphicsProfileButton(backend);
  }

  private setDxvkFloatControls(enabled: boolean): void {
    if (enabled === this.value.dxvkFloatControls) return;
    const next = cloneAppSettings(this.value);
    next.dxvkFloatControls = enabled;
    this.value = next;
    void this.persist();
  }

  private setGpuBcUpload(enabled: boolean): void {
    const next = cloneAppSettings(this.value);
    next.gpuBcUpload = enabled;
    this.value = next;
    void this.persist();
  }

  private setDisableMfDxgiDeviceManager(enabled: boolean): void {
    if (enabled === this.value.disableMfDxgiDeviceManager) return;
    const next = cloneAppSettings(this.value);
    next.disableMfDxgiDeviceManager = enabled;
    this.value = next;
    void this.persist();
  }

  private setFexStrictPrecision(enabled: boolean): void {
    if (enabled === this.value.fexStrictPrecision) return;
    const next = cloneAppSettings(this.value);
    next.fexStrictPrecision = enabled;
    this.value = next;
    void this.persist();
  }



  private setExtraLaunchArguments(text: string): void {
    const next = cloneAppSettings(this.value);
    next.arguments = parseLaunchArgumentText(text);
    this.value = next;
    void this.persist();
  }

  @Builder
  private Field(label: string, value: string, onChange: (value: string) => void) {
    Column({ space: 7 }) {
      Text(label).fontSize(13).fontColor(skinColor('text_secondary'))
      TextInput({ text: value }).height(48).borderRadius(14).backgroundColor(skinColor('search_background'))
        .onChange((text: string) => onChange(text))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack() {
      HdsNavigation() {
        Scroll(this.appSettingsScroller) {
        Column({ space: 18 }) {
          Column({ space: 16 }) {
            SettingsSectionTitle({ title: '卡片与启动' })
            this.Field('显示名称', this.value.customTitle, (text: string): void => {
              this.replace(text, this.value.customCover, this.value.executable,
                this.value.workingDirectory, this.value.displayModeOverride);
              void this.persist();
            })
            Row() {
              Column({ space: 4 }) {
                Text('收藏').fontSize(15).fontWeight(FontWeight.Medium).fontColor(skinColor('text_primary'))
                Text('收藏后可从侧边栏快速访问').fontSize(11).fontColor(skinColor('text_secondary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.value.favorite }).onChange((value: boolean): void => this.setFavorite(value))
            }.width('100%').padding(14).backgroundColor(skinColor('search_background')).borderRadius(14)
            if (this.app && this.app.source === AppSource.DOWNLOAD && !this.app.steam) {
              Column({ space: 6 }) {
                Text('当前游戏目录').fontSize(13).fontColor(skinColor('text_secondary'))
                Text(this.app.directory).fontSize(12).fontColor(skinColor('text_primary')).maxLines(2)
                Text('从此目录及所有子目录选择 EXE、COM、BAT 或 CMD；不会打开系统文件框。')
                  .fontSize(11).fontColor(skinColor('text_secondary'))
                Text(this.value.executable ? '当前主程序：' + this.relativeExecutablePath(this.app.directory, this.value.executable) : '尚未选择主程序')
                  .fontSize(11).fontColor(skinColor('text_secondary')).maxLines(2)
                if (!this.app.available && this.value.executable === this.app.launchTarget.executable) {
                  Text('未找到当前主程序，请重新选择。').fontSize(12).fontColor('#D94848')
                }
                Button('选择此游戏目录中的主程序').width('100%').height(48).backgroundColor(skinColor('search_background'))
                  .fontColor(skinColor('text_primary')).id('app-settings-select-exe').onClick(() => this.openExecutablePicker())
              }.width('100%').padding(14).backgroundColor(skinColor('search_background')).borderRadius(14).alignItems(HorizontalAlign.Start)
            } else {
              Text('内建系统应用由 Wine 运行时提供，不能更换 EXE。').fontSize(12).fontColor(skinColor('text_secondary'))
                .width('100%').padding(14).backgroundColor(skinColor('search_background')).borderRadius(14)
            }
            // 封面仅对下载游戏开放: 每个游戏的封面存各自的游戏目录 (cover.<ext>),
            // 内建应用封面是内置的, 不提供自定义。
            if (this.app?.source === AppSource.DOWNLOAD) {
              Button('选择封面图片').width('100%').height(48).backgroundColor(skinColor('search_background'))
                .fontColor(skinColor('text_primary')).id('app-settings-select-cover').onClick(() => this.selectCover())
              if (this.value.customCover.length > 0) {
                Button('移除封面').width('100%').height(44).margin({ top: 8 })
                  .backgroundColor('#1AD94848').fontColor('#D94848').id('app-settings-remove-cover')
                  .onClick(() => { void this.removeCover(); })
              }
            }
            if (this.app) {
              Text('游戏背景').fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(skinColor('text_primary')).width('100%').margin({ top: 8 })
              Text('来源：' + GameArtworkService.getInstance().sourceLabel(this.app!))
                .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
              Text('首次展示时自动尝试 Steam 公开图源，无需 Key；仅唯一准确匹配才会下载。')
                .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
              if (GameArtworkService.getInstance().resolve(this.app!).length > 0) {
                Image('file://' + GameArtworkService.getInstance().resolve(this.app!))
                  .width('100%').height(160).objectFit(ImageFit.Cover).borderRadius(12)
              }
              Button('手动选择背景').width('100%').height(44).borderRadius(12)
                .backgroundColor(skinColor('search_background')).fontColor(skinColor('text_primary'))
                .id('app-settings-select-background')
                .onClick((): void => { void this.selectGameBackground(); })
              if (this.value.backgroundMode === GameBackgroundMode.MANUAL) {
                Button('恢复自动获取').width('100%').height(44).borderRadius(12)
                  .backgroundColor(skinColor('search_background')).fontColor(skinColor('text_primary'))
                  .id('app-settings-auto-background')
                  .onClick((): void => { void this.restoreAutomaticBackground(); })
              } else if (this.app.source === AppSource.DOWNLOAD &&
                GameArtworkService.getInstance().sourceLabel(this.app!) !== '游戏目录') {
                Button('重新获取背景').width('100%').height(44).borderRadius(12)
                  .backgroundColor(skinColor('search_background')).fontColor(skinColor('text_primary'))
                  .id('app-settings-retry-background')
                  .onClick((): void => this.retryGameBackground())
              }
            }
          }.width('100%').padding(this.cardPadding()).backgroundColor(skinColor('card_background'))
            .borderRadius(20).border({ width: 1, color: skinColor('card_border') })

          Column({ space: 12 }) {
            SettingsSectionTitle({ title: '启动参数' })
            Text('游戏渲染后端').fontSize(13).fontColor(skinColor('text_secondary')).width('100%')
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              ForEach(this.graphicsBackendChoices(), (backend: string) => {
                Button(graphicsBackendLabel(backend))
                  .height(42).padding({ left: 12, right: 12 }).margin({ right: 8, bottom: 8 })
                  .borderRadius(14).fontSize(12)
                  .fontColor(this.selectedGraphicsBackendButton() === backend ?
                    '#FFFFFFFF' : skinColor('text_primary'))
                  .backgroundColor(this.selectedGraphicsBackendButton() === backend ?
                    skinColor('accent') : skinColor('search_background'))
                  .id('app-settings-renderer-' + backend)
                  .onClick((): void => {
                    if (this.selectedGraphicsBackendButton() !== backend) this.setGraphicsBackend(backend);
                  })
              }, (backend: string): string => backend)
            }.width('100%')
            if (this.app?.launchTarget.kind === LaunchKind.WINE_EXE && !this.app?.steam &&
              this.value.graphicsBackend !== 'zink' && !isVirglOpenGLCompatibility(this.value.graphicsBackend ?? 'default')) {
              Text('OpenGL 后端').fontSize(13).fontColor(skinColor('text_secondary')).width('100%')
              Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                ForEach(APP_OPENGL_BACKEND_CHOICES, (backend: string) => {
                  Button(openGLBackendLabel(backend))
                    .height(42).padding({ left: 14, right: 14 }).margin({ right: 8, bottom: 8 })
                    .borderRadius(14).fontSize(13).fontColor(skinColor('text_primary'))
                    .backgroundColor(normalizeAppOpenGLBackend(this.value.openGLBackend) === backend ?
                      skinColor('selected_background') : skinColor('search_background'))
                    .border({ width: 1, color: normalizeAppOpenGLBackend(this.value.openGLBackend) === backend ?
                      skinColor('accent') : Color.Transparent })
                    .id('app-settings-opengl-' + backend)
                    .enabled(backend !== OPENGL_BACKEND_MOBILEGL || this.mobileGLAvailable)
                    .onClick((): void => this.setOpenGLBackend(backend))
                }, (backend: string): string => backend)
              }.width('100%')
            }
            if (this.app?.launchTarget.kind === LaunchKind.WINE_EXE && !this.app?.steam &&
              isVirglOpenGLCompatibility(this.value.graphicsBackend ?? 'default')) {
              Row({ space: 8 }) {
                Text('尝试 OpenGL 3.3（实验）').fontSize(13).layoutWeight(1)
                  .fontColor(skinColor('text_primary'))
                Toggle({ type: ToggleType.Switch, isOn: this.value.graphicsBackend === APP_OPENGL_VIRGL_33 })
                  .id('app-settings-opengl33')
                  .onChange((enabled: boolean): void =>
                    this.setGraphicsBackend(enabled ? APP_OPENGL_VIRGL_33 : APP_OPENGL_VIRGL_COMPAT))
              }.width('100%')
              Text('游戏明确要求 OpenGL 3.3 时再开启。关闭后使用 3.2 兼容模式。')
                .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            } else if (this.app && supportsSteamGameOpenGL(this.app)) {
              Row({ space: 8 }) {
                Text('尝试 OpenGL 3.3（实验）').fontSize(13).layoutWeight(1)
                  .fontColor(skinColor('text_primary'))
                Toggle({ type: ToggleType.Switch, isOn: this.value.steamOpenGL33 === true })
                  .id('app-settings-steam-opengl33')
                  .onChange((enabled: boolean): void => { void this.setSteamOpenGL33(enabled); })
              }.width('100%')
              Text('仅在此游戏下次启动时生效。关闭后使用运行时默认的 OpenGL 版本。')
                .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            }
            Text('当前选择：' + graphicsBackendLabel(resolveGraphicsBackend(
              AppSettingsStore.getInstance().getRenderMode(), this.value.graphicsBackend ?? 'default')) +
              '。DX12 自动在设备和显示路径允许时使用直通。')
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            Text('保存后下次启动生效。切换后端可能需要重启 Wine，会关闭其他 Windows 程序。')
              .fontSize(11).fontColor('#C47A20').width('100%')
            if (this.app?.launchTarget.kind === LaunchKind.WINE_EXE && !this.app?.steam &&
              AppSettingsStore.getInstance().hasGpuBcUpload() && supportsGpuBcUpload(resolveGraphicsBackend(
                AppSettingsStore.getInstance().getRenderMode(), this.value.graphicsBackend ?? 'default'))) {
              Row({ space: 12 }) {
                Text('GPU BC 纹理解码（实验）').fontSize(13).fontColor(skinColor('text_primary')).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.value.gpuBcUpload === true })
                  .onChange((enabled: boolean): void => this.setGpuBcUpload(enabled))
                  .id('app-settings-gpu-bc-upload')
              }.width('100%')
            }
            Text('Game 模式').fontSize(14).fontColor(skinColor('text_primary')).width('100%')
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(['follow', 'on', 'off'], (mode: GameModeOverride) => {
                Button(mode === 'follow' ? '跟随当前模式' : mode === 'on' ? '开启' : '关闭')
                  .height(36).margin({ right: 8, bottom: 8 }).fontSize(13)
                  .fontColor((this.value.gameModeOverride ?? 'follow') === mode ? Color.White : skinColor('text_primary'))
                  .backgroundColor((this.value.gameModeOverride ?? 'follow') === mode ? '#2874BC' : skinColor('search_background'))
                  .onClick((): void => this.setGameOverride(mode)).id('app-game-mode-' + mode)
              })
            }.width('100%')
            Row({ space: 12 }) {
              Text('独立画面设置').fontSize(13).fontColor(skinColor('text_primary')).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: !!this.value.gameModeSettings })
                .onChange((enabled: boolean): void => this.setGameSettings(enabled ?
                  normalizeGameModeSettings(AppSettingsStore.getInstance().getGlobalSettings().gameMode) : undefined))
                .id('app-game-settings-override')
            }.width('100%')
            if (this.value.gameModeSettings) {
              GamePresentationSettings({ value: normalizeGameModeSettings(this.value.gameModeSettings),
                harmonyBlockReason: harmonyGpuLaunchBlockReason(this.app!, this.value,
                  AppSettingsStore.getInstance().getRenderMode()),
                onChange: (value: GameModeSettings): void => this.setGameSettings(value) })
            }
            Text('图形 API').fontSize(13).fontColor(skinColor('text_secondary')).width('100%')
            Text('追加命令行参数，让游戏选择 Direct3D 11 或 OpenGL；与上方渲染后端分别设置。')
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              ForEach(GRAPHICS_LAUNCH_PRESET_IDS, (preset: string) => {
                Button(graphicsLaunchPresetLabel(preset))
                  .height(42)
                  .padding({ left: 12, right: 12 })
                  .margin({ right: 8, bottom: 8 })
                  .borderRadius(14)
                  .fontSize(12)
                  .fontColor(this.value.graphicsLaunchPreset === preset ?
                    '#FFFFFFFF' : skinColor('text_primary'))
                  .backgroundColor(this.value.graphicsLaunchPreset === preset ?
                    skinColor('accent') : skinColor('search_background'))
                  .id('app-settings-gfx-' + preset)
                  .onClick(() => this.setGraphicsLaunchPreset(preset))
              }, (preset: string): string => preset)
            }.width('100%')
            Text(graphicsLaunchPresetDescription(this.value.graphicsLaunchPreset))
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            this.Field('额外参数', formatLaunchArgumentText(this.value.arguments), (text: string): void => {
              this.setExtraLaunchArguments(text);
            })
            Text('空格分隔，例如 -force-gfx-direct 或 -no-cef-sandbox。与上方图形预设合并后启动。')
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
          }.width('100%').padding(this.cardPadding()).backgroundColor(skinColor('card_background'))
            .borderRadius(20).border({ width: 1, color: skinColor('card_border') })

          Column({ space: 12 }) {
            SettingsSectionTitle({ title: '兼容性' })
            Text('转译引擎').fontSize(13).fontColor(skinColor('text_secondary')).width('100%')
            Row({ space: 8 }) {
              ForEach(APP_WINE_TRANSLATION_ENGINES, (engine: string) => {
                Button(appWineTranslationEngineLabel(engine)).layoutWeight(1).height(42).borderRadius(14)
                  .fontColor(this.value.wineTranslationEngine === engine ? '#FFFFFFFF' : skinColor('text_primary'))
                  .backgroundColor(this.value.wineTranslationEngine === engine ? skinColor('accent') : skinColor('search_background'))
                  .id('app-settings-engine-' + engine)
                  .onClick((): void => this.setTranslationEngine(engine))
              }, (engine: string): string => engine)
            }.width('100%')
            Text('仅用于原 Wine 的 32 位 Windows 程序，可按游戏保存。选择 Box64 后可设置兼容性预设；完全退出游戏后，从首页重新启动生效。Wine 桌面内直接启动使用全局设置。Windows Steam 游戏也可按游戏保存兼容设置。')
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            Row({ space: 12 }) {
              Column({ space: 4 }) {
                Text('浮点控制（floatControls）').fontSize(13)
                  .fontColor(skinColor('text_secondary')).width('100%')
                Text('按 D3D11 语义保留 NaN 与 denormal。部分手机 GPU 开启后加载场景会崩溃，可关闭该游戏的浮点控制。')
                  .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.value.dxvkFloatControls })
                .id('app-settings-float-controls')
                .onChange((enabled: boolean): void => this.setDxvkFloatControls(enabled))
            }.width('100%')
            if (this.selectedTranslationEngine() === WineTranslationEngine.BOX64) {
              Text('Box64 兼容性预设').fontSize(13).fontColor(skinColor('text_secondary')).width('100%')
              Text('影响程序在兼容模拟层上的稳定性与性能；跟随全局表示使用系统设置中的预设。')
                .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
              Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                ForEach(BOX64_APP_PRESET_IDS, (preset: string) => {
                  Button(box64PresetLabel(preset))
                    .height(42)
                    .padding({ left: 12, right: 12 })
                    .margin({ right: 8, bottom: 8 })
                    .borderRadius(14)
                    .fontSize(12)
                    .fontColor(this.value.box64Preset === preset ?
                      '#FFFFFFFF' : skinColor('text_primary'))
                    .backgroundColor(this.value.box64Preset === preset ?
                      skinColor('accent') : skinColor('search_background'))
                    .id('app-settings-box64-' + preset)
                    .onClick(() => this.setBox64Preset(preset))
                }, (preset: string): string => preset)
              }.width('100%')
              Text(this.value.box64Preset === BOX64_PRESET_DEFAULT ?
                '此应用跟随全局兼容性预设。' : '此应用使用「' + box64PresetLabel(this.value.box64Preset) + '」。')
                .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            }
            if (this.selectedTranslationEngine() === WineTranslationEngine.FEX) {
              Row() {
                Column({ space: 4 }) {
                  Text('FEX 严格浮点精度').fontSize(15).fontWeight(FontWeight.Medium)
                    .fontColor(skinColor('text_primary'))
                  Text('用于浮点精度导致的启动或音频解码异常。可能降低帧率、延长加载；仅对此游戏生效，完全退出游戏后从首页重新启动。')
                    .fontSize(11).fontColor(skinColor('text_secondary'))
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.value.fexStrictPrecision })
                  .onChange((value: boolean): void => this.setFexStrictPrecision(value))
              }.width('100%').padding(14).backgroundColor(skinColor('search_background')).borderRadius(14)
              .id('app-settings-fex-strict-precision')
            }
            Text('Media Foundation 视频').fontSize(13).fontColor(skinColor('text_secondary'))
              .width('100%').margin({ top: 8 })
            Text('默认关闭。不要因为游戏是 Unity 就自动打开；仅在开场视频黑屏、花屏、有声无画或卡死时按需启用。')
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            Row() {
              Column({ space: 4 }) {
                Text('禁用 Media Foundation DXGI 视频加速').fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor(skinColor('text_primary'))
                Text('部分 Unity / MF 游戏开场视频黑屏、花屏、有声无画或卡死。开启后禁用 DXGI Device Manager，视频可能改走兼容性更高的非 DXGI 路径。')
                  .fontSize(11).fontColor(skinColor('text_secondary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.value.disableMfDxgiDeviceManager })
                .onChange((value: boolean): void => this.setDisableMfDxgiDeviceManager(value))
            }.width('100%').padding(14).backgroundColor(skinColor('search_background')).borderRadius(14)
            .id('app-settings-mf-disable-dxgi')

          }.width('100%').padding(this.cardPadding()).backgroundColor(skinColor('card_background'))
            .borderRadius(20).border({ width: 1, color: skinColor('card_border') })

          Column({ space: 12 }) {
            SettingsSectionTitle({ title: '输入映射' })
            Text('桌面模式始终使用系统设置中的桌面全局方案；这里的应用专用方案在启动单个程序时生效。')
              .fontSize(11).fontColor(skinColor('text_secondary')).width('100%')
            Text(this.currentProfileId() === 'default' ? '当前跟随桌面全局输入方案' : '当前使用应用专用输入方案')
              .fontSize(12).fontColor(skinColor('text_secondary')).width('100%')
            Button('编辑应用专用输入方案')
              .width('100%')
              .height(48)
              .backgroundColor(skinColor('search_background'))
              .fontColor(skinColor('text_primary'))
              .id('app-settings-edit-input-profile')
              .onClick(() => this.editInputProfile())
            if (this.currentProfileId() !== 'default') {
              Button('恢复使用全局输入方案')
                .width('100%')
                .height(48)
                .backgroundColor('#1F246BFD')
                .fontColor(skinColor('accent'))
                .id('app-settings-use-global-input')
                .onClick((): void => { this.useGlobalInputProfile(); })
            }
          }.width('100%').padding(this.cardPadding()).backgroundColor(skinColor('card_background'))
            .borderRadius(20).border({ width: 1, color: skinColor('card_border') })

          if (this.app && !this.app.available) {
            Button('删除不可用卡片').height(48).fontColor('#D94848').backgroundColor(skinColor('card_background')).onClick(() => this.removeUnavailable())
          }
        }
        .width('100%')
        .constraintSize({ minHeight: '100%', maxWidth: this.contentMaxWidth() })
        .padding({
          left: this.contentSidePadding(), right: this.contentSidePadding(),
          top: this.contentTopInset(),
          bottom: Math.max(this.isCompact() ? 32 : 44, this.navBarInsetVp)
        })
        .alignSelf(ItemAlign.Start)
      }
      .width('100%').height('100%').scrollBar(BarState.Off)
      }
      .mode(NavigationMode.Stack)
      .titleBar({
        padding: { start: LengthMetrics.vp(14), end: LengthMetrics.vp(14 + this.titleButtonMargin()) },
        style: {
          scrollEffectOpts: {
            enableScrollEffect: true,
            scrollEffectType: SUPPORTS_HDS_FLOATING ? ScrollEffectType.IMMERSIVE_GRADIENT_BLUR : ScrollEffectType.GRADUAL_BLUR,
            blurEffectiveStartOffset: LengthMetrics.vp(0),
            blurEffectiveEndOffset: LengthMetrics.vp(SUPPORTS_HDS_FLOATING ? 96 : 68)
        },
        originalStyle: {
          backgroundStyle: {
            backgroundColor: this.navigationTitleBackground(false)
          },
          contentStyle: {
              titleStyle: {
                mainTitleColor: skinColor('text_primary'),
                subTitleColor: skinColor('text_secondary')
            },
            menuStyle: {
              backgroundColor: this.navigationControlBackground(),
              iconColor: skinColor('accent')
            },
            backIconStyle: {
              backgroundColor: this.navigationControlBackground(),
              iconColor: skinColor('text_primary')
              }
            }
        },
        scrollEffectStyle: {
          backgroundStyle: {
            backgroundColor: this.navigationTitleBackground(true)
          },
          contentStyle: {
              titleStyle: {
                mainTitleColor: skinColor('text_primary'),
                subTitleColor: skinColor('text_secondary')
            },
            menuStyle: {
              backgroundColor: this.navigationControlBackground(),
              iconColor: skinColor('accent')
            },
            backIconStyle: {
              backgroundColor: this.navigationControlBackground(),
              iconColor: skinColor('text_primary')
              }
            }
        },
        systemMaterialEffect: SUPPORTS_HDS_FLOATING ? {
          materialType: HDS_MATERIAL_TYPE_IMMERSIVE,
          materialLevel: HDS_MATERIAL_LEVEL_EXQUISITE
        } : undefined
        },
        content: {
          title: {
            mainTitle: this.app ? this.app.title + ' 设置' : '应用设置',
            subTitle: this.isCompact() ? undefined : '封面、启动方式、显示模式和专用输入布局'
          },
          menu: {
            value: [],
            maxCount: 1
          } as HdsNavigationMenuContentOptions,
          divider: { showType: DividerShowType.OFF }
      },
        avoidLayoutSafeArea: true
      })
      .titleMode(HdsNavigationTitleMode.MINI)
      .hideToolBar(true)
      .systemBarStyle(
        { statusBarContentColor: this.navigationTitleColor() },
        { statusBarContentColor: this.navigationTitleColor() }
      )
      .bindToScrollable([this.appSettingsScroller])
      .width('100%').height('100%')
      .backgroundColor('#00FFFFFF')
    }
    .width('100%').height('100%')
    .backgroundColor(skinColor('page_background'))
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
  }
}
