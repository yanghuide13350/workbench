/* Shared controls keep native fields as the source of form values and validation. */
(() => {
  const fields = new Map(); let popup = null, owner = null;
  const icon = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" aria-hidden="true"><path d="m7 10 5 5 5-5" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  const calendar = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" aria-hidden="true"><rect x="4" y="6" width="16" height="15" rx="3" stroke="currentColor" stroke-width="1.6"/><path d="M8 3v6m8-6v6M4 12h16" stroke="currentColor" stroke-width="1.6"/></svg>';
  const dateString = d => `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;
  window.positionWorkbenchPopover = (list, input) => {
    const dialog = input.closest('dialog[open]');
    if (dialog && list.parentElement !== dialog) dialog.append(list);
    const rect = input.getBoundingClientRect();
    const width = Math.min(rect.width, innerWidth - 24);
    list.style.width = `${width}px`;
    list.style.maxHeight = `${Math.min(240, Math.max(100, innerHeight - 32))}px`;
    const height = list.offsetHeight;
    list.style.left = `${Math.max(12, Math.min(rect.left, innerWidth-width-12))}px`;
    list.style.top = `${Math.max(12, rect.bottom+height+6 <= innerHeight-12 ? rect.bottom+6 : rect.top-height-6)}px`;
  };
  function close(focus = false) { if (!popup) return; const button = owner && fields.get(owner)?.button; popup.remove(); popup = null; owner = null; button?.setAttribute('aria-expanded','false'); if(focus) button?.focus(); }
  function commit(field, value) { field.value = value; field.dispatchEvent(new Event('input',{bubbles:true})); field.dispatchEvent(new Event('change',{bubbles:true})); sync(); close(true); }
  function position() {
    if(!popup || !owner) return;
    const r = fields.get(owner).button.getBoundingClientRect();
    if(!r.width || !owner.isConnected || owner.closest('dialog:not([open])')) { close(); return; }
    popup.style.width = `${owner.tagName === 'SELECT' ? Math.min(Math.max(r.width,220),innerWidth-24) : Math.min(300,innerWidth-24)}px`;
    const h = popup.offsetHeight, w = popup.offsetWidth;
    popup.style.left = `${Math.max(12, Math.min(r.left,innerWidth-w-12))}px`;
    popup.style.top = `${Math.max(12,r.bottom+h+8 < innerHeight ? r.bottom+6 : r.top-h-6)}px`;
  }
  function panel(field) {
    close(); owner = field; popup = document.createElement('div'); popup.className = 'control-popover';
    (field.closest('dialog[open]') || document.body).append(popup);
    fields.get(field).button.setAttribute('aria-expanded','true');
    popup.addEventListener('keydown',ev=> {if(ev.key==='Escape'){ev.preventDefault();ev.stopPropagation();close(true);} if(ev.key==='Tab')close();});
  }
  function openSelect(field) {
    panel(field); popup.setAttribute('role','listbox'); let options = [...field.options].filter(o=>!o.hidden); const selected = field.value;
    const list = document.createElement('div'); list.className='control-options'; popup.append(list);
    if(options.length>8) { const search=document.createElement('input');search.type='search';search.placeholder='搜索选项';search.className='control-search';search.setAttribute('aria-label','搜索选项');popup.prepend(search);search.oninput=()=>draw(search.value); }
    function draw(query='') {
      list.replaceChildren(); options.filter(o=>o.text.toLowerCase().includes(query.toLowerCase())).forEach(o=>{
        const b=document.createElement('button');b.type='button';b.className='control-option';b.setAttribute('role','option');b.setAttribute('aria-selected',String(o.value===selected));b.disabled=field.disabled||o.disabled||o.parentElement.disabled===true;b.textContent=o.text;b.title=o.text;b.onclick=()=>commit(field,o.value);list.append(b);
      });
      if(!list.children.length){const empty=document.createElement('div');empty.className='control-empty';empty.textContent='没有匹配的选项';list.append(empty);}position();
    }
    popup.addEventListener('keydown',ev=>{if(!['ArrowDown','ArrowUp','Home','End'].includes(ev.key))return;ev.preventDefault();const items=[...list.querySelectorAll('button:not(:disabled)')];if(!items.length)return;let i=items.indexOf(document.activeElement);i=ev.key==='Home'?0:ev.key==='End'?items.length-1:(i+(ev.key==='ArrowDown'?1:-1)+items.length)%items.length;items[i].focus();});
    draw(); (popup.querySelector('input') || list.querySelector('[aria-selected="true"]') || list.querySelector('button'))?.focus();
  }
  function openDate(field) {
    panel(field);popup.setAttribute('role','dialog');popup.setAttribute('aria-label',field.getAttribute('type')==='month'?'选择月份':'选择日期');
    const monthOnly=field.getAttribute('type')==='month';const initial=field.value?new Date(`${field.value.slice(0,7)}-01T12:00:00`):new Date();let year=initial.getFullYear(),month=initial.getMonth();
    function draw() {
      popup.replaceChildren();const header=document.createElement('div');header.className='control-calendar-head';
      const previous=document.createElement('button'),next=document.createElement('button'),title=document.createElement('strong');
      previous.type=next.type='button';previous.textContent='‹';next.textContent='›';previous.setAttribute('aria-label',monthOnly?'上一年':'上个月');next.setAttribute('aria-label',monthOnly?'下一年':'下个月');title.textContent=monthOnly?`${year} 年`:`${year} 年 ${month+1} 月`;
      const move=delta=>{if(monthOnly)year+=delta;else{const d=new Date(year,month+delta,1);year=d.getFullYear();month=d.getMonth();}draw();};previous.onclick=()=>move(-1);next.onclick=()=>move(1);header.append(previous,title,next);popup.append(header);
      const grid=document.createElement('div');grid.className=monthOnly?'control-month-grid':'control-date-grid';
      if(!monthOnly)['一','二','三','四','五','六','日'].forEach(text=>{const day=document.createElement('span');day.textContent=text;grid.append(day);});
      const start=(new Date(year,month,1).getDay()+6)%7;
      for(let i=0;i<(monthOnly?12:42);i++) {
        const d=monthOnly?new Date(year,i,1):new Date(year,month,i-start+1,12);const value=monthOnly?dateString(d).slice(0,7):dateString(d);const b=document.createElement('button');b.type='button';b.textContent=monthOnly?`${i+1} 月`:String(d.getDate());b.setAttribute('aria-label',value);b.setAttribute('aria-pressed',String(value===field.value));b.className='control-day';if(!monthOnly&&d.getMonth()!==month)b.classList.add('is-outside');if(value===(monthOnly?dateString(new Date()).slice(0,7):dateString(new Date())))b.classList.add('is-today');b.disabled=!!(field.min&&value<field.min||field.max&&value>field.max);b.onclick=()=>commit(field,value);grid.append(b);
      }
      popup.append(grid);const footer=document.createElement('div');footer.className='control-calendar-footer';
      const today=document.createElement('button');today.type='button';today.textContent=monthOnly?'本月':'今天';const current=monthOnly?dateString(new Date()).slice(0,7):dateString(new Date());today.disabled=!!(field.min&&current<field.min||field.max&&current>field.max);today.onclick=()=>commit(field,current);footer.append(today);
      if(!field.required){const clear=document.createElement('button');clear.type='button';clear.textContent='清除';clear.onclick=()=>commit(field,'');footer.append(clear);}popup.append(footer);position();
    }
    draw();(popup.querySelector('[aria-pressed="true"]')||popup.querySelector('.control-day:not(:disabled)'))?.focus();
  }
  function enhance() {
    document.querySelectorAll('select,input[type="date"],input[type="month"]').forEach(field=> {
      if(fields.has(field))return;const wrapper=document.createElement('span');wrapper.className='control-field';field.before(wrapper);wrapper.append(field);field.classList.add('control-native');field.tabIndex=-1;field.setAttribute('aria-hidden','true');
      const button=document.createElement('button');button.type='button';button.className='control-trigger';button.setAttribute('aria-haspopup',field.tagName==='SELECT'?'listbox':'dialog');button.setAttribute('aria-expanded','false');const text=document.createElement('span');button.append(text);button.insertAdjacentHTML('beforeend',field.tagName==='SELECT'?icon:calendar);wrapper.append(button);fields.set(field,{button,text,wrapper});
      button.onclick=()=>{if(owner===field){close(true);return;}field.tagName==='SELECT'?openSelect(field):openDate(field);};
      button.onkeydown=ev=>{if(ev.key==='ArrowDown'||ev.key==='ArrowUp'){ev.preventDefault();field.tagName==='SELECT'?openSelect(field):openDate(field);}};
      field.addEventListener('invalid',()=>button.focus());field.addEventListener('change',sync);
    });sync();
  }
  function sync() {for(const [field,{button,text,wrapper}] of fields){if(!field.isConnected){fields.delete(field);continue;}const value=field.tagName==='SELECT'?(field.selectedOptions[0]?.text||'请选择'):field.value.replaceAll('-',' / ')||'选择日期';if(text.textContent!==value)text.textContent=value;button.disabled=field.disabled;wrapper.hidden=field.hidden;button.title=value;const label=field.getAttribute('aria-label')||[...(field.labels?.[0]?.childNodes||[])].filter(n=>n.nodeType===3).map(n=>n.textContent).join('').trim()||value;button.setAttribute('aria-label',label);}}
  document.addEventListener('pointerdown',ev=>{if(popup&&!popup.contains(ev.target)&&!fields.get(owner)?.wrapper.contains(ev.target))close();},true);
  document.addEventListener('close',()=>close(),true);window.addEventListener('resize',position);document.addEventListener('scroll',position,true);
  document.addEventListener('DOMContentLoaded',()=>{enhance();new MutationObserver(enhance).observe(document.body,{childList:true,subtree:true});setInterval(sync,250);});
})();
