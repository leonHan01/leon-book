import test from 'node:test';
import assert from 'node:assert/strict';
import { emptyState, queueEdit, resolveEdit, SyncEngine } from '../src/sync.js';
import { writeStateChanges } from '../src/storage.js';

function capture(next, previous) {
  const writes = [];
  const tx = { objectStore: kind => ({
    put(value, key) { writes.push([kind, key, structuredClone(value)]); },
    delete(key) { writes.push([kind, key]); },
  }) };
  writeStateChanges(tx, next, previous, 2);
  return writes;
}

test('migration separates ordered collections, and a single edit writes only its preview and operation', () => {
  const base = { ...emptyState(), articles: [{ slug: 'z', body: 'long' }, { slug: 'a', body: 'other' }] };
  const migration = capture(base, null);
  assert.deepEqual(migration.find(([, key]) => key === 'articles')[2], ['z', 'a']);
  assert.equal('articles' in migration.at(-1)[2].metadata, false);
  const next = queueEdit(base, 'articles', 'a', 'articles.update', { body: 'edited' }, { slug: 'a', body: 'edited' }, () => 'op');
  assert.equal(next.articles[1], base.articles[0]);
  const writes = capture(next, base);
  assert.deepEqual(writes.map(([kind, key]) => [kind, key]), [
    ['articles', 'a'], ['state', 'articles'], ['outbox', 'op'], ['state', 'outbox'], ['state', 'current'],
  ]);
  const resolved = resolveEdit(next, next.outbox[0], null);
  assert.deepEqual(capture(resolved, next).filter(item => item.length === 2), [['articles', 'a'], ['outbox', 'op']]);
});

test('push attempt, receipt and lastSync keep unrelated cached bodies and old state intact', async () => {
  const article = { slug: 'a', updatedAt: '1', body: 'cached' };
  const todo = { id: 'b', revision: 1 };
  const base = { ...emptyState(), pairing: { workspaceID: 'demo' }, articles: [article], todos: [todo] };
  let previous = queueEdit(base, 'todos', 'b', 'todos.complete', {}, todo, () => 'op');
  const original = previous;
  const operations = [];
  const engine = new SyncEngine(previous, async next => {
    operations.push(capture(next, previous).map(([kind, key]) => kind + '/' + key));
    previous = next;
  }, async (action, args) => {
    if (action === 'hello') return { workspaceID: 'demo' };
    if (action === 'push' || args.method === 'todos.list') return { result: action === 'push' ? todo : [todo] };
    return { result: { items: args.method === 'articles.list' ? [{ slug: 'a', updatedAt: '1' }] : [], hasMore: false } };
  });
  await engine.run();
  assert.equal(original.outbox[0].attempted, false);
  assert.equal(previous.articles[0], article);
  assert.deepEqual(operations[0], ['outbox/op', 'state/current']);
  assert.deepEqual(operations.at(-1), ['state/current']);
  assert.ok(!operations.flat().includes('articles/a'));
});
