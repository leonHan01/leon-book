import { attachmentCacheLimit } from '../shared/attachments.js';
import { collections, keyOf } from './sync.js';

const recordStores = [...collections, 'outbox'];
let committed = null;
let revision = 0;

// Maintain the original presentation order independently of the keyed records.
// All callers use copy-on-write, including retries and restore invalidation.
export function writeStateChanges(tx, next, previous, nextRevision) {
  const state = tx.objectStore('state');
  const metadata = { ...next };
  for (const kind of recordStores) {
    delete metadata[kind];
    if (previous && next[kind] === previous[kind]) continue;
    const store = tx.objectStore(kind);
    const old = new Map((previous?.[kind] ?? []).map(row => [keyOf(kind, row), row]));
    const order = [];
    let reordered = !previous || old.size !== next[kind].length;
    for (const row of next[kind]) {
      const id = keyOf(kind, row);
      if (!reordered && keyOf(kind, previous[kind][order.length]) !== id) reordered = true;
      order.push(id);
      if (old.get(id) !== row) store.put(row, id);
      old.delete(id);
    }
    for (const id of old.keys()) store.delete(id);
    if (reordered) state.put(order, kind);
  }
  state.put({ metadata, revision: nextRevision }, 'current');
}

// One transaction holds the cache and outbox together: a saved edit cannot lose
// its sync intent. Do not silently fall back to ephemeral memory on disk errors.
let connection;
function database() {
  connection ??= new Promise((resolve, reject) => {
    const request = indexedDB.open('leonbook-mobile', 5);
    request.onupgradeneeded = event => {
      const db = request.result;
      if (event.oldVersion < 1) db.createObjectStore('state');
      if (event.oldVersion < 2) {
        const files = db.createObjectStore('attachments');
        files.createIndex('retention', ['usedAt', 'size']);
      }
      if (event.oldVersion < 3) db.createObjectStore('articleDrafts');
      if (event.oldVersion < 4) {
        const meta = db.createObjectStore('attachmentMeta');
        meta.createIndex('retention', ['usedAt', 'size']);
        // Migrate existing retention metadata so loadAttachment can read blobs in
        // readonly transactions without rewriting multi-megabyte blobs just to bump usedAt.
        const files = event.target.transaction.objectStore('attachments');
        const cursor = files.openCursor();
        cursor.onsuccess = () => {
          const entry = cursor.result;
          if (!entry) return;
          const { size = 0, usedAt = 0, expectedSize = size } = entry.value ?? {};
          meta.put({ size, usedAt, expectedSize }, entry.key);
          entry.continue();
        };
      }
      if (event.oldVersion < 5) {
        for (const kind of recordStores) db.createObjectStore(kind);
        const tx = event.target.transaction;
        const legacy = tx.objectStore('state').get('current');
        legacy.onsuccess = () => {
          if (legacy.result) writeStateChanges(tx, legacy.result, null, 1);
        };
      }
    };
    request.onsuccess = () => {
      request.result.onversionchange = () => request.result.close();
      resolve(request.result);
    };
    request.onerror = () => reject(request.error);
    request.onblocked = () => reject(new Error('请关闭其他 LeonBook 页面后重试。'));
  });
  return connection;
}
export async function loadState() {
  const db = await database();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(['state', ...recordStores], 'readonly');
    const state = tx.objectStore('state');
    const head = state.get('current');
    const reads = recordStores.map(kind => [kind, state.get(kind), tx.objectStore(kind).getAll()]);
    tx.oncomplete = () => {
      const loaded = head.result?.metadata ?? null;
      if (loaded) {
        for (const [kind, order, rows] of reads) {
          const byID = new Map(rows.result.map(row => [keyOf(kind, row), row]));
          if (!Array.isArray(order.result) || order.result.length !== byID.size ||
              order.result.some(id => !byID.has(id))) {
            reject(new Error('本机资料索引不完整，请保留本机数据。'));
            return;
          }
          loaded[kind] = order.result.map(id => byID.get(id));
        }
      }
      committed = loaded;
      revision = head.result?.revision ?? 0;
      resolve(loaded);
    };
    tx.onabort = () => reject(tx.error);
    tx.onerror = () => reject(tx.error);
  });
}
const draftRange = workspace => IDBKeyRange.bound([workspace], [workspace, []]);

export async function saveState(state, { clearAttachments = false, removeDraft, adoptLocalDrafts } = {}) {
  const db = await database();
  return new Promise((resolve, reject) => {
    const stores = ['state', ...recordStores];
    if (clearAttachments) stores.push('attachments', 'attachmentMeta');
    if (removeDraft || adoptLocalDrafts) stores.push('articleDrafts');
    const tx = db.transaction(stores, 'readwrite');
    const base = committed;
    const expected = revision;
    const head = tx.objectStore('state').get('current');
    let failure;
    head.onsuccess = () => {
      if ((head.result?.revision ?? 0) !== expected) {
        failure = new Error('另一页面已更新本机资料，请重新打开后再保存。');
        tx.abort();
        return;
      }
      try { writeStateChanges(tx, state, base, expected + 1); }
      catch (error) { failure = error; tx.abort(); }
    };
    if (clearAttachments) {
      tx.objectStore('attachments').clear();
      tx.objectStore('attachmentMeta').clear();
    }
    if (removeDraft) tx.objectStore('articleDrafts').delete(removeDraft);
    if (adoptLocalDrafts) {
      const drafts = tx.objectStore('articleDrafts');
      const cursor = drafts.openCursor(draftRange(''));
      cursor.onsuccess = () => {
        const entry = cursor.result;
        if (!entry) return;
        drafts.put(entry.value, [adoptLocalDrafts, entry.key[1]]);
        entry.delete();
        entry.continue();
      };
    }
    tx.oncomplete = () => {
      committed = state;
      revision = expected + 1;
      resolve();
    };
    // Request errors bubble before abort, when tx.error may still be null.
    tx.onabort = () => reject(failure ?? tx.error ?? new Error('本机存储失败，请保留编辑内容后重试。'));
  });
}

async function articleDraftTransaction(mode, action) {
  const db = await database();
  return new Promise((resolve, reject) => {
    const tx = db.transaction('articleDrafts', mode);
    const request = action(tx.objectStore('articleDrafts'));
    tx.oncomplete = () => resolve(request.result);
    tx.onabort = () => reject(tx.error ?? new Error('无法将草稿保存到手机。'));
    tx.onerror = () => reject(tx.error);
  });
}

export const loadArticleDrafts = workspace => articleDraftTransaction('readonly', store => store.getAll(draftRange(workspace)));
export const saveArticleDraft = (key, draft) => articleDraftTransaction('readwrite', store => store.put(draft, key));
export const removeArticleDraft = key => articleDraftTransaction('readwrite', store => store.delete(key));

const touchIntervalMs = 5 * 60 * 1000;
const recentTouches = new Map();

async function attachmentsTransaction(stores, mode, action) {
  const db = await database();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(stores, mode);
    let result;
    tx.oncomplete = () => resolve(result);
    tx.onabort = () => reject(tx.error ?? new Error('附件缓存操作未完成。'));
    tx.onerror = () => reject(tx.error ?? new Error('附件缓存操作未完成。'));
    action(tx, value => { result = value; });
  });
}

function scheduleAttachmentTouch(key, size, expectedSize) {
  const now = Date.now();
  const touchKey = `${key[0]}\0${key[1]}`;
  if (now - (recentTouches.get(touchKey) ?? 0) < touchIntervalMs) return;
  recentTouches.set(touchKey, now);
  if (recentTouches.size > 512) recentTouches.delete(recentTouches.keys().next().value);
  attachmentsTransaction('attachmentMeta', 'readwrite', tx => {
    tx.objectStore('attachmentMeta').put({ size, usedAt: now, expectedSize }, key);
  }).catch(() => {});
}

export async function loadAttachment(workspaceID, ref) {
  const key = [workspaceID, ref.path];
  const cached = await attachmentsTransaction('attachments', 'readonly', (tx, setResult) => {
    const request = tx.objectStore('attachments').get(key);
    request.onsuccess = () => {
      const value = request.result;
      if (value && value.expectedSize === ref.size) setResult(value);
    };
  });
  if (!cached) return undefined;
  scheduleAttachmentTouch(key, cached.size ?? cached.blob?.size ?? 0, cached.expectedSize);
  return cached.blob;
}

export function storeAttachment(workspaceID, ref, blob) {
  return attachmentsTransaction(['attachments', 'attachmentMeta'], 'readwrite', tx => {
    const files = tx.objectStore('attachments');
    const meta = tx.objectStore('attachmentMeta');
    const key = [workspaceID, ref.path];
    const older = [];
    let bytes = blob.size;
    // A key cursor scans lightweight metadata without materializing the stored blobs.
    const scan = meta.index('retention').openKeyCursor();
    scan.onsuccess = () => {
      const cursor = scan.result;
      if (cursor) {
        const oldKey = cursor.primaryKey;
        if (indexedDB.cmp(oldKey, key) !== 0) {
          const size = cursor.key[1];
          older.push({ key: oldKey, size });
          bytes += size;
        }
        cursor.continue();
        return;
      }
      for (const entry of older) {
        if (bytes <= attachmentCacheLimit) break;
        files.delete(entry.key);
        meta.delete(entry.key);
        bytes -= entry.size;
      }
      const usedAt = Date.now();
      files.put({ blob, size: blob.size, usedAt, expectedSize: ref.size }, key);
      meta.put({ size: blob.size, usedAt, expectedSize: ref.size }, key);
      recentTouches.set(`${workspaceID}\0${ref.path}`, usedAt);
    };
  });
}

export function clearAttachmentCache() {
  recentTouches.clear();
  return attachmentsTransaction(['attachments', 'attachmentMeta'], 'readwrite', tx => {
    tx.objectStore('attachments').clear();
    tx.objectStore('attachmentMeta').clear();
  });
}
