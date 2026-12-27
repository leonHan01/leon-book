import assert from 'node:assert/strict';
import test from 'node:test';
import { autosaveArticleDraft, selectArticleDraft } from '../src/article-draft.js';

test('explicit save stops outstanding autosaves before removing the draft', async () => {
  let read = 'first edit';
  let unblock;
  const blocked = new Promise(resolve => { unblock = resolve; });
  const writes = [];
  const draft = autosaveArticleDraft(() => read, async value => {
    writes.push(value);
    await blocked;
  }, () => {}, false);

  draft.changed();
  const flushing = draft.flush();
  await Promise.resolve();
  read = 'final version submitted explicitly';
  draft.changed();
  const settling = draft.settle();
  unblock();
  await Promise.all([settling, flushing]);
  assert.deepEqual(writes, ['first edit']);
});

test('closing during a slow autosave waits for edits made while the first write was pending', async () => {
  let text = '旧正文';
  let finish;
  const delay = new Promise(resolve => { finish = resolve; });
  const writes = [];
  const draft = autosaveArticleDraft(() => text, async snapshot => {
    writes.push(snapshot);
    await delay;
  }, () => {}, false);
  draft.changed();
  const closing = draft.flush();
  await Promise.resolve();
  text = '最新正文';
  draft.changed();
  assert.equal(draft.hasUnsavedChanges(), true);
  finish();
  assert.equal(await closing, true);
  assert.deepEqual(writes, ['旧正文', '最新正文']);
  assert.equal(draft.hasUnsavedChanges(), false);
  await draft.settle();
});

test('a failed draft write keeps the editor dirty and can be retried', async () => {
  let offlineStorageFailure = true;
  const draft = autosaveArticleDraft(() => '保留的输入', async value => {
    if (offlineStorageFailure) throw new Error('存储失败');
    assert.equal(value, '保留的输入');
  }, () => {}, false);
  draft.changed();
  assert.equal(await draft.flush(), false);
  assert.equal(draft.hasUnsavedChanges(), true);
  offlineStorageFailure = false;
  assert.equal(await draft.flush(), true);
  assert.equal(draft.hasUnsavedChanges(), false);
});

test('editing a public article keeps hidden drafts separate and resumes the visible draft', () => {
  const id = 'article:note';
  const hidden = { id, isPrivate: true };
  const drafts = new Map([[id, hidden]]);
  const select = () => selectArticleDraft(id, drafts, draft => !draft.isPrivate, () => 'fresh');
  const first = select();
  assert.notEqual(first.id, id);
  assert.equal(first.restored, null);
  const visible = { id: first.id, body: 'new text' };
  drafts.set(first.id, visible);
  assert.equal(select().restored, visible);
  assert.equal(drafts.get(id), hidden);
  assert.equal(selectArticleDraft(id, drafts, () => true).restored, hidden);
});
