// Execute the complete production service with deterministic SDKs and clock.
// No test changes the user's prefix, runtime, or device files.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const ts = require(process.argv[2]);
const text = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/service/WineEngineService.ets'), 'utf8');
const compiled = ts.transpileModule(text, {compilerOptions:{target:ts.ScriptTarget.ES2020, module:ts.ModuleKind.CommonJS}}).outputText;
const modelExports = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/model/AppModels.ets'), 'utf8'), {compilerOptions:{target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS}}).outputText, {exports:modelExports,require:()=>({})});
const graphicsExports = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync(path.join(__dirname,
  '../entry/src/main/ets/model/GraphicsBackendSettings.ets'), 'utf8'), {
  compilerOptions: {target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS}
}).outputText, {exports: graphicsExports});
const State = {STOPPED:'stopped', PREPARING:'preparing', SWITCHING:'switching', READY:'ready', ERROR:'error'};
function fixture() {
  let now=1000, next=0, launches=0, stops=0, preparedOutputScale;
  const timers=new Map();
  let snapshot={generation:0,active:false,state:'idle',phase:''};
  const settings={wineLanguage:'zh_CN',defaultDisplayMode:'desktop',wineTranslationEngine:'fex',
    box64Preset:'default',renderMode:'dxvk_1_10',outputScale:125};
  const wm={presentationMode:'desktop',applyModePolicy(){},setStartupForegroundGuard(){},prepareOutputForOrientation(){},
    prepareWineDpi(scale){preparedOutputScale=scale;}};
  const route={setDisplayRoute:()=>true,stopDisplayRouteChain(){},startDisplayRouteChain(){},displayRoutePhase:()=>0};
  const napi={
    getWineStartupState:()=>JSON.stringify(snapshot),getProcessList:()=>[],
    checkWinePrefix:()=>true,normalizeWineFonts:()=>true,
    setHostGraphicsBackend:()=>true,startServer(){
      assert.equal(preparedOutputScale,settings.outputScale,'initialize DPI before starting Wine');
      return true;
    },
    launchClient(){++launches;snapshot={generation:snapshot.generation+1,active:true,state:'starting',phase:'wineboot'};return 0;},
    stopAll(){++stops;snapshot.active=false;snapshot.state='cancelled';}
  };
  function schedule(fn,ms,repeat) {const id=++next;timers.set(id,{fn,ms,repeat,at:now+ms});return id;}
  const context={exports:{},Date:{now:()=>now},Uint8Array,ArrayBuffer,JSON,Math,Set,Map,Promise,
    AppStorage:{setOrCreate(){},get:()=>undefined},
    setTimeout:(f,t)=>schedule(f,t,false),setInterval:(f,t)=>schedule(f,t,true),
    clearTimeout:id=>timers.delete(id),clearInterval:id=>timers.delete(id),
    require(name) {
      if(name==='libentry.so')return {default:napi};
      if(name.includes('X11ClipboardService'))return {X11ClipboardService:{start(){},stop(){}}};
      if(name==='./SystemOpenService')return {SystemOpenService:{start(){},stop(){}}};
      if(name==='libdisplay_route_napi.so')return {default:route};
      if(name==='@kit.CoreFileKit')return {fileIo:{accessSync:()=>false}};
      if(name.includes('LogService'))return {hilog:{info(){},warn(){},error(){}}};
      if(name.includes('AppModels'))return {...modelExports,EngineState:State,WineLanguage:{CHINESE:'zh_CN'},
        WinePresentationMode:{DESKTOP:'desktop',MANAGED_WINDOWS:'managed'},
        ScreenOrientationSetting:{SENSOR_LANDSCAPE:'landscape'},canTransitionEngineState:()=>true};
      if(name.includes('WineUpgradeGuard'))return {WineUpgradeGuard:class {needsReset(){return false;}}};
      if(name.includes('GraphicsBackendSettings'))return graphicsExports;
      if(name.includes('AppSettingsStore'))return {AppSettingsStore:{getInstance:()=>({getGlobalSettings:()=>settings,
        getRenderMode:()=>settings.renderMode,getDxvkDepthD32:()=>true,
        getOpenGLBackend:()=>graphicsExports.OPENGL_BACKEND_AUTO})}};
      if(name.includes('WineWindowManager'))return {WineWindowManager:{getInstance:()=>wm}};
      return {};
    }
  };
  vm.runInNewContext(compiled,context);
  const s=new context.exports.WineEngineService();
  s.context={};s.selectedD3DBackend=()=> 'dxvk_legacy';s.getBundledRuntimeVersion=()=>new Uint8Array([1]);
  s.getMissingRuntimePaths=()=>[];s.runtimeVersionMatches=()=>true;
  s.ensureRuntimeInstalled=async()=>false;s.ensureProductDirectCapability=async()=>true;
  s.syncManagedSmokePayload=()=>true;s.writeVersionMarker=()=>true;
  async function flush(){for(let n=0;n<20;n++)await Promise.resolve();}
  async function advance(ms){
    await flush();
    const until=now+ms;
    while(true){let key,first=Infinity;for(const [id,t]of timers)if(t.at<first){first=t.at;key=id;}
      if(first>until)break; now=first;const t=timers.get(key);if(t.repeat)t.at+=t.ms;else timers.delete(key);t.fn();await flush();}
    now=until;await flush();
  }
  const start=()=>s.startSession('desktop','desktop','/games','reuse');
  return {s,napi,route,settings,start,flush,advance,timers,stats:()=>({launches,stops}),snapshot:()=>snapshot};
}
function deferred(){let resolve,reject;const promise=new Promise((a,b)=>{resolve=a;reject=b;});return {promise,resolve,reject};}
const watchdog=setTimeout(()=>{console.error("Unresolved startup test");process.exit(1);},15000);
(async()=>{
  let count=0;
  async function test(name,run){await run();++count;console.log('PASS '+name);}
  await test('MobileGL checks Vulkan 1.3 for both transports and requires a Direct probe only for Direct',async()=>{
    const v12 = (1 << 22) | (2 << 12) | 999;
    const v13 = (1 << 22) | (3 << 12);
    const v14 = (1 << 22) | (4 << 12);
    const passed = {status:'PASS',apiVersion:v13,loaderVersion:v13,requestedApiVersion:v13};
    for (const [result,direct,expected] of [
      [passed,true,true],
      [{...passed,apiVersion:v14,loaderVersion:v14},true,true],
      [{...passed,apiVersion:v12},true,false],
      [{...passed,loaderVersion:v12},true,false],
      [{...passed,requestedApiVersion:v12},true,false],
      [{...passed,status:'FAIL'},true,false],
      [passed,false,true],
    ]) {
      const f=fixture();
      f.s.hasMobileGLPayload=()=>true;
      f.s.ensureProductDirectCapability=async()=>direct;
      let probes=0;
      f.napi.runDirectVulkanInlineProbe=async()=>{++probes;return result;};
      assert.deepEqual(await Promise.all([f.s.canSelectMobileGL(),f.s.canSelectMobileGL(true)]),
        [expected && direct,expected]);
      assert.equal(probes,1);
    }
  });
  await test('MobileGL Venus selects the Venus host profile when Direct is unavailable',async()=>{
    const f=fixture();
    delete f.s.selectedD3DBackend;
    f.settings.renderMode=graphicsExports.APP_OPENGL_MOBILEGL_VENUS;
    f.s.ensureProductDirectCapability=async()=>false;
    f.s.hasMobileGLPayload=()=>true;
    f.napi.runDirectVulkanInlineProbe=async()=>({status:'PASS',apiVersion:4206592,
      loaderVersion:4206592,requestedApiVersion:4206592});
    let backend;
    f.napi.setHostGraphicsBackend=value=>{backend=value;return true;};
    f.s.extractMobileGLPayload=(name)=>name==='mobilegl/x86/opengl32.dll';
    f.napi.launchClient=()=>{Object.assign(f.snapshot(),{generation:1,active:false,state:'ready',phase:'explorer'});return 0;};
    assert.equal(await f.start(),true);
    assert.equal(backend,'dxvk_modern_2_6');
    let launch;
    f.napi.runWineExe=(...args)=>{launch=args[8];return {pid:42,sessionId:'test',reused:false};};
    f.s.launchExecutable('C:/game.exe', [], '', await f.s.resolveOpenGLLaunchEnvironment('C:/game.exe', 'mobilegl'));
    assert(launch.includes('WINEHUA_MOBILEGL_X86=1'));
    assert(launch.includes('WINEHUA_MOBILEGL=0'));
    assert(!launch.some(line=>line.startsWith('MESA_GL_VERSION_OVERRIDE=')));
  });
  await test('An explicit MobileGL request falls back to builtin OpenGL below Vulkan 1.3',async()=>{
    const f=fixture();
    f.s.hasMobileGLPayload=()=>true;
    f.napi.runDirectVulkanInlineProbe=async()=>({status:'PASS',apiVersion:4202496,
      loaderVersion:4206592,requestedApiVersion:4206592});
    f.napi.launchClient=()=>{Object.assign(f.snapshot(),{generation:1,active:false,state:'ready'});return 0;};
    let launch;
    f.napi.runWineExe=(...args)=>{launch=args[8];return {pid:42,sessionId:'test',reused:false};};
    assert.equal(await f.start(),true);
    const fallbackOpenGL = await f.s.resolveOpenGLLaunchEnvironment('C:/game.exe', 'mobilegl');
    f.s.launchExecutable('C:/game.exe', [], '', fallbackOpenGL);
    assert(launch.includes('WINEDLLOVERRIDES=opengl32=b'));
    assert(launch.includes('WINEHUA_MOBILEGL=0'));
    assert(!launch.some(line=>line.startsWith('MESA_GL_VERSION_OVERRIDE=')));
    f.s.launchExecutable('C:/game.exe', [], '', fallbackOpenGL.concat(graphicsExports.resolveAppOpenGLEnvironment(
      graphicsExports.APP_OPENGL_VIRGL_33)));
    assert.equal(launch.filter(line=>line.startsWith('MESA_GL_VERSION_OVERRIDE=')).at(-1),
      'MESA_GL_VERSION_OVERRIDE=3.3FC');
  });
  await test('terminal before waiter/native callback is recovered from retained state',async()=>{
    const f=fixture();f.napi.launchClient=()=>{Object.assign(f.snapshot(),{generation:1,active:false,state:'ready',phase:'explorer'});return 0;};
    assert.equal(await f.start(),true);assert.equal(f.s.state,State.READY);assert.equal(f.timers.size,0);
  });
  await test('cold start and subsequent app launch select the same CPU policy',async()=>{
    for (const engine of ['fex','box64']) {
      const f=fixture();f.settings.wineTranslationEngine=engine;f.settings.box64Preset='performance';f.s.requireSelectedCpuModule=()=>{};
      let cold,hot;
      f.napi.launchClient=(...args)=>{cold=args[12];Object.assign(f.snapshot(),{generation:1,active:false,state:'ready'});return 0;};
      f.napi.runWineExe=(...args)=>{hot=args[8];return {pid:42,sessionId:'test',reused:false};};
      assert.equal(await f.start(),true);f.s.launchExecutable('C:/game.exe');
      const expected=[...modelExports.resolveWineCpuEnvironment(engine,'performance'),'WINEHUA_DXVK_D24_STORAGE_D32=1'];
      assert.equal(JSON.stringify(cold),JSON.stringify(expected));
      assert.equal(JSON.stringify(hot.slice(0,expected.length)),JSON.stringify(expected));
      assert.equal(cold.some(x=>x.startsWith('BOX64_DYNAREC_')),engine==='box64');
    }
  });
  await test('a pinned route rejection cannot start or kill an existing native session',async()=>{
    const f=fixture();f.route.setDisplayRoute=()=>false;
    assert.equal(await f.start(),false);assert.equal(f.stats().launches,0);assert.equal(f.stats().stops,0);
    assert.match(f.s.message,/上一会话/);assert.equal(f.timers.size,0);
  });
  await test('X11 early failure is detected before Wine launch',async()=>{
    const f=fixture();f.settings.wineDisplayRoute='x11';f.route.displayRoutePhase=()=>4;
    assert.equal(await f.start(),false);assert.equal(f.stats().launches,0);assert.equal(f.stats().stops,1);
    assert.match(f.s.message,/X11/);
  });
  await test('X11 readiness gates Wine and no late readiness revives a timed out session',async()=>{
    const f=fixture();f.settings.wineDisplayRoute='x11';let phase=1;f.route.displayRoutePhase=()=>phase;
    const p=f.start();await f.flush();assert.equal(f.stats().launches,0);
    await f.advance(121000);assert.equal(await p,false);phase=2;await f.advance(1000);
    assert.equal(f.stats().launches,0);assert.equal(f.stats().stops,1);
  });
  await test('missing Box64 component reports a specific error before native startup',async()=>{
    const f=fixture();f.settings.wineTranslationEngine='box64';
    assert.equal(await f.start(),false);assert.match(f.s.message,/Box64 转译组件缺失/);
    assert.equal(f.stats().launches,0);
  });
  await test('missing ready callback recovers by polling; duplicate phases do not renew clock',async()=>{
    const f=fixture();const p=f.start();await f.flush();await f.advance(1000);
    const elapsed=f.s.getPhaseElapsedMs();for(let n=0;n<40;n++)f.s.handleNativeState('state:starting:wineboot');
    assert.equal(f.s.getPhaseElapsedMs(),elapsed);
    Object.assign(f.snapshot(),{state:'ready',active:false});await f.advance(250);
    assert.equal(await p,true);assert.equal(f.stats().launches,1);
  });
  await test('concurrent first launches share extraction; repeated callers cannot prolong timeout',async()=>{
    const f=fixture(),d=deferred();let installs=0;
    f.s.ensureRuntimeInstalled=()=>{++installs;return d.promise;};
    const p=f.start();await f.advance(119000);const q=f.start();
    assert.equal(installs,1);await f.advance(1000);assert.equal(await p,false);assert.equal(await q,false);
    assert.equal(f.s.state,State.ERROR);d.resolve(false);await f.flush();assert.equal(f.stats().launches,0);
    assert.equal(f.stats().stops,1);await f.advance(300);assert.equal(f.timers.size,0);
  });
  await test('native startup cannot wait indefinitely or revive from late ready/phase events',async()=>{
    const f=fixture(),p=f.start();await f.flush();await f.advance(125000);
    assert.equal(await p,false);assert.equal(f.s.state,State.ERROR);assert.equal(f.stats().stops,1);
    for(const raw of ['state:ready','evt:desktop-ready','phase:graphics','state:starting:wineboot'])f.s.handleNativeState(raw);
    assert.equal(f.s.state,State.ERROR);
  });
  await test('stop during prerequisite cancels callers and prevents late native launch',async()=>{
    const f=fixture(),d=deferred();f.s.ensureRuntimeInstalled=()=>d.promise;
    const p=f.start(),stop=f.s.stopSession();await f.advance(300);await stop;
    assert.equal(await p,false);d.resolve(false);await f.flush();assert.equal(f.stats().launches,0);
    assert.equal(f.s.state,State.STOPPED);assert.equal(f.timers.size,0);
  });
  await test('native immediate rejection is an explicit failure, not an orphan waiter',async()=>{
    const f=fixture();f.napi.launchClient=()=>-1;assert.equal(await f.start(),false);
    assert.equal(f.s.state,State.ERROR);assert.match(f.s.message,/未被接受/);
  });
  await test('native early-return failure without any callback releases all callers',async()=>{
    const f=fixture(),p=f.start(),q=f.start();await f.flush();Object.assign(f.snapshot(),{state:'failed',phase:'coordinator',active:false});
    await f.advance(250);assert.equal(await p,false);assert.equal(await q,false);assert.equal(f.stats().launches,1);
  });
  await test('timeout drains then retry starts a single new coordinator',async()=>{
    const f=fixture(),p=f.start();await f.flush();await f.advance(125000);assert.equal(await p,false);await f.advance(300);
    const q=f.start();await f.advance(300);await f.flush();assert.equal(f.stats().launches,2);
    Object.assign(f.snapshot(),{state:'ready',active:false});await f.advance(250);assert.equal(await q,true);
  });
  await test('graphics capability promise is bounded and late completion cannot start Wine',async()=>{
    const f=fixture(),d=deferred();f.s.ensureProductDirectCapability=()=>d.promise;const p=f.start();await f.flush();
    await f.advance(45000);assert.equal(await p,false);d.resolve(true);await f.flush();assert.equal(f.stats().launches,0);
  });
  await test('late old failure/drain callbacks cannot abort a replacement session',async()=>{
    const f=fixture(),p=f.start();await f.flush();
    f.s.handleNativeState('state:failed:wineboot');assert.equal(f.s.state,State.PREPARING);
    Object.assign(f.snapshot(),{state:'ready',active:false});await f.advance(250);assert.equal(await p,true);
    f.s.handleNativeState('state:failed:wineserver');f.s.handleNativeState('state:stopped');assert.equal(f.s.state,State.READY);
  });
  await test('old native coordinator must drain before retry, and drain timeout releases the blocker',async()=>{
    const f=fixture(),p=f.start();await f.flush();
    f.napi.stopAll=()=>{f.snapshot().state='cancelled';};
    const stop=f.s.stopSession();const checked=assert.rejects(stop,/旧 Wine/);
    await f.advance(35000);await checked;assert.equal(await p,false);assert.equal(f.s.state,State.ERROR);
    assert.equal(f.snapshot().active,true);assert.equal(f.stats().launches,1);
  });
  await test('failed restart always clears the shared promise so retry remains available',async()=>{
    const f=fixture();f.s.stopSession=async()=>{throw Error('drain failed');};
    await assert.rejects(f.s.restart('desktop','desktop','/games'),/drain failed/);assert.equal(f.s.restartPromise,null);
  });
  await test('fresh diagnostic binds prefix, socket, CPU/ICU modules and marker to the same isolated container',async()=>{
    const f=fixture(),paths=[];let socket,container;
    f.s.syncManagedFexModules=p=>paths.push(p+'/fex');
    f.s.syncManagedIcuModules=p=>paths.push(p+'/icu');
    f.s.writeVersionMarker=p=>{paths.push(p);return true;};
    f.s.ensureRuntimeInstalled=async()=>true;
    f.napi.startServer=p=>{socket=p;return true;};
    f.napi.launchClient=(...args)=>{container=args[8];Object.assign(f.snapshot(),{generation:1,active:false,state:'ready'});return 0;};
    assert.equal(await f.s.startSession('desktop','desktop','/games','clean'),true);
    const root='/data/storage/el2/base/files/containers/clean/prefix';
    assert.equal(container,'clean');assert.equal(socket,root+'/wine-wayland');
    assert.deepEqual(paths,[root+'/fex',root+'/icu',root+'/.winehua-prefix-runtime-version']);
    assert.equal(paths.some(p=>p.includes('/files/.wine/')),false);
  });
  await test('readiness forwards the current foreground guard to session startup',async()=>{
    const f=fixture();let guard;
    f.s.startSession=async(mode,presentation,home,prefix,current)=>{assert.equal(prefix,'reuse');guard=current;return false;};
    const covered=()=>false;
    assert.equal(await f.s.ensureReady('desktop','desktop','/games',covered),false);
    assert.equal(guard,covered);
    assert.equal(await f.s.ensureReady('desktop','desktop','/games'),false);
    assert.equal(guard,undefined);
  });
  console.log(`${count} production Wine startup cases passed`);
})().catch(e=>{console.error(e);process.exitCode=1;}).finally(()=>clearTimeout(watchdog));
