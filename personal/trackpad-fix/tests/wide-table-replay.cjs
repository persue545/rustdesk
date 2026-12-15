// Replay the recognizer's axis output into a real scrollable table on an isolated browser profile.
const { spawn, execFileSync } = require('node:child_process');
const { mkdtempSync } = require('node:fs');
const { tmpdir } = require('node:os');
const path = require('node:path');
const assert = require('node:assert/strict');
const classes = mkdtempSync(path.join(tmpdir(), 'r37-classes-'));
const gesture = path.resolve(__dirname, '../src/com/carriez/flutter_hbb/pad7fix/TrackpadGesture.java');
execFileSync('javac', ['-encoding', 'UTF-8', '-d', classes, gesture, path.join(__dirname, 'WideTableTrace.java')]);
const trace = execFileSync('java', ['-cp', classes,
  'com.carriez.flutter_hbb.pad7fix.WideTableTrace'], { encoding: 'utf8' }).trim().split(/\r?\n/);
const edge = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  ['--headless', '--disable-gpu', '--disable-extensions', '--disable-background-networking',
   '--no-first-run', '--remote-debugging-pipe', '--user-data-dir=' + mkdtempSync(path.join(tmpdir(), 'r37-edge-'))],
  { stdio: ['ignore','ignore','ignore','pipe','pipe'], windowsHide: true });
const pending = new Map();
let buffer = '', next = 0, sessionId;
edge.stdio[4].setEncoding('utf8');
edge.stdio[4].on('data', chunk => {
  buffer += chunk;
  let end;
  while ((end = buffer.indexOf('\0')) >= 0) {
    const msg = JSON.parse(buffer.slice(0, end));
    buffer = buffer.slice(end + 1);
    if (pending.has(msg.id)) {
      const {resolve, reject} = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) reject(Error(msg.error.message)); else resolve(msg.result);
    }
  }
});
function call(method, params = {}) {
  const id = ++next;
  return new Promise((resolve, reject) => {
    pending.set(id, {resolve, reject});
    edge.stdio[3].write(JSON.stringify({id, method, params, sessionId}) + '\0');
  });
}
async function evaluate(expression) {
  const r = await call('Runtime.evaluate', {expression, returnByValue:true});
  if (r.exceptionDetails) throw Error(r.exceptionDetails.text);
  return r.result.value;
}
const timer = setTimeout(() => { edge.kill(); process.exit(1); }, 45000);
(async () => {
  const {targetId} = await call('Target.createTarget', {url:'about:blank'});
  ({sessionId} = await call('Target.attachToTarget', {targetId, flatten:true}));
  await evaluate(`document.body.innerHTML='<div id="grid" style="width:400px;height:250px;overflow:auto"><table></table></div>';
    document.querySelector('table').innerHTML=('<tr>'+('<td style="min-width:100px;height:24px">data</td>').repeat(50)+'</tr>').repeat(120);
    grid.scrollTo(800,800); window.moves=0; document.onmousemove=()=>moves++;`);
  await call('Input.dispatchMouseEvent', {type:'mouseMoved', x:150, y:100});
  const state = () => evaluate('[grid.scrollLeft,grid.scrollTop,moves,scrollX,scrollY]');
  for (const line of trace) {
    const [axis, ticks] = line.split(' ');
    const index = axis === 'x' ? 0 : 1;
    const before = await state();
    const delta = Number(ticks) * 32;
    await call('Input.dispatchMouseEvent', {type:'mouseWheel', x:150, y:100,
      modifiers:index === 0 && process.argv.includes('--shift') ? 8 : 0,
      deltaX:index === 0 && !process.argv.includes('--shift') ? delta : 0,
      deltaY:index === 1 || process.argv.includes('--shift') ? delta : 0});
    const expected = before.slice();
    expected[index] += delta;
    let after;
    for (let wait = 0; wait < 40; wait++) {
      after = await state();
      if (after[index] === expected[index]) break;
      await new Promise(r => setTimeout(r, 25));
    }
    assert.deepEqual(after, expected);
  }
  console.log('PASS: ' + trace.length + ' alternating strokes; table offsets, pointer movement count, outer page offsets verified');
})().catch(e => {console.error(e);process.exitCode=1;}).finally(() => {clearTimeout(timer);edge.kill();});
