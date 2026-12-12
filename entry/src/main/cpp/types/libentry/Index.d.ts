export const startServer: (sockPath: string) => boolean;
export interface GamescopeRuntimeStatus {
  standaloneOutputSupported: boolean;
  loaded: boolean;
  renderQualified: boolean;
  stage: string;
  detail: string;
  processBackend: string;
  launchCode: number;
  pid: number;
}
export const prepareGamescopeProcessBackend: () => number;
export const startGamescopeDiagnosticClient: () => number;
export const probeGamescopeRuntime: () => Promise<GamescopeRuntimeStatus>;
export interface HarmonyFrameGenerationModeCapability {
  deviceSupport: 'unknown' | 'supported' | 'unsupported';
  vulkanEntryPointsAvailable: boolean;
  stage: string;
  detail: string;
}
export interface HarmonyFrameGenerationCapability {
  libraryLoaded: boolean;
  supportQueryAvailable: boolean;
  renderQualified: boolean;
  gpuVulkan: HarmonyFrameGenerationModeCapability;
  aiVulkan: HarmonyFrameGenerationModeCapability;
}
export const probeHarmonyFrameGeneration: () => Promise<HarmonyFrameGenerationCapability>;
export interface GamescopeSessionOptions {
  surfaceId: bigint;
  renderWidth: number;
  renderHeight: number;
  outputWidth: number;
  outputHeight: number;
  filter: number;
  fpsLimit: number;
  sharpness: number;
}
export interface GamescopeSessionStatus {
  active: boolean;
  outputReady: boolean;
  displayReady: boolean;
  presented: boolean;
  stage: string;
  detail: string;
  display: string;
  pid: number;
  error: number;
}
export const startGamescopeSession: (options: GamescopeSessionOptions) => Promise<number>;
export const stopGamescopeSession: () => boolean;
export const getGamescopeSessionStatus: () => GamescopeSessionStatus;
export const setGamescopeOutputState: (width: number, height: number, visible: boolean) => boolean;
export const setFrameLoopDiagnostics: (enabled: boolean) => void;
export interface NativePerformanceSnapshot {
  pid: number;
  monotonicAvailable: boolean;
  cpuAvailable: boolean;
  rssAvailable: boolean;
  monotonicNs: number;
  processCpuNs: number;
  rssHighWaterKiB: number;
  clockTicksPerSecond: number;
  directActive: boolean;
  directPresents: number;
  directGamePresents: number;
  eglPresents: number;
  eglGpuPresents: number;
}
export const captureNativePerformance: () => NativePerformanceSnapshot;
export interface PhoneSharedBufferProbeResult {
  gate: string;
  status: string;
  stage: string;
  lastChildStage: string;
  loaderPath: string;
  deviceName: string;
  childStderr: string;
  parentPid: number;
  pid: number;
  forkServerPid: number;
  launchCode: number;
  childExitCode: number;
  childWaitStatus: number;
  childSignal: number;
  childReaped: boolean;
  childExitObserved: boolean;
  localParcelRoundtrip: boolean;
  preserveLowMappings: boolean;
  standardFork: boolean;
  systemStart: boolean;
  guestExport: boolean;
  childImageAllocations: number;
  childNativeBufferExports: number;
  childRealReleaseFenceImports: number;
  childRealRenderFenceExports: number;
  hostRealRenderFenceImports: number;
  hostRealReleaseFenceExports: number;
  childKilledByProbe: boolean;
  childDeviceCreated: boolean;
  vkResult: number;
  systemError: number;
  parentFdBefore: number;
  parentFdAfter: number;
  backingFds: number;
  originalFieldCount: number;
  framesVerified: number;
  childImageImports: number;
  childReleaseFenceImports: number;
  childRenderFenceExports: number;
  hostImageImports: number;
  hostImageReuses: number;
  hostRenderFenceImports: number;
  hostReleaseFenceExports: number;
  diagnosticCpuReadBytes: number;
  imageCpuReadBytes: number;
  imageCpuUploadBytes: number;
  imageGpuCopyCount: number;
}
export const runPhoneSharedBufferProbe: (preserveLowMappings?: boolean, standardFork?: boolean,
  systemStart?: boolean, guestExport?: boolean) => Promise<PhoneSharedBufferProbeResult>;
export interface ProductDirectProbeResult {
  supported: boolean;
  status: string;
  stage: string;
  deviceName: string;
  framesVerified: number;
}
export const probeProductDirectSupport: () => Promise<ProductDirectProbeResult>;
export interface ExternalImageProbeResult {
  handleType: number;
  format: number;
  tiling: number;
  usage: number;
  result: number;
  features: number;
  compatibleHandleTypes: number;
  exportFromImportedHandleTypes: number;
}
export interface DirectVulkanProbeResult {
  nativeBufferMemory?: string;
  gate: string;
  status: string;
  launchMode: string;
  stage: string;
  pid: number;
  callbackStatus: number;
  parentFdCount: number;
  parentRssKiB: number;
  ncpStatus: number;
  vkResult: number;
  loaderVersion: number;
  requestedApiVersion: number;
  instanceExtensionCount: number;
  deviceExtensionCount: number;
  nativeCapabilities: number;
  externalImages: ExternalImageProbeResult[];
  opaqueFdBufferQueried: boolean;
  opaqueFdBufferFeatures: number;
  apiVersion: number;
  icdEnvironment: string;
  pixelCheck: boolean;
  elapsedMs: number;
  loaderPath: string;
  deviceName: string;
}
export const runDirectVulkanProbe: (earlyPhoneFork?: boolean) => Promise<DirectVulkanProbeResult>;
export const runDirectVulkanInlineProbe: () => Promise<DirectVulkanProbeResult>;
export const preparePhoneDirectForkServer: () => number;
export const runDirectVulkanForkServerProbe: () => Promise<DirectVulkanProbeResult>;
export const runDirectVulkanCreateProbe: (nativeMemory?: boolean) => Promise<DirectVulkanProbeResult>;
export const runDirectVulkanSystemCreateProbe: () => Promise<DirectVulkanProbeResult>;
export interface DirectWineIpcProbeResult {
  gate: string;
  status: string;
  stage: string;
  pid: number;
  replyPid: number;
  fdCount: number;
  launchCode: number;
  callbackCode: number;
  ipcCode: number;
  parentFdsOpen: number;
  deathReceived: number;
  registryExited: number;
}
export const runDirectWineIpcProbe: () => Promise<DirectWineIpcProbeResult>;
export const runDirectWineBrokerIpcProbe: () => Promise<DirectWineIpcProbeResult>;
export interface DirectWineSurfaceIpcProbeResult {
  gate: string;
  status: string;
  stage: string;
  pid: number;
  launchCode: number;
  firstAttach: number;
  directRoute: number;
  firstQuery: number;
  staleRejected: number;
  staleAttachAccepted: number;
  firstQueryAfterStale: number;
  resized: number;
  oldGenerationRejected: number;
  detach: number;
  detachedQueryRejected: number;
  deathReceived: number;
}
export const runDirectWineSurfaceIpcProbe: () => Promise<DirectWineSurfaceIpcProbeResult>;
export interface DirectSurfaceProbeResult {
  gate: string;
  status: string;
  stage: string;
  pid: number;
  framesPassed: number;
  width: number;
  height: number;
  queueSize: number;
  lastBufferSeq: number;
  launchCode: number;
  callbackCode: number;
  killCode: number;
  abortMode: boolean;
  parentFdCount: number;
  parentRssKiB: number;
  pixelCheck: boolean;
  importCheck: boolean;
  importCount: number;
  reuseCount: number;
  importVkResult: number;
}
export const runDirectSurfaceProbe: () => Promise<DirectSurfaceProbeResult>;
export const runDirectSurfaceAbortProbe: () => Promise<DirectSurfaceProbeResult>;
export const runDirectGpuSurfaceProbe: () => Promise<DirectSurfaceProbeResult>;
export const runDirectGpuImportProbe: () => Promise<DirectSurfaceProbeResult>;
export const setHostShadowProfile: (profile: string) => boolean;
export const launchClient: (exePath: string, argv: string[], sockPath: string, libPath: string,
  homeDir: string, d3dBackend?: string, dxvkBackend?: string, wineLang?: string,
  containerId?: string, directNcpSession?: boolean, desktopVulkanCompositor?: boolean,
  desktopStallSeconds?: number, cpuEnvironment?: string[]) => number;
export const stopClient: () => void;
export const stopAll: () => void;
export const setStateCallback: (cb: (state: string) => void) => void;
export const setToplevelCallback: (cb: (id: number, event: string, data: string) => void) => void;
export const setImeCallback: (cb: (active: number, x: number, y: number, w: number, h: number) => void) => void;
export const registerHostWindow: (windowId: number) => void;
export const dumpWindowLayout: (displayId?: number) => void;
export const setPointerLockCallback: (cb: (active: boolean, toplevelId: number,
  relative: boolean, drawn: boolean) => void) => void;
export const sendImeCommit: (text: string) => void;
export const sendImePreedit: (text: string, start: number, end: number) => void;
export const imeBackspace: () => void;
export const setPendingToplevel: (id: number) => void;
export const cancelPendingToplevel: (id: number) => void;
export const getCurrentToplevelId: () => number;
export const destroyToplevel: (id: number) => void;
export const sendToplevelClose: (id: number) => void;
/** wine/wine_exe.cpp: current ten-argument launch contract. */
export interface WineLaunchResult {
  pid: number;
  sessionId: string;
  reused: boolean;
}
export const runWineExe: (binDir: string, sockPath: string, libPath: string, exePath: string,
  homeDir?: string, argv?: string[], workingDirectory?: string, d3dBackend?: string,
  environment?: string[], wineLang?: string) => WineLaunchResult;
export interface WineProgramOptions {
  windowsExePath: string;
  argv: string[];
  environment: Record<string, string>;
  workingDirectory: string;
  containerId?: string;
  d3dBackend: string;
  presentBackend?: string;
}
export interface WineProcessHandle {
  found: boolean;
  pid: number;
  status: string;
  startTimestamp: number;
  endTimestamp: number;
  exitCode: number | null;
  exitCodeSource: string;
}
export const runWineProgram: (options: WineProgramOptions) => WineProcessHandle;
export const queryWineProcess: (pid: number) => WineProcessHandle;
export const terminateWineProcess: (pid: number) => boolean;
export const normalizeWineFonts: (containerId: string) => boolean;
export const checkWinePrefix: (containerId?: string) => boolean;
export const resetWinePrefix: (containerId?: string) => boolean;
export const setOutputSize: (w: number, h: number) => void;
export const setWineLogPixels: (pixels: number) => boolean;
export const setDisplayScale: (scale: number) => void;
export const setDesktopMode: (enabled: boolean) => void;
export const setPhoneMode: (enabled: boolean) => void;
export const findToplevelAt: (px: number, py: number, presentationToplevel?: number) => number;
export const raiseToplevel: (toplevelId: number) => void;
// Queue restore, raise and keyboard focus on the compositor event-loop thread.
export const activateToplevel: (toplevelId: number) => void;
export const moveExternalHost: (source: number, host: number, resizeEdges?: number) => boolean;
export const isExternalHostResizing: (host: number) => boolean;
export const bindExternalToplevel: (source: number, host: number, sourcePid: number,
  hostPid: number, x: number, y: number, width: number, height: number) => boolean;
export const unbindExternalToplevel: (host: number) => void;
export const getKeyboardFocusedToplevel: () => number;
export const createRenderer: (toplevelId: number, surfaceId: BigInt) => void;
export const resizeRenderer: (toplevelId: number, width: number, height: number, surfaceId?: bigint) => void;
export const destroyRenderer: (toplevelId: number, surfaceId?: bigint) => void;
export const sendPointerEvent: (toplevelId: number, action: number, px: number, py: number, button: number, rawDeltaX?: number, rawDeltaY?: number, fromMouse?: boolean) => void;
export const sendKeyEvent: (toplevelId: number, evdevCode: number, pressed: boolean) => void;
export const sendScrollEvent: (toplevelId: number, axis: number, value: number, scrollStep: number, px: number, py: number) => void;
export const notifyToplevelResize: (toplevelId: number, w: number, h: number, resizing?: boolean) => void;
export const notifyToplevelResizeEnd: (toplevelId: number) => void;
export const setToplevelVisible: (toplevelId: number, visible: boolean) => void;
export const clearGuestCursorPosition: (outputToplevelId: number) => void;
export const setHostCursorForcedVisible: (visible: boolean, blockCapture?: boolean) => void;
export const getWineStartupState: () => string;
export const getProcessList: () => Array<{pid: number, name: string, path: string, state: string, desktopShell: boolean}>;
export const killProcess: (pid: number) => boolean;
export const termRun: (cols: number, rows: number, cb: (data: ArrayBuffer) => void, onExit: () => void) => number;
export const termSend: (data: ArrayBuffer) => void;
export const termResize: (cols: number, rows: number) => void;
export const termClose: () => void;

export interface FontZipExtractResult {
  ok: boolean;
  fonts: number;
  bad: number;
  firstBadExt: string;
  error: string;
  errorCode: string;
  zlibCode: number;
}
export const extractFontZipAsync: (zipPath: string, outDir: string) => Promise<FontZipExtractResult>;

// Contracts verified against bridge/napi_init.cpp and input/controller/*.cpp.
export const initAppLog: (path: string) => void;
export const clearNativeLog: () => void;
export const controllerSetEnabled: (enabled: boolean) => void;
export const controllerSetButton: (source: number, slot: number, button: number, pressed: boolean) => void;
export const controllerSetStick: (source: number, slot: number, stick: number, x: number, y: number) => void;
export const controllerSetHat: (source: number, slot: number, x: number, y: number) => void;
export const controllerResetSource: (source: number) => void;
export const controllerSetOutputMode: (mode: string) => void;
export const controllerGetOutputMode: () => string;
export const controllerGetStateText: (slot?: number) => string;
export const setHostGraphicsBackend: (backend: string) => boolean;
export const getHostGpuName: () => string;
export const getDesktopRootId: () => number;
// Proton currently returns inert null/false. These declarations do not restore session functionality.
export interface NativeWineSessionInfo {
  pid: number; sessionId: string; path: string; state: string; toplevelId: number;
}
export const getWineSession: (sessionId: string) => NativeWineSessionInfo | null;
export const activateWineSession: (sessionId: string) => boolean;
export const stopWineSession: (sessionId: string) => boolean;
export const initGameController: () => number;
export const isGamepadConnected: () => boolean;
export const setGamepadButtonCallback: (callback: (buttonCode: number, pressed: boolean) => void) => void;
export const setGamepadAxisCallback: (callback: (axisType: number, x: number, y: number) => void) => void;
export const setGamepadDeviceCallback: (callback: (connected: boolean) => void) => void;
export const setGamepadRumbleCallback: (callback: (low: number, high: number, durationMs: number, deviceId: string) => void) => void;
export const refreshRenderer: (toplevelId: number) => void;
export const setRendererPaused: (toplevelId: number, paused: boolean) => void;
export const getDisplayFps: (toplevelId?: number) => number;
export const readPerformanceCounters: (appCpu: boolean, systemCpu: boolean) => Promise<string>;
export const wineTextInputCommit: (text: string) => boolean;
export const wineTextInputPreedit: (text: string) => boolean;
export const wineTextInputEnabled: () => boolean;
export const wineTextInputActive: () => boolean;
export const wineTextInputFocusedToplevel: () => number;
/** The current native implementation accepts but ignores armed. */
export const wineTextInputSetArmed: (armed: boolean) => void;
export const runHostVulkanProbe: (surfaceId: BigInt, runId: string, harmonyGpu?: boolean) => boolean;
export interface HarmonyGpuProbeResult {
  runId: string;
  stage: string;
  detail: string;
  baselineFrames: number;
  realFrames: number;
  generatedFrames: number;
  sdkError: number;
  active: boolean;
}
export const getHarmonyGpuProbeResult: () => HarmonyGpuProbeResult;
export const stopHostVulkanProbe: () => boolean;
export interface SteamZipProgress { done: number; total: number; }
export interface SteamGameOpenGLSetting { directory: string; enabled: boolean; }
export const setSteamGameOpenGLSettings: (settings: SteamGameOpenGLSetting[]) => void;
export const extractSteamZipAsync: (fd: number, outDir: string) => Promise<void>;
export const getSteamZipProgress: () => SteamZipProgress;

export const setToplevelIsolated: (id: number, isolated: boolean) => void;

export const setSystemOpenEnabled: (enabled: boolean) => void;
export const setOpenTargetCallback: (callback: ((target: string) => boolean) | null) => void;

export const configureGamePresentation: (enabled: boolean, scaling: string, frameLimit: number, sharpness?: number, frameGeneration?: string) => void;
export interface GameFrameGenerationStatus {
  state: number;
  realFps: number;
  generatedFps: number;
  presentedFps: number;
  gpuMs: number;
  generatedPresents: number;
}
export const getGameFrameGenerationStatus: () => GameFrameGenerationStatus;

export const presentGameToplevel: (id: number) => boolean;

export const controllerSetUiCapture: (captured: boolean) => void;
