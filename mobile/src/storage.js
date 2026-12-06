import { attachmentCacheLimit } from '../shared/attachments.js';

// One transaction holds the cache and outbox together: a saved edit cannot lose
// its sync intent. Do not silently fall back to ephemeral memory on disk errors.
let connection;
function database() {
  connection ??= new Promise((resolve, reject) => {
    const request = indexedDB.open('leonbook-mobile', 4);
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
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
    request.onblocked = () => reject(new Error('请关闭其他 LeonBook 页面后重试。'));
  });
  return connection;
}
export async function loadState() {
  const db = await database();
  return new Promise((resolve, reject) => {
    const tx = db.transaction('state', 'readonly');
    const request = tx.objectStore('state').get('current');
    tx.oncomplete = () => resolve(request.result ?? null);
    tx.onabort = () => reject(tx.error);
    tx.onerror = () => reject(tx.error);
  });
}
const draftRange = workspace => IDBKeyRange.bound([workspace], [workspace, []]);

export async function saveState(state, { clearAttachments = false, removeDraft, adoptLocalDrafts } = {}) {
  const db = await database();
  return new Promise((resolve, reject) => {
    const stores = ['state'];
    if (clearAttachments) stores.push('attachments', 'attachmentMeta');
    if (removeDraft || adoptLocalDrafts) stores.push('articleDrafts');
    const tx = db.transaction(stores, 'readwrite');
    // IDBObjectStore.put already performs structured cloning synchronously.
    tx.objectStore('state').put(state, 'current');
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
    tx.oncomplete = resolve;
    tx.onabort = () => reject(tx.error ?? new Error('本机存储失败，请保留编辑内容后重试。'));
    tx.onerror = () => reject(tx.error);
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
