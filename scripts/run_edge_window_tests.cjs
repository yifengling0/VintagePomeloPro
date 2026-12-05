const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(path.resolve(process.argv[2]));
const root = path.resolve(__dirname, '../entry/src/main/ets');
const values = new Map();
const AppStorage = {get:key=>values.get(key), setOrCreate:(key,value)=>values.set(key,value)};
const hilog = {info(){},warn(){},error(){}};
const models = {DesktopWindowMode:{FLOATING:'floating',FULLSCREEN:'fullscreen',SAFE_AREA:'safe_area'},
  DisplayMode:{DESKTOP:'desktop'},
  ScreenOrientationSetting:{PORTRAIT:'portrait',LANDSCAPE:'landscape',SENSOR_LANDSCAPE:'sensor-landscape'},
  WinePresentationMode:{DESKTOP:'desktop',MANAGED_WINDOWS:'managed-windows'}};
function load(name,deps,globals={}) {
  const exports={};
  const code=ts.transpileModule(fs.readFileSync(path.join(root,name),'utf8'),{compilerOptions:{
    target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS}}).outputText;
  vm.runInNewContext(code,{exports,AppStorage,Set,Map,setTimeout,clearTimeout,...globals,
    require(id){if(id in deps)return deps[id];throw Error('missing mock '+id);}});
  return exports;
}
const status={FULL_SCREEN:1,MAXIMIZE:2,FLOATING:4};
const windowApi={WindowStatusType:status,MaximizePresentation:{ENTER_IMMERSIVE:2,ENTER_IMMERSIVE_DISABLE_TITLE_AND_DOCK_HOVER:3},Orientation:{},RectChangeReason:{DRAG:4,DRAG_START:5,DRAG_END:6}};
let device={deviceType:'tablet'},setting='unknown',observer=null,reads=0,registered=0,unregistered=0;
const ctx={};let failRead=false;
const policy=load('common/DeviceCapabilityPolicy.ets',{
  '../model/ValueAddedModels':{},'@ohos.deviceInfo':{default:device},
  '@kit.BasicServicesKit':{settings:{domainName:{USER_PROPERTY:'user'},
    getValueSync(context,key,fallback,domain){assert.equal(key,'settings.sceneboard.ispcmode');assert.equal(domain,'user');reads++;if(failRead)throw Error('temporarily unavailable');return setting;},
    registerKeyObserver(context,key,domain,callback){registered++;observer=callback;return true;},
    unregisterKeyObserver(){unregistered++;return true;}}},
  '@kit.ArkUI':{window:windowApi},'../service/LogService':{hilog},'../model/AppModels':models
}).DeviceCapabilityPolicy;
policy.startPcModeMonitoring(ctx);
assert.equal(reads,2,'read before and after observer registration');
assert.equal(policy.usesManagedWineWindows(),false);
let notifications=0;const listener=()=>notifications++;
policy.addPcModeListener(listener);
for(const [type,mode,expected] of [
  ['tablet','true',true],['tablet','false',false],['tablet','unknown',false],
  ['tablet','1',true],['tablet','0',false],
  ['2in1','unknown',true],['2in1','false',false],['2in1','true',true],
  ['phone','true',false],['tv','true',false],['pc','false',true]]) {
  device.deviceType=type;setting=mode;policy.refreshPcMode(ctx);
  assert.equal(policy.usesManagedWineWindows(),expected,`${type}/${mode}`);
}
device.deviceType='tablet';setting='true';policy.refreshPcMode(ctx);
assert.equal(policy.usesForkNativeChildProcess(),false,'PC mode never changes the NCP ABI policy');
policy.removePcModeListener(listener);const count=notifications;
setting='false';observer();assert.equal(notifications,count);
policy.stopPcModeMonitoring(ctx);assert.equal(unregistered,1);
policy.startPcModeMonitoring(ctx);assert.equal(registered,2);
setting='true';policy.refreshPcMode(ctx);failRead=true;policy.refreshPcMode(ctx);
assert.equal(policy.usesManagedWineWindows(),true,'transient failure preserves the last known workspace');failRead=false;
const sessionCtx={};policy.startPcModeMonitoring(sessionCtx);policy.stopPcModeMonitoring(ctx);
assert.equal(registered,3,'closing launcher rebinds the observer to the remaining session');
setting='false';observer();assert.equal(policy.usesManagedWineWindows(),false);
policy.stopPcModeMonitoring(sessionCtx);
console.log('Edge tablet/PC switch, legacy fallback, non-latching policy and observer lifecycle PASS');

async function fullscreenTests(){
  let mode='fullscreen',requestCount=0,finish;
  const attached = [], detached = [], exited = [], floatingConfigured = [], titleButtons = [], titleHover = [];
  const settings = {desktopWindowMode:mode, desktopInputProfileId:'pc-layout',
    virtualInputEnabled:true, showVirtualControls:true, controlOpacity:72};
  const wm={isDesktopMode:true, refreshManagedDisplay(){}, getDesktopRootId:()=>7,
    enterImmersiveFullscreen:()=>{
      requestCount++;
      return new Promise(resolve=>finish=resolve);
    },
    exitImmersiveFullscreen:async (target, recoverWindowed)=>{
      assert.equal(values.get('vdRestoring'),true);
      exited.push([target, recoverWindowed]);
    },
    applyProportionalFloatingBounds:async (target)=>{
      floatingConfigured.push(target);
    }};
  const DWA=load('entryability/DesktopAbility.ets',{
    '../service/AppReviewService':{AppReviewService:{foreground(){},background(){}}},
    '../service/X11ClipboardService':{X11ClipboardService:{foreground(){},background(){}}},
    '@kit.AbilityKit':{UIAbility:class{}},'@kit.ArkUI':{window:windowApi},'libentry.so':{},
    '../service/LogService':{hilog},'../service/WineWindowManager':{WineWindowManager:{getInstance:()=>wm}},
    '../service/WineImeCoordinator':{},'../service/GamepadManager':{},'../service/InputRouter':{},'../service/InputDispatcher':{},
    '../service/InputOverlayWindowCoordinator':{InputOverlayWindowCoordinator:{getInstance:()=>({
      attach:async (...args)=>attached.push(args), detach:async reason=>detached.push(reason), syncBounds:async ()=>{}
    })}},
    '../service/AppSettingsStore':{AppSettingsStore:{getInstance:()=>({
      getGlobalSettings:()=>({...settings,desktopWindowMode:mode})
    })}},
    '../model/AppModels':models,'../service/WineEngineService':{},'../common/DeviceCapabilityPolicy':{DeviceCapabilityPolicy:policy}
  }).default;
  const ability=new DWA(),events={};
  const win={on:(name,cb)=>events[name]=cb,setWindowTitle(){},setWindowLayoutFullScreen:async()=>{},
    setSpecificSystemBarEnabled:async()=>{},setWindowBackgroundColor:async()=>{},
    setWindowDecorVisible:visible=>assert.equal(visible,true),
    setWindowTitleButtonVisible:(...buttons)=>titleButtons.push(buttons),
    setTitleAndDockHoverShown:async (...flags)=>titleHover.push(flags)};
  device.deviceType='tablet';setting='1';policy.refreshPcMode(ctx);
  assert.equal(policy.isTabletPcMode(),true);
  ability.attachVirtualDesktopStatus(win);
  values.set('vdImmersive',false);
  events.windowStatusChange(status.MAXIMIZE);
  events.windowStatusChange(status.MAXIMIZE);
  assert.equal(requestCount,0,'native maximize leaves the title bar available');
  const firstRequest=ability.requestImmersive(win);
  await ability.requestImmersive(win);
  assert.equal(requestCount,1,'concurrent fullscreen requests are coalesced');
  assert.equal(values.get('vdImmersive'),false,'accepting a request is not FULL_SCREEN confirmation');
  finish(true);await firstRequest;
  assert.equal(values.get('vdImmersive'),false);
  events.windowStatusChange(status.FULL_SCREEN);assert.equal(values.get('vdImmersive'),true);
  assert.deepEqual(titleHover.at(-1),[false,false],'immersive mode disables the system title and Dock hover zones');
  events.windowStatusChange(status.FLOATING);assert.equal(values.get('vdImmersive'),false);
  const failed=ability.requestImmersive(win);finish(false);await failed;
  assert.equal(ability.fullscreenRequestPending,false,'failure permits a future retry');
  values.set('vdRestoring',true);events.windowStatusChange(status.MAXIMIZE);
  assert.equal(requestCount,2,'EXIT_IMMERSIVE intermediate MAXIMIZE cannot re-enter fullscreen');
  values.set('vdRestoring',false);
  mode='floating';
  const edge=ability.applyDesktopWindowMode(win);await new Promise(setImmediate);
  assert.equal(requestCount,3,'Edge enters fullscreen automatically in PC mode');
  finish(true);await edge;
  assert.equal(ability.lastAppliedWindowMode,'pc-fullscreen');
  assert.deepEqual(titleButtons.at(-1),[true,true,true],'all native title buttons are enabled');
  device.deviceType='pc';policy.refreshPcMode(ctx);
  await ability.applyDesktopWindowMode(win);assert.equal(requestCount,3,'native PC with a windowed preference stays windowed');
  assert.equal(ability.lastAppliedWindowMode,'pc-floating');
  mode='fullscreen';const applied=ability.applyDesktopWindowMode(win);await new Promise(setImmediate);await Promise.resolve();
  finish(true);await applied;
  assert.equal(ability.lastAppliedWindowMode,'pc-fullscreen');
  console.log('Fullscreen system confirmation, duplicate requests, failure, restore and windowed preference PASS');

  const stage = {};
  device.deviceType = 'pc';
  ability.stage = stage;
  ability.mainWindow = win;
  ability.foreground = true;
  ability.attachInputOverlay();
  assert.deepEqual(attached[0], [stage, win, 'desktop-7', 'desktop', 7, 'pc-layout', true, 72, true, true, 'desktop', true]);
  assert.equal(values.get('pcDesktopWindowControls'),true);

  settings.virtualInputEnabled = false;
  ability.attachInputOverlay();
  assert.equal(attached[1][8],false,'PC virtual desktop honors the screen input setting');
  events.windowStatusChange(status.FULL_SCREEN);
  await ability.toggleDesktopFullscreen();
  assert.deepEqual(exited,[[win,true]],'fullscreen restore targets the parent, not the input overlay');
  assert.equal(floatingConfigured.length,1,'first exit from fullscreen configures locked proportional floating bounds');
  assert.equal(values.get('vdRestoring'),false);
  events.windowStatusChange(status.FLOATING);
  const entering = ability.toggleDesktopFullscreen();
  assert.equal(requestCount,5,'windowed toggle requests immersion');
  finish(true);await entering;

  device.deviceType = 'tablet';
  ability.attachInputOverlay();
  assert.equal(values.get('pcDesktopWindowControls'),true,'Edge PC mode exposes the same fullscreen controls');
  assert.equal(attached.length,3,'tablet PC workspace can still use the virtual input overlay');

  wm.isDesktopMode = false;
  ability.attachInputOverlay();
  assert.equal(values.get('pcDesktopWindowControls'),false);
  assert.equal(attached.length,3,'independent Wine windows do not use the desktop overlay');
  assert.equal(detached.length,1);
  wm.isDesktopMode = true;
  setting='0';policy.refreshPcMode(ctx);
  ability.attachInputOverlay();
  assert.equal(values.get('pcDesktopWindowControls'),false,'tablet workspace omits PC controls');
  assert.equal(attached.at(-1).at(-1),false);
  console.log('PC virtual desktop overlay, settings, and fullscreen toggle target PASS');
}

async function sceneIdentityTests(){
  const resolvers=new Map(),identities=[],ready=[];
  class LocalStorage {constructor(initial){this.values=new Map(Object.entries(initial||{}));}get(k){return this.values.get(k);}setOrCreate(k,v){this.values.set(k,v);}}
  const FWM=load('service/FusionWindowManager.ets',{
    '@kit.ArkUI':{window:windowApi,display:{getDefaultDisplaySync:()=>({width:3120,height:2080})}},
    './LogService':{hilog},'libentry.so':{default:{cancelPendingToplevel(){}}}
  },{LocalStorage}).FusionWindowManager.getInstance();
  const stage={createSubWindowWithOptions:name=>new Promise(resolve=>resolvers.set(name,resolve)),
    getMainWindowSync:()=>({getWindowProperties:()=>({id:1}),setWindowSystemBarEnable:async()=>{}})};
  FWM.initIfNeeded(stage,()=>2);
  for(const id of [10,20,30])FWM.ensure(id,640,480,(id,win)=>ready.push([id,win]));
  function window(id){return {async loadContent(page,storage){identities.push([id,storage.get('wineToplevelId')]);},
    getWindowProperties:()=>({id}),setWindowCornerRadius(){},setWindowBackgroundColor(){},enableDrag:async()=>{},
    setWindowKeepScreenOn(){},resize:async()=>{},moveWindowToGlobal:async()=>{},showWindow:async()=>{}};}
  for(const id of [30,10,20]){resolvers.get('wine_fusion_'+id)(window(id));await new Promise(setImmediate);}
  assert.deepEqual(identities,[[30,30],[10,10],[20,20]],'reverse completion cannot bind a different renderer');
  assert.deepEqual(ready.map(x=>x[0]),[30,10,20]);
  console.log('Concurrent scene creation with out-of-order completion keeps renderer IDs isolated PASS');
}

async function carrierTests(){
  let settingMode='floating';const starts=[],resizes=[];let nativeTasks=[];
  const wm=load('service/WineWindowManager.ets',{
    '../model/DisplayScalePolicy':load('model/DisplayScalePolicy.ets',{}),'./InputRouter':{},
    '@kit.AbilityKit':{},'@kit.ArkUI':{window:windowApi},'./LogService':{hilog},
    '@kit.BasicServicesKit':{},'@kit.InputKit':{},'libentry.so':{default:{setDesktopMode(){},notifyToplevelResize:(...x)=>resizes.push(x),notifyToplevelResizeEnd:id=>resizes.push([id,'end'])}},'libsmoke_napi.so':{default:{}},
    './HostWindowTasks':{HostWindowTasks:{getInstance:()=>({foregroundRevision:()=>0,isForegroundSelectionCurrent:()=>true,reset(){},onEvent(){},snapshot:()=>nativeTasks})}},
    './InputDispatcher':{},'../model/AppModels':models,'./PopupWindowManager':{},'./ModalWindowManager':{},'./FusionWindowManager':{},
    './AppSettingsStore':{AppSettingsStore:{getInstance:()=>({usesManagedWineWindows:()=>policy.usesManagedWineWindows(),getGlobalSettings:()=>({desktopWindowMode:settingMode})})}},
    './DesktopModeService':{},'../common/DeviceCapabilityPolicy':{DeviceCapabilityPolicy:policy}
  }).WineWindowManager.getInstance();
  wm.uiAbilityContext={startAbility:async want=>{starts.push(want);}};
  wm.startFusionSubWindow=(id)=>starts.push({subwindow:id});
  device.deviceType='tablet';setting='false';policy.refreshPcMode(ctx);
  wm.setPresentationMode('managed-windows');wm.startWineWindowAbility(10,'{}');
  assert.equal(starts[0].subwindow,10);
  setting='true';policy.refreshPcMode(ctx);wm.startWineWindowAbility(20,'{}');
  assert.equal(starts[1].subwindow,20,'live tablet session cannot change carrier halfway through');
  wm.setPresentationMode('managed-windows');wm.startWineWindowAbility(30,'{}');await new Promise(setImmediate);
  assert.equal(starts[2].abilityName,'WineWindowAbility','new Edge PC session uses an independent Ability');
  wm.startWineWindowAbility(30,'{}');await new Promise(setImmediate);
  assert.equal(starts.length,3,'AMS acceptance does not release the carrier reservation before WindowStage');
  wm.registerWindow(30,{});assert.equal(wm.pendingStarts.has(30),false);
  wm.startWineWindowAbility(30,'{}');await new Promise(setImmediate);
  assert.equal(starts.length,3,'registered windows cannot be launched again by ownership polling');
  setting='false';policy.refreshPcMode(ctx);assert.equal(wm.fusionUsesSubWindow(),false);
  wm.setPresentationMode('desktop');wm.onToplevelEvent(50,'desktop_root','{}');
  assert.equal(values.get('desktopEmbeddedHost'),true);assert.equal(starts.length,3);
  setting='true';policy.refreshPcMode(ctx);wm.onToplevelEvent(50,'desktop_root','{}');
  assert.equal(values.get('desktopEmbeddedHost'),true,'mode switch cannot steal an embedded renderer');
  wm.setPresentationMode('desktop');wm.onToplevelEvent(60,'desktop_root','{}');await new Promise(setImmediate);
  assert.equal(values.get('desktopEmbeddedHost'),false);assert.equal(starts[3].abilityName,'DesktopAbility');
  setting='false';policy.refreshPcMode(ctx);wm.onToplevelEvent(60,'desktop_root','{}');
  assert.equal(values.get('desktopEmbeddedHost'),false,'dedicated root must not appear in the launcher too');
  let n=0;assert.equal(await wm.enterImmersiveFullscreen({maximize:async mode=>{n++;if(mode!==undefined)throw Error('unsupported');}}),true);
  assert.equal(n,2);assert.equal(await wm.enterImmersiveFullscreen({maximize:async()=>{throw Error('rejected');}}),false);
  const presentations=[];
  const recordPresentation={maximize:async mode=>presentations.push(mode)};
  await wm.enterImmersiveFullscreen(recordPresentation);
  await wm.enterImmersiveFullscreen(recordPresentation,7);
  const immersive = windowApi.MaximizePresentation.ENTER_IMMERSIVE_DISABLE_TITLE_AND_DOCK_HOVER;
  assert.deepEqual(presentations,[immersive, immersive]);
  console.log('Session carrier pinning, desktop single ownership and fullscreen API fallbacks PASS');
  const windowSizes=[];
  wm.isDesktopMode=false;wm.displayScale=2;wm.scaleBoost=1;wm.fusionUsesSubWindow=()=>false;
  wm.registerWindow(77,{resize:(...x)=>windowSizes.push(x)});
  const rect=(width,height)=>({left:100,top:100,width,height});
  wm.onHostWindowRectChange(77,{reason:3,rect:rect(1280,960)});
  assert.equal(resizes.length,0,'moving cannot start a resize session');
  wm.onHostWindowRectChange(77,{reason:5,rect:rect(1280,960)});
  wm.onHostWindowRectChange(77,{reason:4,rect:rect(1440,1000)});
  assert.deepEqual(resizes.at(-1),[77,720,500,true]);
  wm.applyEvent(77,'resize',JSON.stringify({w:680,h:490}));
  assert.equal(windowSizes.length,0,'old Wine frames cannot pull the user drag backward');
  wm.onHostWindowRectChange(77,{reason:6,rect:rect(1440,1000)});
  assert.equal(wm.isHostWindowResizing(77),true);
  wm.applyEvent(77,'resize',JSON.stringify({w:720,h:500}));
  assert.deepEqual(resizes.at(-1),[77,'end']);assert.equal(wm.isHostWindowResizing(77),false);
  wm.applyEvent(77,'resize',JSON.stringify({w:800,h:600}));
  assert.deepEqual(windowSizes.at(-1),[1600,1200],'programmatic sizes still apply outside user dragging');
  wm.onHostWindowRectChange(77,{reason:5,rect:rect(1280,960)});
  wm.onHostWindowRectChange(77,{reason:6,rect:rect(1280,960)});
  await new Promise(resolve=>setTimeout(resolve,550));
  assert.equal(wm.isHostWindowResizing(77),false,'unresponsive client cannot retain resize state forever');
  wm.scaleBoost=0.625;
  const attempts=[];
  wm.uiAbilityContext={startAbility:async (want, options)=>{
    attempts.push(options);
    if (options && want.parameters.toplevelId===89) throw {code:801};
  }};
  await wm.startWineWindowAbility(88,'{"w":1600,"h":1200}');
  assert.equal(attempts[0].windowWidth,2000);
  assert.equal(attempts[0].windowHeight,1500);
  await wm.startWineWindowAbility(89,'{"w":1600,"h":1200}');
  assert.equal(attempts.length,3);
  assert.equal(attempts.at(-1),undefined,'unsupported size hints retry using default launch options');
  let actual={width:800,height:600}, requested=[], windowStatus=status.FLOATING;
  const freeform={getWindowStatus:()=>windowStatus,getWindowProperties:()=>({windowRect:actual}),
    resize:async (w,h)=>{requested.push([w,h]);actual={width:Math.min(1800,w),height:Math.min(1350,h)};}};
  await wm.prepareIndependentWindow(88,freeform,1600,1200);
  assert.deepEqual(requested,[[2000,1500]]);
  assert.equal(actual.width,1800,'WMS can constrain the request');
  actual={width:2000,height:1500};
  await wm.prepareIndependentWindow(88,freeform,1600,1200);
  windowStatus=status.MAXIMIZE;
  await wm.prepareIndependentWindow(88,freeform,640,480);
  windowStatus=status.FLOATING;
  wm.pendingEvents.set(88,[['geometry','{}']]);
  await wm.prepareIndependentWindow(88,freeform,640,480);
  wm.pendingEvents.delete(88);
  const rejected={...freeform,resize:async()=>{throw Error('WMS denied resize');}};
  await wm.prepareIndependentWindow(88,rejected,640,480);
  assert.equal(requested.length,1,'accepted size, maximized state and newer geometry take priority');
  console.log('PC initial size, constrained windows, rejected hints and newer geometry PASS');
  console.log('Managed border resize state, Wine acknowledgment, feedback isolation and bounded teardown PASS');

  wm.getWineLaunchDisplay = () => ({ id: 0, width: 3120, height: 2080, densityPixels: 1.9 });
  const floatingCalls = [];
  await wm.applyProportionalFloatingBounds({
    getWindowDecorHeight: () => 37,
    resize: async (w, h) => floatingCalls.push(['resize', w, h]),
    moveWindowTo: async (x, y) => floatingCalls.push(['move', x, y]),
    setContentAspectRatio: async (r, p, u) => floatingCalls.push(['aspect', r, p, u]),
    setResizeByDragEnabled: async (en) => floatingCalls.push(['dragResize', en])
  });
  assert.deepEqual(floatingCalls, [
    ['resize', 2496, 1734],
    ['move', 312, 105],
    ['aspect', 1.5, false, false],
    ['dragResize', false]
  ], 'PC floating virtual desktop locks to crisp 80% exact display aspect ratio without drag resize');
  console.log('PC floating virtual desktop proportional bounds, aspect lock and drag-resize lock PASS');
}

fullscreenTests().then(sceneIdentityTests).then(carrierTests).catch(error=>{console.error(error);process.exitCode=1;});
