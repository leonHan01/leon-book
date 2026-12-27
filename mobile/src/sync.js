import { isPrivateIPv4 } from '../shared/network.js';
import { inlineArticleIDs, replaceInlineArticleImages } from '../shared/inline-article-images.js';

export const collections = ['articles', 'moments', 'todos'];
export function emptyState() {
  return { version: 1, pairing: null, articles: [], articleFolders: [], moments: [], todos: [], outbox: [], lastSync: null };
}

export function upgradeSyncState(state) {
  if (state.syncGeneration || !state.outbox.some(op => op.error?.code === 'message_too_large')) return state;
  const outbox = state.outbox.map(op => op.error?.code === 'message_too_large' ? {
    ...op, error: { code: 'write_unknown', message: '旧版本无法确认这条大内容是否已保存，请先在 Mac 核对。' },
  } : op);
  return { ...state, outbox };
}

export function isPrivateRecord(item) { return item?.isPrivate === true || item?.remoteIsPrivate === true; }
export const hasConflict = op => ['conflict', 'not_found', 'already_exists', 'workspace_restored'].includes(op?.error?.code);

export function keyOf(kind, item) { return kind === 'articles' ? item.slug : item.id; }
const invalidPairing = () => new Error('配对信息无效，请扫描或粘贴 LeonBook 显示的配对信息。');

export function parsePairing(text, now = Date.now()) {
  let value, url;
  try {
    if (typeof text !== 'string' || text.length > 4096) throw invalidPairing();
    value = JSON.parse(text);
    if (typeof value.url !== 'string') throw invalidPairing();
    url = new URL(value.url);
  } catch { throw invalidPairing(); }
  const local = ['127.0.0.1', '[::1]'].includes(url.hostname) || isPrivateIPv4(url.hostname);
  if (!(url.protocol === 'https:' || (url.protocol === 'http:' && local)) || url.username || url.password ||
      url.pathname !== '/' || url.search || url.hash ||
      typeof value.workspaceID !== 'string' || !/^[\w-]{16,128}$/.test(value.workspaceID)) {
    throw invalidPairing();
  }
  const origin = { url: url.origin, workspaceID: value.workspaceID };
  if (value.type === 'leonbook-pair') {
    if (value.version !== 1 || typeof value.code !== 'string' || !/^[\w-]{43}$/.test(value.code) ||
        !Number.isFinite(value.expiresAt)) throw invalidPairing();
    // Mac validates expiration against its own clock. Allow modest clock skew on mobile.
    if (value.expiresAt < now - 60_000) throw new Error('配对码已过期，请在 Mac 上生成新的二维码。');
    return { ...origin, code: value.code };
  }
  if (typeof value.token !== 'string' || !/^[\w-]{32,128}$/.test(value.token)) throw invalidPairing();
  return { ...origin, token: value.token };
}

export async function pairDevice(invitation, name) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 15_000);
  try {
    let response;
    try {
      response = await fetch(`${invitation.url}/v1/pair`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, cache: 'no-store', redirect: 'error',
        body: JSON.stringify({ workspaceID: invitation.workspaceID, code: invitation.code, name }), signal: controller.signal,
      });
    } catch {
      throw new Error('无法连接 Mac。请确认手机和 Mac 在同一 Wi-Fi、Mac 已启动同步，并使用当前显示的配对码。');
    }
    if (response.status === 403) throw new Error('配对码不可用，请在 Mac 上生成新的二维码后重试。');
    if (!response.ok) throw new Error('Mac 未接受配对，请检查同步服务。');
    const { result } = await response.json();
    if (result?.workspaceID !== invitation.workspaceID || typeof result.token !== 'string' ||
        !/^[\w-]{43}$/.test(result.token) || typeof result.deviceID !== 'string') throw invalidPairing();
    return { url: invitation.url, workspaceID: result.workspaceID, token: result.token, deviceID: result.deviceID };
  } finally { clearTimeout(timeout); }
}

export const versions = { articles: 'expectedUpdatedAt', moments: 'expectedUpdatedAt', todos: 'expectedRevision' };
export const revision = (kind, item) => kind === 'todos' ? item.revision : item.updatedAt;
export const lookup = (kind, key) => ({ [kind === 'articles' ? 'slug' : 'id']: key });

export async function fetchWithBusyRetry(send, signal) {
  let response = await send();
  // A 503 from the bridge means the request was rejected before execution.
  for (const delay of [180, 420]) {
    if (response.status !== 503 || signal.aborted) break;
    void response.body?.cancel().catch(() => {});
    await new Promise(resolve => {
      const timer = setTimeout(done, delay);
      function done() {
        clearTimeout(timer);
        signal.removeEventListener('abort', done);
        resolve();
      }
      signal.addEventListener('abort', done, { once: true });
    });
    if (signal.aborted) throw signal.reason;
    response = await send();
  }
  return response;
}

export async function request(pairing, action, args = {}) {
  const { files, ...parameters } = args;
  const uploading = action === 'push' && files?.length;
  const metadata = { ...parameters, action, workspaceID: pairing.workspaceID };
  const headers = { Authorization: `Bearer ${pairing.token}` };
  let body;
  if (uploading) {
    body = new FormData();
    body.append('mutation', JSON.stringify({ ...metadata, files: files.map(({ id, name }) => ({ id, name })) }));
    for (const file of files) body.append(file.id, file.blob, 'upload.bin');
  } else {
    headers['Content-Type'] = 'application/json';
    body = JSON.stringify(metadata);
  }
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), uploading ? 180_000 : 50_000);
  try {
    let response;
    try {
      response = await fetchWithBusyRetry(() => fetch(`${pairing.url}${uploading ? '/v1/push-with-files' : '/v1/sync'}`, {
        method: 'POST', headers, body,
        redirect: 'error', signal: controller.signal, cache: 'no-store',
      }), controller.signal);
    } catch {
      throw readError({ code: 'mac_unreachable', message: '连接 Mac 失败。请检查网络、配对地址和 Mac 同步服务。' });
    }
    if (response.status === 401) throw readError({ code: 'pairing_expired', message: '此设备的配对已失效，请在 Mac 重新生成配对码。' });
    if (response.status === 503) throw readError({ code: 'mac_busy', message: 'Mac 正在处理其他请求，请稍后继续同步。' });
    if (uploading && response.status === 404) throw new Error('请更新并重启 Mac 的同步服务后再上传附件。');
    if (!response.ok) throw new Error('Mac 未接受同步请求，请检查配对信息。');
    // Fetch resolves at the headers. Keep the deadline in force while reading the body.
    return await response.json();
  } catch (error) {
    if (controller.signal.aborted) throw readError({ code: 'sync_timeout', message: '与 Mac 同步超时，请检查网络后重试。' });
    throw error;
  } finally { clearTimeout(timeout); }
}

// A sent payload is immutable. Even after a timeout its UUID must replay the
// exact payload, because the Mac may already have committed the operation.
export function queueEdit(state, kind, key, method, params, preview, uuid, { files, baseFields } = {}) {
  const previous = state.outbox.find(op => op.kind === kind && op.key === key);
  if (previous?.attempted || previous?.error) {
    throw new Error('这条内容有待确认的同步，请先同步或处理冲突。');
  }
  if (previous && previous.method !== method) {
    throw new Error('请先同步这条内容，再执行下一项操作。');
  }
  const next = { ...state };
  params = { ...params };
  const op = previous
    ? { ...previous, params }
    : { id: uuid(), kind, key, method, params, attempted: false };
  delete op.transferError;
  if (baseFields) op.baseFields = baseFields;
  if (files?.length) op.files = files;
  else if (files) delete op.files;
  // Never advance the base revision during repeated offline edits.
  if (previous?.params.expectedUpdatedAt) op.params.expectedUpdatedAt = previous.params.expectedUpdatedAt;
  if (previous?.params.expectedRevision !== undefined) op.params.expectedRevision = previous.params.expectedRevision;
  next.outbox = [...next.outbox.filter(item => item.id !== op.id), op];
  next[kind] = [preview, ...next[kind].filter(item => keyOf(kind, item) !== key)];
  return next;
}

export function resolveEdit(state, op, remote) {
  const next = { ...state };
  next.outbox = next.outbox.filter(item => item.id !== op.id);
  next[op.kind] = next[op.kind].filter(item => keyOf(op.kind, item) !== op.key);
  if (remote) next[op.kind].unshift(remote);
  return next;
}

function readError(error) {
  return Object.assign(new Error(error.message || 'Mac 暂时无法读取资料。'), { code: error.code });
}

export async function readRecord(rpc, kind, key, context = {}) {
  const method = `${kind}.get`;
  const params = lookup(kind, key);
  const response = await rpc('read', { ...context, method, params });
  if (response.error?.code === 'not_found') return null;
  if (!response.error) {
    if (!response.result || keyOf(kind, response.result) !== key) throw new Error('Mac 返回了无效的资料编号。');
    return response.result;
  }
  if (kind !== 'articles' || response.error.code !== 'response_too_large') throw readError(response.error);

  const chunks = [];
  let article;
  let offset = 0;
  do {
    const page = await rpc('read', { ...context, method, params: {
      ...params, bodyOffset: offset, ...(article ? { expectedUpdatedAt: article.updatedAt } : {}),
    } });
    if (page.error) throw readError(page.error);
    const { body, nextOffset, updatedAt, article: metadata } = page.result ?? {};
    article ??= metadata;
    if (article?.slug !== key || typeof updatedAt !== 'string' || article.updatedAt !== updatedAt ||
        typeof body !== 'string' || (nextOffset !== null && (!Number.isSafeInteger(nextOffset) || nextOffset <= offset))) {
      throw new Error('Mac 正文分段结果有误，请重试。');
    }
    chunks.push(body);
    offset = nextOffset;
  } while (offset !== null);
  return { ...article, body: chunks.join('') };
}

const restored = {
  code: 'workspace_restored',
  message: 'Mac 资料库已恢复，请对照 Mac 版本处理手机保留的修改。',
};
const snapshotChanged = { code: 'snapshot_changed', message: 'Mac 上的资料在同步过程中已变化，请重试。' };
const collectionLabels = { articles: '文章', moments: '微博', todos: '待办' };
const destinationUpgrade = '请升级 Mac 版 LeonBook，再同步指定目录的文章。';

function sameValue(a, b) {
  if (Object.is(a, b)) return true;
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object') return false;
  if (Array.isArray(a) || Array.isArray(b)) {
    if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) if (!sameValue(a[i], b[i])) return false;
    return true;
  }
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  for (const key of keysA) {
    if (!Object.hasOwn(b, key) || !sameValue(a[key], b[key])) return false;
  }
  return true;
}

// Only the operation being acknowledged changes. Preserve immutable records and
// attachment references so IndexedDB can skip them in the same transaction.
function editingOperation(state, id) {
  return { ...state, outbox: state.outbox.map(op => op.id === id ? { ...op } : op) };
}

export class SyncEngine {
  constructor(state, persist, rpc) {
    this.state = state;
    this.persist = persist;
    this.rpc = rpc;
    this.todosDisabled = false;
  }
  async commit(next, options) { await this.persist(next, options); this.state = next; }
  async run({ onlyOperationID } = {}) {
    const identity = await this.rpc('hello');
    if (identity.workspaceID !== this.state.pairing.workspaceID) throw new Error('Mac 工作区已变化，请检查配对信息。');
    const generation = identity.generation;
    if (this.state.syncGeneration && !generation) throw new Error('请升级 Mac 同步服务后再同步。');
    if (generation && generation !== this.state.syncGeneration) {
      const next = { ...this.state };
      const wasRestored = Boolean(next.syncGeneration) || generation !== 'initial';
      if (wasRestored) {
        // Persist invalidation together with the generation, even if this pull
        // fails or the app closes before the first article is downloaded.
        for (const kind of collections) {
          const pending = new Set(next.outbox.filter(op => op.kind === kind).map(op => op.key));
          next[kind] = next[kind].map(item => pending.has(keyOf(kind, item))
            ? item : { ...item, needsRefresh: true });
        }
        next.outbox = next.outbox.map(({ transferError, ...op }) => ({ ...op, error: restored }));
      }
      next.syncGeneration = generation;
      await this.commit(next, { clearAttachments: wasRestored });
    }
    const supportsContentPrivacy = identity.supportsContentPrivacy === true;
    const context = {
      ...(generation ? { generation } : {}),
      ...(supportsContentPrivacy ? { includePrivate: true } : {}),
    };
    // Flush each operation and durably acknowledge it before sending the next.
    for (const original of [...this.state.outbox]) {
      if (original.error || (onlyOperationID && original.id !== onlyOperationID)) continue;
      let next = editingOperation(this.state, original.id);
      let upgrade;
      const local = this.state[original.kind].find(item => keyOf(original.kind, item) === original.key);
      // Earlier clients could queue an edit from an invalidated cache.
      // Keep the local preview for manual reconciliation, never push it blindly.
      if (local?.needsRefresh && !original.method.endsWith('.create')) {
        const stale = next.outbox.find(op => op.id === original.id);
        stale.error = restored;
        delete stale.transferError;
        await this.commit(next);
        continue;
      }
      if (original.kind === 'articles' && identity.supportsInlineArticleImages !== true && inlineArticleIDs(original.params.body).size) {
        upgrade = '请升级 Mac 版 LeonBook，再同步含正文插图的文章。';
      } else if (original.method === 'articles.create' && original.params.destinationFolder && identity.supportsArticleDestination !== true) {
        upgrade = destinationUpgrade;
      } else if (!supportsContentPrivacy && (isPrivateRecord(local) || original.baseFields?.isPrivate || Object.hasOwn(original.params, 'isPrivate'))) {
        upgrade = '请升级 Mac 版 LeonBook，再同步私密内容。';
      }
      if (upgrade) {
        if (original.transferError !== upgrade) {
          next.outbox.find(op => op.id === original.id).transferError = upgrade;
          await this.commit(next);
        }
        continue;
      }
      next.outbox.find(op => op.id === original.id).attempted = true;
      await this.commit(next);
      let response;
      try {
        response = await this.rpc('push', {
          ...context, ...(generation ? { compact: true } : {}),
          id: original.id, method: original.method, params: original.params,
          ...(original.files?.length ? { files: original.files } : {}),
        });
      } catch (error) {
        next = editingOperation(this.state, original.id);
        next.outbox.find(op => op.id === original.id).transferError = error.message || '发送中断，请重试。';
        await this.commit(next);
        throw error;
      }
      next = editingOperation(this.state, original.id);
      if (response.error) {
        const rejected = next.outbox.find(op => op.id === original.id);
        rejected.error = response.error;
        delete rejected.transferError;
      } else {
        if (!response.result || typeof keyOf(original.kind, response.result) !== 'string') throw new Error('Mac 返回了无效的保存结果。');
        let record = response.result;
        if (response.receipt && original.kind === 'articles') {
          const { uploadedAttachments, ...receipt } = record;
          const local = next.articles.find(item => item.slug === original.key);
          record = { ...local, ...receipt, needsRefresh: true };
          delete record.remoteIsPrivate;
          if (uploadedAttachments?.length) {
            const media = new Map([...(local?.media ?? []), ...uploadedAttachments].map(item => [item.url, item]));
            record.media = [...media.values()];
            const paths = new Map((original.files ?? []).flatMap((file, index) =>
              uploadedAttachments[index]?.url ? [[file.id, uploadedAttachments[index].url]] : []));
            if (typeof record.body === 'string') record.body = replaceInlineArticleImages(record.body, paths);
          }
        }
        next.outbox = next.outbox.filter(op => op.id !== original.id);
        next[original.kind] = [record, ...next[original.kind].filter(item =>
          keyOf(original.kind, item) !== original.key &&
          keyOf(original.kind, item) !== keyOf(original.kind, record))];
      }
      await this.commit(next);
    }
    // Commit each complete collection independently. Never replace a cache with a partial scan.
    const failures = [];
    for (const kind of collections) {
      let records;
      try {
        try { records = await this.pullCollection(kind, context); }
        catch (error) {
          if (error.code !== 'snapshot_changed') throw error;
          records = await this.pullCollection(kind, context);
        }
      } catch (error) {
        if (kind === 'todos' && error.code === 'module_disabled') this.todosDisabled = true;
        else failures.push(`${collectionLabels[kind]}：${error.message}`);
        if (error.code === 'workspace_restored') break;
        continue;
      }
      const pending = new Set(this.state.outbox.filter(op => op.kind === kind).map(op => op.key));
      const remotePrivacy = new Map(records.map(item => [keyOf(kind, item), item.isPrivate === true]));
      const previews = this.state[kind].filter(item => pending.has(keyOf(kind, item))).map(item => {
        const isPrivate = remotePrivacy.get(keyOf(kind, item));
        return isPrivate !== undefined && isPrivate !== (item.remoteIsPrivate === true)
          ? { ...item, remoteIsPrivate: isPrivate } : item;
      });
      const existing = new Map(this.state[kind].map(item => [keyOf(kind, item), item]));
      const merged = [...previews];
      for (const item of records) {
        const key = keyOf(kind, item);
        if (pending.has(key)) continue;
        const old = existing.get(key);
        merged.push(sameValue(old, item) ? old : item);
      }
      let nextFolders = this.state.articleFolders;
      let foldersUpdated = false;
      if (kind === 'articles' && identity.supportsArticleFolders) {
        try {
          const response = await this.rpc('read', { ...context, method: 'articles.folders', params: {} });
          if (response.error) throw readError(response.error);
          if (!Array.isArray(response.result) || response.result.some(path => typeof path !== 'string')) {
            throw new Error('Mac 返回的目录格式有误。');
          }
          nextFolders = response.result;
          foldersUpdated = !sameValue(this.state.articleFolders, nextFolders);
        } catch (error) {
          if (error.code !== 'method_not_found') failures.push(`文章目录：${error.message}`);
          if (error.code === 'workspace_restored') break;
        }
      }
      const unchanged = merged.length === this.state[kind].length && merged.every((item, i) => item === this.state[kind][i]);
      if (unchanged && !foldersUpdated) continue;
      const next = { ...this.state, [kind]: merged, ...(foldersUpdated ? { articleFolders: nextFolders } : {}) };
      await this.commit(next);
    }
    if (failures.length) throw new Error(failures.join('；'));
    await this.commit({ ...this.state, lastSync: new Date().toISOString(), lastSyncError: null, lastSyncErrorCode: null });
    return this.state;
  }
  async pullCollection(kind, context) {
    const method = `${kind}.list`;
    const checked = Boolean(context.generation);
    if (kind === 'todos' && !checked) {
      const response = await this.rpc('read', { method, params: {} });
      if (response.error) throw readError(response.error);
      if (!Array.isArray(response.result)) throw new Error('待办数据格式有误。');
      return response.result;
    }
    const summaries = new Map();
    let offset = 0;
    let limit = 100;
    let snapshot = '';
    let total;
    for (;;) {
      const params = { offset, limit, ...(checked ? { snapshot } : {}) };
      const response = await this.rpc('read', { ...context, method, params });
      if (response.error?.code === 'response_too_large' && limit > 1) {
        limit = Math.floor(limit / 2);
        continue;
      }
      if (response.error) throw readError(response.error);
      const page = response.result;
      if (!Array.isArray(page?.items) || (page.hasMore && !page.items.length) ||
          (checked && (typeof page.snapshot !== 'string' || !page.snapshot || !Number.isSafeInteger(page.total)))) {
        throw new Error('Mac 分页结果有误，请重试。');
      }
      if ((snapshot && snapshot !== page.snapshot) || (total !== undefined && total !== page.total)) {
        throw readError(snapshotChanged);
      }
      snapshot = page.snapshot ?? '';
      total = page.total;
      for (const item of page.items) {
        const key = keyOf(kind, item);
        if (typeof key !== 'string') throw new Error('Mac 返回了无效的资料编号。');
        if (summaries.has(key)) throw readError(snapshotChanged);
        summaries.set(key, item);
      }
      offset += page.items.length;
      if (!page.hasMore) {
        if (total !== undefined && offset !== total) throw readError(snapshotChanged);
        break;
      }
    }
    if (kind === 'todos') return [...summaries.values()];

    const records = [];
    const cached = new Map(this.state[kind].map(item => [keyOf(kind, item), item]));
    const pending = new Set(this.state.outbox.filter(op => op.kind === kind).map(op => op.key));
    // Recheck missing cached keys before treating them as remote deletions.
    for (const key of new Set([...summaries.keys(), ...cached.keys()])) {
      const summary = summaries.get(key);
      if (pending.has(key)) {
        if (summary) records.push(summary);
        continue;
      }
      const old = cached.get(key);
      if (summary && kind === 'moments') records.push(summary);
      else if (summary && old && !old.needsRefresh && old.updatedAt === summary.updatedAt && typeof old.body === 'string') {
        records.push({ ...old, ...summary });
      } else {
        const item = await readRecord(this.rpc, kind, key, context);
        if (checked && summary && item?.updatedAt !== summary.updatedAt) throw readError(snapshotChanged);
        if (item) records.push(item);
      }
    }
    return records;
  }
}
