import { common } from '@kit.AbilityKit';
import { promptAction, router } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError, zlib } from '@kit.BasicServicesKit';
import { hilog } from './LogService';
import displayRoute from 'libdisplay_route_napi.so';
import { X11ClipboardService } from './X11ClipboardService';
import { SystemOpenService } from './SystemOpenService';
import testNapi, { ProductDirectProbeResult } from 'libentry.so';
import {
  D3DRendererPreference,
  DisplayMode,
  EngineState,
  NativeLaunchResult,
  NativeProcessInfo,
  ScreenOrientationSetting,
  WineLanguage,
  WinePresentationMode,
  canTransitionEngineState,
  LaunchKind,
  resolveWinePresentationMode,
  WineTranslationEngine,
  normalizeWineTranslationEngine,
  resolveWineCpuEnvironment
} from '../model/AppModels';
import { AppSettingsStore } from './AppSettingsStore';
import { APP_OPENGL_MOBILEGL, APP_OPENGL_MOBILEGL_VENUS, APP_OPENGL_SOFTPIPE,
  isVirglOpenGLCompatibility, isVkd3dBackend, normalizeAppGraphicsBackend,
  DEFAULT_GRAPHICS_BACKEND, GRAPHICS_BACKEND_DEFAULT, OPENGL_BACKEND_VIRGL,
  resolveAppOpenGLEnvironment, resolveGraphicsBackend, resolveOpenGLBackend, supportsMobileGLVulkan } from '../model/GraphicsBackendSettings';
import { WineWindowManager } from './WineWindowManager';
import { WineUpgradeGuard, WINE_UPGRADE_RESET_MESSAGE } from './WineUpgradeGuard';

const DOMAIN = 0x0000;
const TAG = 'WineEngine';
// Wine strips the WINE prefix when importing SDL variables into the Windows
// environment. Older SDL 2 releases accept only a single driver name.
const SDL_PLAYBACK_ENVIRONMENT: string[] = [
  'WINESDL_AUDIODRIVER=directsound',
  'WINESDL_AUDIO_DRIVER=directsound,wasapi'
];
const FILES_BASE = '/data/storage/el2/base/files';
const WINE_ROOT = FILES_BASE + '/wine';
const BUILTIN_TEST_SOURCE = WINE_ROOT + '/builtin-tests/';
const VKD3D_TEST_SOURCE = WINE_ROOT + '/vkd3d/demos/';
const WINE_BIN = WINE_ROOT + '/bin';
const WINE_LIB = WINE_BIN + '/x86_64-unix';
const MOBILEGL_RAWFILE = 'mobilegl/opengl32.dll';
const MOBILEGL_DIRECTORY = FILES_BASE + '/mobilegl/9df3600-x64';
const MOBILEGL_X86_RAWFILE = 'mobilegl/x86/opengl32.dll';
const MOBILEGL_X86_DIRECTORY = FILES_BASE + '/mobilegl/9df3600-x86';
const BOX64 = WINE_BIN + '/box64';
const SOCK = FILES_BASE + '/.wine/wine-wayland';
const PREFIX_MARKER = WINE_ROOT + '/share/wine/wine.inf';
const PREVIOUS_PREFIX_MARKER = FILES_BASE + '/.winehua-wine.inf.previous';
const RUNTIME_VERSION_RAWFILE = 'wine_runtime.version';
const RUNTIME_VERSION_MARKER = WINE_ROOT + '/.winehua-runtime-version';
// Runtime extraction and prefix configuration are versioned independently.
// The user's prefix and Download games must remain intact across upgrades.
const PREFIX_RUNTIME_VERSION_MARKER = FILES_BASE + '/.wine/.winehua-prefix-runtime-version';
const PREFIX_SYSTEM_REG = FILES_BASE + '/.wine/system.reg';
// Bounds cover prerequisite awaits as well as native startup. Repeated
// callers/events never renew these deadlines. Native state is polled as a
// level signal, so a missed callback cannot leave the UI waiting forever.
const ENGINE_STARTUP_TOTAL_MS = 210000;
const ENGINE_STARTUP_COLD_TOTAL_MS = 390000;
const ENGINE_STARTUP_POLL_MS = 250;
interface WineStartupSnapshot { generation: number; active: boolean; state: string; phase: string; }
// 对齐 native drain 上限 (约 30s) + tsfn 余量。NCP 退出靠 appspawn 回调,
// 回调丢失时提前放行会让新会话与旧 drain 抢跑 (winehua d256317e)。
const NATIVE_SHUTDOWN_TIMEOUT_MS = 35000;
const NATIVE_SHUTDOWN_POLL_MS = 100;
const PREFIX_DIR = FILES_BASE + '/.wine';
const RESET_KEEP_DIR = '/data/storage/el2/base/cache/wine-reset-keep';
const PREFIX_USER_KEEP_FOLDERS: string[] = [
  'Documents', 'Desktop', 'Pictures', 'Music', 'Videos', 'Saved Games'
];
interface RuntimePathRequirement {
  path: string;
  label: string;
  directory?: boolean;
}

interface FontSubstitute {
  name: string;
  replacement: string;
  // Wine's font installer canonicalizes a small set of legacy aliases after
  // startup. Keep them in wine.inf/direct migration, but do not make those
  // non-persistent aliases a perpetual runtime health failure.
  persistent?: boolean;
}

// Keep this list aligned with the OHOS FontSubstitutes block assembled into
// wine.inf. Fresh prefixes do not reliably retain every sans-serif mapping,
// while older prefixes predate the block entirely. Update only this registry
// section directly before Wine starts instead of running the slow wineboot
// --update.
// Device fonts register localized family names. HarmonyOS_Sans_SC.ttf is
// "鸿蒙黑体", not "HarmonyOS Sans SC". Noto CJK *.ttc also exposes JP first.
// Point SC replacements at the registered SC TTF so GBK games (宋体) do not
// pick the Japanese face. Keep the English alias for leftover lookups.
const MASTER_FONT_SC = '鸿蒙黑体';
const MASTER_FONT_SC_GB2312 = MASTER_FONT_SC + ',134';

function isAsciiHexDigit(code: number): boolean {
  return (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x46) ||
    (code >= 0x61 && code <= 0x66);
}

// wineserver dumps non-ASCII as \xHH / \xHHHH; parse_strW also accepts UTF-8.
// Match the dumped form so prefixFontSubstitutesCurrent() stays true after Wine
// flushes system.reg.
function wineRegistryEscape(text: string): string {
  let out = '';
  const len = text.length;
  for (let i = 0; i < len; i++) {
    const code = text.charCodeAt(i);
    if (code > 127) {
      let hex = code.toString(16);
      const next = i + 1 < len ? text.charCodeAt(i + 1) : 0;
      if (next > 0 && next <= 127 && isAsciiHexDigit(next)) {
        while (hex.length < 4) {
          hex = '0' + hex;
        }
      }
      out += '\\x' + hex;
    } else {
      out += text.charAt(i);
    }
  }
  return out;
}

function escapeRegExp(text: string): string {
  return text.replace(/[\\^$.*+?()[\]{}|]/g, '\\$&');
}

function fontSubstituteRegistryLine(item: FontSubstitute): string {
  return '"' + wineRegistryEscape(item.name) + '"="' + wineRegistryEscape(item.replacement) + '"';
}

function fontSubstituteRegistryKeys(item: FontSubstitute): string[] {
  const escaped = wineRegistryEscape(item.name);
  if (escaped === item.name) {
    return [item.name];
  }
  return [escaped, item.name];
}

function fontSubstituteLinePresent(registry: string, item: FontSubstitute): boolean {
  const escapedLine = fontSubstituteRegistryLine(item);
  if (registry.includes(escapedLine)) {
    return true;
  }
  const utf8Line = '"' + item.name + '"="' + item.replacement + '"';
  return utf8Line !== escapedLine && registry.includes(utf8Line);
}

const MASTER_FONT_SUBSTITUTES: FontSubstitute[] = [
  { name: 'HarmonyOS Sans SC', replacement: MASTER_FONT_SC },
  { name: '宋体', replacement: MASTER_FONT_SC },
  { name: '新宋体', replacement: MASTER_FONT_SC },
  { name: '黑体', replacement: MASTER_FONT_SC },
  { name: '楷体', replacement: MASTER_FONT_SC },
  { name: '楷体_GB2312', replacement: MASTER_FONT_SC },
  { name: '仿宋', replacement: MASTER_FONT_SC },
  { name: '仿宋_GB2312', replacement: MASTER_FONT_SC },
  { name: '微软雅黑', replacement: MASTER_FONT_SC },
  { name: '萝莉体', replacement: MASTER_FONT_SC },
  { name: 'Lolita', replacement: MASTER_FONT_SC },
  { name: 'Noto Sans CJK KR', replacement: MASTER_FONT_SC },
  { name: 'Noto Serif CJK JP', replacement: MASTER_FONT_SC },
  { name: 'Noto Serif CJK KR', replacement: MASTER_FONT_SC },
  { name: '宋体,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: '新宋体,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: '黑体,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: '微软雅黑,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: '萝莉体,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: 'Lolita,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: 'System', replacement: MASTER_FONT_SC },
  { name: 'MS Sans Serif', replacement: MASTER_FONT_SC, persistent: false },
  { name: 'MS Shell Dlg', replacement: MASTER_FONT_SC },
  { name: 'MS Shell Dlg 2', replacement: MASTER_FONT_SC },
  { name: 'Arial', replacement: MASTER_FONT_SC },
  { name: 'Arial Black', replacement: MASTER_FONT_SC },
  { name: 'Calibri', replacement: MASTER_FONT_SC },
  { name: 'Cambria', replacement: 'Noto Serif' },
  { name: 'Candara', replacement: MASTER_FONT_SC },
  { name: 'Comic Sans MS', replacement: MASTER_FONT_SC },
  { name: 'Constantia', replacement: 'Noto Serif' },
  { name: 'Corbel', replacement: MASTER_FONT_SC },
  { name: 'Impact', replacement: MASTER_FONT_SC },
  { name: 'Palatino Linotype', replacement: 'Noto Serif' },
  { name: 'Segoe UI', replacement: MASTER_FONT_SC },
  { name: 'Tahoma', replacement: MASTER_FONT_SC, persistent: false },
  { name: 'Trebuchet MS', replacement: MASTER_FONT_SC },
  { name: 'Verdana', replacement: MASTER_FONT_SC },
  { name: 'Georgia', replacement: 'Noto Serif' },
  { name: 'Times New Roman', replacement: 'Noto Serif' },
  { name: 'Microsoft JhengHei', replacement: 'HarmonyOS Sans TC', persistent: false },
  { name: 'Microsoft JhengHei UI', replacement: 'HarmonyOS Sans TC', persistent: false },
  { name: 'MS Gothic', replacement: MASTER_FONT_SC },
  { name: 'MS PGothic', replacement: MASTER_FONT_SC },
  { name: 'MS UI Gothic', replacement: MASTER_FONT_SC },
  { name: 'Noto Sans CJK JP', replacement: MASTER_FONT_SC },
  { name: 'Microsoft YaHei', replacement: MASTER_FONT_SC },
  { name: 'Microsoft YaHei UI', replacement: MASTER_FONT_SC },
  { name: 'SimSun', replacement: MASTER_FONT_SC },
  { name: 'NSimSun', replacement: MASTER_FONT_SC },
  { name: 'SimSun,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: 'NSimSun,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: 'Microsoft YaHei,134', replacement: MASTER_FONT_SC_GB2312 },
  { name: 'SimHei', replacement: MASTER_FONT_SC },
  { name: 'FangSong', replacement: MASTER_FONT_SC },
  { name: 'KaiTi', replacement: MASTER_FONT_SC },
  { name: 'YouYuan', replacement: MASTER_FONT_SC },
  { name: 'LiSu', replacement: MASTER_FONT_SC },
  { name: 'DengXian', replacement: MASTER_FONT_SC },
  { name: 'STSong', replacement: MASTER_FONT_SC },
  { name: 'STKaiti', replacement: MASTER_FONT_SC },
  { name: 'STFangsong', replacement: MASTER_FONT_SC },
  { name: 'STHeiti', replacement: MASTER_FONT_SC },
  { name: 'STXihei', replacement: MASTER_FONT_SC },
  { name: 'STLiti', replacement: MASTER_FONT_SC },
  { name: 'STXingkai', replacement: MASTER_FONT_SC },
  { name: 'STXinwei', replacement: MASTER_FONT_SC },
  { name: 'STHupo', replacement: MASTER_FONT_SC },
  { name: 'STCaiyun', replacement: MASTER_FONT_SC },
  { name: 'STZhongSong', replacement: MASTER_FONT_SC },
  { name: 'STBaoli', replacement: MASTER_FONT_SC },
  { name: 'FZShuTi', replacement: MASTER_FONT_SC },
  { name: 'FZYaoti', replacement: MASTER_FONT_SC },
  { name: '汉仪魏碑', replacement: '汉仪魏碑简' },
  { name: '汉仪魏碑,134', replacement: '汉仪魏碑简,134' },
  { name: 'HYWeiBei', replacement: '汉仪魏碑简' },
  { name: 'hyh1gjm', replacement: '汉仪魏碑简' },
  { name: '汉仪中黑', replacement: '汉仪中黑 简' },
  { name: '汉仪中黑简', replacement: '汉仪中黑 简' },
  { name: '汉仪中黑,134', replacement: '汉仪中黑 简,134' },
  { name: 'hyb1gjm', replacement: '汉仪中黑 简' },
  { name: '汉仪柏青体', replacement: '汉仪柏青体简' },
  { name: '汉仪柏青简', replacement: '汉仪柏青体简' },
  { name: '华康少女体', replacement: '华康少女文字W5' },
  { name: 'hksnt', replacement: '华康少女文字W5' },
  { name: 'MingLiU', replacement: 'HarmonyOS Sans TC', persistent: false },
  { name: 'PMingLiU', replacement: 'HarmonyOS Sans TC', persistent: false },
  { name: 'DFKai-SB', replacement: 'Noto Serif CJK TC' },
  { name: 'Consolas', replacement: 'Noto Sans Mono' },
  { name: 'Courier', replacement: 'Noto Sans Mono', persistent: false },
  { name: 'Courier New', replacement: 'Noto Sans Mono' },
  { name: 'Fixedsys', replacement: 'Noto Sans Mono' },
  { name: 'Lucida Console', replacement: 'Noto Sans Mono' }
];

// Game TTFs registered via AddFontResourceEx must keep their own family names.
// Older prefixes mapped these to 鸿蒙黑体, which then served Hangul/kana at GBK
// code points. Strip leftover keys even when the master list is otherwise current.
// Real game TTF families must not be redirected to 鸿蒙黑体. Alias keys for
// slightly-wrong CreateFont names live in MASTER_FONT_SUBSTITUTES instead.
const OBSOLETE_GAME_FONT_SUBSTITUTES: string[] = [
  '汉仪魏碑简', 'HYWeiBeiJ',
  '汉仪中黑 简', 'HYZhongHeiJ', 'HYZhongHei',
  '汉仪柏青体简', 'HYBaiQingJ', 'HYBaiQing',
  '华康少女文字W5',
  '方正胖头鱼简体'
];

function fontSubstituteRegistryKey(line: string): string {
  const trimmed = line.trim();
  if (!trimmed.startsWith('"')) {
    return '';
  }
  const end = trimmed.indexOf('"=', 1);
  if (end < 0) {
    return '';
  }
  return trimmed.substring(1, end);
}

function unescapeWineRegistryKey(key: string): string {
  let out = '';
  for (let i = 0; i < key.length; i++) {
    if (key.charAt(i) === '\\' && i + 1 < key.length && key.charAt(i + 1) === 'x') {
      let hex = '';
      let j = i + 2;
      while (j < key.length && isAsciiHexDigit(key.charCodeAt(j)) && hex.length < 4) {
        hex += key.charAt(j);
        j++;
      }
      if (hex.length > 0) {
        out += String.fromCharCode(parseInt(hex, 16));
        i = j - 1;
        continue;
      }
    }
    out += key.charAt(i);
  }
  return out;
}

function isObsoleteGameFontSubstituteKey(key: string): boolean {
  const decoded = unescapeWineRegistryKey(key);
  const base = decoded.split(',')[0];
  return OBSOLETE_GAME_FONT_SUBSTITUTES.indexOf(base) >= 0 ||
    OBSOLETE_GAME_FONT_SUBSTITUTES.indexOf(decoded) >= 0;
}

function registryHasObsoleteGameFontSubstitutes(registry: string): boolean {
  const sectionHeader = '[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]';
  const sectionStart = registry.indexOf(sectionHeader);
  if (sectionStart < 0) return false;
  let sectionEnd = registry.indexOf('\n[', sectionStart + sectionHeader.length);
  if (sectionEnd < 0) sectionEnd = registry.length;
  const lines = registry.substring(sectionStart, sectionEnd).split('\n');
  for (let i = 0; i < lines.length; i++) {
    if (isObsoleteGameFontSubstituteKey(fontSubstituteRegistryKey(lines[i]))) {
      return true;
    }
  }
  return false;
}

const REQUIRED_RUNTIME_PATHS: RuntimePathRequirement[] = [
  { path: PREFIX_MARKER, label: 'share/wine/wine.inf' },
  { path: WINE_BIN + '/explorer.exe', label: 'bin/explorer.exe' },
  { path: WINE_BIN + '/guest_gfx/winehua-guest-gfx.env', label: 'bin/guest_gfx/winehua-guest-gfx.env' },
  { path: WINE_BIN + '/guest_gfx/lib/libEGL.so', label: 'bin/guest_gfx/lib/libEGL.so' },
  { path: WINE_BIN + '/guest_gfx/lib/dri/virtio_gpu_dri.so', label: 'bin/guest_gfx/lib/dri/virtio_gpu_dri.so' },
  { path: WINE_BIN + '/guest_vulkan/lib/libvulkan.so.1', label: 'bin/guest_vulkan/lib/libvulkan.so.1' },
  { path: WINE_BIN + '/guest_vulkan/share/vulkan/icd.d/venus_icd.aarch64.json',
    label: 'bin/guest_vulkan/share/vulkan/icd.d/venus_icd.x86_64.json' },
  { path: WINE_ROOT + '/dxvk/manifest.json', label: 'dxvk/manifest.json' },
  { path: WINE_ROOT + '/dxvk/legacy/x64/d3d11.dll', label: 'dxvk/legacy/x64/d3d11.dll' },
  { path: WINE_ROOT + '/dxvk/legacy/x64/dxgi.dll', label: 'dxvk/legacy/x64/dxgi.dll' },
  { path: WINE_ROOT + '/dxvk/legacy/x86/d3d10core.dll', label: 'dxvk/legacy/x86/d3d10core.dll' },
  { path: WINE_ROOT + '/dxvk/legacy/x86/d3d10.dll', label: 'dxvk/legacy/x86/d3d10.dll' },
  { path: WINE_ROOT + '/dxvk/legacy/x86/d3d10_1.dll', label: 'dxvk/legacy/x86/d3d10_1.dll' },
  { path: WINE_ROOT + '/dxvk/legacy/x86/d3d11.dll', label: 'dxvk/legacy/x86/d3d11.dll' },
  { path: WINE_ROOT + '/dxvk/legacy/x86/dxgi.dll', label: 'dxvk/legacy/x86/dxgi.dll' },
  { path: WINE_BIN + '/aarch64-windows', label: 'bin/aarch64-windows', directory: true },
  { path: WINE_BIN + '/i386-windows', label: 'bin/i386-windows', directory: true }
];

export type EngineStateListener = (state: EngineState, message: string) => void;

function pathExists(path: string): boolean {
  try {
    return !!fs.accessSync(path);
  } catch (_) {
    return false;
  }
}

function pathMatchesRequirement(item: RuntimePathRequirement): boolean {
  if (!pathExists(item.path)) return false;
  if (!item.directory) return true;
  try {
    return fs.statSync(item.path).isDirectory();
  } catch (_) {
    return false;
  }
}

function isCommandScript(executable: string): boolean {
  const lower = executable.trim().toLowerCase();
  return lower.endsWith('.bat') || lower.endsWith('.cmd');
}

function isWineDesktopProgram(executable: string): boolean {
  const name = executable.trim().replace(/\\/g, '/').toLowerCase();
  const base = name.substring(name.lastIndexOf('/') + 1);
  return base === 'explorer' || base === 'explorer.exe';
}

function ensureDirectory(path: string): void {
  if (!pathExists(path)) {
    fs.mkdirSync(path, true);
  }
}

// Wine opens C:\windows\fonts in lowercase. OHOS paths are case-sensitive, so a
// user-imported C:\windows\Fonts directory is invisible to GDI and games that
// CreateFont() a packed face (萝莉体) get a random /system/fonts fallback.
const WINE_WINDOWS_DIR = PREFIX_DIR + '/drive_c/windows';
const WINE_FONTS_DIR = WINE_WINDOWS_DIR + '/fonts';

function ensureWineFontsDirectory(prefixDirectory: string = PREFIX_DIR): void {
  const winDir = prefixDirectory + '/drive_c/windows';
  if (!pathExists(winDir)) return;
  const fontsDir = winDir + '/fonts';
  const fontsDirLegacy = winDir + '/Fonts';
  const hasLower = pathExists(fontsDir);
  const hasUpper = pathExists(fontsDirLegacy);
  if (hasUpper && !hasLower) {
    fs.renameSync(fontsDirLegacy, fontsDir);
    hilog.info(DOMAIN, TAG, 'renamed C:\\windows\\Fonts to fonts for case-sensitive Wine lookup');
    return;
  }
  if (!hasUpper) {
    if (!hasLower) {
      fs.mkdirSync(fontsDir, true);
    }
    return;
  }
  const names = fs.listFileSync(fontsDirLegacy);
  for (let i = 0; i < names.length; i++) {
    const src = fontsDirLegacy + '/' + names[i];
    const dst = fontsDir + '/' + names[i];
    if (!pathExists(dst)) {
      fs.renameSync(src, dst);
    } else {
      try { fs.unlinkSync(src); } catch (_) {}
    }
  }
  try { fs.rmdirSync(fontsDirLegacy); } catch (_) {}
  hilog.info(DOMAIN, TAG, 'merged legacy C:\\windows\\Fonts into fonts');
}

const WINE_SHARE_FONTS = WINE_ROOT + '/share/wine/fonts';

function importedFontShouldPublish(name: string): boolean {
  const lower = name.toLowerCase();
  if (lower === '1.ttf' || lower === '1.otf' || lower === '1.ttc') return true;
  if (lower.indexOf('simsun') >= 0 || lower.indexOf('simhei') >= 0 ||
    lower.indexOf('simkai') >= 0 || lower.indexOf('msyh') >= 0) return true;
  if (lower.indexOf('lolita') >= 0) return true;
  if (name.indexOf('萝莉') >= 0 || name.indexOf('安装字体') >= 0) return true;
  return false;
}

// Wine's unix NT path through $WINEPREFIX cannot see ".wine" (dotfiles hidden),
// and C:\\windows\\fonts directory enumeration does not surface imported TTFs.
// Copy the CJK faces this title needs into share/wine/fonts, which Wine already
// loads via \\??\\unix\\...\\wine\\share\\wine\\fonts (see marlett.ttf).
function copyImportedFontsIntoWineShare(): void {
  if (!pathExists(WINE_FONTS_DIR) || !pathExists(WINE_SHARE_FONTS)) return;
  const names = fs.listFileSync(WINE_FONTS_DIR);
  let copied = 0;
  for (let i = 0; i < names.length; i++) {
    const name = names[i];
    if (!importedFontShouldPublish(name)) continue;
    const src = WINE_FONTS_DIR + '/' + name;
    const dst = WINE_SHARE_FONTS + '/' + name;
    try {
      if (pathExists(dst) && fs.statSync(src).size === fs.statSync(dst).size) continue;
      copyRecursiveOrThrow(src, dst);
      copied++;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'failed to publish imported font %{public}s: %{public}s',
        name, JSON.stringify(error));
    }
  }
  if (copied > 0) {
    hilog.info(DOMAIN, TAG, 'published %{public}d imported fonts into wine share/fonts', copied);
  }
}

function wineUnixNtRegPath(unixPath: string): string {
  return '\\\\??\\\\unix' + unixPath.split('/').join('\\\\');
}

interface ImportedFontFace {
  face: string;
  file: string;
}

const IMPORTED_FONT_FACES: ImportedFontFace[] = [
  { face: 'Lolita', file: '1.ttf' },
  { face: '萝莉体', file: '1.ttf' },
  { face: 'Microsoft YaHei', file: 'msyh.ttc' },
  { face: 'Microsoft YaHei UI', file: 'msyh.ttc' }
];

const FONTS_REGISTRY_SECTIONS: string[] = [
  '[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts]',
  '[Software\\\\Wow6432Node\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts]',
  '[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Fonts]'
];

function importedFontRegistryLine(face: ImportedFontFace): string {
  return '"' + wineRegistryEscape(face.face) + ' (TrueType)"="' +
    wineUnixNtRegPath(WINE_SHARE_FONTS + '/' + face.file) + '"';
}

function upsertRegistrySectionLine(registry: string, sectionHeader: string, line: string): string {
  const sectionStart = registry.indexOf(sectionHeader);
  if (sectionStart < 0) return registry;
  let sectionEnd = registry.indexOf('\n[', sectionStart + sectionHeader.length);
  if (sectionEnd < 0) sectionEnd = registry.length;
  const section = registry.substring(sectionStart, sectionEnd);
  if (section.indexOf(line) >= 0) return registry;
  const eq = line.indexOf('=');
  if (eq < 0) return registry;
  const keyRe = new RegExp('^' + escapeRegExp(line.substring(0, eq + 1)) + '.*$', 'm');
  const nextSection = keyRe.test(section)
    ? section.replace(keyRe, line)
    : section + (section.endsWith('\n') ? '' : '\n') + line + '\n';
  return registry.substring(0, sectionStart) + nextSection + registry.substring(sectionEnd);
}

// Directory enumeration of both C:\\windows\\fonts and share/wine/fonts misses
// newly copied TTFs. load_registry_fonts() still loads a full unix NT path, which
// is how marlett.ttf gets into GDI. Register 萝莉体 the same way.
function ensureImportedFontFacesRegistered(): void {
  if (!pathExists(PREFIX_SYSTEM_REG) || !pathExists(WINE_SHARE_FONTS)) return;
  let registry = fs.readTextSync(PREFIX_SYSTEM_REG);
  let changed = false;
  IMPORTED_FONT_FACES.forEach((face: ImportedFontFace) => {
    if (!pathExists(WINE_SHARE_FONTS + '/' + face.file)) return;
    const line = importedFontRegistryLine(face);
    FONTS_REGISTRY_SECTIONS.forEach((header: string) => {
      const updated = upsertRegistrySectionLine(registry, header, line);
      if (updated !== registry) {
        registry = updated;
        changed = true;
      }
    });
  });
  if (!changed) return;
  const temporary = PREFIX_SYSTEM_REG + '.winehua-fontfaces.tmp';
  const output = fs.openSync(temporary, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(output.fd, registry);
  } finally {
    fs.closeSync(output);
  }
  fs.renameSync(temporary, PREFIX_SYSTEM_REG);
  hilog.info(DOMAIN, TAG, 'registered imported CJK faces in HKLM Fonts');
}

function isDirectory(path: string): boolean {
  try {
    return fs.statSync(path).isDirectory();
  } catch (_) {
    return false;
  }
}

function removeRecursive(path: string): void {
  if (!pathExists(path)) {
    return;
  }
  try {
    const stat = fs.lstatSync(path);
    if (stat.isSymbolicLink() || !stat.isDirectory()) {
      fs.unlinkSync(path);
      return;
    }
  } catch (_) {
    return;
  }
  try {
    const names = fs.listFileSync(path);
    for (let i = 0; i < names.length; i++) {
      removeRecursive(`${path}/${names[i]}`);
    }
  } catch (_) {}
  try {
    fs.rmdirSync(path);
  } catch (_) {}
}

function copyRecursiveOrThrow(source: string, target: string): void {
  const stat = fs.statSync(source);
  if (!stat.isDirectory()) {
    const slash = target.lastIndexOf('/');
    if (slash > 0) {
      ensureDirectory(target.substring(0, slash));
    }
    fs.copyFileSync(source, target);
    return;
  }
  ensureDirectory(target);
  const names = fs.listFileSync(source);
  for (let i = 0; i < names.length; i++) {
    copyRecursiveOrThrow(`${source}/${names[i]}`, `${target}/${names[i]}`);
  }
}

function backupPrefixUserData(keepDir: string): void {
  removeRecursive(keepDir);
  ensureDirectory(keepDir);
  if (!pathExists(PREFIX_DIR)) {
    return;
  }
  const regs: string[] = ['user.reg', 'system.reg', 'userdef.reg'];
  for (let i = 0; i < regs.length; i++) {
    const src = `${PREFIX_DIR}/${regs[i]}`;
    if (pathExists(src)) {
      copyRecursiveOrThrow(src, `${keepDir}/${regs[i]}`);
    }
  }
  const users = `${PREFIX_DIR}/drive_c/users`;
  if (!pathExists(users) || !isDirectory(users)) {
    return;
  }
  let names: string[] = [];
  try {
    names = fs.listFileSync(users);
  } catch (_) {
    return;
  }
  for (let u = 0; u < names.length; u++) {
    const userDir = `${users}/${names[u]}`;
    if (!isDirectory(userDir)) {
      continue;
    }
    for (let f = 0; f < PREFIX_USER_KEEP_FOLDERS.length; f++) {
      const folder = PREFIX_USER_KEEP_FOLDERS[f];
      const src = `${userDir}/${folder}`;
      if (pathExists(src)) {
        copyRecursiveOrThrow(src, `${keepDir}/users/${names[u]}/${folder}`);
      }
    }
  }
}

function restorePrefixUserData(keepDir: string): void {
  if (!pathExists(keepDir)) {
    return;
  }
  ensureDirectory(PREFIX_DIR);
  const regs: string[] = ['user.reg', 'system.reg', 'userdef.reg'];
  for (let i = 0; i < regs.length; i++) {
    const src = `${keepDir}/${regs[i]}`;
    if (pathExists(src)) {
      copyRecursiveOrThrow(src, `${PREFIX_DIR}/${regs[i]}`);
    }
  }
  const usersKeep = `${keepDir}/users`;
  if (!pathExists(usersKeep) || !isDirectory(usersKeep)) {
    return;
  }
  let names: string[] = [];
  try {
    names = fs.listFileSync(usersKeep);
  } catch (_) {
    return;
  }
  for (let u = 0; u < names.length; u++) {
    const userDir = `${usersKeep}/${names[u]}`;
    if (!isDirectory(userDir)) {
      continue;
    }
    for (let f = 0; f < PREFIX_USER_KEEP_FOLDERS.length; f++) {
      const folder = PREFIX_USER_KEEP_FOLDERS[f];
      const src = `${userDir}/${folder}`;
      if (pathExists(src)) {
        copyRecursiveOrThrow(src, `${PREFIX_DIR}/drive_c/users/${names[u]}/${folder}`);
      }
    }
  }
}

export class WineEngineService {
  private static instance: WineEngineService | null = null;
  private context: common.UIAbilityContext | null = null;
  private state: EngineState = EngineState.STOPPED;
  private message: string = 'Wine 引擎未启动';
  private mode: DisplayMode | null = null;
  private presentationMode: WinePresentationMode | null = null;
  private homeDirectory: string = '';
  private listeners: Set<EngineStateListener> = new Set<EngineStateListener>();
  private waiters: Array<(ready: boolean) => void> = [];
  private callbackInstalled: boolean = false;
  private restartPromise: Promise<boolean> | null = null;
  private upgradeGuard: WineUpgradeGuard = new WineUpgradeGuard();
  private upgradeWarningPromise: Promise<void> | null = null;
  private prefixRefreshRequired: boolean = false;
  private pendingPrefixVersion: Uint8Array = new Uint8Array(0);
  private d3dBackend: string = 'dxvk_legacy';
  // Broker/Spawner prefix is session-scoped; smoke clean must switch the whole
  // engine session rather than only overriding one child process environment.
  private activePrefixMode: string = 'reuse';
  private activeDxvkDepthD32: boolean = false;
  private activeWineLanguage: WineLanguage = WineLanguage.CHINESE;
  private hostGraphicsBackend: string = 'dxvk_legacy';
  // Product sessions derive Host and Guest from the selected D3D backend.
  private appGraphicsBackend: string = 'default';
  private mobileGLCapability: Promise<boolean> | null = null;
  private readonly mobileGLPayloadReady: Set<string> = new Set<string>();
  private appliedHostGraphicsBackend: string = 'dxvk_legacy';
  private productDirectProbe: Promise<boolean> | null = null;
  private enginePhase: string = '';
  private phaseStartedAt: number = 0;
  private preparationStartedAt: number = 0;
  private readySafetyTimer: number = -1;
  private startupGeneration: number = 0;
  private nativeGeneration: number = 0;
  private requestedSessionKey: string = '';
  private nativeStopPromise: Promise<void> | null = null;
  private runtimeInstallPromise: Promise<boolean> | null = null;
  private currentLaunchIsCold: boolean = false;
  // Want 自动化 (winehua.autoStart / winehua.program): 挂在本服务, 不引入 WineEnvService
  autoStartPending: boolean = false;
  private autoProgram: string = '';

  static getInstance(): WineEngineService {
    if (!WineEngineService.instance) WineEngineService.instance = new WineEngineService();
    return WineEngineService.instance;
  }

  initialize(context: common.UIAbilityContext): void {
    this.context = context;
    SystemOpenService.initialize();
    if (this.callbackInstalled) return;
    this.callbackInstalled = true;
    testNapi.setStateCallback((raw: string) => this.handleNativeState(raw));
  }

  setAutoProgram(v: string): void {
    this.autoProgram = v;
  }

  getAutoProgram(): string {
    return this.autoProgram;
  }

  consumeAutoProgram(): string {
    const p = this.autoProgram;
    this.autoProgram = '';
    return p;
  }

  consumeAutoStart(): boolean {
    if (!this.autoStartPending) return false;
    this.autoStartPending = false;
    return true;
  }

  /**
   * Want 自动化: 按当前 applyModePolicy 拉起引擎 (autoStart / program 共用)。
   */
  async ensureEngineReady(): Promise<boolean> {
    if (!this.context) return false;
    const settings = AppSettingsStore.getInstance().getGlobalSettings();
    const home = this.homeDirectory.length > 0 ? this.homeDirectory :
      '/storage/Users/currentUser/Download/com.vintage.pomelopro';
    WineWindowManager.getInstance().applyModePolicy();
    return this.ensureReady(settings.defaultDisplayMode,
      WineWindowManager.getInstance().presentationMode, home);
  }

  getState(): EngineState {
    return this.state;
  }

  getMessage(): string {
    return this.message;
  }

  getPhase(): string {
    return this.enginePhase;
  }

  getPhaseText(): string {
    return this.enginePhase ? this.phaseText(this.enginePhase) : '';
  }

  getPhaseElapsedMs(): number {
    return this.enginePhase ? Math.max(0, Date.now() - this.phaseStartedAt) : this.getPreparationElapsedMs();
  }

  getPreparationElapsedMs(): number {
    return this.preparationStartedAt > 0 ? Math.max(0, Date.now() - this.preparationStartedAt) : 0;
  }

  private phaseText(phase: string): string {
    switch (phase) {
      case 'runtime': return '准备运行组件';
      case 'graphics': return '准备图形栈';
      case 'wineserver': return '启动 Wine 服务';
      case 'wineboot': return '初始化 Wine 环境';
      case 'explorer': return '启动桌面';
      case 'ready': return '就绪';
      default: return phase;
    }
  }

  private failReasonText(reason: string): string {
    switch (reason) {
      case 'graphics-unavailable': return '图形栈未就绪';
      case 'wineserver-spawn': return 'Wine 服务启动失败';
      case 'wineserver':
      case 'wineserver-died': return 'Wine 服务退出';
      case 'wineboot-spawn': return 'Wine 环境初始化启动失败';
      case 'wineboot-no-progress': return 'Wine 环境初始化无进展';
      case 'wineboot-cap': return 'Wine 环境初始化超时';
      case 'wineboot-dispatch': return 'Wine 初始化进程创建或执行失败，请重新启动';
      case 'wineboot':
      case 'wineboot-failed': return 'Wine 环境初始化失败';
      case 'prefix-prepare': return '运行环境准备失败';
      case 'explorer-spawn': return '桌面启动失败';
      case 'explorer-died': return '桌面进程退出';
      case 'runtime': return '安装运行组件';
      case 'coordinator': return '启动协调器未完成';
      case 'explorer-root-timeout': return '桌面就绪超时';
      default: return reason;
    }
  }

  getMode(): DisplayMode | null {
    return this.mode;
  }

  getPresentationMode(): WinePresentationMode | null {
    return this.presentationMode;
  }

  isReady(): boolean {
    return this.state === EngineState.READY;
  }

  /** 判断当前是否需要首次冷初始化（解压运行组件或首次 wineboot --init）。 */
  isColdInitializationRequired(): boolean {
    try {
      if (this.getMissingRuntimePaths().length > 0) return true;
      if (this.context && !this.runtimeVersionMatches(this.getBundledRuntimeVersion())) return true;
      return !(testNapi.checkWinePrefix() as boolean);
    } catch (_) {
      return false;
    }
  }

  isCurrentStartupCold(): boolean {
    return this.currentLaunchIsCold;
  }

  /** Native runWineProgram compatibility: expose the applied product backend
   * without duplicating the backend-selection policy in smoke/UI callers. */
  getD3dBackend(): string {
    return this.d3dBackend;
  }

  subscribe(listener: EngineStateListener): void {
    this.listeners.add(listener);
    listener(this.state, this.message);
  }

  unsubscribe(listener: EngineStateListener): void {
    this.listeners.delete(listener);
  }

  /**
   * 会话生命周期三原语（对齐 WineHua d256317e 命名；行为保持本仓既有路径）。
   * startSession = 幂等拉起引擎。首启/二启仍由 native prefix 状态决定，
   * 不上游 WineEnvService、不引入前台 overlay / opBusy。
   * 产品入口 ensureReady 转发到本方法，AppSessionService 无需改调用方。
   */
  async startSession(mode: DisplayMode, presentationMode: WinePresentationMode,
    homeDirectory: string, prefixMode: string = 'reuse', foregroundCurrent?: () => boolean): Promise<boolean> {
    if (!this.context) return false;
    if (this.nativeStopPromise) await this.nativeStopPromise;
    // Inspect the old installation before extraction changes its markers and
    // before the ERROR retry path can start any native services.
    try {
      if (this.blockLegacyWineUpgrade()) return false;
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'Wine upgrade check failed: %{public}s', JSON.stringify(error));
      this.setState(EngineState.PREPARING, '正在检查 Wine 安装');
      this.setState(EngineState.ERROR, 'Wine 安装检测失败，请在系统设置中检查或重置 Wine 环境');
      this.finishWaiters(false);
      return false;
    }
    const requestedPrefixMode = prefixMode === 'clean' ? 'clean' : 'reuse';
    const requestedWineLanguage = AppSettingsStore.getInstance().getGlobalSettings().wineLanguage;
    const requestedD3DBackend = this.selectedD3DBackend();
    this.hostGraphicsBackend = requestedD3DBackend;
    if (this.state === EngineState.READY && this.mode === mode &&
      this.presentationMode === presentationMode && this.d3dBackend === requestedD3DBackend &&
      this.activePrefixMode === requestedPrefixMode &&
      this.activeWineLanguage === requestedWineLanguage &&
      this.appliedHostGraphicsBackend === this.hostGraphicsBackend) {
      return true;
    }
    const sessionKey = [mode, presentationMode, requestedD3DBackend, requestedPrefixMode,
      requestedWineLanguage, homeDirectory, this.hostGraphicsBackend].join('|');
    if (this.state === EngineState.PREPARING && this.requestedSessionKey === sessionKey) {
      return this.waitForReady();
    }

    if (this.state === EngineState.ERROR) {
      // A failed coordinator has no pending ready event. Residual services
      // cannot recover it; use the existing serialized stop/drain/restart path
      // so runtime repair runs before a new Wine session starts.
      return this.restart(mode, presentationMode, homeDirectory, requestedPrefixMode, foregroundCurrent);
    }

    if (this.state !== EngineState.STOPPED &&
      (this.mode !== mode || this.presentationMode !== presentationMode ||
       this.d3dBackend !== requestedD3DBackend ||
       this.activePrefixMode !== requestedPrefixMode ||
       this.activeWineLanguage !== requestedWineLanguage ||
       this.appliedHostGraphicsBackend !== this.hostGraphicsBackend)) {
      const switchingHost = (this.appliedHostGraphicsBackend !== this.hostGraphicsBackend) &&
        this.mode === mode && this.presentationMode === presentationMode &&
        this.d3dBackend === requestedD3DBackend;
      this.setState(EngineState.SWITCHING,
        switchingHost ? '正在切换图形主机配置' :
        (this.d3dBackend !== requestedD3DBackend ? '正在切换 Direct3D 渲染策略' : '正在切换显示模式'));
      await this.stopSession();
    }

    this.activeDxvkDepthD32 = AppSettingsStore.getInstance().getDxvkDepthD32();
    this.mode = mode;
    this.presentationMode = presentationMode;
    this.d3dBackend = requestedD3DBackend;
    this.activePrefixMode = requestedPrefixMode;
    this.activeWineLanguage = requestedWineLanguage;
    this.homeDirectory = homeDirectory;
    this.requestedSessionKey = sessionKey;
    this.currentLaunchIsCold = requestedPrefixMode === 'clean' || this.isColdInitializationRequired();
    const generation = ++this.startupGeneration;
    this.nativeGeneration = 0;
    this.setState(EngineState.PREPARING, '正在准备 Wine 引擎');
    this.handleEnginePhase('runtime');
    this.resetReadySafetyNet();
    // Subscribe before any asynchronous prerequisite or native launch. Return
    // this bounded result even if an SDK promise never settles.
    const ready = this.waitForReady();
    this.prepareSession(generation, homeDirectory, foregroundCurrent).catch(() => {
      this.failStartup(generation, 'Wine 引擎准备失败，请重试');
    });
    return ready;
  }

  private startupCurrent(generation: number): boolean {
    return generation === this.startupGeneration && this.state === EngineState.PREPARING;
  }

  private async prepareSession(generation: number, homeDirectory: string,
    foregroundCurrent?: () => boolean): Promise<void> {
    try {
      const settings = AppSettingsStore.getInstance().getGlobalSettings();
      const bundledRuntimeVersion = this.getBundledRuntimeVersion();
      const prefixRefreshRequired = await this.ensureRuntimeInstalled(bundledRuntimeVersion);
      if (!this.startupCurrent(generation)) return;
      this.prefixRefreshRequired = prefixRefreshRequired;
      this.pendingPrefixVersion = prefixRefreshRequired ? bundledRuntimeVersion : new Uint8Array(0);
      // 桌面模式按最新设置统一判定 (phone 恒虚拟; tablet 默虚拟可切多窗口; PC 按设置)。
      // 切换后重启引擎即生效 — applyModePolicy 内部已同步 native setDesktopMode。
      WineWindowManager.getInstance().applyModePolicy();
      WineWindowManager.getInstance().setStartupForegroundGuard(foregroundCurrent ?? null);
      this.presentationMode = WineWindowManager.getInstance().presentationMode;
      if (this.presentationMode !== WinePresentationMode.MANAGED_WINDOWS) {
        const orientation = settings.desktopOrientation ?? ScreenOrientationSetting.SENSOR_LANDSCAPE;
        // This must happen before startServer/launchClient. A later ArkUI
        // window resize can correct the surface, but cannot prevent the first
        // Wayland desktop frame from being created at the old orientation.
        WineWindowManager.getInstance().prepareOutputForOrientation(orientation);
      }
      WineWindowManager.getInstance().prepareWineDpi(settings.outputScale);
      // Display owns presentation capabilities. Select it before resolving
      // the paired Host/Guest transport, including the desktop consumer.
      if (displayRoute.setDisplayRoute(settings.wineDisplayRoute === 'x11' ? 'x11' : 'wayland') === false) {
        this.failStartup(generation, '显示后端仍被上一会话占用，请完整退出后重试', false);
        return;
      }
      // Resolve the backend intent into one Native-owned Host/Guest route
      // before VirGL starts. ArkTS no longer duplicates shadow/upload flags.
      try {
        // VPP product-vulkan 图形路由 (注入 virgl/guest_gfx/vulkan/dxvk 会话 env)。
        // 注: explorer 等进程 exit=11 是 wine SEH 正常形态 (fault-forensics:
        // "宿主返回码不等于失败"), 不作为路由回归的依据。
        this.handleEnginePhase('graphics');
        await this.ensureProductDirectCapability();
        if (!this.startupCurrent(generation)) return;
        const policyApplied = testNapi.setHostGraphicsBackend(this.hostGraphicsBackend) as boolean;
        if (!policyApplied) {
          this.failStartup(generation, '图形配置无效');
          return;
        }
        this.appliedHostGraphicsBackend = this.hostGraphicsBackend;
      } catch (error) {
        hilog.error(DOMAIN, TAG,
          'graphics policy resolve failed backend=%{public}s error=%{public}s',
          this.hostGraphicsBackend, JSON.stringify(error));
        this.failStartup(generation, '图形配置解析失败');
        return;
      }
      if (!this.startupCurrent(generation)) return;
      const prefixDirectory = this.activePrefixMode === 'clean' ?
        FILES_BASE + '/containers/clean/prefix' : PREFIX_DIR;
      const socket = prefixDirectory + '/wine-wayland';
      SystemOpenService.start(prefixDirectory);
      this.requireSelectedCpuModule(settings.wineTranslationEngine);
      if (this.activePrefixMode === 'clean') {
        this.syncManagedFexModules(prefixDirectory);
        this.syncManagedIcuModules(prefixDirectory);
      }
      const serverReady = testNapi.startServer(socket) as boolean;
      if (!serverReady) {
        this.failStartup(generation, 'Wayland 服务启动失败');
        return;
      }
      if (settings.wineDisplayRoute === 'x11') {
        this.handleEnginePhase('x11');
        displayRoute.startDisplayRouteChain(BigInt(0), false, 0, 0, true,
          this.presentationMode === WinePresentationMode.MANAGED_WINDOWS);
        const deadline = Date.now() + 120000;
        while (displayRoute.displayRoutePhase() !== 2) {
          if (!this.startupCurrent(generation)) return;
          if (displayRoute.displayRoutePhase() === 4 || Date.now() >= deadline) {
            displayRoute.stopDisplayRouteChain();
            this.failStartup(generation, 'X11 显示服务启动失败，请重试或切回 Wayland');
            return;
          }
          await new Promise<void>((resolve: () => void) => setTimeout(resolve, 100));
        }
      }
      X11ClipboardService.start();
      // Native runs wineboot --init only for a new prefix. Existing prefixes
      // are migrated above before any wineserver process starts.
      // proton 方案③ launchClient 参数布局 (containerSession 语义):
      // exe, argv, sock, libPath, home, d3d, dxvk, lang, containerId,
      // directNcp, desktopVulkanCompositor, desktopStallSeconds, cpuEnvironment
      // Native derives the automatic product/LAB transport and compositor from the applied
      // graphics policy; these booleans remain defaults for older callers.
      const wineUnixSubdir = pathExists(`${WINE_BIN}/aarch64-unix`) ? 'aarch64-unix' : 'x86_64-unix';
      const launched = testNapi.launchClient(BOX64, [], socket, WINE_BIN + ':' + WINE_BIN + '/' + wineUnixSubdir,
        homeDirectory, this.d3dBackend, this.d3dBackend, this.activeWineLanguage,
        this.activePrefixMode === 'clean' ? 'clean' : 'default', false, false, 0,
        resolveWineCpuEnvironment(settings.wineTranslationEngine, settings.box64Preset).concat(this.depthStorageEnvironment()));
      if (launched !== 0) {
        this.failStartup(generation, 'Wine 启动请求未被接受，请重试');
        return;
      }
      const snapshot = JSON.parse(testNapi.getWineStartupState()) as WineStartupSnapshot;
      this.nativeGeneration = snapshot.generation;
      this.pollStartup(generation);
    } catch (error) {
      const detail = error instanceof Error ? error.message : (JSON.stringify(error) || '未知异常');
      hilog.error(DOMAIN, TAG, 'ensureReady failed: %{public}s', detail);
      // Component verification has actionable product messages. Preserve them
      // instead of serializing Error to {} and hiding the cause from the user.
      this.failStartup(generation, detail.startsWith('Box64 转译组件') ? detail :
        'Wine 引擎准备失败，请重试');
    }
  }

  private blockLegacyWineUpgrade(): boolean {
    if (!this.upgradeGuard.needsReset(this.getBundledRuntimeVersion())) return false;
    // Pending program requests observe PREPARING -> ERROR and resolve instead
    // of remaining queued for a ready event that this blocked launch cannot emit.
    this.setState(EngineState.PREPARING, '正在检查 Wine 安装');
    this.setState(EngineState.ERROR, '旧版 Wine 环境需要重置，请进入系统设置 → Wine 引擎');
    this.finishWaiters(false);
    if (!this.upgradeWarningPromise) {
      this.upgradeWarningPromise = promptAction.showDialog({
        title: '升级后需要重置 Wine',
        message: WINE_UPGRADE_RESET_MESSAGE,
        buttons: [{ text: '稍后处理', color: '#667085' }, { text: '前往重置', color: '#D94848' }]
      }).then(async (answer): Promise<void> => {
        if (answer.index === 1) {
          await router.pushUrl({ url: 'pages/SystemSettings', params: { section: 'engine' } });
        }
      }).catch((error: BusinessError): void => {
        hilog.warn(DOMAIN, TAG, 'Wine upgrade reminder dismissed or unavailable: %{public}s', JSON.stringify(error));
      }).finally((): void => { this.upgradeWarningPromise = null; });
    }
    return true;
  }

  async ensureReady(mode: DisplayMode, presentationMode: WinePresentationMode,
    homeDirectory: string, foregroundCurrent?: () => boolean): Promise<boolean> {
    return this.startSession(mode, presentationMode, homeDirectory, 'reuse', foregroundCurrent);
  }

  launchExecutable(executable: string, argumentsValue: string[] = [],
    workingDirectory: string = '', envOverrides: string[] = []): NativeLaunchResult {
    if (this.state !== EngineState.READY) {
      hilog.warn(DOMAIN, '[ENG]', 'launchExecutable skipped exe=%{public}s state=%{public}s',
        executable, this.state);
      return { pid: -1, sessionId: '', reused: false };
    }
    const vkd3dTest = executable.startsWith(VKD3D_TEST_SOURCE);
    if (vkd3dTest || executable.startsWith(BUILTIN_TEST_SOURCE)) {
      const filename = executable.substring((vkd3dTest ? VKD3D_TEST_SOURCE : BUILTIN_TEST_SOURCE).length);
      const validTest = vkd3dTest ? filename === 'triangle.exe' || filename === 'gears.exe' :
        /^winehua_[a-z0-9_]+\.exe$/.test(filename);
      if (!validTest) {
        throw new Error('内建测试程序路径无效');
      }
      const prefix = this.activePrefixMode === 'clean' ? FILES_BASE + '/containers/clean/prefix' : PREFIX_DIR;
      const directory = prefix + '/drive_c/vpp-builtin-tests';
      const destination = directory + '/' + filename;
      const staging = destination + '.tmp';
      ensureDirectory(directory);
      try {
        fs.copyFileSync(executable, staging);
        fs.renameSync(staging, destination);
      } catch (error) {
        try { fs.unlinkSync(staging); } catch (_) {}
        hilog.error(DOMAIN, TAG, 'Built-in test copy failed: %{public}s', JSON.stringify(error));
        throw new Error('无法准备内建测试程序');
      }
      workingDirectory = 'C:\\vpp-builtin-tests';
      executable = workingDirectory + '\\' + filename;
    }
    // Batch files need Wine's command interpreter. This still uses the exact
    // same runWineExe -> process broker -> BuildWineEnv path as explorer.exe;
    // only Wine's program argument changes, so GL/VirGL and runtime variables
    // cannot diverge from a normal Explorer-launched Windows application.
    const program = isCommandScript(executable) ? 'cmd.exe' : executable;
    const launchArguments = isCommandScript(executable) ?
      ['/c', executable].concat(argumentsValue) : argumentsValue;
    // Carry the already-applied LAB id into the child launch. Native resolves
    // the Guest half from the same policy authority that configured Host;
    // product sessions add no experiment override.
    const settings = AppSettingsStore.getInstance().getGlobalSettings();
    const launchEnvironment = resolveWineCpuEnvironment(settings.wineTranslationEngine, settings.box64Preset)
      .concat(this.depthStorageEnvironment(), SDL_PLAYBACK_ENVIRONMENT, envOverrides);
    const systemScript = argumentsValue.lastIndexOf('-system_script');
    if (this.d3dBackend === 'dxvk_legacy_d3d9' && systemScript >= 0 &&
      argumentsValue[systemScript + 1] === 'vpp-harmony-frame-camera.cpp') {
      launchEnvironment.push('WINEHUA_DXVK9_CAMERA_FILE=../data/vpp-harmony-frame-camera.bin');
    }
    // App overrides are last, matching native environment application. Validate
    // the selected module even when the already-running desktop uses FEX.
    let launchCpuEngine = settings.wineTranslationEngine;
    for (const entry of launchEnvironment) {
      if (entry === 'WINEHUA_WOW64_ENGINE=box') launchCpuEngine = WineTranslationEngine.BOX64;
      else if (entry === 'WINEHUA_WOW64_ENGINE=fex') launchCpuEngine = WineTranslationEngine.FEX;
    }
    this.requireSelectedCpuModule(launchCpuEngine);
    // 旧 Windows 游戏（梦幻群侠传/XYQ 系）用 GDI 把文字画进位图后再二值化成字形
    // 遮罩：启动器.exe 0x4a5b40 只把 > 0x7ffe 的像素当笔画。灰度抗锯齿会把 12px
    // 汉字笔画变成灰色，于是被当成透明，游戏内文字只剩零散笔画碎片，看起来像乱码。
    // 游戏进程关掉 GDI 文字抗锯齿，桌面 shell 保持默认外观。
    const fontAntialiasOverridden = launchEnvironment.some((entry: string) =>
      entry.startsWith('WINEHUA_FONT_AA='));
    if (!isWineDesktopProgram(program) && !fontAntialiasOverridden) {
      launchEnvironment.push('WINEHUA_FONT_AA=bitmap');
    }
    return testNapi.runWineExe(
      WINE_BIN,
      SOCK,
      WINE_BIN + ':' + WINE_LIB,
      program,
      this.homeDirectory,
      launchArguments,
      workingDirectory,
      this.d3dBackend,
      launchEnvironment,
      this.activeWineLanguage
    ) as NativeLaunchResult;
  }

  private depthStorageEnvironment(): string[] {
    return ['WINEHUA_DXVK_D24_STORAGE_D32=' +
      (this.activeDxvkDepthD32 &&
        (this.d3dBackend === 'dxvk_legacy' || this.d3dBackend === 'dxvk_legacy_d3d9') ? '1' : '0')];
  }

  private selectedGraphicsMode(): string {
    const stored = AppSettingsStore.getInstance().getRenderMode();
    return resolveGraphicsBackend(stored.length > 0 ? stored :
      (AppStorage.get<string>('winehua.render.mode') ?? DEFAULT_GRAPHICS_BACKEND), this.appGraphicsBackend);
  }

  private selectedD3DBackend(): string {
    const mode = this.selectedGraphicsMode();
    let backend = 'dxvk_legacy_d3d9';
    if (isVkd3dBackend(mode)) {
      backend = mode;
    } else if (mode === 'zink') {
      backend = 'wined3d_zink';
    } else if (mode === 'virgl' || mode === APP_OPENGL_MOBILEGL) {
      backend = 'dxvk_legacy';
    } else if (mode === APP_OPENGL_SOFTPIPE || isVirglOpenGLCompatibility(mode)) {
      backend = 'wined3d';
    } else if (mode === APP_OPENGL_MOBILEGL_VENUS || (mode === 'dxvk_2_6' && this.gpuSupportsDxvk26())) {
      backend = 'dxvk_modern_2_6';
    }
    AppStorage.setOrCreate<string>('winehua.render.resolved', backend);
    try {
      const gpu = (testNapi.getHostGpuName() as string) ?? '';
      hilog.info(DOMAIN, TAG, 'render adapt mode=%{public}s gpu=%{public}s backend=%{public}s source=%{public}s',
        mode, gpu, backend, this.appGraphicsBackend === 'default' ? 'system' : 'game');
    } catch (_) {
      hilog.info(DOMAIN, TAG, 'render adapt mode=%{public}s backend=%{public}s', mode, backend);
    }
    return backend;
  }

  /** GPU 能力判定: 马良 (Mali-Gxxx) 920 以上支持 DXVK 2.6。 */
  private gpuSupportsDxvk26(): boolean {
    try {
      const name = (testNapi.getHostGpuName() as string) ?? '';
      // 马良 GPU: "Maleoon 910" / "Mali-G920" 等。920 以下不支持 DXVK2.6。
      const m = /(?:Maleoon|Mali-?G)\s*(\d+)/i.exec(name);
      if (m) return parseInt(m[1], 10) >= 920;
      return true;
    } catch (_) {
      return true;
    }
  }

  selectHostGraphicsBackendForExecutable(executable: string, graphicsBackend: string = 'default'): string {
    this.appGraphicsBackend = normalizeAppGraphicsBackend(graphicsBackend);
    this.hostGraphicsBackend = this.selectedD3DBackend();
    return this.hostGraphicsBackend;
  }

  async resolveOpenGLLaunchEnvironment(executable: string, appBackend?: string): Promise<string[]> {
    if (isWineDesktopProgram(executable)) return [];
    const store = AppSettingsStore.getInstance();
    const mode = this.selectedGraphicsMode();
    const selected = resolveOpenGLBackend(store.getOpenGLBackend(), appBackend, mode);
    if (selected === GRAPHICS_BACKEND_DEFAULT) return [];

    const builtin = ['WINEHUA_MOBILEGL=0', 'WINEHUA_MOBILEGL_X86=0', 'WINEDLLOVERRIDES=opengl32=b'];
    if (selected === OPENGL_BACKEND_VIRGL) return builtin;
    if (store.getGlobalSettings().wineDisplayRoute === 'x11' || !await this.canSelectMobileGL(true)) return builtin;

    try {
      const mobileGL = this.prepareMobileGLEnvironment();
      if (mobileGL.length > 0) return mobileGL;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'MobileGL payload unavailable: %{public}s', JSON.stringify(error));
    }
    hilog.warn(DOMAIN, TAG, 'MobileGL unavailable, using builtin OpenGL for %{public}s', executable);
    return builtin;
  }

  private ensureProductDirectCapability(): Promise<boolean> {
    if (!this.productDirectProbe) {
      this.productDirectProbe = this.probeProductDirectCapability();
    }
    return this.productDirectProbe;
  }

  private hasMobileGLPayload(rawfile: string = MOBILEGL_RAWFILE): boolean {
    if (!this.context) return false;
    try {
      const resources = this.context.resourceManager;
      const descriptor = resources.getRawFdSync(rawfile);
      resources.closeRawFdSync(rawfile);
      return descriptor.length > 0;
    } catch (_) {
      return false;
    }
  }

  async canSelectMobileGL(venus: boolean = false): Promise<boolean> {
    if (!this.hasMobileGLPayload() && !this.hasMobileGLPayload(MOBILEGL_X86_RAWFILE)) return false;
    if (!this.mobileGLCapability) {
      this.mobileGLCapability = this.probeMobileGLCapability();
    }
    return await this.mobileGLCapability && (venus || await this.ensureProductDirectCapability());
  }

  private async probeMobileGLCapability(): Promise<boolean> {
    try {
      const result = await testNapi.runDirectVulkanInlineProbe();
      const vulkanSupported = result.status === 'PASS' && supportsMobileGLVulkan(result.apiVersion) &&
        supportsMobileGLVulkan(result.loaderVersion) && supportsMobileGLVulkan(result.requestedApiVersion);
      hilog.info(DOMAIN, TAG,
        'MobileGL Vulkan device=%{public}s api=%{public}d loader=%{public}d instance=%{public}d probe=%{public}s stage=%{public}s available=%{public}s',
        result.deviceName, result.apiVersion, result.loaderVersion, result.requestedApiVersion,
        result.status, result.stage, vulkanSupported ? 'true' : 'false');
      return vulkanSupported;
    } catch (_) {
      return false;
    }
  }

  private extractMobileGLPayload(rawfile: string, directory: string): boolean {
    if (!this.context || !this.hasMobileGLPayload(rawfile)) return false;
    const dll = directory + '/opengl32.dll';
    const resourceManager = this.context.resourceManager;
    const descriptor = resourceManager.getRawFdSync(rawfile);
    try {
      if (!this.mobileGLPayloadReady.has(rawfile) || !pathExists(dll) || fs.statSync(dll).size !== descriptor.length) {
        ensureDirectory(directory);
        const bytes = resourceManager.getRawFileContentSync(rawfile);
        const staging = dll + '.tmp';
        const output = fs.openSync(staging, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try {
          if (fs.writeSync(output.fd, bytes.buffer, { length: bytes.byteLength }) !== bytes.byteLength) {
            throw new Error('MobileGL 运行库写入不完整');
          }
        } finally { fs.closeSync(output); }
        fs.renameSync(staging, dll);
        this.mobileGLPayloadReady.add(rawfile);
      }
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'MobileGL extraction failed for %{public}s: %{public}s', rawfile, JSON.stringify(error));
      return false;
    } finally {
      resourceManager.closeRawFdSync(rawfile);
    }
  }

  private prepareMobileGLEnvironment(): string[] {
    const x64 = this.extractMobileGLPayload(MOBILEGL_RAWFILE, MOBILEGL_DIRECTORY);
    const x86 = this.extractMobileGLPayload(MOBILEGL_X86_RAWFILE, MOBILEGL_X86_DIRECTORY);
    if (!x64 && !x86) return [];
    return ['WINEHUA_MOBILEGL=' + (x64 ? '1' : '0'), 'WINEHUA_MOBILEGL_X86=' + (x86 ? '1' : '0'),
      'WINEDLLOVERRIDES=opengl32=n,b', 'MOBILEGL_BACKEND_TYPE=DirectVulkan'];
  }

  private async probeProductDirectCapability(): Promise<boolean> {
    try {
      const result = await testNapi.probeProductDirectSupport() as ProductDirectProbeResult;
      hilog.info(DOMAIN, TAG,
        'Direct capability supported=%{public}s stage=%{public}s device=%{public}s frames=%{public}d',
        result.supported ? 'true' : 'false', result.stage, result.deviceName, result.framesVerified);
      return result.supported;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'Direct capability unavailable; using Venus: %{public}s', JSON.stringify(error));
      return false;
    }
  }

  needsHostGraphicsRestart(): boolean {
    return this.appliedHostGraphicsBackend !== this.hostGraphicsBackend;
  }

  /**
   * Desktop root 被用户关闭后，只重启 Wine explorer shell。
   * 不调用 stopSession，因而不会中断桌面模式中仍在运行的其它 Windows 程序。
   */
  restartDesktopShell(): NativeLaunchResult {
    if (this.state !== EngineState.READY ||
      this.presentationMode !== WinePresentationMode.DESKTOP) {
      return { pid: -1, sessionId: '', reused: false };
    }
    // Initial desktop startup uses Wine's `explorer` program name.  Reusing
    // that same form is essential after users close the shell; `explorer.exe`
    // is not guaranteed to resolve from a reconstructed Wayland session.
    return this.launchExecutable('explorer', [
      WineWindowManager.getInstance().getDesktopShellArgument()
    ]);
  }

  /**
   * 停止全部登记进程并等待 native drain。无论当前是否 READY 都执行：
   * 无会话时主 wineserver 仍可能常驻，跳过停止会在活引擎脚下 wipe。
   * 产品入口 stopAll 转发到本方法。NAPI 仍是 testNapi.stopAll。
   */
  async stopSession(): Promise<void> {
    ++this.startupGeneration;
    this.nativeGeneration = 0;
    this.finishWaiters(false);
    try { await this.drainNativeSession(); } catch (error) {
      this.setState(EngineState.ERROR, 'Wine 停止超时，请稍后重试；若仍失败请重新打开应用');
      throw new Error((error as Error).message);
    }
    this.mode = null;
    this.presentationMode = null;
    this.activePrefixMode = 'reuse';
    this.setState(EngineState.STOPPED, 'Wine 引擎已停止');
  }

  private async drainNativeSession(): Promise<void> {
    if (this.nativeStopPromise) return this.nativeStopPromise;
    const operation = this.performNativeStop();
    this.nativeStopPromise = operation;
    try { await operation; } finally {
      if (this.nativeStopPromise === operation) this.nativeStopPromise = null;
    }
  }

  private async performNativeStop(): Promise<void> {
    X11ClipboardService.stop();
    SystemOpenService.stop();
    testNapi.stopAll();
    await this.waitForNativeShutdown();
    displayRoute.stopDisplayRouteChain();
    const displayDeadline = Date.now() + 5000;
    while (displayRoute.displayRoutePhase() !== 0 && displayRoute.displayRoutePhase() !== 4) {
      if (Date.now() >= displayDeadline) throw new Error('X11 显示服务停止超时');
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, 50));
    }
    await new Promise<void>((resolve: () => void) => setTimeout(resolve, 300));
  }

  async stopAll(): Promise<void> {
    return this.stopSession();
  }

  /**
   * 重启 = stopSession + startSession。不删 prefix。
   * Concurrent UI requests share one operation so two taps cannot start competing servers.
   */
  async restart(mode: DisplayMode, presentationMode: WinePresentationMode,
    homeDirectory: string, prefixMode: string = 'reuse', foregroundCurrent?: () => boolean): Promise<boolean> {
    if (this.restartPromise) return this.restartPromise;
    const operation = this.performRestart(mode, presentationMode, homeDirectory, prefixMode, foregroundCurrent);
    this.restartPromise = operation;
    try { return await operation; } finally {
      if (this.restartPromise === operation) this.restartPromise = null;
    }
  }

  private async performRestart(mode: DisplayMode, presentationMode: WinePresentationMode,
    homeDirectory: string, prefixMode: string, foregroundCurrent?: () => boolean): Promise<boolean> {
    if (this.state !== EngineState.STOPPED) {
      this.setState(EngineState.SWITCHING, '正在重新启动 Wine 引擎');
    }
    await this.stopSession();
    return this.startSession(mode, presentationMode, homeDirectory, prefixMode, foregroundCurrent);
  }

  private async waitForNativeShutdown(): Promise<void> {
    const deadline = Date.now() + NATIVE_SHUTDOWN_TIMEOUT_MS;
    while (Date.now() < deadline) {
      let processes: NativeProcessInfo[] = [];
      try { processes = testNapi.getProcessList() as NativeProcessInfo[]; } catch (_) {}
      const startup = JSON.parse(testNapi.getWineStartupState()) as WineStartupSnapshot;
      if (processes.length === 0 && !startup.active) return;
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, NATIVE_SHUTDOWN_POLL_MS));
    }
    throw new Error('旧 Wine 会话尚未停止，请稍后重试');
  }

  async switchDisplaySession(): Promise<void> {
    if (this.state === EngineState.READY || this.state === EngineState.PREPARING) {
      this.setState(EngineState.SWITCHING, '正在切换显示模式');
    }
    await this.stopSession();
  }

  /**
   * 清空 Wine prefix 并重装 bundled runtime。调用前必须已经 stopSession，
   * 否则活着的 wineserver 可能把内存 registry 回写进新 prefix。
   * 本仓不清 WINE_ROOT 整树（forceRefreshRuntime 解绑版本标记后按缺失路径重装）。
   */
  async wipeEnvironment(): Promise<void> {
    if (!(testNapi.resetWinePrefix() as boolean)) {
      this.setState(EngineState.ERROR, 'Wine 环境清理失败，请备份数据后卸载本应用并重新安装');
      throw new Error('Unable to reset Wine prefix');
    }
    await this.forceRefreshRuntime();
  }

  /**
   * 重置 = stopSession + wipeEnvironment + startSession。
   * 文档/注册表备份还原是本仓产品逻辑，包在 wipe 前后，不改变三原语语义。
   */
  async resetPrefix(preserveUserData?: boolean, homeDirectory?: string): Promise<void> {
    const preserve = preserveUserData ??
      AppSettingsStore.getInstance().getGlobalSettings().preserveUserDataOnReset;
    const home = homeDirectory ?? '';
    await this.stopSession();
    if (preserve) {
      try {
        backupPrefixUserData(RESET_KEEP_DIR);
      } catch (error) {
        hilog.error(DOMAIN, TAG, 'prefix user-data backup failed: %{public}s', JSON.stringify(error));
        this.setState(EngineState.ERROR, '备份文档或注册表失败，已中止重置');
        throw new Error('备份文档或注册表失败: ' + JSON.stringify(error));
      }
    }
    try {
      await this.wipeEnvironment();
    } catch (error) {
      this.setState(EngineState.ERROR, 'Wine 环境重置失败，请备份重要数据后卸载本应用并重新安装');
      throw new Error('Wine 环境重置失败: ' + (error as Error).message);
    }
    if (preserve) {
      try {
        restorePrefixUserData(RESET_KEEP_DIR);
        removeRecursive(RESET_KEEP_DIR);
      } catch (error) {
        hilog.error(DOMAIN, TAG, 'prefix user-data restore failed: %{public}s', JSON.stringify(error));
        this.setState(EngineState.ERROR, '还原文档或注册表失败，备份仍在 cache/wine-reset-keep');
        throw new Error('还原文档或注册表失败: ' + JSON.stringify(error));
      }
    } else {
      removeRecursive(RESET_KEEP_DIR);
    }
    // Acknowledging the dialog never clears the requirement. Only a completed
    // prefix wipe, runtime reinstall and optional data restore can release it.
    this.upgradeGuard.completeReset();
    if (home.length > 0) {
      const settings = AppSettingsStore.getInstance().getGlobalSettings();
      const presentation = resolveWinePresentationMode(
        LaunchKind.WINE_EXE, settings.defaultDisplayMode,
        AppSettingsStore.getInstance().usesManagedWineWindows());
      if (!await this.startSession(settings.defaultDisplayMode, presentation, home)) {
        this.setState(EngineState.ERROR, '重置后仍无法启动 Wine，请备份重要数据后卸载本应用并重新安装');
        throw new Error(this.message);
      }
      return;
    }
    this.setState(EngineState.STOPPED, 'Wine 环境已重置');
  }

  private async forceRefreshRuntime(): Promise<void> {
    try { fs.unlinkSync(RUNTIME_VERSION_MARKER); } catch (_) {}
    try { fs.unlinkSync(PREFIX_RUNTIME_VERSION_MARKER); } catch (_) {}
    const bundled = this.getBundledRuntimeVersion();
    await this.ensureRuntimeInstalled(bundled);
  }

  private waitForReady(): Promise<boolean> {
    if (this.state === EngineState.READY) return Promise.resolve(true);
    if (this.state !== EngineState.PREPARING && this.state !== EngineState.SWITCHING) {
      return Promise.resolve(false);
    }
    return new Promise<boolean>((resolve: (ready: boolean) => void) => {
      let completed = false;
      const finish = (ready: boolean): void => {
        if (completed) return;
        completed = true;
        resolve(ready);
      };
      this.waiters.push(finish);
    });
  }

  private resetReadySafetyNet(): void {
    if (this.readySafetyTimer >= 0) return;
    const generation = this.startupGeneration;
    this.readySafetyTimer = setInterval(() => this.pollStartup(generation), ENGINE_STARTUP_POLL_MS);
  }

  private failStartup(generation: number, message: string, drain: boolean = true): void {
    if (!this.startupCurrent(generation)) return;
    SystemOpenService.stop();
    X11ClipboardService.stop();
    this.captureInitializationDiagnostic();
    ++this.startupGeneration;
    this.nativeGeneration = 0;
    this.setState(EngineState.ERROR, message);
    this.finishWaiters(false);
    if (!drain) return;
    this.drainNativeSession().catch((error: Error): void => {
      hilog.error(DOMAIN, TAG, 'startup cleanup incomplete: %{public}s', error.message);
    });
  }

  private pollStartup(generation: number): void {
    if (!this.startupCurrent(generation)) return;
    try {
      if (this.nativeGeneration > 0) {
        const snapshot = JSON.parse(testNapi.getWineStartupState()) as WineStartupSnapshot;
        if (snapshot.generation !== this.nativeGeneration || snapshot.state === 'cancelled') {
          this.failStartup(generation, 'Wine 启动已中止，请重试');
          return;
        }
        if (snapshot.state === 'failed') {
          this.failStartup(generation, 'Wine 启动失败：' + this.failReasonText(snapshot.phase));
          return;
        }
        if (snapshot.state === 'ready') {
          this.completeStartup();
          return;
        }
        if (snapshot.phase && snapshot.phase !== this.enginePhase) this.handleEnginePhase(snapshot.phase);
      }
      const cold = this.currentLaunchIsCold;
      const phaseLimit = (this.enginePhase === 'runtime' || this.enginePhase === 'x11') ?
        (cold ? 150000 : 120000) :
        (this.enginePhase === 'wineboot' ? (cold ? 185000 : 125000) :
          (this.enginePhase === 'explorer' ? (cold ? 90000 : 65000) : 45000));
      const totalLimit = cold ? ENGINE_STARTUP_COLD_TOTAL_MS : ENGINE_STARTUP_TOTAL_MS;
      if (this.getPreparationElapsedMs() >= totalLimit || this.getPhaseElapsedMs() >= phaseLimit) {
        hilog.error(DOMAIN, TAG, 'startup timeout stage=%{public}s cold=%{public}s totalMs=%{public}d phaseMs=%{public}d',
          this.enginePhase, cold ? 'true' : 'false', this.getPreparationElapsedMs(), this.getPhaseElapsedMs());
        this.failStartup(generation, 'Wine 启动超时（' + this.getPhaseText() + '），已中止，可重新启动');
      }
    } catch (_) {
      this.failStartup(generation, '无法查询 Wine 启动状态，请重试');
    }
  }

  private captureInitializationDiagnostic(): void {
    if (this.activePrefixMode !== 'clean') return;
    try {
      const now = new Date();
      const day = `${now.getFullYear()}${String(now.getMonth() + 1).padStart(2, '0')}${String(now.getDate()).padStart(2, '0')}`;
      const log = '/data/storage/el2/base/temp/wine_stderr_' + day + '.log';
      const size = fs.statSync(log).size;
      const length = Math.min(size, 512 * 1024);
      const file = fs.openSync(log, fs.OpenMode.READ_ONLY);
      const buffer = new ArrayBuffer(length);
      let count = 0;
      try { count = fs.readSync(file.fd, buffer, { offset: size - length, length: length }); }
      finally { fs.closeSync(file); }
      const output = fs.openSync(FILES_BASE + '/containers/clean/prefix/.winehua-init-tail.log',
        fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(output.fd, buffer, { length: count }); }
      finally { fs.closeSync(output); }
    } catch (_) {}
  }

  private completeStartup(): void {
    this.captureInitializationDiagnostic();
    try {
      const activePrefix = this.activePrefixMode === 'clean' ?
        FILES_BASE + '/containers/clean/prefix' : PREFIX_DIR;
      ensureWineFontsDirectory(activePrefix);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'post-startup Wine fonts directory normalization failed: %{public}s',
        JSON.stringify(error));
    }
    if (this.prefixRefreshRequired) {
      const marker = this.activePrefixMode === 'clean' ?
        FILES_BASE + '/containers/clean/prefix/.winehua-prefix-runtime-version' : PREFIX_RUNTIME_VERSION_MARKER;
      if (!this.writeVersionMarker(marker, this.pendingPrefixVersion)) {
        this.failStartup(this.startupGeneration, 'Wine 环境配置结果保存失败');
        return;
      }
      this.prefixRefreshRequired = false;
      this.pendingPrefixVersion = new Uint8Array(0);
    }
    this.setState(EngineState.READY, 'Wine 引擎已就绪');
    this.finishWaiters(true);
  }

  private finishWaiters(ready: boolean): void {
    const pending = this.waiters;
    this.waiters = [];
    pending.forEach((resolve: (ready: boolean) => void) => resolve(ready));
  }

  private handleNativeState(raw: string): void {
    if (this.state === EngineState.STOPPED || this.state === EngineState.ERROR) return;
    if (this.state === EngineState.PREPARING) {
      if (!this.nativeGeneration) return;
      // A delayed callback may belong to the previous generation. Only the
      // retained state can fail/complete this generation.
      this.pollStartup(this.startupGeneration);
      return;
    }
    if (this.state !== EngineState.READY) return;
    if (raw.startsWith('state:failed:') || raw.startsWith('fail:')) {
      const snapshot = JSON.parse(testNapi.getWineStartupState()) as WineStartupSnapshot;
      if (snapshot.generation === this.nativeGeneration && snapshot.state === 'ready') return;
      this.setState(EngineState.ERROR, 'Wine 运行失败：' + this.failReasonText(raw.substring(raw.lastIndexOf(':') + 1)));
    } else if (raw === 'state:stopped' || raw === 'stopped') {
      const snapshot = JSON.parse(testNapi.getWineStartupState()) as WineStartupSnapshot;
      // A queued acknowledgement of an earlier drain is harmless.
      if (snapshot.generation === this.nativeGeneration && snapshot.state === 'ready') return;
      this.setState(EngineState.STOPPED, 'Wine 引擎已停止');
    } else if (raw === 'wine-failed' || raw === 'wineboot-failed' || raw === 'wineserver-failed') {
      this.setState(EngineState.ERROR, 'Wine 运行失败');
    } else if (raw.endsWith(':wine-failed')) {
      // One card failing must not tear down a healthy shared Wine session.
      hilog.warn(DOMAIN, TAG, 'Windows program launch failed while engine remains ready');
    }
  }

  private handleEnginePhase(phase: string): void {
    if (this.state !== EngineState.PREPARING && this.state !== EngineState.SWITCHING) return;
    if (this.enginePhase !== phase) {
      this.enginePhase = phase;
      this.phaseStartedAt = Date.now();
    }
    this.setState(this.state, '正在初始化 Wine：' + this.phaseText(phase));
  }

  private setState(state: EngineState, message: string): void {
    if (!canTransitionEngineState(this.state, state)) {
      hilog.warn(DOMAIN, TAG, 'unexpected engine transition %{public}s -> %{public}s', this.state, state);
    }
    hilog.info(DOMAIN, TAG, 'engine state %{public}s -> %{public}s: %{public}s', this.state, state, message);
    const wasBusy = this.state === EngineState.PREPARING || this.state === EngineState.SWITCHING;
    const busy = state === EngineState.PREPARING || state === EngineState.SWITCHING;
    if (busy && !wasBusy) {
      this.preparationStartedAt = Date.now();
      this.enginePhase = '';
      this.phaseStartedAt = 0;
    }
    this.state = state;
    this.message = message;
    if (state === EngineState.READY || state === EngineState.STOPPED || state === EngineState.ERROR) {
      if (this.readySafetyTimer >= 0) {
        clearInterval(this.readySafetyTimer);
        this.readySafetyTimer = -1;
      }
    }
    if (state === EngineState.STOPPED || state === EngineState.ERROR) this.finishWaiters(false);
    this.listeners.forEach((listener: EngineStateListener) => listener(state, message));
  }

  private getMissingRuntimePaths(): string[] {
    const missing: string[] = [];
    REQUIRED_RUNTIME_PATHS.forEach((item: RuntimePathRequirement) => {
      if (!pathMatchesRequirement(item)) missing.push(item.label);
    });
    return missing;
  }

  private getBundledRuntimeVersion(): Uint8Array {
    if (!this.context) return new Uint8Array(0);
    return this.context.resourceManager.getRawFileContentSync(RUNTIME_VERSION_RAWFILE);
  }

  private versionMarkerMatches(path: string, expected: Uint8Array): boolean {
    if (expected.byteLength === 0 || !pathExists(path)) return false;
    let input: fs.File | null = null;
    try {
      const stat = fs.statSync(path);
      if (stat.size !== expected.byteLength) return false;
      input = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const buffer = new ArrayBuffer(expected.byteLength);
      const length = fs.readSync(input.fd, buffer, { length: expected.byteLength });
      if (length !== expected.byteLength) return false;
      const actual = new Uint8Array(buffer);
      for (let index = 0; index < expected.byteLength; index++) {
        if (actual[index] !== expected[index]) return false;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      if (input) {
        try { fs.closeSync(input); } catch (_) {}
      }
    }
  }

  private runtimeVersionMatches(expected: Uint8Array): boolean {
    return this.versionMarkerMatches(RUNTIME_VERSION_MARKER, expected);
  }

  private prefixVersionMatches(expected: Uint8Array): boolean {
    return this.versionMarkerMatches(PREFIX_RUNTIME_VERSION_MARKER, expected);
  }

  private prefixFontSubstitutesCurrent(): boolean {
    if (!pathExists(PREFIX_SYSTEM_REG)) return false;
    try {
      const registry = fs.readTextSync(PREFIX_SYSTEM_REG);
      if (registryHasObsoleteGameFontSubstitutes(registry)) {
        return false;
      }
      return MASTER_FONT_SUBSTITUTES.every((item: FontSubstitute) =>
        item.persistent === false || fontSubstituteLinePresent(registry, item));
    } catch (_) {
      return false;
    }
  }

  private updatePrefixFontSubstitutes(): boolean {
    if (!pathExists(PREFIX_SYSTEM_REG)) return false;
    const temporary = PREFIX_SYSTEM_REG + '.winehua-fonts.tmp';
    let output: fs.File | null = null;
    try {
      const registry = fs.readTextSync(PREFIX_SYSTEM_REG);
      const sectionHeader = '[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]';
      const sectionStart = registry.indexOf(sectionHeader);
      // proton 方案③ 的 system.reg 节名转义/结构与方案②不同时, 节可能找不到;
      // 字体替换是增强项, 缺节直接跳过而不是阻塞引擎 (实测阻塞 smoke 启动)。
      if (sectionStart < 0) return true;
      let sectionEnd = registry.indexOf('\n[', sectionStart + sectionHeader.length);
      if (sectionEnd < 0) sectionEnd = registry.length;
      const replacements: Map<string, FontSubstitute> = new Map<string, FontSubstitute>();
      MASTER_FONT_SUBSTITUTES.forEach((item: FontSubstitute) => {
        fontSubstituteRegistryKeys(item).forEach((key: string) => {
          replacements.set(key, item);
        });
      });
      const seen: Set<string> = new Set<string>();
      const lines = registry.substring(sectionStart, sectionEnd).split('\n');
      const updatedLines: string[] = [];
      lines.forEach((line: string) => {
        const key = fontSubstituteRegistryKey(line);
        if (isObsoleteGameFontSubstituteKey(key)) return;
        const item = replacements.get(key);
        if (!item) {
          updatedLines.push(line);
        } else if (!seen.has(item.name)) {
          updatedLines.push(fontSubstituteRegistryLine(item));
          seen.add(item.name);
        }
      });
      MASTER_FONT_SUBSTITUTES.forEach((item: FontSubstitute) => {
        if (!seen.has(item.name)) updatedLines.push(fontSubstituteRegistryLine(item));
      });
      const updatedSection = updatedLines.join('\n') + '\n';
      const updatedRegistry = registry.substring(0, sectionStart) + updatedSection +
        registry.substring(sectionEnd);
      output = fs.openSync(temporary,
        fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      fs.writeSync(output.fd, updatedRegistry);
      fs.closeSync(output);
      output = null;
      // rename is atomic on the prefix filesystem and replaces the old file.
      fs.renameSync(temporary, PREFIX_SYSTEM_REG);
      if (!this.prefixFontSubstitutesCurrent()) {
        throw new Error('FontSubstitutes verification failed after registry update');
      }
      hilog.info(DOMAIN, TAG, 'updated existing prefix to master FontSubstitutes without wineboot');
      return true;
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'FontSubstitutes registry update failed: %{public}s', JSON.stringify(error));
      try { fs.unlinkSync(temporary); } catch (_) {}
      return false;
    } finally {
      if (output) {
        try { fs.closeSync(output); } catch (_) {}
      }
    }
  }

  private writeVersionMarker(path: string, expected: Uint8Array): boolean {
    let output: fs.File | null = null;
    try {
      output = fs.openSync(path,
      fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      const buffer = new ArrayBuffer(expected.byteLength);
      new Uint8Array(buffer).set(expected);
      fs.writeSync(output.fd, buffer, { length: expected.byteLength });
      return true;
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'write version marker failed path=%{public}s error=%{public}s',
        path, JSON.stringify(error));
      return false;
    } finally {
      if (output) {
        try { fs.closeSync(output); } catch (_) {}
      }
    }
  }

  private textFilesMatch(left: string, right: string): boolean {
    try {
      const leftStat = fs.statSync(left);
      const rightStat = fs.statSync(right);
      return leftStat.size === rightStat.size &&
        fs.readTextSync(left) === fs.readTextSync(right);
    } catch (_) {
      return false;
    }
  }

  private reconcilePreservedWineInf(): void {
    if (!pathExists(PREVIOUS_PREFIX_MARKER)) return;
    try {
      if (!pathExists(PREFIX_MARKER)) {
        fs.renameSync(PREVIOUS_PREFIX_MARKER, PREFIX_MARKER);
        hilog.warn(DOMAIN, TAG, 'restored wine.inf left by an interrupted runtime refresh');
      } else if (this.textFilesMatch(PREVIOUS_PREFIX_MARKER, PREFIX_MARKER)) {
        // Restore the old inode, including its mtime. Wine compares wine.inf's
        // mtime with .update-timestamp; replacing identical content would make
        // every graphics-only/runtime-only build reinstall the whole prefix.
        fs.unlinkSync(PREFIX_MARKER);
        fs.renameSync(PREVIOUS_PREFIX_MARKER, PREFIX_MARKER);
        hilog.info(DOMAIN, TAG, 'preserved unchanged wine.inf timestamp; prefix reinstall not required');
      } else {
        fs.unlinkSync(PREVIOUS_PREFIX_MARKER);
        hilog.info(DOMAIN, TAG, 'wine.inf content changed; prefix refresh remains required');
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'wine.inf refresh reconciliation failed: %{public}s', JSON.stringify(error));
      throw new Error('wine.inf refresh reconciliation failed: ' + JSON.stringify(error));
    }
  }

  // Equal file sizes cannot identify an upgraded FEX/ICU binary. Compare in
  // bounded chunks, preserving the previous module if either read is incomplete.
  private binaryFilesMatch(source: string, target: string): boolean {
    let size = 0;
    try {
      const left = fs.statSync(source);
      const right = fs.statSync(target);
      if (!left.isFile() || !right.isFile() || left.size !== right.size) return false;
      size = left.size;
    } catch (_) { return false; }
    const leftFile = fs.openSync(source, fs.OpenMode.READ_ONLY);
    try {
      const rightFile = fs.openSync(target, fs.OpenMode.READ_ONLY);
      try {
        const left = new ArrayBuffer(65536);
        const right = new ArrayBuffer(65536);
        const leftBytes = new Uint8Array(left);
        const rightBytes = new Uint8Array(right);
        for (let offset = 0; offset < size; offset += left.byteLength) {
          const length = Math.min(left.byteLength, size - offset);
          if (fs.readSync(leftFile.fd, left, { offset, length }) !== length ||
            fs.readSync(rightFile.fd, right, { offset, length }) !== length) {
            throw new Error('Incomplete managed module read');
          }
          for (let i = 0; i < length; ++i) if (leftBytes[i] !== rightBytes[i]) return false;
        }
        return true;
      } finally { fs.closeSync(rightFile); }
    } finally { fs.closeSync(leftFile); }
  }

  private requireSelectedCpuModule(engine: string): void {
    if (normalizeWineTranslationEngine(engine) !== WineTranslationEngine.BOX64) return;
    const module = WINE_BIN + '/aarch64-windows/wowbox64.dll';
    if (!pathExists(module) || !fs.statSync(module).isFile() || fs.statSync(module).size === 0) {
      throw new Error('Box64 转译组件缺失，请重新安装完整 Wine 运行组件');
    }
  }

  private syncManagedFexModules(prefixDirectory: string = PREFIX_DIR): void {
    // These two CPU modules are paired with the app's Wine runtime. They are
    // ordinary MinGW PE files, so wineboot's WineFakeDlls update skips them.
    // Run before starting Wine, including after an interrupted runtime refresh.
    const system32 = prefixDirectory + '/drive_c/windows/system32';
    const names: string[] = ['libwow64fex.dll', 'libarm64ecfex.dll'];
    const boxModule = WINE_BIN + '/aarch64-windows/wowbox64.dll';
    if (pathExists(boxModule)) names.push('wowbox64.dll');
    if (!names.some((name: string): boolean => pathExists(WINE_BIN + '/aarch64-windows/' + name))) {
      return; // Historical x64-only Wine runtime.
    }
    // wineboot does not install these ordinary MinGW DLLs. On a fresh prefix
    // its 32-bit registration workers already need FEX, so create system32
    // and deploy both CPU modules before the first wineserver/wineboot launch.
    for (const name of names) {
      const source = WINE_BIN + '/aarch64-windows/' + name;
      if (!pathExists(source) || !fs.statSync(source).isFile() || fs.statSync(source).size === 0) {
        throw new Error('Missing or empty managed CPU module: ' + name);
      }
    }
    if (!pathExists(system32)) fs.mkdirSync(system32, true);
    for (const name of names) {
      const source = WINE_BIN + '/aarch64-windows/' + name;
      const target = system32 + '/' + name;
      if (this.binaryFilesMatch(source, target)) continue;
      const temporary = target + '.winehua-update';
      try {
        fs.copyFileSync(source, temporary);
        if (!this.binaryFilesMatch(source, temporary)) {
          throw new Error('Incomplete managed CPU module copy: ' + name);
        }
        fs.renameSync(temporary, target);
        hilog.info(DOMAIN, TAG, 'updated managed CPU module: %{public}s', name);
      } finally {
        if (pathExists(temporary)) fs.unlinkSync(temporary);
      }
    }
  }

  private isWineBuiltinModule(path: string): boolean {
    if (!pathExists(path) || fs.statSync(path).size < 80) return false;
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(80);
      if (fs.readSync(file.fd, buffer, { offset: 0, length: 80 }) !== 80) {
        throw new Error('Incomplete builtin module header');
      }
      const bytes = new Uint8Array(buffer);
      const signature = 'Wine builtin DLL';
      for (let i = 0; i < signature.length; i++) {
        if (bytes[64 + i] !== signature.charCodeAt(i)) return false;
      }
      return true;
    } finally { fs.closeSync(file); }
  }

  private syncManagedIcuModules(prefixDirectory: string = PREFIX_DIR): void {
    if (!pathExists(WINE_ROOT + '/icu-compat.json')) return;
    const names: string[] = ['icu.dll', 'icuuc.dll', 'icuin.dll'];
    const arches: string[] = ['aarch64-windows', 'i386-windows'];
    const dirs: string[] = ['system32', 'syswow64'];
    // Validate the whole pair before publishing anything into the prefix.
    for (const arch of arches) {
      for (const name of names) {
        if (!this.isWineBuiltinModule(WINE_BIN + '/' + arch + '/' + name)) {
          throw new Error('Missing or invalid managed ICU module: ' + arch + '/' + name);
        }
      }
    }
    const data = WINE_ROOT + '/share/wine/nls/icudtl.dat';
    if (!pathExists(data) || !fs.statSync(data).isFile() || fs.statSync(data).size === 0) {
      throw new Error('Missing managed ICU Unicode data');
    }
    for (let arch = 0; arch < arches.length; arch++) {
      const directory = prefixDirectory + '/drive_c/windows/' + dirs[arch];
      if (!pathExists(directory)) fs.mkdirSync(directory, true);
      for (const name of names) {
        const source = WINE_BIN + '/' + arches[arch] + '/' + name;
        const target = directory + '/' + name;
        // Respect user-installed native Windows ICU overrides.
        if (pathExists(target) && !this.isWineBuiltinModule(target)) continue;
        if (this.binaryFilesMatch(source, target)) continue;
        const temporary = target + '.winehua-update';
        try {
          fs.copyFileSync(source, temporary);
          if (!this.binaryFilesMatch(source, temporary)) throw new Error('Incomplete managed ICU copy');
          fs.renameSync(temporary, target);
        } finally {
          if (pathExists(temporary)) fs.unlinkSync(temporary);
        }
      }
    }
  }

  // Only retired files shipped inside our managed runtime. Never traverse a
  // link or touch a prefix, Steam library, account configuration or save.
  private retireLinuxRuntimeBridge(): void {
    if (!pathExists(WINE_ROOT)) return;
    const root = fs.lstatSync(WINE_ROOT);
    if (root.isSymbolicLink() || !root.isDirectory()) return;
    const retired = [
      'bin/i386-windows/lsteamclient.dll',
      'bin/aarch64-windows/lsteamclient.dll',
      'linux-steam-bridge.json'
    ];
    for (const relative of retired) {
      const parts = relative.split('/');
      let current = WINE_ROOT;
      let safe = true;
      for (let index = 0; index < parts.length; ++index) {
        current += '/' + parts[index];
        if (!pathExists(current)) { safe = false; break; }
        const stat = fs.lstatSync(current);
        if (stat.isSymbolicLink() ||
          (index < parts.length - 1 ? !stat.isDirectory() : !stat.isFile())) {
          safe = false;
          break;
        }
      }
      if (safe) {
        fs.unlinkSync(current);
        hilog.info(DOMAIN, TAG, 'removed retired managed bridge: %{public}s', relative);
      }
    }
  }

  private async ensureRuntimeInstalled(bundledVersion: Uint8Array): Promise<boolean> {
    if (this.runtimeInstallPromise) return this.runtimeInstallPromise;
    const operation = this.installRuntime(bundledVersion);
    this.runtimeInstallPromise = operation;
    try { return await operation; } finally {
      if (this.runtimeInstallPromise === operation) this.runtimeInstallPromise = null;
    }
  }

  private async installRuntime(bundledVersion: Uint8Array): Promise<boolean> {
    // Recover or reconcile a marker stashed by a previous interrupted extract
    // before deciding whether this runtime is complete.
    this.reconcilePreservedWineInf();
    this.retireLinuxRuntimeBridge();
    try {
      ensureWineFontsDirectory();
      copyImportedFontsIntoWineShare();
      ensureImportedFontFacesRegistered();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'Wine fonts directory migration failed: %{public}s', JSON.stringify(error));
    }
    const missingBefore = this.getMissingRuntimePaths();
    const versionMatches = this.runtimeVersionMatches(bundledVersion);
    const prefixMatches = this.prefixVersionMatches(bundledVersion);
    const fontSubstitutesCurrent = this.prefixFontSubstitutesCurrent();
    if (missingBefore.length === 0 && versionMatches) {
      this.requireSelectedCpuModule(AppSettingsStore.getInstance().getGlobalSettings().wineTranslationEngine);
      this.syncManagedFexModules();
      this.syncManagedIcuModules();
      if (prefixMatches && fontSubstitutesCurrent) return false;
      // Upgrade path for versions released before the prefix marker existed:
      // when the extracted runtime itself did not change and the prefix is
      // complete, migrate the targeted registry values and adopt it.
      let prefixInitialized = false;
      try { prefixInitialized = testNapi.checkWinePrefix() as boolean; } catch (_) {}
      if (prefixInitialized && !fontSubstitutesCurrent) {
        hilog.warn(DOMAIN, TAG, 'existing prefix uses stale FontSubstitutes; applying direct migration');
        if (!this.updatePrefixFontSubstitutes()) {
          throw new Error('Unable to migrate master FontSubstitutes');
        }
      }
      if (prefixInitialized) {
        hilog.info(DOMAIN, TAG, 'adopting initialized prefix for unchanged runtime version');
        if (!this.writeVersionMarker(PREFIX_RUNTIME_VERSION_MARKER, bundledVersion)) {
          throw new Error('Unable to persist Wine prefix baseline marker');
        }
        return false;
      }
      return true;
    }
    if (!this.context) throw new Error('Ability context unavailable');
    hilog.warn(DOMAIN, TAG,
      'runtime refresh required, extracting wine-data.zip, runtimeVersionMatch=%{public}s '
        + 'prefixVersionMatch=%{public}s fontSubstitutesCurrent=%{public}s missing=%{public}s',
      versionMatches ? 'true' : 'false', prefixMatches ? 'true' : 'false',
      fontSubstitutesCurrent ? 'true' : 'false', missingBefore.join(','));
    const rawFd = this.context.resourceManager.getRawFdSync('wine-data.zip');
    const temporaryZip = FILES_BASE + '/wine-data.zip';
    let wineInfPreserved = false;
    try {
      const output = fs.openSync(temporaryZip, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      const chunkSize = 4 * 1024 * 1024;
      const buffer = new ArrayBuffer(chunkSize);
      let position = rawFd.offset;
      const end = rawFd.offset + rawFd.length;
      while (position < end) {
        const requested = Math.min(chunkSize, end - position);
        const length = fs.readSync(rawFd.fd, buffer, { offset: position, length: requested });
        if (length <= 0) break;
        fs.writeSync(output.fd, buffer, { length: length });
        position += length;
      }
      fs.closeSync(output);
      try {
        fs.mkdirSync(WINE_ROOT, true);
      } catch (_) {}
      if (pathExists(PREFIX_MARKER)) {
        try { fs.unlinkSync(PREVIOUS_PREFIX_MARKER); } catch (_) {}
        fs.renameSync(PREFIX_MARKER, PREVIOUS_PREFIX_MARKER);
        wineInfPreserved = true;
      }
      await zlib.decompressFile(temporaryZip, WINE_ROOT, {});
      if (wineInfPreserved) {
        this.reconcilePreservedWineInf();
        wineInfPreserved = false;
      }
      const missingAfter = this.getMissingRuntimePaths();
      if (missingAfter.length > 0) {
        throw new Error('Wine runtime incomplete after extract: ' + missingAfter.join(', '));
      }
      this.requireSelectedCpuModule(AppSettingsStore.getInstance().getGlobalSettings().wineTranslationEngine);
      this.syncManagedFexModules();
      this.syncManagedIcuModules();
      if (!this.writeVersionMarker(RUNTIME_VERSION_MARKER, bundledVersion)) {
        throw new Error('Unable to persist Wine runtime version marker');
      }
      copyImportedFontsIntoWineShare();
      ensureImportedFontFacesRegistered();
    } finally {
      this.context.resourceManager.closeRawFdSync('wine-data.zip');
      try { fs.unlinkSync(temporaryZip); } catch (_) {}
      if (wineInfPreserved) this.reconcilePreservedWineInf();
    }
    let prefixInitialized = false;
    try { prefixInitialized = testNapi.checkWinePrefix() as boolean; } catch (_) {}
    if (prefixInitialized && !this.prefixFontSubstitutesCurrent() && !this.updatePrefixFontSubstitutes()) {
      throw new Error('Unable to migrate master FontSubstitutes after runtime refresh');
    }
    return true;
  }
}
