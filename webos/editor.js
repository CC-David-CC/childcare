import '../src/styles/tokens.css';
import '../src/styles/base.css';
import '../src/styles/components.css';
import '../src/styles/shell.css';
import '../src/styles/views.css';
import '../src/styles/chart.css';
import '../src/styles/print.css';
import { app } from '../src/app.js';
import { createMemoryBackend } from '../src/core/backend.js';
import { availableCenterProfile, centerDocuments, centerSummary } from '../src/core/centers.js';
import { isValidName } from '../src/core/keys.js';
import { setMoneyDefaults } from '../src/core/money.js';
import { CURRENCIES } from '../src/core/settings.js';
import { createStore } from '../src/core/store.js';
import { replaceProjectFiles, projectFile } from '../src/files.js';
import { centerTools } from '../src/ui/centers.js';
import { buildShell } from '../src/ui/shell.js';
import { initTheme } from '../src/ui/theme.js';
import { startViews } from '../src/ui/viewhost.js';

function refs(value, list = []) {
  if (!value || typeof value !== 'object') return list;
  if (typeof value.path === 'string' && typeof value.name === 'string') {
    list.push(value);
    if (value.thumb) list.push({ path: value.thumb, size: value.thumbSize, type: 'image/jpeg' });
  } else {
    for (const child of Object.values(value)) refs(child, list);
  }
  return list;
}

function check(doc) {
  if (doc.format !== 'childcare-backup' || !doc.settings || typeof doc.settings !== 'object' ||
      Array.isArray(doc.settings) || !doc.collections || typeof doc.collections !== 'object' ||
      Array.isArray(doc.collections)) throw new Error('Invalid Childcare register.');
  const currency = doc.settings.currency;
  if (currency !== undefined && (typeof currency !== 'string' || !/^[A-Z]{3}$/.test(currency))) {
    throw new Error('Invalid Childcare currency.');
  }
  for (const [name, records] of Object.entries(doc.collections)) {
    if (name === 'settings' || !isValidName(name) || !Array.isArray(records)) {
      throw new Error('Invalid Childcare register collection.');
    }
    const ids = new Set();
    for (const record of records) {
      if (typeof record?.id !== 'string' || !record.id || ids.has(record.id)) {
        throw new Error('A register record identifier is missing or duplicated.');
      }
      ids.add(record.id);
    }
  }
  const children = new Set((doc.collections.students ?? []).map(({ id }) => id));
  const staff = new Set((doc.collections.staff ?? []).map(({ id }) => id));
  for (const [name, records] of Object.entries(doc.collections)) {
    if (!name.startsWith('attendance:')) continue;
    for (const record of records) {
      const linked = record.kind === 'staff' ? staff.has(record.staffId) : children.has(record.studentId);
      if (!linked || !Array.isArray(record.events)) throw new Error('An attendance record has an invalid register reference.');
    }
  }
}

async function prepareCenter(profile, document) {
  let files = new Map();
  if (document) {
    check(document);
    files = window.projectAttachments.unpack(refs([document.collections, document.settings]), document.files);
  }
  const backend = createMemoryBackend(document ?? {});
  const store = createStore({ backend });
  await store.init();
  return { profile, backend, store, files };
}

async function flushedCollections({ store, backend }) {
  await store.flush();
  if (store.pendingCount()) throw new Error('Register changes are still pending.');
  return backend.projectCollections();
}

async function snapshotCenter(center) {
  const collections = await flushedCollections(center);
  const settings = structuredClone(center.store.state.settings);
  const files = await window.projectAttachments.pack(refs([collections, settings]), (path) => projectFile(path, center.files));
  return { format: 'childcare-backup', settings, collections, files };
}

window.mountJsonProject({
  app: 'childcare',
  version: 1,
  async prepare(doc, identity) {
    const centers = [];
    for (const { profile, document } of centerDocuments(doc)) centers.push(await prepareCenter(profile, document));
    let active;
    let shell;
    let views;
    let changed;
    const subscriptions = new Map();

    function switchCenter(center) {
      views?.dispose();
      shell?.dispose();
      app.env = 'webos';
      app.center = center.profile;
      app.store = center.store;
      app.user = { uuid: identity.owner, username: identity.displayName };
      replaceProjectFiles(center.files);
      if (active !== center) history.replaceState({}, '', location.pathname + location.search + '#/children');
      active = center;
      initTheme();
      setMoneyDefaults({ currency: center.store.state.settings.currency });
      if (!subscriptions.has(center)) {
        subscriptions.set(center, center.store.subscribe((names) => {
          if (active === center && names.has('settings')) setMoneyDefaults({ currency: center.store.state.settings.currency });
          if (center.store.pendingCount() && [...names].some((name) => name !== 'sync')) changed();
        }));
      }
      shell = buildShell({
        centerTools: centerTools(centers, center, { canLeave: () => views.canLeave(), switchCenter, saveCenter, report }),
      });
      document.querySelector('#app').replaceChildren(shell.root);
      views = startViews(shell.main);
    }

    async function saveCenter(existing, fields) {
      const profile = availableCenterProfile(centers, existing, fields);
      if (existing) {
        existing.profile = profile;
        changed();
        switchCenter(existing);
        return;
      }
      if (!CURRENCIES.includes(fields.currency)) throw new Error('Choose a supported currency.');
      const center = await prepareCenter(profile, null);
      center.store.saveSettings({ currency: fields.currency });
      centers.push(center);
      changed();
      switchCenter(center);
    }

    async function report(range) {
      const now = new Date();
      return Promise.all(centers.map(async (center) => {
        const collections = await flushedCollections(center);
        return centerSummary(center.profile, collections, center.store.state.settings.currency, range, now);
      }));
    }

    return {
      activate(onChange) {
        changed = onChange;
        switchCenter(centers[0]);
      },
      async snapshot() {
        const [primary, ...rest] = await Promise.all(centers.map(async (center) => ({
          center: center.profile, document: await snapshotCenter(center),
        })));
        return {
          ...primary.document,
          ...(primary.center ? { center: primary.center } : {}),
          ...(rest.length ? { centers: rest } : {}),
        };
      },
      dispose() {
        for (const unsubscribe of subscriptions.values()) unsubscribe();
        views.dispose();
        shell.dispose();
      },
    };
  },
});
