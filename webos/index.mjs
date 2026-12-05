import {createAppProjectStore, mountBinaryStudio} from './binary-studio.mjs';
import manifest from './app.json' with {type:'json'};

const projectStore = createAppProjectStore({resource:manifest.id, name:manifest.name, maxBytes:128*1024*1024});

const pickupLabels = {completed:'Completed pickup', missed:'Missed pickup', refused:'Refused pickup'};
const pickupColumns = ['day','center','child','at','outcome','pickup','reason','recordedBy','actor','revision','source'];

function csvCell(value) {
  let text = String(value ?? '');
  if (/^(?:[\t\r\n]|\s*[=+\-@＝＋－＠])/.test(text)) text = "'"+text;
  return '"'+text.replaceAll('"','""')+'"';
}

function installPickupHistory(view, context, signal) {
  const open = document.createElement('button');
  open.type = 'button';
  open.textContent = 'Pickup decisions';
  view.element.querySelector('.binary-studio-tools').append(open);
  open.onclick = () => {
    if (view.element.querySelector('.childcare-pickup-decisions')) return;
    const dialog = document.createElement('dialog');
    dialog.className = 'childcare-pickup-decisions';
    dialog.setAttribute('aria-label', 'Pickup decisions');
    dialog.style.cssText = 'max-width:90vw;max-height:85dvh;overflow:auto';
    const title = document.createElement('h2');
    title.textContent = 'Pickup decisions';
    const day = document.createElement('input');
    day.type = 'date';
    day.value = new Date().toISOString().slice(0, 10);
    const label = document.createElement('label');
    label.append('Attendance day ', day);
    const status = document.createElement('p');
    status.setAttribute('role', 'status');
    const list = document.createElement('ul');
    const download = document.createElement('button');
    download.type = 'button';
    download.textContent = 'Download decisions';
    download.disabled = true;
    let report;
    function clearReport() {
      report = null;
      download.disabled = true;
      list.replaceChildren();
    }
    day.oninput = () => { clearReport(); status.textContent = ''; };
    download.onclick = () => {
      const opened = view.inspect();
      if (!report || opened.dirty || report.registerRevision !== opened.acceptedRevision) {
        clearReport();
        status.textContent = 'Review the accepted decisions again to download them.';
        return;
      }
      const rows = [['registerRevision', ...pickupColumns],
        ...report.decisions.map(row => [report.registerRevision, ...pickupColumns.map(column => row[column])])];
      const csv = rows.map(row => row.map(csvCell).join(',')).join('\r\n')+'\r\n';
      const url = URL.createObjectURL(new Blob([csv], {type:'text/csv;charset=utf-8'}));
      const link = document.createElement('a');
      link.href = url;
      link.download = `pickup-decisions-${report.day}.csv`;
      link.hidden = true;
      dialog.append(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 60000);
    };
    const show = document.createElement('button');
    show.type = 'button';
    show.textContent = 'Show accepted decisions';
    show.onclick = async () => {
      const opened = view.inspect();
      clearReport();
      if (opened.dirty || !(opened.project || opened.path) || !opened.acceptedRevision || !day.value) {
        status.textContent = 'Open a saved register and choose an attendance day.';
        return;
      }
      show.disabled = day.disabled = true;
      status.textContent = 'Loading accepted decisions';
      try {
        const selector = opened.project ? {project:opened.project} : {path:opened.path};
        const {decisions} = await context.files.request('pickup-status', {resource:manifest.id,
          ...selector, revision:opened.acceptedRevision, day:day.value});
        if (!dialog.open) return;
        for (const row of decisions) {
          const item = document.createElement('li');
          const actor = row.source === 'recorded' ? 'Recorded by ' : 'Imported by ';
          const outcome = pickupLabels[row.outcome ?? 'completed'];
          item.textContent = [row.center, row.child, row.at, outcome, row.pickup && 'Pickup by '+row.pickup,
            row.reason, actor+row.recordedBy, 'Revision '+row.revision].filter(Boolean).join(' · ');
          list.append(item);
        }
        report = {day:day.value, registerRevision:opened.acceptedRevision, decisions};
        download.disabled = !decisions.length;
        status.textContent = decisions.length ? decisions.length+' accepted pickup decisions' : 'No accepted pickup decisions on that day.';
      } catch (error) {
        if (dialog.open) status.textContent = error.status === 409 ? 'Reopen the current register to review its decisions.' : error.message;
      } finally { show.disabled = day.disabled = false; }
    };
    const close = document.createElement('button');
    close.type = 'button';
    close.textContent = 'Close';
    close.onclick = () => dialog.close();
    const abort = () => dialog.close();
    dialog.onclose = () => {
      signal.removeEventListener('abort', abort);
      dialog.remove();
      if (!signal.aborted) open.focus();
    };
    signal.addEventListener('abort', abort, {once:true});
    dialog.append(title, label, ' ', show, status, list, download, ' ', close);
    view.element.append(dialog);
    dialog.showModal();
  };
}

export function mount(host) {
  const view = mountBinaryStudio(host, {
    name:manifest.name, extension:manifest.extension, openExtensions:[manifest.extension],
    browserSession:true, scopedStorage:true, projectStore,
  });
  if (host.session().public.kind !== 'registered') return view;
  const controller = new AbortController();
  const dispose = view.dispose;
  view.dispose = () => { controller.abort(); dispose(); };
  view.ready.then(async () => {
    const context = await host.storage.workspaceFileContext();
    if (!context.valid() || controller.signal.aborted) return;
    installPickupHistory(view, context, controller.signal);
    const {installCommunityPrograms} = await import('./community-programs.mjs');
    installCommunityPrograms(view,context,controller.signal,host,'care');
    const { installTeamProjects } = await import('./team-projects.mjs');
    await installTeamProjects(view, context, controller.signal, manifest);
  }).catch(error => {
    if (!controller.signal.aborted && ![403, 404].includes(error.status)) console.warn('Childcare team controls unavailable.', error.message);
  });
  return view;
}
