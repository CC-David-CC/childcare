import { expect, it } from 'vitest';
import { centerDocuments, centerSummary } from '../src/core/centers.js';
import { localClock } from '../src/core/dates.js';

it('reports one local attendance and tuition book at a common instant', () => {
  const instant = new Date('2026-11-30T00:30:00Z');
  const west = { name: 'West center', zone: 'America/Los_Angeles' };
  const east = { name: 'Tokyo center', zone: 'Asia/Tokyo' };
  const dates = { from: '2026-11-29', to: '2026-11-30' };
  expect(localClock(west.zone, instant)).toEqual({ day: '2026-11-29', time: '16:30' });
  expect(localClock(east.zone, instant)).toEqual({ day: '2026-11-30', time: '09:30' });
  const westSummary = centerSummary(west, {
    students: [{ status: 'active' }, { status: 'inactive' }],
    'attendance:2026-11-29': [
      { studentId: 'a', events: [{ type: 'in', at: '08:00' }, { type: 'out', at: '16:30' }] },
      { studentId: 'b', events: [{ type: 'in', at: '12:00' }] },
      { staffId: 't', kind: 'staff', events: [{ type: 'in', at: '08:00' }] },
    ],
    invoices: [
      { issueDate: '2026-11-25', items: [{ amountCents: 10000 }] },
      { issueDate: '2026-11-29', items: [{ amountCents: 25000 }] },
      { issueDate: '2026-11-29', status: 'void', items: [{ amountCents: 9700 }] },
    ],
    payments: [
      { date: '2026-11-29', amountCents: 5000 },
      { date: '2026-11-29', kind: 'credit', amountCents: 2500 },
      { date: '2026-12-01', amountCents: 5000 },
    ],
  }, 'USD', dates, instant);
  const eastSummary = centerSummary(east, {
    invoices: [{ issueDate: '2026-11-30', items: [{ amountCents: 3400000 }] }],
  }, 'JPY', dates, instant);
  expect(westSummary).toMatchObject({ localDate: '2026-11-29', enrolled: 1, daysPresent: 2, minutes: 510,
    unfinished: 1, currency: 'USD', billed: 25000, collected: 5000, credits: 2500, balance: 27500 });
  expect(eastSummary).toMatchObject({ localDate: '2026-11-30', currency: 'JPY', billed: 3400000, balance: 3400000 });
});

it('validates nested center identity and calendar before opening', () => {
  const center = { id: 'west', name: 'West', zone: 'America/Los_Angeles' };
  expect(() => centerDocuments({ center, centers: [{ center, document: {} }] })).toThrow(/duplicated/);
  expect(() => centerDocuments({
    center,
    centers: [{ center: { id: 'east', name: 'Tokyo', zone: 'Asia/Missing' }, document: {} }],
  })).toThrow(/not recognized/);
});
