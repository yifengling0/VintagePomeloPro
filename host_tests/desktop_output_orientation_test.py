"""Replay phone launcher/settings/surface ordering using production ArkTS methods."""
from pathlib import Path
import argparse
import json
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--node', default='node')
parser.add_argument('--typescript', default='typescript')
parser.add_argument('--revision')
args = parser.parse_args()
path = 'entry/src/main/ets/service/WineWindowManager.ets'
source = subprocess.check_output(['git', 'show', f'{args.revision}:{path}'], cwd=ROOT).decode() if args.revision else (ROOT / path).read_text()

def method(signature):
    start = source.index('  ' + signature)
    return source[start:source.index('\n  }', start) + 4]

methods = '\n'.join(method(signature) for signature in [
    'setOutputScalePercent(', 'syncOutputSize(', 'prepareOutputForOrientation(',
    'desktopDisplaySafeSize(', 'private shouldNotifyDesktopToplevelResize('] +
    (['prepareWineDpi('] if '  prepareWineDpi(' in source else []) +
    (['private getWineLaunchDisplay('] if '  private getWineLaunchDisplay(' in source else []))
scale_policy = (ROOT / 'entry/src/main/ets/model/DisplayScalePolicy.ets').read_text().replace('export ', '')
fixture = scale_policy + '''\nclass Manager {
displayScale=1; scaleBoost=1; outputScalePercent=100;
outputHostWidth=0; outputHostHeight=0; outputHostDisplayId=-1; mainWindow=null; wineDisplayWindow=null;
presentationMode=WinePresentationMode.DESKTOP; isDesktopMode=true; desktopRootId=0;
''' + methods + '\n}\nglobalThis.Manager=Manager;'
runner = '''const ts = require(TS_MODULE);
const assert = require('assert');
global.WinePresentationMode={DESKTOP:'desktop',MANAGED_WINDOWS:'managed'};
global.DesktopWindowMode={FULLSCREEN:'fullscreen',SAFE_AREA:'safe-area',FLOATING:'floating'};
global.ScreenOrientationSetting={PORTRAIT:'portrait',LANDSCAPE:'landscape',SENSOR_LANDSCAPE:'sensor-landscape'};
global.hilog={info(){},warn(){}}; global.DOMAIN=0; global.TAG='test';
let phone=true, managed=false, expanded=false;
const settings={desktopOrientation:'sensor-landscape',desktopWindowMode:'fullscreen'};
global.DeviceCapabilityPolicy={isPhoneDevice:()=>phone,usesExpandedFoldDisplay:()=>phone && expanded};
global.AppSettingsStore={getInstance:()=>({getGlobalSettings:()=>settings,usesManagedWineWindows:()=>managed})};
global.resolveCornerSafeMarginPx=()=>48;
let screen={width:1280,height:2832,densityPixels:3.5};
global.display={getDefaultDisplaySync:()=>screen};
let outputs=[], configures=[];
const dpis=[];
global.testNapi={setDisplayScale(){},setOutputSize:(w,h)=>outputs.push([w,h]),notifyToplevelResize:(id,w,h)=>configures.push([id,w,h]),
  setWineLogPixels:(dpi)=>{ dpis.push(dpi); return true; }};
eval(ts.transpileModule(FIXTURE,{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText);
const last=()=>outputs.at(-1);
const m=new Manager();
// Engine prepares landscape, then Index completes its asynchronous settings load
// while the phone display is still portrait. This is the captured failing order.
m.prepareOutputForOrientation(settings.desktopOrientation);
assert.deepStrictEqual(last(),[2832,1280]);
m.setOutputScalePercent(100);
assert.deepStrictEqual(last(),[2832,1280],'late unchanged Index settings must preserve prepared landscape output');
m.setOutputScalePercent(125);
assert.deepStrictEqual(last(),[2266,1024],'a real scale change must reuse desktop geometry, not portrait library geometry');
m.setOutputScalePercent(100);
m.desktopRootId=7;
const before=outputs.length;
m.syncOutputSize(1280,2832);
assert.strictEqual(outputs.length,before,'transient portrait XComponent must not change landscape output');
assert.strictEqual(configures.length,0,'transient geometry must not configure the Wine root');
m.syncOutputSize(2832,1280);
assert.deepStrictEqual(last(),[2832,1280]);
assert.deepStrictEqual(configures.at(-1),[7,2832,1280]);
// A library resume/unrelated settings notification occurs after desktop creation.
screen={width:1280,height:2832,densityPixels:3.5};
m.setOutputScalePercent(100);
assert.deepStrictEqual(last(),[2832,1280]);
settings.desktopOrientation='portrait';
m.prepareOutputForOrientation('portrait');
assert.deepStrictEqual(last(),[1280,2832]);
const portraitCount=outputs.length;
m.syncOutputSize(2832,1280);
assert.strictEqual(outputs.length,portraitCount,'portrait desktop rejects transient landscape surface');
m.syncOutputSize(1280,2832);
assert.deepStrictEqual(last(),[1280,2832]);
expanded=true; settings.desktopOrientation='sensor-landscape';
screen={width:2240,height:2496,densityPixels:2};
m.prepareOutputForOrientation(settings.desktopOrientation);
assert.deepStrictEqual(last(),[2240,2496]);
m.syncOutputSize(2200,2450);
assert.deepStrictEqual(configures.at(-1),[7,2200,2450]);
expanded=false; screen={width:1280,height:2832,densityPixels:3.5};
// Tablet and managed windows retain their existing resize behavior.
phone=false; settings.desktopOrientation='landscape';
m.syncOutputSize(1280,2832);
assert.deepStrictEqual(last(),[1280,2832]);
phone=true; m.presentationMode='managed'; managed=true;
m.syncOutputSize(1280,2832);
assert.deepStrictEqual(last(),[1280,2832]);
// Floating thumbnails never resize the root; explicit orientation preparation can.
managed=false; m.presentationMode='desktop'; settings.desktopWindowMode='floating';
configures=[]; m.syncOutputSize(2832,1280);
assert.strictEqual(configures.length,0);
m.prepareOutputForOrientation('sensor-landscape');
assert.deepStrictEqual(configures.at(-1),[7,2832,1280]);
// Safe margins are applied once and remain unchanged when the scale changes.
settings.desktopWindowMode='safe-area'; m.prepareOutputForOrientation('landscape');
assert.deepStrictEqual(last(),[2736,1280]);
m.setOutputScalePercent(125);
assert.deepStrictEqual(last(),[2189,1024]);
m.setOutputScalePercent(75);
assert.deepStrictEqual(last(),[3648,1707]);
m.setOutputScalePercent(150);
assert.deepStrictEqual(last(),[1824,853]);
if (m.prepareWineDpi) {
  settings.desktopWindowMode='fullscreen';
  phone=false;
  screen={width:3120,height:2080,densityPixels:1.9,xDPI:264.16,yDPI:264.16};
  m.setOutputScalePercent(100);
  m.syncOutputSize(screen.width, screen.height);
  m.prepareWineDpi(100);
  assert.strictEqual(dpis.at(-1),182,'Pro S follows the system UI scale');
  assert.deepStrictEqual(last(),[3120,2080],'DPI does not change desktop pixels');
  screen={width:2560,height:1600,densityPixels:2.375,xDPI:344.406,yDPI:344.042};
  m.syncOutputSize(screen.width, screen.height);
  m.prepareWineDpi(100);
  assert.strictEqual(dpis.at(-1),192,'Mini retains a 1280x800 logical desktop');
  m.prepareWineDpi(150);
  assert.strictEqual(dpis.at(-1),128,'presentation scaling is compensated once');
  settings.desktopWindowMode='floating';
  m.prepareWineDpi(100);
  assert.strictEqual(dpis.at(-1),228,'floating windows follow system density without the fullscreen cap');
  settings.desktopWindowMode='fullscreen';
  screen={id:0,width:1920,height:1080,densityPixels:1.25,xDPI:0,yDPI:0};
  m.syncOutputSize(screen.width, screen.height);
  m.prepareWineDpi(100);
  assert.strictEqual(dpis.at(-1),120,'density sets the scale of a standard desktop');
  if (m.getWineLaunchDisplay) {
    const external = {id:7,width:3840,height:2160,densityPixels:1.5,xDPI:320,yDPI:320};
    managed=true;
    m.mainWindow = {getWindowProperties:()=>({displayId:7})};
    global.display.getDisplayByIdSync = id => {
      assert.strictEqual(id,7);
      return external;
    };
    m.prepareWineDpi(100);
    assert.strictEqual(dpis.at(-1),144,'external display uses its own system UI scale');
    m.prepareOutputForOrientation(settings.desktopOrientation);
    assert.deepStrictEqual(last(),[3840,2160],'initial output follows the launcher onto the external display');
    const host = {id:8,width:1600,height:1200,densityPixels:2};
    m.wineDisplayWindow={getWindowProperties:()=>({displayId:host.id})};
    global.display.getDisplayByIdSync = id => id === host.id ? host : external;
    m.setOutputScalePercent(100);
    assert.deepStrictEqual(configures.at(-1),[7,1600,1200]);
    const settled=configures.length;
    m.setOutputScalePercent(100);
    assert.equal(configures.length,settled,'same physical display during a drag does not configure Wine');
    host.width=3200; host.height=2400;
    m.setOutputScalePercent(100);
    assert.deepStrictEqual(last(),[3200,2400]);
    assert.deepStrictEqual(configures.at(-1),[7,3200,2400],'existing root follows a mode change with unchanged display ID');
    m.setOutputScalePercent(125);
    assert.deepStrictEqual(configures.at(-1),[7,2560,1920]);
    host.id=9; host.width=1200; host.height=1600; host.densityPixels=1.5;
    m.prepareOutputForOrientation('landscape');
    assert.deepStrictEqual(last(),[960,1280],'PC output follows portrait monitor without swapping axes');
    assert.equal(m.displayScale,1.5);
    global.display.getDisplayByIdSync = () => { throw new Error('display disconnected'); };
    m.setOutputScalePercent(100);
    assert.deepStrictEqual(last(),[960,1280],'transient display loss preserves the live output');
    m.wineDisplayWindow=null;
    m.prepareWineDpi(100);
    assert.strictEqual(dpis.at(-1),120,'a disconnected external display falls back to the default');
    managed=false;
  }
  global.display.getDefaultDisplaySync=()=>{ throw new Error('display unavailable'); };
  m.prepareWineDpi(100);
  assert.strictEqual(dpis.at(-1),192,'the previous default covers absent display metadata');
}
console.log('Desktop output orientation PASS: captured startup race, scale updates, transient rotation, portrait, managed/tablet, floating and safe margins');
'''
runner = runner.replace('TS_MODULE', json.dumps(args.typescript)).replace('FIXTURE', json.dumps(fixture))
with tempfile.TemporaryDirectory(prefix='vp-orientation-test-') as tmp:
    script = Path(tmp) / 'test.cjs'
    script.write_text(runner)
    subprocess.run([args.node, str(script)], check=True)
