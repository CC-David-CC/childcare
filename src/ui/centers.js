import { app } from '../app.js';
import { toCSV, downloadText } from '../core/csv.js';
import { addDays } from '../core/dates.js';
import { formatDecimalHours } from '../core/format.js';
import { formatMoney } from '../core/money.js';
import { CURRENCIES } from '../core/settings.js';
import { h } from './dom.js';
import { openDialog } from './dialog.js';

export function centerTools(centers, active, { canLeave, switchCenter, saveCenter, report }) {
  const index = String(centers.indexOf(active));
  const picker = h('select.select', { 'aria-label': 'Childcare center' },
    centers.map((center, i) => h('option', { value: String(i) }, center.profile?.name ?? 'Default register')));
  picker.value = index;
  picker.addEventListener('change', async () => {
    const target = centers[Number(picker.value)];
    picker.value = index;
    if (target && target !== active && await canLeave()) switchCenter(target);
  });
  async function chooseEditor(existing) {
    if (await canLeave()) openCenterEditor(existing, active, saveCenter);
  }
  return h('div.center-toolbar', { 'aria-label': 'Childcare centers' },
    picker,
    active.profile ? h('span.subtle.small', `${active.profile.zone} · ${active.store.state.settings.currency}`) : null,
    h('button.btn.sm', { type: 'button', onClick: () => chooseEditor(active) },
      active.profile ? 'Rename center' : 'Name center'),
    centers[0].profile
      ? h('button.btn.sm', { type: 'button', onClick: () => chooseEditor(null) }, 'Add center') : null,
    centers.length > 1
      ? h('button.btn.sm', { type: 'button', onClick: () => openCenterReport(report) }, 'Center report') : null,
  );
}

function field(label, control) {
  return h('label.center-field', h('span', label), control);
}

function openCenterEditor(existing, active, saveCenter) {
  const profile = existing?.profile;
  const name = h('input.input', { name: 'center-name', type: 'text', maxlength: 80, value: profile?.name ?? '' });
  const zone = h('input.input', {
    name: 'center-zone', type: 'text', readonly: Boolean(profile),
    value: profile?.zone ?? Intl.DateTimeFormat().resolvedOptions().timeZone,
  });
  const currentCurrency = active.store.state.settings.currency;
  const currency = h('select.select', { name: 'center-currency' },
    CURRENCIES.map((code) => h('option', { value: code }, code)));
  currency.value = CURRENCIES.includes(currentCurrency) ? currentCurrency : 'USD';
  const error = h('p.notice.warning', { role: 'alert', hidden: true });
  const save = h('button.btn.primary', { type: 'button' }, 'Save center');
  const { close } = openDialog({
    title: profile ? 'Rename center' : existing ? 'Name the default register' : 'Add center',
    body: h('div.stack', field('Center name', name), field('Time zone', zone),
      existing ? h('p.subtle', `Register currency: ${currentCurrency}.`) : field('Currency', currency),
      profile ? null : h('p.subtle', 'The center calendar and currency stay fixed after setup.'), error),
    footer: save,
  });
  save.addEventListener('click', async () => {
    save.disabled = true;
    try {
      await saveCenter(existing, { name: name.value, zone: zone.value, currency: currency.value });
      close();
    } catch (failure) {
      error.hidden = false;
      error.textContent = failure.message;
      save.disabled = false;
    }
  });
}

function openCenterReport(report) {
  const today = app.today();
  const from = h('input.input', { type: 'date', value: addDays(today, -29), 'aria-label': 'From' });
  const to = h('input.input', { type: 'date', value: today, 'aria-label': 'Until' });
  const view = h('div.center-report-table');
  const exportButton = h('button.btn.primary', { type: 'button', disabled: true }, 'Download center CSV');
  const columns = ['Center', 'Time zone', 'Local date', 'Enrolled', 'Child-days present', 'Completed hours',
    'Unfinished visits', 'Currency', 'Tuition billed', 'Payments recorded', 'Credits', 'Balance through end'];
  let rows = [];
  let version = 0;
  const values = (row, money) => [row.name, row.zone, row.localDate, row.enrolled, row.daysPresent,
    formatDecimalHours(row.minutes), row.unfinished, row.currency,
    ...[row.billed, row.collected, row.credits, row.balance].map((amount) => money(amount, row.currency))];
  async function render() {
    const request = ++version;
    exportButton.disabled = true;
    const range = { from: from.value, to: to.value };
    if (!range.from || !range.to || range.to < range.from) {
      view.textContent = 'Choose the start and end dates.';
      return;
    }
    view.textContent = 'Calculating report…';
    try {
      const next = await report(range);
      if (request !== version) return;
      rows = next;
      view.replaceChildren(h('table',
        h('thead', h('tr', columns.map((column) => h('th', { scope: 'col' }, column)))),
        h('tbody', rows.map((row) => {
          const [name, ...cells] = values(row, formatMoney);
          return h('tr', h('th', { scope: 'row' }, name), cells.map((cell) => h('td', String(cell))));
        })),
      ));
      exportButton.disabled = false;
    } catch (failure) {
      if (request === version) view.textContent = failure.message;
    }
  }
  from.addEventListener('change', render);
  to.addEventListener('change', render);
  exportButton.addEventListener('click', () => downloadText(
    `childcare-centers-${from.value}_${to.value}.csv`,
    toCSV([['From', 'Until', ...columns],
      ...rows.map((row) => [from.value, to.value, ...values(row, (amount) => (amount / 100).toFixed(2))])]),
  ));
  render();
  openDialog({
    title: 'Center report', size: 'wide',
    body: h('div.stack',
      h('p', 'Dates apply in each center’s calendar. Attendance hours use completed visits. Tuition and recorded payments stay in each center’s currency.'),
      h('div.row.gap-4', field('From', from), field('Until', to)), view),
    footer: exportButton,
  });
}
