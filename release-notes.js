(() => {
  let notes=[],current=null,version=0,busy=false;
  const el=id=>document.getElementById(id);
  const dialog=()=>el('release-note-dialog');
  const status=text=>el('release-note-status').textContent=text;
  function controls() { ['ai','save','copy'].forEach(key=>el(`release-note-${key}`).disabled=busy||!current);el('release-note-history').disabled=busy;el('release-note-content').disabled=busy||!current; }
  function display(note) { current=note;el('release-note-history').value=note?.id||'';el('release-note-repository').value=note?.repository_name||'';el('release-note-content').value=note?.content||'';el('release-note-meta').textContent=note?`${note.project_name} · ${note.branch_name} → ${note.target_branch} · ${note.created_at.slice(0,16).replace('T',' ')}`:'';controls(); }
  async function generate() {
    if(!current||busy)return;const request=version,id=current.id;busy=true;controls();status('AI 正在整理本次业务变化…');
    try { const note=await save('/api/release-notes/ai',{id,revision:current.revision});if(request!==version)return;notes=notes.map(n=>n.id===id?note:n);display(note);status('AI 说明已保存，可以编辑后复制给发版负责人。'); }
    catch(error){if(request===version)status(`${error.message}。已有说明已保留，可直接编辑。`);}
    finally {if(request===version){busy=false;controls();}}
  }
  window.openReleaseNote=async(id=null,automatic=false)=> {
    const request=++version;busy=true;current=null;display(null);status('正在读取发版说明…');if(!dialog().open)dialog().showModal();
    try {const data=await api('/api/release-notes');if(request!==version)return;notes=data.notes;const select=el('release-note-history');select.replaceChildren();notes.forEach(note=>{const option=document.createElement('option');option.value=note.id;option.textContent=`${note.project_name} · ${note.branch_name} · ${note.created_at.slice(0,10)}`;select.append(option);});display(notes.find(note=>note.id===id)||notes[0]);status(current?'仓库名与本次发版内容会一起复制。':'暂无发版说明，发布到生产分支成功后会自动生成。');}
    catch(error){if(request===version)status(error.message);}
    finally {if(request===version){busy=false;controls();}}
    if(request===version&&automatic&&current)generate();
  };
  document.addEventListener('DOMContentLoaded',()=> {
    document.addEventListener('click',event=>{if(event.target.closest('[data-release-notes]'))window.openReleaseNote();});
    el('release-note-close').onclick=()=>dialog().close();dialog().addEventListener('close',()=>{version++;busy=false;});
    el('release-note-history').onchange=()=>{version++;display(notes.find(note=>note.id===el('release-note-history').value));status('仓库名与本次发版内容会一起复制。');};
    el('release-note-ai').onclick=generate;
    el('release-note-save').onclick=async()=>{
      if(!current||busy)return;const request=version;busy=true;controls();
      try {const note=await save('/api/release-notes/save',{id:current.id,revision:current.revision,content:el('release-note-content').value});if(request!==version)return;notes=notes.map(n=>n.id===note.id?note:n);display(note);status('修改已保存。');}
      catch(error){if(request===version)status(error.message);}finally{if(request===version){busy=false;controls();}}
    };
    el('release-note-copy').onclick=async()=>{if(!current)return;try {await window.copyWorkbenchText(`仓库名：${current.repository_name}\n${el('release-note-content').value.trim()}`);status('已复制发版说明。');}catch(error){status(error.message);}};
  });
})();
