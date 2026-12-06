import assert from 'node:assert/strict';
import test from 'node:test';
import { browsingViewKey, loadBrowsingState, privateBrowsingState, saveBrowsingState, setBrowsingPosition } from '../src/browsing-state.js';

test('private searches and positions leave the public view intact across a restart', t => {
  const data = new Map();
  const descriptor = Object.getOwnPropertyDescriptor(globalThis, 'localStorage');
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: {
    getItem: key => data.get(key) ?? null,
    setItem: (key, value) => data.set(key, value),
  } });
  t.after(() => {
    if (descriptor) Object.defineProperty(globalThis, 'localStorage', descriptor);
    else delete globalThis.localStorage;
  });
  const browsing = loadBrowsingState('workspace');
  browsing.queries.articles = '公开文章';
  setBrowsingPosition(browsing, browsingViewKey(browsing), { top: 90 });
  saveBrowsingState('workspace', browsing);

  const session = privateBrowsingState(browsing);
  session.tab = 'moments';
  session.queries.moments = '私密微博';
  session.folder = '私密目录';
  setBrowsingPosition(session, browsingViewKey(session), { top: 80, key: 'private-record' });
  saveBrowsingState('workspace', session);

  assert.equal(browsing.positions.size, 1);
  assert.equal(browsing.queries.moments, '');
  assert.deepEqual(loadBrowsingState('workspace'), browsing);
});
