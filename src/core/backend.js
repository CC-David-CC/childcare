/**
 * Storage backends. The store only talks to this interface:
 *
 *   loadMeta(metaKeys)          -> { [name]: version } for those meta items
 *   loadCollections(names)      -> { [name]: record[] }
 *   loadSettings()              -> object | null
 *   putRecords(name, records)   -> void
 *   deleteRecords(name, ids)    -> void
 *   saveSettings(settings)      -> void
 *   bumpVersions(names)         -> { [name]: version } for the meta items touched
 *   nextNumber(kind, atLeast, count) -> first of `count` reserved numbers, >= atLeast
 *
 * See keys.js for the KV layout. One item per record keeps writes small and
 * lets a collection or partition load with a single prefix query, the access
 * pattern KV is cheapest at.
 */
import { PREFIX, recordKey, recordPrefix, flattenMeta, bumpPlan } from './keys.js';

const BATCH = 100;

/** Run async jobs with a small concurrency cap (bounded concurrency). */
export async function pool(items, limit, fn) {
  const queue = items.map((it, i) => [it, i]);
  const out = new Array(items.length);
  const worker = async () => {
    while (queue.length) {
      const [it, i] = queue.shift();
      out[i] = await fn(it);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return out;
}

/**
 * In-memory backend for tests and the signed-out demo. Several stores can
 * share one instance to simulate two devices on the same account. It keeps
 * the same meta item layout as KV so tests exercise the real grouping.
 */
export function createMemoryBackend(seed = {}) {
  const data = new Map();
  let settings = seed.settings ? structuredClone(seed.settings) : null;
  const metaItems = new Map(); // metaKey -> { path: version }
  const seq = {};
  const coll = (name) => {
    if (!data.has(name)) data.set(name, new Map());
    return data.get(name);
  };
  for (const [name, records] of Object.entries(seed.collections || {})) {
    for (const r of records) coll(name).set(r.id, structuredClone(r));
  }
  // Seeded data counts as written once, as it would be in KV.
  for (const [k, paths] of Object.entries(bumpPlan(Object.keys(seed.collections || {}).filter((n) => seed.collections[n].length)))) {
    metaItems.set(k, Object.fromEntries(Object.keys(paths).map((p) => [p, 1])));
  }
  let failing = false;
  const guard = () => {
    if (failing) throw Object.assign(new Error('offline'), { code: 'network' });
  };
  const calls = [];
  return {
    kind: 'memory',
    projectCollections() {
      return Object.fromEntries([...data].map(([name,records])=>[name,structuredClone([...records.values()])]));
    },
    calls,
    setFailing(v) {
      failing = v;
    },
    peek(name) {
      return [...coll(name).values()];
    },
    async loadMeta(metaKeys) {
      guard();
      calls.push(['loadMeta', metaKeys]);
      return flattenMeta(Object.fromEntries(metaKeys.map((k) => [k, metaItems.get(k) || null])));
    },
    async loadCollections(names) {
      guard();
      calls.push(['loadCollections', names]);
      return Object.fromEntries(names.map((n) => [n, [...coll(n).values()].map((r) => structuredClone(r))]));
    },
    async loadSettings() {
      guard();
      return settings ? structuredClone(settings) : null;
    },
    async putRecords(name, records) {
      guard();
      for (const r of records) coll(name).set(r.id, structuredClone(r));
    },
    async deleteRecords(name, ids) {
      guard();
      for (const id of ids) coll(name).delete(id);
    },
    async saveSettings(s) {
      guard();
      settings = structuredClone(s);
    },
    async bumpVersions(names) {
      guard();
      const plan = bumpPlan(names);
      const out = {};
      for (const [k, paths] of Object.entries(plan)) {
        const cur = metaItems.get(k) || {};
        for (const p of Object.keys(paths)) cur[p] = (cur[p] || 0) + 1;
        metaItems.set(k, cur);
        out[k] = { ...cur };
      }
      return flattenMeta(out);
    },
    async nextNumber(kind, atLeast = 1, count = 1) {
      guard();
      const first = Math.max((seq[kind] || 0) + 1, atLeast);
      seq[kind] = first + count - 1;
      return first;
    },
  };
}
