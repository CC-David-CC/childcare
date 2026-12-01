/** Attachments belong to the open WebOS project. */
import { newId } from './core/ids.js';

const MAX_EDGE = 1920;
const THUMB_EDGE = 480;
const MAX_BYTES = 25 * 1024 * 1024;
let memory = new Map(); // mounted register: path -> Blob
const urlCache = new Map(); // path -> object URL, least recently used first
const MAX_URLS = 400; // each object URL keeps its file in memory
const inflight = new Map(); // path -> Promise<url>

export function isImage(type) {
  return /^image\/(png|jpe?g|webp|gif|avif|svg\+xml)$/i.test(type || '');
}

async function drawScaled(bmp, edge, type, quality) {
  const scale = Math.min(1, edge / Math.max(bmp.width, bmp.height));
  const w = Math.max(1, Math.round(bmp.width * scale));
  const h = Math.max(1, Math.round(bmp.height * scale));
  const canvas = typeof OffscreenCanvas === 'function' ? new OffscreenCanvas(w, h) : Object.assign(document.createElement('canvas'), { width: w, height: h });
  const ctx = canvas.getContext('2d');
  ctx.drawImage(bmp, 0, 0, w, h);
  const blob = canvas.convertToBlob ? await canvas.convertToBlob({ type, quality }) : await new Promise((r) => canvas.toBlob(r, type, quality));
  return { blob, w, h };
}

/** Resize a photo and make its thumbnail. Non-photos pass through. */
export async function preparePhoto(file, preserveOriginal = false) {
  if (!/^image\/(png|jpe?g|webp|heic|heif|avif)$/i.test(file.type) || typeof createImageBitmap !== 'function') return { blob: file };
  try {
    const bmp = await createImageBitmap(file, { imageOrientation: 'from-image' });
    if (preserveOriginal) {
      try {
        const thumb = Math.max(bmp.width, bmp.height) > THUMB_EDGE || !isImage(file.type)
          ? await drawScaled(bmp, THUMB_EDGE, 'image/jpeg', 0.78) : null;
        return { blob: file, thumb: thumb?.blob || null, w: bmp.width, h: bmp.height };
      } finally { bmp.close?.(); }
    }
    const type = file.type === 'image/png' ? 'image/png' : 'image/jpeg';
    const big = Math.max(bmp.width, bmp.height) > MAX_EDGE || file.size > 1.5 * 1024 * 1024 || !/png|jpe?g|webp/i.test(file.type) ? await drawScaled(bmp, MAX_EDGE, type, 0.85) : { blob: file, w: bmp.width, h: bmp.height };
    const thumb = Math.max(bmp.width, bmp.height) > THUMB_EDGE ? await drawScaled(bmp, THUMB_EDGE, 'image/jpeg', 0.78) : null;
    bmp.close?.();
    // HEIC and HEIF only display in Safari, so they are converted even when
    // the JPEG comes out larger.
    const blob = big.blob && (big.blob.size < file.size || !isImage(file.type)) ? big.blob : file;
    return { blob, thumb: thumb?.blob || null, w: big.w, h: big.h };
  } catch {
    return { blob: file };
  }
}

function safeName(name) {
  return String(name || 'file').replace(/[^\w.\- ]+/g, '_').replace(/\.{2,}/g, '.').replace(/^[.\s]+/, '').slice(-80) || 'file';
}

export function currentProjectFiles() {
  return memory;
}

/**
 * Upload one File under area/owner. Resolves the attachment reference.
 * area: 'media' (activity photos; owner = month), 'students', 'messages', 'staff', 'school'.
 */
export async function saveFile(file, { area, owner, files = memory, preserveOriginal = false }) {
  if (file.size > MAX_BYTES) throw new Error(`${file.name} is larger than 25 MB.`);
  const { blob, thumb, w, h } = await preparePhoto(file, preserveOriginal);
  const id = newId();
  // A photo converted to JPEG gets a name that says so.
  const name = blob !== file && blob.type === 'image/jpeg' && !/\.jpe?g$/i.test(file.name) ? `${String(file.name || 'photo').replace(/\.[^.]*$/, '')}.jpg` : file.name;
  const base = safeName(name);
  const path = `${area}/${owner}/${id}-${base}`;
  const thumbPath = thumb ? `${area}/${owner}/${id}-t.jpg` : null;
  files.set(path, blob);
  if (thumb) files.set(thumbPath, thumb);
  const type = blob.type || file.type || 'application/octet-stream';
  if (files === memory) {
    remember(path, blob);
    if (thumb) remember(thumbPath, thumb);
  }
  return clean({ id, name, type, size: blob.size, path, thumb: thumbPath, thumbSize:thumb?.size, w, h });
}

function clean(o) {
  return Object.fromEntries(Object.entries(o).filter(([, v]) => v !== null && v !== undefined));
}

function remember(path, blob) {
  if (!urlCache.has(path)) cacheUrl(path, URL.createObjectURL(blob));
}

/** Keep an object URL, releasing the least recently used beyond the cap. */
function cacheUrl(path, url) {
  urlCache.delete(path);
  urlCache.set(path, url);
  for (const [p, u] of urlCache) {
    if (urlCache.size <= MAX_URLS) break;
    urlCache.delete(p);
    URL.revokeObjectURL(u); // images already showing it stay on screen
  }
}

/**
 * Object URL for an attachment (or its thumbnail with { thumb: true }).
 * `ref` and `id` name the record that shows the file; families need them so
 * the school server can check they may see it.
 */
export function fileUrl(att, { thumb = false } = {}) {
  const path = thumb && att.thumb ? att.thumb : att.path;
  if (urlCache.has(path)) {
    const url = urlCache.get(path);
    cacheUrl(path, url);
    return Promise.resolve(url);
  }
  if (inflight.has(path)) return inflight.get(path);
  const p = (async () => {
    let blob = memory.get(path);
    if (!blob) throw new Error('File not available in the open project.');
    const type = path === att.thumb ? 'image/jpeg' : att.type;
    if (type && blob.type !== type) blob = new Blob([blob], { type });
    const url = URL.createObjectURL(blob);
    cacheUrl(path, url);
    return url;
  })();
  inflight.set(path, p);
  p.finally(() => { if (inflight.get(path) === p) inflight.delete(path); }).catch(() => {});
  return p;
}

export async function deleteFile(att, files = memory) {
  for (const path of [att.path, att.thumb].filter(Boolean)) {
    files.delete(path);
    if (files !== memory) continue;
    const url = urlCache.get(path);
    if (url) URL.revokeObjectURL(url);
    urlCache.delete(path);

  }
}

export async function clearFileCache() {
  replaceProjectFiles(new Map());
}

/** Demo files are generated in the browser and kept in memory. */
export function putDemoFile(path, blob) {
  memory.set(path, blob);
}

export function formatBytes(n) {
  if (!n) return '0 B';
  const u = ['B', 'KB', 'MB', 'GB'];
  const i = Math.min(u.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return `${(n / 1024 ** i).toFixed(i ? 1 : 0)} ${u[i]}`;
}

export function replaceProjectFiles(files) {
  for(const url of urlCache.values()) URL.revokeObjectURL(url);
  urlCache.clear();
  inflight.clear();
  memory = files;
}
export function projectFile(path, files = memory) { return files.get(path); }
