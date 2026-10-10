(() => {
  const stages = ['待开发', '开发中', '测试中', '待上线', '已上线'];
  const stageText = r => r.workflow_mode === 'simple' ? ({'待开发':'开发','开发中':'开发','测试中':'测试','已上线':'生产'}[r.stage] || r.stage) : r.stage;
  const importance = { '普通': 1, '重要': 2, '紧急': 3 }, importanceLabel = { '普通': '低', '重要': '中', '紧急': '高' };
  let rows = [], projects = [], editing = null, mode = 'list', releaseMonth = today().slice(0,7), selectedDate = '', selectedId = '', scope = 'active', requestId = 0, branchRequest = 0, calendarInitialized = false;
  const e = escapeHtml;
  function branchPicker(inputId, optionsId, enabled) {
    const input = $(inputId), list = $(optionsId);
    let choices = [], matches = [], active = -1;
    function close() {
      list.hidden = true; active = -1;
      input.setAttribute('aria-expanded', 'false');
      input.removeAttribute('aria-activedescendant');
    }
    function show() {
      if (!enabled()) { close(); return; }
      const query = input.value.trim().toLowerCase();
      matches = choices.filter(name => name.toLowerCase().includes(query));
      active = -1;
      list.innerHTML = matches.length ? matches.map((name, index) => `<button type="button" role="option" tabindex="-1" id="${optionsId.slice(1)}-${index}" data-branch-choice="${index}" aria-selected="false">${e(name)}</button>`).join('') : '<div class="req-branch-empty">没有匹配的本机分支</div>';
      list.scrollTop = 0; list.hidden = false;
      window.positionWorkbenchPopover?.(list, input);
      input.setAttribute('aria-expanded', 'true');
      input.removeAttribute('aria-activedescendant');
    }
    function choose(index) {
      if (!matches[index]) return;
      input.value = matches[index]; close(); input.focus();
      // Focus may reopen the list when choosing with a pointer.
      close();
    }
    const position = () => { if (!list.hidden) window.positionWorkbenchPopover?.(list, input); };
    window.addEventListener?.('resize', position);
    document.addEventListener('scroll', position, true);
    input.closest?.('dialog')?.addEventListener('close', close);
    input.addEventListener('focus', show);
    input.addEventListener('click', show);
    input.addEventListener('input', show);
    input.addEventListener('blur', close);
    list.addEventListener('pointerdown', event => event.preventDefault());
    list.addEventListener('click', event => {
      const option = event.target.closest('[data-branch-choice]');
      if (option) { event.preventDefault(); choose(Number(option.dataset.branchChoice)); }
    });
    input.addEventListener('keydown', event => {
      if (event.key === 'Escape' && !list.hidden) {
        event.preventDefault(); event.stopPropagation(); close(); return;
      }
      if (!['ArrowDown', 'ArrowUp', 'Enter'].includes(event.key)) return;
      if (event.key === 'Enter') {
        if (!list.hidden && active >= 0) { event.preventDefault(); choose(active); }
        return;
      }
      event.preventDefault(); if (list.hidden) show();
      if (list.hidden || !matches.length) return;
      active = active < 0 ? (event.key === 'ArrowDown' ? 0 : matches.length - 1)
        : (active + (event.key === 'ArrowDown' ? 1 : -1) + matches.length) % matches.length;
      const options = list.querySelectorAll('[data-branch-choice]');
      options.forEach((option, index) => option.setAttribute('aria-selected', String(index === active)));
      input.setAttribute('aria-activedescendant', options[active].id);
      options[active].scrollIntoView({block: 'nearest'});
    });
    return {close, setChoices(names) { choices = names; close(); if (document.activeElement === input) show(); }};
  }
  const inlineBranchPicker = branchPicker('#req-branch-name', '#req-branch-options', () => $('#req-branch-mode').value === 'existing');
  const linkBranchPicker = branchPicker('#req-link-name', '#req-link-options', () => $('#req-link-mode').value === 'existing');
  let planOffset = 0, formGeneration = 0;
  const days = date => RequirementPlanning.days(date,today());
  const due = r => r.stage === '已上线' ? '已完成' : days(r.release_date) < 0 ? `逾期 ${-days(r.release_date)} 天` : days(r.release_date) === 0 ? '今天上线' : `还剩 ${days(r.release_date)} 天`;
  const matching = () => rows.filter(r => (!$('#req-project-filter').value || String(r.project_id) === $('#req-project-filter').value) && `${r.title} ${r.description} ${r.branch_name} ${r.branch_explanation || ''}`.toLowerCase().includes($('#req-search').value.trim().toLowerCase()));
  const needsAttention = r => !!r.blocked || days(r.release_date)<0 || reminderDue(r) || r.branch_status==='missing';
  const scoped = () => matching().filter(r => (scope === 'completed' ? r.stage === '已上线' : r.stage !== '已上线' && (scope !== 'attention' || needsAttention(r))) && (!$('#req-priority-filter').value || r.priority === $('#req-priority-filter').value) && (!$('#req-date-filter').value || ($('#req-date-filter').value === 'today' ? days(r.release_date)<=0 : days(r.release_date)>=0 && days(r.release_date)<=7)));
  const filtered = () => scoped().filter(r => !selectedDate || r.release_date === selectedDate);
  const sorted = list => [...list].sort((a,b)=>RequirementPlanning.compare(a,b,today(),new Date(),$('#req-sort').value));
  const reminderDue = r => RequirementPlanning.reminderDue(r,new Date());
  const reminderText = r => !r.remind_at ? '未设置提醒' : r.reminder_ack_for === r.remind_at ? '提醒已处理' : `${reminderDue(r) ? '待处理提醒' : '提醒'} · ${r.remind_at.replace('T',' ')}`;

  const recoveryText = record => {
    if (!record.recover_until) return '删除后 30 天内可恢复';
    const remaining = Math.max(0, Math.ceil((new Date(record.recover_until) - Date.now()) / 86400000));
    return `剩余 ${remaining} 天可恢复 · ${record.recover_until.slice(0,10)} 到期彻底删除`;
  };
  window.loadRequirements = async (quiet = false) => {
    const id = ++requestId;
    try {
      const data = await api('/api/requirements'); if (id !== requestId) return;
      rows = data.requirements; projects = data.projects;
      const removed = data.deleted_requirements || [];
      $('#req-deleted').hidden = !removed.length;
      $('#req-deleted-list').innerHTML = removed.map(r=>`<div class="req-deleted-item"><span>${e(r.title)}<small>${e(r.project_name)}</small><small>${e(recoveryText(r))}</small></span><button type="button" data-restore-req="${r.id}">恢复</button></div>`).join(''); if(!calendarInitialized){calendarInitialized=true;const upcoming=rows.filter(r=>r.stage!=='已上线'&&r.release_date>=today()).sort((a,b)=>a.release_date.localeCompare(b.release_date));if(!rows.some(r=>r.stage!=='已上线'&&r.release_date.startsWith(releaseMonth))&&upcoming.length)releaseMonth=upcoming[0].release_date.slice(0,7);} $('#req-sync').hidden = true;
      const filter = $('#req-project-filter'), value = filter.value;
      filter.innerHTML = '<option value="">全部项目</option>' + projects.map(p => `<option value="${p.id}">${e(p.name)}</option>`).join('');
      filter.value = projects.some(p => String(p.id) === value) ? value : '';
      render(); renderHome(); if (state.view === 'branches') renderDetail();
    } catch (err) { if (id !== requestId) return; $('#req-sync').hidden=false;$('#req-sync').textContent='同步失败，稍后自动重试'; if(!rows.length)$('#req-list').innerHTML = '<div class="empty-state">需求读取失败，请刷新重试。</div>'; if(!quiet)toast(err.message, true); }
  };
  function canReleaseRequirement(r) {
    return r.stage !== '已上线' && !!r.branch_name && r.branch_status === 'present'
      && !allBranches().some(b=>b.projectId===r.project_id&&b.name===r.branch_name&&b.is_baseline);
  }
  const workflowLabel = r => { return ({submit:'提测',release:'发布到生产'}[r.workflow_actions?.[0]] || r.stage); };
  function requirementActions(r, detail = false) {
    const secondary = detail ? ' class="req-action-secondary"' : '';
    return `${r.stage !== '已上线' ? `<button type="button"${secondary} data-postpone="${r.id}" aria-label="调整期限：${e(r.title)}">调整期限</button>` : ''}${canReleaseRequirement(r) && (r.workflow_mode !== 'simple' || r.workflow_actions?.length) ? `<button type="button"${detail ? ' class="req-action-primary"' : ''} data-release-req="${r.id}" aria-label="${e(r.workflow_mode === 'simple' ? workflowLabel(r) : '发版上线')}：${e(r.title)}">${e(r.workflow_mode === 'simple' ? workflowLabel(r) : '发版上线')}</button>` : ''}${detail ? `<button type="button"${secondary} data-edit="${r.id}">编辑需求</button>` : `<button type="button" data-req="${r.id}" aria-label="查看详情：${e(r.title)}">详情</button>`}<button type="button" class="req-delete-button" data-delete-req="${r.id}" aria-label="删除需求：${e(r.title)}">删除</button>`;
  }
  function row(r) {
    const blocked = r.stage !== '已上线' && !!r.blocked;
    const risk = r.stage !== '已上线' && days(r.release_date)<0;
    const alerts = [blocked ? `<span class="req-row-alert">阻塞 · ${e(r.blocked)}</span>` : '', r.stage!=='已上线'&&r.branch_status==='missing'?'<span class="req-row-alert">关联分支未找到</span>':'', reminderDue(r) ? `<span class="req-row-reminder">上线准备提醒待处理 <button type="button" data-ack="${r.id}">已处理</button></span>` : ''].join('');
    return `<div class="req-compact-row ${risk || blocked || (r.stage!=='已上线'&&r.branch_status==='missing') ? 'has-risk' : ''}"><div class="req-row-identity"><button type="button" class="req-title-button" data-req="${r.id}">${e(r.title)}</button><small>${e(r.project_name)}</small>${alerts}</div><span class="req-row-stage">${e(stageText(r))}</span><div class="req-row-date ${risk?'req-risk':''}"><time datetime="${e(r.release_date)}">${e((r.release_date.slice(0,4)===today().slice(0,4)?r.release_date.slice(5).replace('-','月'):r.release_date.slice(0,4)+'年'+r.release_date.slice(5).replace('-','月')))}日</time>${risk || days(r.release_date)===0 ? `<small>${due(r)}</small>` : ''}</div><span class="req-row-priority priority-${importance[r.priority]}" aria-label="${importanceLabel[r.priority]}优先级">${importanceLabel[r.priority]}</span><div class="req-row-actions">${requirementActions(r)}</div></div>`;
  }
  function listMarkup(list) {
    return `<section class="req-compact-list" aria-label="需求清单"><div class="req-list-columns" aria-hidden="true"><span>需求 / 项目</span><span>阶段</span><span>计划上线</span><span title="3天内高，7天内中，超过7天低">优先级（自动）</span><span>操作</span></div>${list.map(row).join('')}</section>`;
  }
  function render() {
    const list = sorted(filtered());
    const all = matching(), active = all.filter(r => r.stage !== '已上线');
    const stats = [['进行中',active.length,'active'],['需关注',active.filter(needsAttention).length,'attention'],[all.length && all.every(r=>r.workflow_mode==='simple') ? '生产' : '已上线',all.length-active.length,'completed']];
    $('#req-metrics').innerHTML = stats.map(([label,count,key])=>`<button type="button" class="${scope===key?'active':''}" data-scope="${key}" aria-pressed="${scope===key}">${label}<span>${count}</span></button>`).join('');
    const hasFilters = selectedDate || $('#req-search').value || $('#req-project-filter').value || $('#req-date-filter').value || $('#req-priority-filter').value || $('#req-sort').value !== 'recommended';
    $('#req-view-summary').innerHTML = `<span>${list.length} 项需求${selectedDate ? ` · ${e(selectedDate)}<button data-clear-date type="button">清除日期</button>` : ''}</span>${hasFilters?'<button id="req-reset" type="button">清除筛选</button>':''}`;
    $('#req-more-filters').classList.toggle('has-filters',!!($('#req-date-filter').value || $('#req-priority-filter').value));
    $('#req-list').innerHTML = !list.length ? `<div class="req-empty"><h3>${hasFilters?'没有符合条件的需求':scope==='completed'?'暂无已上线需求':scope==='attention'?'暂无需要关注的需求':'暂无进行中的需求'}</h3>${hasFilters?'<p>调整或清除筛选条件。</p>':scope==='active'?'<button type="button" class="ghost-btn" data-new-requirement>新增需求</button>':''}</div>` : listMarkup(list);
    $('#req-board').innerHTML = (projects.every(p=>p.workflow_mode==='simple') || all.length && all.every(r=>r.workflow_mode==='simple') ? ['开发','测试','生产'] : stages).map(stage=>`<section class="req-column"><h3>${stage}<span class="req-column-count">${list.filter(r=>(r.workflow_mode==='simple' ? stageText(r) : r.stage)===stage).length}</span></h3><div class="req-cards">${list.filter(r=>(r.workflow_mode==='simple' ? stageText(r) : r.stage)===stage).map(r=>`<button class="req-card" data-req="${r.id}"><div class="req-card-meta"><span>${e(r.project_name)}</span><span>${importanceLabel[r.priority]}优先级</span></div><strong>${e(r.title)}</strong>${r.blocked?`<p class="req-risk">阻塞 · ${e(r.blocked)}</p>`:''}<div class="req-card-footer"><span>${r.release_date} 上线</span><span>${r.stage==='已上线'?'已完成':due(r)}</span></div></button>`).join('') || '<div class="req-column-empty">暂无需求</div>'}</div></section>`).join('');
    $('#req-list').hidden = mode !== 'list'; $('#req-board').hidden = mode !== 'board'; $('#req-month-view').hidden = mode !== 'calendar'; $('#req-plan').hidden = mode !== 'plan';
    const scheduling = mode === 'plan' || mode === 'calendar';
    $('#req-schedule-views').hidden = !scheduling;
    for (const [key,on] of [['list',mode==='list'],['plan',scheduling],['timeline',mode==='plan'],['calendar',mode==='calendar']]) {const tab=$(`#req-${key}-tab`);tab.classList.toggle('active',on);tab.setAttribute('aria-pressed',String(on));}
    $('#req-view-switch').value = mode === 'board' ? 'board' : 'list';
    if(mode==='plan')renderPlan(); if(mode==='calendar')renderCalendar(); renderSelected();
  }
  function calendarMarkup(full) {
    const [year,month] = releaseMonth.split('-').map(Number), offset=(new Date(year,month-1,1).getDay()+6)%7, count=new Date(year,month,0).getDate();
    const list=scoped();
    return ['一','二','三','四','五','六','日'].map(d=>`<span class="release-weekday">${d}</span>`).join('') + '<span class="req-calendar-blank" aria-hidden="true"></span>'.repeat(offset) + Array.from({length:count},(_,i)=>{
      const date=`${releaseMonth}-${String(i+1).padStart(2,'0')}`, items=sorted(list.filter(r=>r.release_date===date));
      return `<button type="button" class="${full?'req-month-day':'release-day'} ${date===today()?'is-today':''} ${items.length?'has-release':''}" data-release-date="${date}" aria-pressed="${selectedDate===date}" aria-label="${date}，${items.length}项需求"><span>${i+1}${date===today()?'<small>今天</small>':''}</span>${full ? items.slice(0,2).map(r=>`<span class="req-calendar-item priority-${importance[r.priority]}">${e(r.title)}<small>${due(r)}</small></span>`).join('')+(items.length>2?`<small>另有 ${items.length-2} 项</small>`:'') : items.length?`<small>${items.length}项</small>`:''}</button>`;
    }).join('');
  }
  function renderCalendar() {
    const dateRows=sorted(filtered());
    $('#req-month-view').innerHTML=`<div class="req-month-head"><button type="button" data-month="-1">上个月</button><strong>${releaseMonth.replace('-','年')}月</strong><button type="button" data-month="1">下个月</button><button type="button" data-current-month>本月</button></div><div class="req-month-grid">${calendarMarkup(true)}</div>${selectedDate?`<div class="req-day-heading">${selectedDate} · ${dateRows.length} 项需求</div>${dateRows.length?listMarkup(dateRows):'<p class="req-timeline-empty">这一天没有需求上线。</p>'}`:''}`;
  }
  let detailSignature = '', returnToDetail = false;
  function renderSelected() {
    const dialog=$('#req-detail-dialog');
    if(!dialog.open)return;
    const r=rows.find(r=>r.id===selectedId), target=$('#req-selected');
    if(!r){dialog.close();return;}
    const signature=JSON.stringify(r); if(signature===detailSignature)return; detailSignature=signature;
    target.innerHTML=`<small class="req-detail-project">${e(r.project_name)}</small><h2 id="req-detail-title">${e(r.title)}</h2><div class="req-detail-status"><span>${e(stageText(r))}</span><span>${importanceLabel[r.priority]}优先级</span></div>${r.workflow_mode==='simple'?`<p class="req-workflow-reason">${e(r.stage_reason)}</p>`:''}${r.blocked&&r.stage!=='已上线'?`<p class="req-detail-risk">阻塞 · ${e(r.blocked)}</p>`:''}<dl class="req-detail-dates">${r.start_date?`<div><dt>计划开始</dt><dd>${e(r.start_date)}</dd></div>`:''}<div><dt>计划上线</dt><dd>${e(r.release_date)}${r.stage!=='已上线'&&days(r.release_date)<=0?` <span class="req-risk">${due(r)}</span>`:''}</dd></div>${r.remind_at?`<div><dt>上线提醒</dt><dd>${e(reminderText(r))}${reminderDue(r)?`<button type="button" data-ack="${r.id}">已处理</button>`:''}</dd></div>`:''}</dl><div class="req-detail-actions">${requirementActions(r, true)}</div><p id="req-release-feedback" class="req-release-feedback" role="alert"></p>${r.description?`<section class="req-detail-section"><h3>需求说明与验收标准</h3><p>${e(r.description)}</p></section>`:''}<section class="req-detail-section"><h3>开发分支</h3>${branchMarkup(r)}${r.branch_explanation?`<p>${e(r.branch_explanation)}</p>`:''}<p id="req-detail-message" role="status"></p></section>${r.history?.length?`<details class="req-detail-section req-detail-history"><summary>变更记录 <span>${r.history.length}</span></summary><ol class="req-history">${r.history.map(h=>`<li><time>${e(h.created_at.replace('T',' ').slice(0,16))}</time><span>${e(h.summary)}</span></li>`).join('')}</ol></details>`:''}`;
  }
  function renderPlan() {
    const list = sorted(filtered()), base=new Date(today()+'T12:00:00');base.setDate(base.getDate()+planOffset);const origin=`${base.getFullYear()}-${String(base.getMonth()+1).padStart(2,'0')}-${String(base.getDate()).padStart(2,'0')}`, span = 30;
    const ticks = Array.from({length:span},(_,i)=>{const d=new Date(origin+'T12:00:00');d.setDate(d.getDate()+i);return `<span class="${i+planOffset===0?'is-today':''}">${i+planOffset===0?'今天':`${d.getMonth()+1}/${d.getDate()}`}</span>`;}).join('');
    $('#req-plan').innerHTML = `<div class="req-plan-caption">${origin} 起 · 30 天排期 <span><button type="button" data-plan-offset="-30">← 前 30 天</button><button type="button" data-plan-today>今天</button><button type="button" data-plan-offset="30">后 30 天 →</button></span></div><div class="req-plan-scroll"><div class="req-plan-grid"><div class="req-plan-axis"><strong>需求 / 记录进度</strong><div>${ticks}</div></div>${list.map(r=>{
      const start=(r.start_date?days(r.start_date):days(r.release_date))-planOffset, end=days(r.release_date)-planOffset;
      const left=Math.max(0,Math.min(span-1,start)), right=Math.max(left,Math.min(span-1,end));
      return `<button class="req-plan-row" type="button" data-req="${r.id}"><span><strong>${e(r.title)}</strong><small>${e(r.project_name)} · ${e(stageText(r))}</small></span><span class="req-plan-lane">${end<0||start>=span?`<small class="req-plan-outside">${e(r.release_date)} 上线 · ${end<0?'在此窗口之前':'在此窗口之后'}</small>`:`<span class="req-plan-bar plan-left-${left} plan-width-${right-left+1} ${r.blocked || days(r.release_date)<0?'risk':''} ${!r.start_date?'milestone':''}"><strong>${!r.start_date?'上线':e(r.start_date.slice(5))+' → '+e(r.release_date.slice(5))}</strong></span>`}</span></button>`;
    }).join('')||'<div class="req-empty">当前没有排期，新增需求后可在这里查看。</div>'}</div></div><p class="req-plan-legend">条形表示计划日期范围，填充表示记录进度；未填开始日期的需求显示上线节点。</p>`;
  }
  function renderHome() {
    window.homeCalendarRequirements = rows.map(r => ({id:r.id,title:r.title,project_name:r.project_name,release_date:r.release_date,stage:r.stage,stage_label:stageText(r),workflow_mode:r.workflow_mode,blocked:r.blocked}));
    window.renderWorkCalendar?.();
  }
  function openHomeRelease(date) {
    const list = sorted(rows.filter(r => r.release_date === date));
    if (!list.length) return;
    if (list.length === 1) { select(list[0]); return; }
    $('#home-release-title').textContent = `${date.replaceAll('-', '/')} · ${list.length} 项上线需求`;
    $('#home-release-list').innerHTML = list.map(r => `<button type="button" class="home-release-item" data-req="${e(r.id)}"><strong>${e(r.title)}</strong><small>${e(r.project_name)} · ${e(stageText(r))}</small></button>`).join('');
    $('#home-release-dialog').showModal();
  }
  function branchMarkup(r) {
    if(!r.branch_name)return `<div class="req-unlinked-branch"><span>尚未关联分支</span><button type="button" class="ghost-btn" data-link-branch="${r.id}">关联分支</button></div>`;
    const missing=r.branch_status==='missing', unknown=r.branch_status==='unknown';
    return `<div class="req-detail-branch"><div class="req-branch-identity">${missing||unknown?`<code>${e(r.branch_name)}</code>`:`<button type="button" class="req-branch-jump" data-jump-branch="${r.id}">${e(r.branch_name)}</button>`}${missing?'<span class="req-branch-status">未找到</span>':unknown?'<span class="req-branch-status">暂无法核对</span>':''}</div>${missing?'<p>本机引用中未找到，需求进度与排期保留。</p>':unknown?'<p>暂无法读取仓库，可稍后重试或更换关联。</p>':''}<div class="req-branch-actions"><button type="button" data-link-branch="${r.id}">更换关联</button><button type="button" data-unlink-branch="${r.id}">解除关联</button></div></div>`;
  }
  let linkEditing=null, linkMode='existing', linkRequest=0, returnFromLink=false;
  function updateLinkMode() {
    linkBranchPicker.close();$('#req-link-ai-actions').hidden=linkMode==='unlink'||$('#req-link-mode').value!=='new';
    const unlink=linkMode==='unlink', creating=$('#req-link-mode').value==='new';
    $('#req-link-mode-label').hidden=unlink;$('#req-link-name-label').hidden=unlink;
    $('#req-link-base-label').hidden=unlink||!creating;$('#req-link-name').required=!unlink;$('#req-link-base').required=!unlink&&creating;
    $('#req-link-name').placeholder=creating?'输入新分支名称':'选择本机已有分支';
    $('#req-link-hint').textContent=unlink?'仅解除关联，Git 分支保留；需求进度、排期与历史记录保留。':creating?'创建本地分支并关联，不切换当前工作分支；原关联记入变更记录。':'需求进度与排期保留，原关联记入变更记录。';
  }
  async function openLink(r,unlink=false) {
    if(!r)return;linkEditing=r;linkMode=unlink?'unlink':'existing';returnFromLink=$('#req-detail-dialog').open;
    if(returnFromLink)$('#req-detail-dialog').close();
    const id=++linkRequest;$('#req-link-form').reset();$('#req-link-mode').value='new';$('#req-link-name').value='';
    $('#req-link-title').textContent=unlink?'解除分支关联':r.branch_name?'更换分支关联':'关联开发分支';
    $('#req-link-current').textContent=r.branch_name?'当前关联：'+r.branch_name:r.title;
    linkBranchPicker.setChoices([]);$('#req-link-base').innerHTML='';$('#req-link-message').textContent='';$('#req-link-submit').disabled=!unlink;
    $('#req-link-submit').textContent=unlink?'解除关联':'保存关联';updateLinkMode();$('#req-link-dialog').showModal();
    if(unlink)return;
    try {const data=await api('/api/requirements/bases?project_id='+r.project_id);if(id!==linkRequest)return;
      const choices=data.branches.filter(b=>b!==r.branch_name);
      linkBranchPicker.setChoices(choices);
      $('#req-link-base').innerHTML=data.branches.map(b=>`<option value="${e(b)}">${e(b)}</option>`).join('');
      const base=projects.find(p=>p.id===r.project_id)?.base_branch || 'test';
      if(data.branches.includes(base))$('#req-link-base').value=base;
      $('#req-link-submit').disabled=!data.branches.length;
      if(!data.branches.length)$('#req-link-message').textContent='当前项目没有可用的本机分支引用。';
    }catch(err){if(id===linkRequest)$('#req-link-message').textContent=err.message;}
  }
  async function saveLink(ev) {
    ev.preventDefault();const r=linkEditing;if(!r)return;const btn=$('#req-link-submit');btn.disabled=true;$('#req-link-message').textContent='';
    const mode=linkMode==='unlink'?'unlink':$('#req-link-mode').value;
    try {await save('/api/requirements/branch',{id:r.id,mode,branch_name:$('#req-link-name').value.trim(),base_branch:$('#req-link-base').value,replace:!!r.branch_name,expected_branch_name:r.branch_name||''});
      if(mode==='new')await loadData().catch(()=>toast('分支已创建，请刷新分支清单查看。',true));
      await window.loadRequirements();$('#req-link-dialog').close();toast(mode==='unlink'?'分支关联已解除，需求已保留':'分支关联已更新');
    }catch(err){$('#req-link-message').textContent=err.message;}
    finally{btn.disabled=false;}
  }
  function changeMonth(delta) { const [y,m]=releaseMonth.split('-').map(Number),d=new Date(y,m-1+delta,1);releaseMonth=`${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}`; selectedDate='';render(); }
  function select(r) { if(!r)return;selectedId=r.id;detailSignature='';const dialog=$('#req-detail-dialog');if(!dialog.open)dialog.showModal();renderSelected(); }
  async function loadBranchChoices() {
    const id=++branchRequest,projectId=$('#req-form').elements.project_id.value;
    inlineBranchPicker.setChoices([]); $('#req-base-select').innerHTML='';
    try { const data=await api('/api/requirements/bases?project_id='+projectId); if(id!==branchRequest)return;
      inlineBranchPicker.setChoices(data.branches);
      $('#req-base-select').innerHTML=data.branches.map(b=>`<option value="${e(b)}">${e(b)}</option>`).join('');
      const base=projects.find(p=>String(p.id)===String(projectId))?.base_branch || 'test';
      if(data.branches.includes(base))$('#req-base-select').value=base;
      $('#req-branch-hint').textContent=data.branches.length?'使用本机已有分支引用。':'当前项目没有可用分支。';
    }catch(err){if(id===branchRequest)$('#req-branch-hint').textContent=err.message;}
  }
  function updateBranchMode() { inlineBranchPicker.close(); const value=$('#req-branch-mode').value;$('#req-branch-ai-actions').hidden=value!=='new';$('#req-branch-name').placeholder=value==='new'?'输入新分支名称':'输入关键字搜索本机分支';$('#req-branch-fields').hidden=value==='none';$('#req-base-label').hidden=value!=='new';$('#req-branch-name').required=false;$('#req-base-select').required=value==='new'; }
  function open(r=null,branch=null) {
    formGeneration++;
    returnToDetail=$('#req-detail-dialog').open;if(returnToDetail)$('#req-detail-dialog').close();editing=r;const form=$('#req-form');form.reset();$('#req-dialog-title').textContent=r?'编辑需求':'新增需求';
    form.elements.project_id.innerHTML=projects.map(p=>`<option value="${p.id}">${e(p.name)}</option>`).join('');
    if(r&&!projects.some(p=>p.id===r.project_id))form.elements.project_id.innerHTML+=`<option value="${r.project_id}">${e(r.project_name)}（已停用）</option>`;
    form.elements.project_id.disabled=!!r?.branch_name;
    if(r)for(const k of ['title','description','release_date','stage','progress','blocked','project_id','branch_explanation','start_date','remind_at'])form.elements[k].value=r[k] || (k==='progress'?0:'');
    $('#req-auto-stage').textContent=r?.stage_source==='unavailable'?'暂无法核对':r?.stage || '待开发';$('#req-branch-section').hidden=!r?.branch_name;
    if(r?.branch_name)$('#req-branch-content').innerHTML=`<div class="req-branch-linked"><code>${e(r.branch_name)}</code><span>${r.base_branch?`从 ${e(r.base_branch)} 创建`:'已关联现有分支'}</span></div>`;
    $('#req-inline-branch').hidden=!!r?.branch_name;$('#req-branch-mode').value='new';$('#req-branch-name').value='';updateBranchMode();
    if(branch){form.elements.project_id.value=branch.projectId;form.elements.title.value=branch.name;form.elements.branch_explanation.value=branch.note?.purpose || '';$('#req-branch-mode').value='existing';$('#req-branch-name').value=branch.name;updateBranchMode();}
    loadBranchChoices();$('#req-dialog').showModal();
  }
  function linked(projectId,name){return [...rows].sort((a,b)=>Number(a.stage==='已上线')-Number(b.stage==='已上线')||b.updated_at.localeCompare(a.updated_at)).find(r=>r.project_id===projectId&&r.branch_name===name);}
  window.requirementBranchSummary=branch=>{const r=linked(branch.projectId,branch.name);return `<div class="detail-section req-linked-summary"><h3>关联需求</h3>${r?`<strong>${e(r.title)}</strong><p>${e(r.branch_explanation || '')}</p><small>${due(r)} · ${importanceLabel[r.priority]}优先级</small>`:'<p>为这个分支补充需求说明和截止日期。</p>'}<button type="button" class="ghost-btn" data-open-requirement>${r?'查看需求':'关联新需求'}</button></div>`;};
  window.openRequirementFromBranch=(projectId,name)=>{const r=linked(projectId,name);if(r){scope=r.stage==='已上线'?'completed':'active';selectedId=r.id;mode='list';clearFilters();$('#req-project-filter').value=String(projectId);setView('requirements');render();select(r);}else{const branch=allBranches().find(b=>b.projectId===projectId&&b.name===name);if(branch)open(null,branch);}};
  function jumpBranch(id){const r=rows.find(r=>r.id===id);if(!r)return;state.projectFilter=String(r.project_id);state.attentionFilter='all';state.query='';state.selectedKey=branchKey(r.project_id,r.branch_name);state.openGroups.add(r.project_id);$('#project-filter').value=state.projectFilter;$('#attention-filter').value='all';$('#branch-search').value='';renderBranches();const items=state.filtered.filter(b=>b.projectId===r.project_id);const index=items.findIndex(b=>b.name===r.branch_name);if(index>=0){branchPages.set(r.project_id,Math.floor(index/BRANCH_PAGE_SIZE));renderBranches();setView('branches');window.openBranchDetail?.(items[index]);}else if($('#req-detail-dialog').open)$('#req-detail-message').textContent='当前扫描中未找到此分支，请重新扫描。';else toast('当前扫描中未找到此分支，请重新扫描。',true);}
  async function saveForm(ev){ev.preventDefault();const form=ev.currentTarget,btn=form.querySelector('[type=submit]');btn.disabled=true;let saved=false;
    try{const values=Object.fromEntries(new FormData(form));if(editing)values.id=editing.id;
      const result=await save('/api/requirements/save',values);saved=true;selectedId=result.id;
      const branchMode=!editing?.branch_name&&$('#req-branch-name').value.trim()?$('#req-branch-mode').value:'none';
      if(!editing?.branch_name&&branchMode!=='none'&&$('#req-branch-name').value.trim())await save('/api/requirements/branch',{id:result.id,mode:branchMode,branch_name:$('#req-branch-name').value.trim(),base_branch:$('#req-base-select').value || 'test'});
      if(branchMode==='new')await loadData().catch(()=>toast('分支已创建，请刷新分支清单查看。',true));
      selectedId=result.id;clearFilters();scope=form.elements.stage.value==='已上线'?'completed':'active';await window.loadRequirements();$('#req-dialog').close();toast('需求已保存'+(branchMode==='new'?'，本地分支已创建':branchMode==='existing'?'，分支已关联':''));
    }catch(err){toast((saved?'需求已保存，分支处理未完成：':'')+err.message,true);if(saved){await window.loadRequirements();editing=rows.find(r=>r.id===selectedId)||editing;}}
    finally{btn.disabled=false;}
  }
  async function acknowledge(id){const r=rows.find(r=>r.id===id);if(!r)return;try{await save('/api/requirements/reminder-ack',{id:r.id,remind_at:r.remind_at});await window.loadRequirements();toast('提醒已处理');}catch(err){toast(err.message,true);}}
  let actionRequirement = null, actionMode = '', actionBusy = false;
  function openAction(r, operation) {
    if (!r) return;
    actionRequirement = r; actionMode = operation === 'postpone' ? 'reschedule' : operation;
    $('#req-action-title').textContent = operation === 'delete' ? '删除需求' : '调整期限';
    $('#req-action-description').textContent = operation === 'delete' ? `删除“${r.title}”？删除后 30 天内可在“已删除需求”中恢复，到期自动彻底删除，关联的 Git 分支会保留。` : `${r.title} · 原计划 ${r.release_date} 上线`;
    $('#req-postpone-field').hidden = operation !== 'postpone';
    $('#req-postpone-date').required = operation === 'postpone';
    $('#req-postpone-date').min = r.start_date || '';
    $('#req-postpone-date').value = operation === 'postpone' ? r.release_date : '';
    $('#req-action-status').textContent = '';
    $('#req-action-submit').textContent = operation === 'delete' ? '确认删除' : '确认调整期限';
    $('#req-action-dialog').showModal();
  }
  async function releaseRequirement(r) {
    if (!r) return;
    const fail = message => {
      if ($('#req-detail-dialog').open) $('#req-release-feedback').textContent = message;
      else toast(message, true);
    };
    if (!r.branch_name) { fail('尚未关联开发分支，请先关联后再发版上线。'); return; }
    if (r.branch_status !== 'present') { fail(r.branch_status === 'missing' ? '关联分支未找到，请更换关联后再发版上线。' : '暂无法核对关联分支，请刷新后重试。'); return; }
    try {
      let branch = allBranches().find(b=>b.projectId===r.project_id&&b.name===r.branch_name);
      if (!branch) { await loadData(); branch=allBranches().find(b=>b.projectId===r.project_id&&b.name===r.branch_name); }
      if (!branch) { fail('当前扫描中未找到关联分支，请重新扫描或更换关联。'); return; }
      if (branch.is_baseline) { fail('关联的是主线分支，请先更换为开发分支。'); return; }
      if (branchAlreadyReleased(branch)) { fail('该分支已进入生产分支，无需重复上线。'); return; }
      if ($('#req-detail-dialog').open) $('#req-detail-dialog').close();
      openBranchRelease(r.workflow_mode === 'simple' ? {...branch, ...r, name:branch.name, projectId:branch.projectId, projectName:branch.projectName} : branch);
    } catch (err) { fail('无法打开发版窗口：' + err.message); }
  }
  $('#req-action-form').onsubmit = async ev => {
    ev.preventDefault(); if (actionBusy || !actionRequirement) return;
    actionBusy = true; $('#req-action-submit').disabled = true;
    const r = actionRequirement;
    try {
      await save('/api/requirements/' + actionMode, {id:r.id,release_date:$('#req-postpone-date').value,expected_release_date:r.release_date});
      if (actionMode === 'delete') { if (selectedId === r.id) { selectedId=''; $('#req-detail-dialog').close(); } }
      clearFilters(); await window.loadRequirements(); $('#req-action-dialog').close(); toast(actionMode === 'delete' ? '需求已删除，30 天内可恢复' : '已调整期限，优先级已重新计算');
    } catch (err) { $('#req-action-status').textContent = err.message; }
    finally { actionBusy=false; $('#req-action-submit').disabled=false; }
  };
  const closeAction = () => { if (!actionBusy) $('#req-action-dialog').close(); };
  $('#req-action-close').onclick = $('#req-action-cancel').onclick = closeAction;
  $('#req-action-dialog').addEventListener('cancel', ev=>{if(actionBusy)ev.preventDefault();});
  async function restoreRequirement(id) {
    try { await save('/api/requirements/restore',{id}); await window.loadRequirements(); toast('需求已恢复'); } catch(err) { toast(err.message,true); }
  }
  function handleClick(ev){
    const postpone=ev.target.closest('[data-postpone]'), remove=ev.target.closest('[data-delete-req]'), release=ev.target.closest('[data-release-req]'), restore=ev.target.closest('[data-restore-req]');
    if(postpone || remove){openAction(rows.find(r=>r.id===(postpone?.dataset.postpone || remove?.dataset.deleteReq)),postpone?'postpone':'delete');return;}
    if(release){releaseRequirement(rows.find(r=>r.id===release.dataset.releaseReq));return;}
    if(restore){restoreRequirement(restore.dataset.restoreReq);return;}
const link=ev.target.closest('[data-link-branch]'),unlink=ev.target.closest('[data-unlink-branch]');if(link||unlink){openLink(rows.find(r=>r.id===(link?.dataset.linkBranch||unlink?.dataset.unlinkBranch)),!!unlink);return;}if(ev.target.closest('#req-reset')){clearFilters();render();return;}if(ev.target.closest('[data-new-requirement]')){projects.length?open():toast('请先添加项目',true);return;}const offset=ev.target.closest('[data-plan-offset]');if(offset){planOffset+=Number(offset.dataset.planOffset);renderPlan();return;}if(ev.target.closest('[data-plan-today]')){planOffset=0;renderPlan();return;}const ack=ev.target.closest('[data-ack]');if(ack){acknowledge(ack.dataset.ack);return;}const edit=ev.target.closest('[data-edit]');if(edit){open(rows.find(r=>r.id===edit.dataset.edit));return;}const jump=ev.target.closest('[data-jump-branch]');if(jump){jumpBranch(jump.dataset.jumpBranch);return;}const item=ev.target.closest('[data-req]');if(item){select(rows.find(r=>r.id===item.dataset.req));return;}const filter=ev.target.closest('[data-scope]');if(filter){scope=filter.dataset.scope;selectedDate='';$('#req-date-filter').value='';$('#req-priority-filter').value='';render();return;}if(ev.target.closest('[data-clear-date]')){selectedDate='';render();return;}const date=ev.target.closest('[data-release-date]');if(date){selectedDate=selectedDate===date.dataset.releaseDate?'':date.dataset.releaseDate;render();return;}const month=ev.target.closest('[data-month]');if(month){changeMonth(Number(month.dataset.month));return;}if(ev.target.closest('[data-current-month]')){releaseMonth=today().slice(0,7);selectedDate='';render();}}
  $('#view-requirements').addEventListener('click',handleClick);$('#req-detail-dialog').addEventListener('click',handleClick);
  $('#req-link-form').onsubmit=saveLink;$('#req-link-mode').onchange=updateLinkMode;
  $('#req-link-close').onclick=$('#req-link-cancel').onclick=()=>$('#req-link-dialog').close();
  $('#req-link-dialog').addEventListener('close',()=>{linkRequest++;if(returnFromLink&&['home','requirements'].includes(state.view)){returnFromLink=false;select(rows.find(r=>r.id===selectedId));}});
  window.closeRequirementDetail=()=>$('#req-detail-dialog').close();
  $('#req-detail-close').onclick=window.closeRequirementDetail;
  $('#req-detail-dialog').addEventListener('click',ev=>{if(ev.target===$('#req-detail-dialog')){const box=ev.currentTarget.getBoundingClientRect();if(ev.clientX<box.left || ev.clientX>box.right || ev.clientY<box.top || ev.clientY>box.bottom)ev.currentTarget.close();}});
  $('#req-dialog').addEventListener('close',()=>{if(returnToDetail && ['home','requirements'].includes(state.view)){returnToDetail=false;select(rows.find(r=>r.id===selectedId));}});
  $('#req-new').onclick=()=>projects.length?open():toast('请先添加项目',true);$('#req-close').onclick=$('#req-cancel').onclick=()=>$('#req-dialog').close();
  $('#req-form').onsubmit=saveForm;
  $('#req-form').elements.project_id.onchange=()=>{loadBranchChoices();$('#req-branch-name').value='';};$('#req-branch-mode').onchange=updateBranchMode;
  $('#req-project-filter').onchange=()=>{selectedDate='';render();};$('#req-search').oninput=render;$('#req-sort').onchange=render;
  function clearFilters(){selectedDate='';$('#req-search').value='';$('#req-project-filter').value='';$('#req-date-filter').value='';$('#req-priority-filter').value='';$('#req-sort').value='recommended';$('#req-more-filters').open=false;}
  function applyHomeScope(value){clearFilters();scope=['completed','attention'].includes(value)?value:'active';if(value==='soon'||value==='today')$('#req-date-filter').value=value;if(value==='important')$('#req-priority-filter').value='紧急';}
  document.addEventListener('click',ev=>{if(!$('#req-more-filters').contains(ev.target))$('#req-more-filters').open=false;});
  document.addEventListener('keydown',ev=>{if(ev.key==='Escape'&&$('#req-more-filters').open){$('#req-more-filters').open=false;$('#req-more-filters summary').focus();}});
  $('#req-date-filter').onchange=()=>{selectedDate='';render();};$('#req-priority-filter').onchange=render;
  $('#req-list-tab').onclick=()=>{mode='list';selectedDate='';render();};
  $('#req-plan-tab').onclick=()=>{mode=mode==='calendar'?'calendar':'plan';render();};
  $('#req-timeline-tab').onclick=()=>{mode='plan';selectedDate='';render();};
  $('#req-calendar-tab').onclick=()=>{mode='calendar';render();};
  $('#req-view-switch').onchange=ev=>{mode=ev.target.value;selectedDate='';render();};
  $('#home-req-new').onclick=()=>projects.length?open():toast('请先添加项目',true);
  $('#home-req-all').onclick=()=>{applyHomeScope('active');mode='list';setView('requirements');render();};
  $('#code-calendar').addEventListener('click',ev=>{const item=ev.target.closest('[data-home-release]');if(item)openHomeRelease(item.dataset.homeRelease);});
  $('#home-release-close').onclick=()=>$('#home-release-dialog').close();
  $('#home-release-list').addEventListener('click',ev=>{const item=ev.target.closest('[data-req]');if(item){$('#home-release-dialog').close();select(rows.find(r=>r.id===item.dataset.req));}});
  window.requirementAIBrief = formId => {
    if (formId === '#req-link-form') return linkEditing ? {revision:linkRequest,project_id:linkEditing.project_id,title:linkEditing.title,description:linkEditing.description,branch_explanation:linkEditing.branch_explanation,mode:$('#req-link-mode').value} : null;
    const form=$('#req-form');return {revision:formGeneration,project_id:form.elements.project_id.value,title:form.elements.title.value,description:form.elements.description.value,branch_explanation:form.elements.branch_explanation.value,mode:$('#req-branch-mode').value};
  };
  const sync=()=>{if(!document.hidden&&!$('#req-dialog').open && !$('#req-link-dialog').open && ['home','requirements','branches'].includes(state.view))window.loadRequirements(true);};
  setInterval(sync,30000);window.addEventListener('focus',sync);document.addEventListener('visibilitychange',sync);

  window.loadRequirements();
})();
