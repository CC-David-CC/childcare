import '../src/styles/tokens.css';
import '../src/styles/base.css';
import '../src/styles/components.css';
import '../src/styles/shell.css';
import '../src/styles/views.css';
import '../src/styles/chart.css';
import '../src/styles/print.css';
import {app} from '../src/app.js';
import {createStore} from '../src/core/store.js';
import {createMemoryBackend} from '../src/core/backend.js';
import {isValidName} from '../src/core/keys.js';
import {setMoneyDefaults} from '../src/core/money.js';
import {replaceProjectFiles,projectFile} from '../src/files.js';
import {buildShell} from '../src/ui/shell.js';
import {startViews} from '../src/ui/viewhost.js';
import {initTheme} from '../src/ui/theme.js';

function refs(value,list=[]){
  if(!value || typeof value!=='object')return list;
  if(typeof value.path==='string' && typeof value.name==='string'){
    list.push(value);
    if(value.thumb)list.push({path:value.thumb,size:value.thumbSize,type:'image/jpeg'});
  }else for(const child of Object.values(value))refs(child,list);
  return list;
}
function check(doc){
  const invalid=()=>{throw Error('Invalid Childcare register.');};
  if(doc.format!=='childcare-backup' || !doc.settings || typeof doc.settings!=='object' || !doc.collections || Array.isArray(doc.collections))invalid();
  const children=new Set((doc.collections.students??[]).map(s=>s.id));
  for(const [name,records] of Object.entries(doc.collections)){
    if(name==='settings' || !isValidName(name) || !Array.isArray(records))invalid();
    const ids=new Set();
    for(const r of records){
      if(typeof r?.id!=='string' || !r.id || ids.has(r.id))invalid();
      if(name.startsWith('attendance:') && r.studentId && !children.has(r.studentId))invalid();
      ids.add(r.id);
    }
  }
}
window.mountJsonProject({app:'childcare',version:1,async prepare(doc,identity){
  let files=new Map();
  if(doc){check(doc);files=window.projectAttachments.unpack(refs([doc.collections,doc.settings]),doc.files);}
  const backend=createMemoryBackend(doc||{}),store=createStore({backend});
  await store.init();
  let shell,views,unsubscribe;
  return {
    activate(changed){
      app.env='webos';app.store=store;app.user={uuid:identity.owner,username:identity.displayName};
      replaceProjectFiles(files);initTheme();setMoneyDefaults({currency:store.state.settings.currency});
      history.replaceState({},'',location.pathname+location.search+'#/children');
      shell=buildShell();document.querySelector('#app').replaceChildren(shell.root);views=startViews(shell.main);
      unsubscribe=store.subscribe(names=>{
        if(names.has('settings'))setMoneyDefaults({currency:store.state.settings.currency});
        if(store.pendingCount() && [...names].some(n=>n!=='sync'))changed();
      });
    },
    dispose(){unsubscribe();views.dispose();shell.dispose();},
    async snapshot(){
      await store.flush();if(store.pendingCount())throw Error('Register changes are still pending.');
      const collections=backend.projectCollections(),settings=structuredClone(store.state.settings);
      return {format:'childcare-backup',settings,collections,files:await window.projectAttachments.pack(refs([collections,settings]),projectFile)};
    },
  };
}});
