import { minutesPresent, statusOf } from './attendance.js';
import { invoiceTotal } from './billing.js';
import { localClock } from './dates.js';
import { newId } from './ids.js';

function centerDetails({ name, zone }) {
  if (typeof name !== 'string' || !name.trim() || name.trim().length > 80) {
    throw new Error('Enter a center name of up to 80 characters.');
  }
  if (typeof zone !== 'string' || (zone !== 'UTC' && !/^[a-z_]+(?:\/[a-z0-9_+.-]+)+$/i.test(zone))) {
    throw new Error('Enter an IANA time zone such as America/Los_Angeles or Asia/Tokyo.');
  }
  try { localClock(zone); }
  catch { throw new Error('That time zone is not recognized.'); }
  return { name: name.trim(), zone };
}

export function availableCenterProfile(centers, current, fields) {
  const profile = centerDetails({ ...fields, zone: current?.profile?.zone ?? fields.zone });
  if (centers.some((center) => center !== current && center.profile?.name.toLowerCase() === profile.name.toLowerCase())) {
    throw new Error('A center with that name already exists.');
  }
  return { id: current?.profile?.id ?? newId(), ...profile };
}

export function centerDocuments(doc) {
  if (!doc) return [{ profile: null, document: null }];
  const nested = doc.centers === undefined ? [] : doc.centers;
  if (!Array.isArray(nested) || (nested.length && !doc.center)) throw new Error('Invalid Childcare center list.');
  const ids = new Set();
  const names = new Set();
  function readProfile(value) {
    if (!value || typeof value.id !== 'string' || !value.id || ids.has(value.id)) {
      throw new Error('A center identifier is missing or duplicated.');
    }
    const profile = centerDetails(value);
    const name = profile.name.toLowerCase();
    if (names.has(name)) throw new Error('A center name is duplicated.');
    names.add(name);
    ids.add(value.id);
    return { id: value.id, ...profile };
  }
  return [
    { profile: doc.center === undefined ? null : readProfile(doc.center), document: doc },
    ...nested.map((entry) => {
      const profile = readProfile(entry?.center);
      if (!entry.document || entry.document.centers !== undefined || entry.document.center !== undefined) {
        throw new Error('Invalid nested Childcare register.');
      }
      return { profile, document: entry.document };
    }),
  ];
}

export function centerSummary(profile, collections, currency, { from, to }, now = new Date()) {
  const within = (date) => date && date >= from && date <= to;
  let daysPresent = 0, minutes = 0, unfinished = 0;
  for (const [name, records] of Object.entries(collections)) {
    if (!name.startsWith('attendance:') || !within(name.slice('attendance:'.length))) continue;
    for (const record of records) {
      if (!record.studentId || !record.events?.some(({ type }) => type === 'in')) continue;
      daysPresent++;
      minutes += minutesPresent(record);
      if (statusOf(record) === 'in') unfinished++;
    }
  }

  let billed = 0, collected = 0, credits = 0, balance = 0;
  for (const invoice of collections.invoices ?? []) {
    if (invoice.status === 'void' || !invoice.issueDate || invoice.issueDate > to) continue;
    const amount = invoiceTotal(invoice);
    if (within(invoice.issueDate)) billed += amount;
    balance += amount;
  }
  for (const payment of collections.payments ?? []) {
    if (!payment.date || payment.date > to) continue;
    const amount = Number(payment.amountCents) || 0;
    if (within(payment.date)) {
      if (payment.kind === 'credit') credits += amount;
      else collected += amount;
    }
    balance -= amount;
  }
  return {
    name: profile?.name ?? 'Default register',
    zone: profile?.zone ?? Intl.DateTimeFormat().resolvedOptions().timeZone,
    localDate: localClock(profile?.zone, now).day,
    enrolled: (collections.students ?? []).filter(({ status }) => status === 'active').length,
    daysPresent, minutes, unfinished, currency, billed, collected, credits, balance,
  };
}
