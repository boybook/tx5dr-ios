import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = fs.readFileSync(new URL('../TX5DR/station-bridge.js', import.meta.url), 'utf8');

function station(path = '/', reply = async () => ({ automaticSignIn: false })) {
  const calls = [];
  const storage = new Map([['tx5dr_shell_sign_in', 'initial'], ['layout', 'compact']]);
  const window = { webkit: { messageHandlers: { stations: { postMessage(command) {
    calls.push(command);
    return reply();
  } } } } };
  vm.runInNewContext(source, {
    window, navigator: {}, location: new URL(path, 'http://127.0.0.1:18100'),
    localStorage: { getItem: key => storage.get(key), removeItem: key => storage.delete(key) },
  });
  return { ...window.electronAPI, storage, calls };
}

test('only station home pages offer session coordination', async () => {
  for (const path of ['/logbook.html', '/plugins/sample/', 'https://example.org/']) {
    const { bridge, stations, calls } = station(path);
    assert.equal(bridge.capabilities.includes('stationSession'), false);
    assert.equal(stations.sessionChanged, undefined);
    await stations.openManager();
    assert.deepEqual(calls, ['openManager']);
  }
});

test('reports explicit actions without sending credentials or erasing preferences', async () => {
  const { bridge, stations, calls, storage } = station();
  assert.ok(bridge.capabilities.includes('stationSession'));
  storage.set('tx5dr_jwt', 'web-session');
  await stations.sessionChanged('signedIn');
  await assert.rejects(stations.sessionChanged('signedOut'));
  await assert.rejects(stations.sessionChanged({ action: 'signedOut' }));
  storage.delete('tx5dr_jwt');
  await stations.sessionChanged('signedOut');
  assert.deepEqual(calls, ['signedIn', 'signedOut']);
  assert.deepEqual([...storage], [['layout', 'compact']]);
});

test('a delayed reply cannot erase the next sign-in marker', async () => {
  const { stations, storage } = station();
  const pending = stations.sessionChanged('signedOut');
  storage.set('tx5dr_shell_sign_in', 'next');
  await pending;
  assert.equal(storage.get('tx5dr_shell_sign_in'), 'next');
});

test('the page keeps its injection guard until the host retires the script', async () => {
  const { stations, storage } = station('/', async () => { throw new Error('offline'); });
  await assert.rejects(stations.sessionChanged('invalidated'));
  assert.equal(storage.get('tx5dr_shell_sign_in'), 'initial');
});
