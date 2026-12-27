import { attachmentLimit, supportsMomentUpload, uploadBatchLimit, uploadFileCount } from '../shared/attachments.js';
import { articleSourcePath, defaultArticleFolder, validArticleDestination } from '../shared/article-placement.js';
import { hasConflict, isPrivateRecord, keyOf, lookup, queueEdit, resolveEdit, revision, versions } from './sync.js';

const now = () => new Date().toISOString();

export function uuid() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  const hex = [...bytes].map(byte => byte.toString(16).padStart(2, '0')).join('');
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-');
}

export function validateUploadSelection(kind, original, files) {
  const existing = kind === 'moments' ? original?.images?.length ?? 0 : 0;
  if (existing + files.length > uploadFileCount) throw new Error('一次最多添加 9 个附件，微博以已有和新增的总数计。');
  let size = 0;
  for (const file of files) {
    if (kind === 'moments' && !supportsMomentUpload(file.name)) throw new Error('微博可添加常见图片、MP3 和 MP4。');
    if (new TextEncoder().encode(file.name).length > 250) throw new Error('附件文件名太长，请缩短后重新选择。');
    if (file.blob.size < 1 || file.blob.size > attachmentLimit) throw new Error('单个附件须大于 0 字节且最多 32 MiB。');
    size += file.blob.size;
  }
  if (size > uploadBatchLimit) throw new Error('一次最多上传 64 MiB，请分批添加。');
  return size;
}

// Only a definite rejection can receive a new operation ID. Preserve its base
// revision so a concurrent Mac edit is still checked on the next sync.
export function retryRejectedEdit(state, operation) {
  const next = { ...state, outbox: state.outbox.map(op =>
    op.id === operation.id ? { ...op, params: { ...op.params } } : op) };
  const retry = next.outbox.find(op => op.id === operation.id);
  if (!retry?.error || hasConflict(retry) || retry.error.code === 'write_unknown') {
    throw new Error('请重新打开这条修改，核对同步状态。');
  }
  next[retry.kind] = state[retry.kind].map(item =>
    keyOf(retry.kind, item) === retry.key ? { ...item } : item);
  const record = next[retry.kind].find(item => keyOf(retry.kind, item) === retry.key);
  if (!record) throw new Error('手机上已没有这条记录。');
  retry.id = uuid();
  if (retry.method === 'articles.create') {
    retry.key = 'mobile-' + retry.id;
    retry.params.slug = record.slug = retry.key;
    record.sourceRelativePath = articleSourcePath(retry.params.destinationFolder ?? defaultArticleFolder, retry.key);
  }
  retry.attempted = false;
  delete retry.error;
  delete retry.transferError;
  return { state: next, record };
}

export function copyFields(kind, local, latest) {
  const fields = editableFields(kind, local);
  if (kind !== 'todos') fields.isPrivate = isPrivateRecord(local) || isPrivateRecord(latest);
  if (kind !== 'moments') fields.title += '（手机副本）';
  return fields;
}

function requireFreshRecord(state, kind, original) {
  if (!original) return;
  const key = keyOf(kind, original);
  if (original.needsRefresh || state[kind].some(item => keyOf(kind, item) === key && item.needsRefresh)) {
    throw new Error('内容尚未刷新，请先完成同步再编辑。');
  }
}

export function saveEditor(state, kind, original, fields, files, { articleDestination, retryOperation } = {}) {
  if (retryOperation) {
    const retry = retryRejectedEdit(state, retryOperation);
    state = retry.state;
    original = retry.record;
  }
  requireFreshRecord(state, kind, original);
  const creating = !original;
  const operationID = uuid();
  const key = creating ? (kind === 'articles' ? `mobile-${operationID}` : `local-${operationID}`) : keyOf(kind, original);
  const identity = lookup(kind, key);
  const pending = state.outbox.find(op => op.kind === kind && op.key === key);
  const previousFiles = pending?.files ?? [];
  const selected = files ?? previousFiles;
  if (files && kind !== 'todos') {
    let pendingBytes = validateUploadSelection(kind, original, selected);
    for (const op of state.outbox) {
      if (op.id !== pending?.id) for (const file of op.files ?? []) pendingBytes += file.blob.size;
    }
    if (pendingBytes > 128 * 1024 * 1024) throw new Error('手机已有 128 MiB 待上传附件，请先同步一部分。');
  }
  const isCreate = creating || pending?.method === `${kind}.create`;
  const choosesFolder = kind === 'articles' && isCreate && articleDestination !== undefined;
  if (choosesFolder && !validArticleDestination(articleDestination)) throw new Error('请选择有效的文章目录。');
  const base = isCreate
    ? (kind === 'articles' ? identity : {})
    : { ...identity, [versions[kind]]: revision(kind, original) };
  const patch = {};
  const previous = editableFields(kind, original);
  for (const [field, value] of Object.entries(fields)) {
    if (field === 'isPrivate' && creating && value !== true) continue;
    if (field !== 'format' && (creating || previous[field] !== value)) patch[field] = value;
  }
  if (kind === 'articles' && (Object.hasOwn(patch, 'body') || previous.format !== fields.format)) {
    patch.body = fields.body;
    patch.format = fields.format;
  }
  const filesChanged = selected.length !== previousFiles.length || selected.some((file, index) => file.id !== previousFiles[index]?.id);
  const folderChanged = choosesFolder && articleDestination !== (pending?.params.destinationFolder ?? defaultArticleFolder);
  if (!Object.keys(patch).length && !filesChanged && !folderChanged) return state;
  if (pending?.attempted || pending?.error) throw new Error('这条内容有待确认的同步，请先同步或处理冲突。');
  const params = { ...pending?.params, ...base, ...patch };
  if (isCreate && params.isPrivate === false) delete params.isPrivate;
  if (choosesFolder) {
    if (articleDestination === defaultArticleFolder) delete params.destinationFolder;
    else params.destinationFolder = articleDestination;
  }
  const baseFields = { ...pending?.baseFields };
  if (!isCreate) {
    for (const field of Object.keys(patch)) {
      // A queue saved by older versions may have no baseline for a field that
      // was already edited. Keep that field until it can be reviewed.
      if (!Object.hasOwn(pending?.params ?? {}, field)) baseFields[field] = previous[field];
    }
    for (const field of Object.keys(baseFields)) {
      if (field === 'body' || field === 'format') continue;
      if (params[field] === baseFields[field]) delete params[field];
    }
    if (Object.hasOwn(baseFields, 'body') && Object.hasOwn(baseFields, 'format') &&
        params.body === baseFields.body && params.format === baseFields.format) {
      delete params.body;
      delete params.format;
    }
  }
  const preview = {
    ...(kind === 'articles' ? { status: 'draft' } : {}),
    ...(kind === 'moments' ? { createdAt: now() } : {}),
    updatedAt: now(), ...original, ...identity, ...fields,
  };
  if (!isCreate && original.isPrivate && (!pending || pending.baseFields?.isPrivate)) preview.remoteIsPrivate = true;
  if (choosesFolder) preview.sourceRelativePath = articleSourcePath(articleDestination, key);
  if (!isCreate && !selected.length && pending?.method === `${kind}.update` &&
      Object.keys(params).every(field => Object.hasOwn(base, field))) {
    return resolveEdit(state, pending, preview);
  }
  if (new TextEncoder().encode(JSON.stringify(params)).length > 3 * 1024 * 1024) {
    throw new Error('内容太长，无法通过手机同步。请缩短内容或在 Mac 上编辑。');
  }
  return queueEdit(state, kind, key, `${kind}.${isCreate ? 'create' : 'update'}`,
    params, preview, () => operationID, { files, baseFields });
}

export function canChangeTodoCompletion(operation) {
  if (!operation) return true;
  return operation.method === 'todos.complete' && !operation.attempted && !operation.error &&
    (operation.params.completed === true || Boolean(operation.baseFields?.completedAt));
}

export function completeTodo(state, todo, completedAt) {
  requireFreshRecord(state, 'todos', todo);
  const pending = state.outbox.find(op => op.kind === 'todos' && op.key === todo.id);
  if (pending?.method === 'todos.complete') {
    if (!canChangeTodoCompletion(pending)) throw new Error('请先同步这条状态修改。');
    if (pending.params.completed === Boolean(completedAt)) return state;
    return resolveEdit(state, pending, { ...todo, completedAt: pending.baseFields?.completedAt ?? null });
  }
  return queueEdit(state, 'todos', todo.id, 'todos.complete', {
    id: todo.id, expectedRevision: todo.revision, completed: Boolean(completedAt),
  }, { ...todo, completedAt }, uuid, { baseFields: { completedAt: todo.completedAt ?? null } });
}

export function mergeEditorFields(kind, remote, operation) {
  const fields = editableFields(kind, remote);
  const { params } = operation;
  // The outbox already records exactly which fields the phone intended to write.
  for (const key of Object.keys(fields)) {
    if (key !== 'format' && Object.hasOwn(params, key)) fields[key] = params[key];
  }
  if (kind === 'articles' && Object.hasOwn(params, 'body')) {
    const body = editableFields(kind, { body: params.body, format: params.format });
    fields.body = body.body;
    fields.format = body.format;
  }
  return fields;
}

export function editableFields(kind, item) {
  item ??= {};
  if (kind === 'articles') {
    const body = item.body ?? '';
    const wrapped = /^<article data-leon-format="html-v1">((?:<p>[^<>]*<\/p>)+)<\/article>$/.exec(body);
    if (!item.format && wrapped) {
      const entities = { '&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"' };
      const paragraphs = Array.from(wrapped[1].matchAll(/<p>([^<>]*)<\/p>/g), match => match[1]);
      if (paragraphs.every(text => !/&(?!(?:amp|lt|gt|quot);)/.test(text))) {
        const plain = paragraphs.map(text => text.replace(/&(?:amp|lt|gt|quot);/g, entity => entities[entity])).join('\n');
        return { title: item.title ?? '', body: plain, format: 'text', isPrivate: item.isPrivate === true };
      }
    }
    return { title: item.title ?? '', body, format: item.format ?? (/^\s*</.test(body) ? 'html' : 'text'), isPrivate: item.isPrivate === true };
  }
  if (kind === 'moments') return { text: item.text ?? '', isPrivate: item.isPrivate === true };
  return { title: item.title ?? '', notes: item.notes ?? '', priority: item.priority ?? 1, dueDay: item.dueDay ?? null };
}
