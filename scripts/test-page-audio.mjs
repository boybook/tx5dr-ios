// Runs page-audio.js against a minimal model of WebKit's audio behavior.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = fs.readFileSync(new URL('../TX5DR/page-audio.js', import.meta.url), 'utf8');
const settle = () => new Promise(resolve => setTimeout(resolve, 30));

function page() {
  const all = [];
  class AudioContext extends EventTarget {
    state = 'running';
    constructor() { super(); all.push(this); }
    become(state) { this.state = state; this.dispatchEvent(new Event('statechange')); }
    async suspend() { this.become('suspended'); }
    async resume() { this.become('running'); }
  }
  const window = new EventTarget();
  // The dialog's suspension arrives after the call returned, as on iOS.
  const dialog = answer => () => { setTimeout(() => all.filter(c => c.state === 'running').forEach(c => c.become('suspended')), 10); return answer; };
  Object.assign(window, { AudioContext, document: {}, setTimeout, clearTimeout, alert: dialog(), confirm: dialog(true), prompt: dialog('x'), WeakRef, WeakSet, Set, Symbol });
  window.window = window.top = window;
  vm.runInNewContext(source, window);
  return window;
}

test('audio survives a dialog', async () => {
  const window = page(), context = new window.AudioContext();
  assert.equal(window.confirm('?'), true);
  await settle();
  assert.equal(context.state, 'running');
});

test('audio the page paused stays paused', async () => {
  const window = page(), paused = new window.AudioContext(), later = new window.AudioContext();
  await paused.suspend();
  window.alert('!');
  await later.suspend();
  await settle();
  window.dispatchEvent(new Event('tx5dr-active'));
  assert.deepEqual([paused.state, later.state], ['suspended', 'suspended']);
});

test('audio returns after an interruption', () => {
  for (const event of ['tx5dr-active', 'pointerdown']) {
    const window = page(), context = new window.AudioContext();
    context.become('interrupted');
    window.dispatchEvent(new Event(event));
    assert.equal(context.state, 'running');
  }
});
