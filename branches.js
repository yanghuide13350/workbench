// 分支列表与按需详情；Git 判断和保存协议保持不变。
// 状态只用三层：朱=需要你做决定，苔=已归位，墨=只是信息。
const ATTENTION_TIER = {
  '核对清理': 'act', '核对用途': 'act',
  '主线分支': 'settled', '发布留档': 'settled', '人工保留': 'settled',
  '开发': 'act', '测试': 'info', '生产': 'settled',
  '等待测试': 'info', '长期未更新': 'info', '正在使用': 'info',
};
function badgeClass(attention) {
  return ATTENTION_TIER[attention] || 'info';
}

// 三个主线闸门是三个独立事实（提交是否已在该主线），不是推进顺序：
// 实测 641 个分支"已进测试但本机 dev 引用里没有"，所以三个格子各自开关，不画轨道。
const GATES = [['in_dev', '开', '开发'], ['in_test', '测', '测试'], ['in_prod', '产', '生产']];
function gatesHtml(branch, extraClass = '') {
  const gates = branch.workflow_mode === 'simple' ? [['has_work_branch', '开', '开发'], ['in_dev', '测', '测试'], ['in_test', '产', '生产']] : GATES;
  const marks = gates.map(([key, mark, full]) => {
    const status = branch.workflow_mode === 'simple' && key === 'has_work_branch' ? '开发：在需求分支上开发' : branch[key] === true ? `已进入${full}主线` : branch[key] == null ? `${full}主线缺失，无法判断` : `未确认进入${full}主线`;
    return `<span class="gate${branch[key] === true ? ' on' : branch[key] == null ? ' unknown' : ''}" title="${status}">${branch[key] == null ? '?' : mark}</span>`;
  }).join('');
  const reached = gates.filter(([key]) => branch[key]).map(([, , full]) => full);
  const unknown = gates.filter(([key]) => branch[key] == null).map(([, , full]) => full);
  const label = (reached.length ? `提交已进入${reached.join('、')}分支` : '当前未确认进入主线') + (unknown.length ? `；${unknown.join('、')}主线缺失，无法判断` : '');
  return `<span class="gates${extraClass}" role="img" aria-label="${label}">${marks}</span>`;
}
function renderMetrics() {
  const branches = allBranches();
  $('#overview-projects').textContent = activeProjects().length ? `已连接 ${activeProjects().length} 个本机项目，共 ${branches.length} 个分支` : '尚未添加项目';
  // 四格互斥：前三格是互不相交的子集，末格是总数，避免出现加起来超过分支数的数字
  const counts = [
    ['核对清理', branches.filter((item) => item.attention === '核对清理').length],
    ['等待测试', branches.filter((item) => item.attention === '等待测试').length],
    ['长期未更新', branches.filter((item) => item.attention === '长期未更新').length],
    ['分支总数', branches.length],
  ];
  $('#metric-row').innerHTML = [counts[3], ...counts.slice(0, 3)].map(([label, number]) => `<button type="button" class="branch-scope" data-branch-status="${label === '分支总数' ? 'all' : label}"><span class="metric-label">${label}</span><span class="metric-number">${number}</span></button>`).join('');
}

function renderBranchLoading() {
  $('#branch-count').textContent = '正在扫描本机仓库…';
  $('#branch-list').innerHTML = Array.from({ length: 4 }, () => '<div class="branch-skeleton" aria-hidden="true"><span></span><span></span></div>').join('');
}

function renderScanError(message) {
  $('#branch-count').textContent = '扫描失败';
  $('#branch-list').innerHTML = `<div class="empty-state">扫描失败：${escapeHtml(message)}<br>处理后可点右上角「重新扫描」。</div>`;
}

function branchAlreadyReleased(branch) {
  if (branch.workflow_mode === 'simple') return branch.stage === '已上线';
  return branch.in_prod === true || ['已发布', '已上线'].includes(branch.note?.work_stage);
}
const WORKFLOW_ACTION_LABELS = {submit: '提测', release: '发布到生产'};
function branchActionLabel(branch) {
  if (branch.workflow_mode !== 'simple') return branchAlreadyReleased(branch) ? '已上线' : '上线';
  return WORKFLOW_ACTION_LABELS[branch.workflow_actions?.[0]] || (branch.stage === '已上线' ? '生产' : '开发');
}
function branchActionDisabled(branch) {
  return branchAlreadyReleased(branch) || (branch.workflow_mode === 'simple' && !branch.workflow_actions?.length);
}
function branchStatusLabel(branch) {
  return branch.workflow_mode === 'simple' && !branch.is_baseline ? ({'待开发':'开发','开发中':'开发','测试中':'测试','已上线':'生产'}[branch.stage] || branch.attention) : branch.attention;
}
function branchRowHtml(branch, index) {
  const selected = branchKey(branch.projectId, branch.name) === state.selectedKey;
  const released = branchActionDisabled(branch), actionLabel = branchActionLabel(branch);
  return `<div class="branch-row-shell${selected ? ' selected' : ''}" data-index="${index}">
    <div class="branch-row${selected ? ' selected' : ''}" ${selected ? 'aria-current="true"' : ''}>
      <span class="branch-identity"><span class="branch-name-line"><span class="branch-name">${escapeHtml(branch.name)}</span><button type="button" class="branch-copy-btn" data-copy-index="${index}" title="复制分支名" aria-label="复制分支名 ${escapeHtml(branch.name)}"><svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/></svg></button></span><span class="branch-meta">${escapeHtml(branch.note?.purpose || branch.sync_status)}${branch.note?.work_stage ? ' · ' + escapeHtml(branch.note.work_stage) : ''}</span></span>
      ${gatesHtml(branch)}
      <span class="badge ${badgeClass(branchStatusLabel(branch))}">${escapeHtml(branchStatusLabel(branch))}</span>
      <span class="branch-updated">${shortDate(branch.modified)}<small>${branch.days_idle == null ? '—' : branch.days_idle + ' 天未更新'}</small></span>
    </div><div class="branch-row-actions"><button type="button" class="branch-view-btn" data-view-index="${index}" aria-label="详情 ${escapeHtml(branch.name)}">详情</button>${!branch.is_baseline ? `<button type="button" class="branch-release-btn" data-release-index="${index}" aria-label="${escapeHtml(actionLabel)} ${escapeHtml(branch.name)}" ${released ? (branch.workflow_mode === 'simple' ? 'disabled' : 'disabled title="已进入生产分支，无需重复上线"') : ''}>${escapeHtml(actionLabel)}</button>` : ''}</div></div>`;
}

function renderBranches() {
  if (!state.branchesLoaded) return;
  const query = state.query.trim().toLowerCase();
  const signature = JSON.stringify([state.projectFilter, state.attentionFilter, query]);
  if (signature !== branchFilterSignature) { branchPages.clear(); branchFilterSignature = signature; }
  state.filtered = allBranches().filter((branch) =>
    (state.projectFilter === 'all' || String(branch.projectId) === state.projectFilter) &&
    (state.attentionFilter === 'all' || branch.attention === state.attentionFilter || branch.workflow_mode === 'simple' && ({'待开发':'开发','开发中':'开发','测试中':'测试','已上线':'生产'}[branch.stage]) === state.attentionFilter) &&
    (!query || `${branch.name} ${branch.projectName} ${branch.note?.purpose || ''}`.toLowerCase().includes(query))
  );
  $('#branch-count').textContent = `${state.filtered.length} 个分支${state.lastScan ? `，扫描于 ${state.lastScan.slice(11, 16)}` : ''}`;
  document.querySelectorAll('[data-branch-status]').forEach(button => {
    const active = button.dataset.branchStatus === state.attentionFilter;
    button.classList.toggle('active', active); button.setAttribute('aria-pressed', String(active));
  });
  // 全局下标先固定下来：点击与删除仍按 state.filtered 的下标取数据，分组只影响渲染顺序
  const indexed = state.filtered.map((branch, index) => ({ branch, index }));
  const groups = state.projects
    .map((project) => ({ project, rows: indexed.filter((item) => item.branch.projectId === project.id) }))
    .filter((group) => group.rows.length);
  if (state.selectedKey && !state.filtered.some(b => branchKey(b.projectId, b.name) === state.selectedKey)) {
    closeBranchDetail();
    state.selectedKey = '';
  }
  // 筛选或搜索时全展开，但只作用于本次渲染，不改写手动折叠的状态
  const narrowed = state.projectFilter !== 'all' || state.attentionFilter !== 'all' || Boolean(query);
  const errors = state.projects.filter((p) => p.scan_error).map((p) => `${p.name}：${p.scan_error}`);
  const body = groups.map((group) => {
    const open = narrowed || state.openGroups.has(group.project.id);
    const cleanup = group.rows.filter((item) => item.branch.attention === '核对清理').length;
    const idle = group.rows.filter((item) => !item.branch.is_baseline && (item.branch.days_idle || 0) >= 60).length;
    const pages = Math.ceil(group.rows.length / BRANCH_PAGE_SIZE);
    const page = Math.min(branchPages.get(group.project.id) || 0, pages - 1);
    const visible = group.rows.slice(page * BRANCH_PAGE_SIZE, (page + 1) * BRANCH_PAGE_SIZE);
    return `<section class="branch-group">
      <button class="branch-group-head" type="button" data-toggle="${group.project.id}" aria-expanded="${open}" aria-controls="branch-group-${group.project.id}">
        <span class="branch-group-name">${escapeHtml(group.project.name)}</span>
        <span class="branch-group-meta"><span><b>${group.rows.length}</b> 个分支</span>${cleanup ? `<span><b class="act">${cleanup}</b> 待核对</span>` : ''}${idle ? `<span>${idle} 久未更新</span>` : ''}</span>
        <span class="branch-group-chevron" aria-hidden="true"></span>
      </button>
      <div class="branch-group-body" id="branch-group-${group.project.id}"${open ? '' : ' hidden'}>${open ? `<div class="branch-columns" aria-hidden="true"><span>分支 / 备注</span><span>已进入主线</span><span>状态</span><span>最后更新</span><span>操作</span></div>${visible.map((item) => branchRowHtml(item.branch, item.index)).join('')}${pages > 1 ? `<div class="branch-pagination"><span>${page * BRANCH_PAGE_SIZE + 1}–${Math.min((page + 1) * BRANCH_PAGE_SIZE, group.rows.length)} / ${group.rows.length} 个分支</span><button type="button" data-page-project="${group.project.id}" data-page="${page - 1}" ${page === 0 ? 'disabled' : ''}>上一页</button><span>${page + 1} / ${pages}</span><button type="button" data-page-project="${group.project.id}" data-page="${page + 1}" ${page === pages - 1 ? 'disabled' : ''}>下一页</button></div>` : ''}` : ''}</div>
    </section>`;
  }).join('');
  $('#branch-list').innerHTML = `${errors.map((message) => `<div class="empty-state">${escapeHtml(message)}</div>`).join('')}${body || '<div class="empty-state">没有符合条件的分支。试试切换项目或清除筛选。</div>'}`;
  renderDetail();
}

function openDeleteBranchDialog(branch) {
  state.deleteTarget = branch;
  $('#delete-branch-summary').innerHTML = `<span class="delete-summary-project">${escapeHtml(branch.projectName)}</span><strong>${escapeHtml(branch.name)}</strong>`;
  $('#delete-local-option').hidden = !branch.local;
  $('#delete-all-option').hidden = !branch.remote;
  $('#delete-all-label').textContent = branch.local ? '同时删除本地和远端分支' : '删除远端分支';
  $('#delete-branch-form').reset();
  $('#delete-branch-confirm').disabled = true;
  $('#delete-branch-dialog').showModal();
  $('#delete-branch-confirm-name').focus();
}

const branchCommitCache = new Map();
function branchCommitKey(branch) {
  return JSON.stringify([branch.projectId, branch.name, branch.local?.oid || branch.remote?.oid || branch.sha]);
}
function recentCommitsHtml(branch) {
  const entry = branchCommitCache.get(branchCommitKey(branch));
  if (!entry || entry.loading) return '<p class="branch-commit-message" role="status">正在读取最近提交…</p>';
  if (entry.error) return `<p class="branch-commit-message error" role="status">${escapeHtml(entry.error)}</p><button type="button" class="ghost-btn" data-retry-commits>重新读取</button>`;
  if (!entry.commits.length) return '<p class="branch-commit-message">暂无提交记录。</p>';
  return `<ol class="branch-commit-list">${entry.commits.map(commit => `<li><p class="branch-commit-subject">${escapeHtml(commit.subject)}</p><div class="branch-commit-meta"><span>${escapeHtml(commit.author)}</span><time datetime="${escapeHtml(commit.committed_at)}" title="${escapeHtml(commit.committed_at)}">${escapeHtml(commit.committed_at.slice(0,16).replace('T',' '))}</time><code title="${escapeHtml(commit.sha)}">${escapeHtml(commit.sha.slice(0,8))}</code></div>${commit.body ? `<details><summary>提交说明</summary><div class="branch-commit-body">${escapeHtml(commit.body)}</div></details>` : ''}</li>`).join('')}</ol>`;
}
async function loadBranchCommits(branch) {
  const key = branchCommitKey(branch);
  if (branchCommitCache.has(key)) return;
  const entry = {loading:true, commits:[], error:''};
  branchCommitCache.set(key, entry);
  try {
    const result = await api(`/api/branches/commits?${new URLSearchParams({project_id:branch.projectId,branch_name:branch.name})}`);
    entry.commits = result.commits;
  } catch (error) { entry.error = error.message; }
  entry.loading = false;
  const current = selectedBranch();
  if (branchCommitCache.get(key) !== entry || !$('#branch-detail-dialog').open || !current || branchCommitKey(current) !== key) return;
  // Update only the history section: unsaved notes and expanded detail fields stay intact.
  $('#branch-recent-commits').innerHTML = recentCommitsHtml(current);
}

function renderDetail() {
  if (!$('#branch-detail-dialog').open) return;
  // Polling must not replace an input while the user is typing.
  if (document.activeElement?.matches('#note-form textarea, #note-form input, #note-form select')) return;
  const branch = selectedBranch();
  if (!branch) {
    $('#branch-detail').innerHTML = '<div class="empty-state">选择一个分支，查看判断依据与备注。</div>';
    return;
  }
  const note = state.drafts.get(state.selectedKey) || branch.note || {};
  const safe = escapeHtml;
  $('#branch-detail').innerHTML = `
    <div class="detail-overline">${safe(branch.projectName)}</div>
    <h2 id="branch-detail-title" class="detail-title">${safe(branch.name)}</h2>
    <div class="detail-subtitle"><span class="badge ${badgeClass(branch.attention)}">${safe(branch.attention)}</span><span>${safe(branch.workflow_mode === 'simple' ? branchStatusLabel(branch) : branch.stage)}</span></div>
    <div class="detail-gates">${gatesHtml(branch, '')}<small>已进入的主线</small></div>
    <div id="branch-overview-panel" role="tabpanel" aria-labelledby="branch-overview-tab">
    <div class="detail-section branch-commits-section"><div class="branch-commits-heading"><h3>最近提交</h3><span>最近 20 条 · ${branch.local ? '本地分支' : 'origin 记录'}</span></div><div id="branch-recent-commits">${recentCommitsHtml(branch)}</div></div>
    ${window.requirementBranchSummary ? window.requirementBranchSummary(branch) : ''}
    <div class="detail-section"><h3>Git 事实</h3>
      <div class="fact-row"><span>本地分支</span><span>${branch.local ? '存在' : '不存在'}</span></div>
      <div class="fact-row"><span>远端引用</span><span>${branch.remote ? '本机有 origin/* 记录' : '本机未见'}</span></div>
      <div class="fact-row"><span>本地 / 远端</span><span>${safe(branch.sync_status)}</span></div>
      <div class="fact-row"><span>当前工作区</span><span>${branch.checked_out ? '正在使用此分支' : '未检出此分支'}</span></div>
      <div class="fact-row"><span>最后提交</span><span>${shortDate(branch.modified)}</span></div>
      <div class="fact-row"><span>提交标识</span><span class="sha">${safe(branch.sha)}</span></div>
      <div class="fact-row"><span>提交标题</span><span>${safe(branch.subject)}</span></div>
    </div>
    <div class="detail-section"><h3>判断依据</h3><div class="evidence">${safe(branch.evidence)}${branch.local_safe_to_delete === false && branch.attention === '核对清理' ? '<br>本地提交尚未确认进入测试或生产主线，已禁止删除。' : ''}</div></div>
    ${!branch.is_baseline ? `<div class="branch-release-detail"><button type="button" class="primary-btn" data-release-selected ${branchActionDisabled(branch) ? 'disabled' : ''}>${escapeHtml(branchActionLabel(branch))}</button></div>` : ''}
    ${(branch.attention === '核对清理' || branch.stage === '已上线') && branch.local_safe_to_delete !== false ? '<div class="branch-danger-zone"><button type="button" class="ghost-btn" data-delete-selected>删除分支</button></div>' : ''}
    </div><div id="branch-record-panel" role="tabpanel" aria-labelledby="branch-record-tab"><form id="note-form" class="detail-form">
      <label>这个分支在做什么？<textarea name="purpose" rows="3" maxlength="500" placeholder="例如：优化列表搜索">${safe(note.purpose || '')}</textarea></label>
      <label>${branch.workflow_mode === 'simple' ? '备注阶段（不改变流程）' : '人工确认的阶段'}<select name="work_stage"><option value="">暂不确认</option>${(branch.workflow_mode === 'simple' ? ['开发中','测试中','暂停','保留'] : ['开发中','待测试','测试中','待发布','已发布','暂停','保留']).map((s) => `<option value="${s}" ${note.work_stage === s ? 'selected' : ''}>${s}</option>`).join('')}</select></label>
      <label>保留原因<input name="keep_reason" maxlength="300" value="${safe(note.keep_reason || '')}" placeholder="例如：仍需回归或等待发布"></label>
      <button class="primary-btn" type="submit">保存备注</button>
    <p id="branch-draft-status" role="status">${state.drafts.has(state.selectedKey) ? '有未保存的修改' : ''}</p></form></div>`;
  applyBranchDetailTab();
  loadBranchCommits(branch);
  $('#branch-detail [data-release-selected]')?.addEventListener('click', () => { closeBranchDetail(); openBranchRelease(branch); });
  $('#branch-detail [data-delete-selected]')?.addEventListener('click', () => openDeleteBranchDialog(branch));
  $('#branch-detail [data-open-requirement]')?.addEventListener('click', () => { closeBranchDetail(); window.openRequirementFromBranch(branch.projectId, branch.name); });
  const key = state.selectedKey;
  const noteForm = $('#note-form');
  const rememberDraft = () => { state.drafts.set(key, Object.fromEntries(new FormData(noteForm))); $('#branch-draft-status').textContent = '有未保存的修改'; };
  noteForm.addEventListener('input', rememberDraft);
  noteForm.addEventListener('change', rememberDraft);
  $('#note-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const submit = form.querySelector('[type="submit"]');
    const values = Object.fromEntries(new FormData(form));
    submit.disabled = true;
    try {
      await save('/api/notes', { project_id: branch.projectId, branch_name: branch.name, ...values });
    } catch (error) { submit.disabled = false; toast(error.message, true); return; }
    state.drafts.delete(key);
    toast('分支备注已保存在本机');
    try { await loadData(); } catch (error) { toast(`已保存，页面刷新失败：${error.message}`, true); }
    submit.disabled = false;
  });
}

let branchDetailTab = 'overview';
function applyBranchDetailTab() {
  for (const tab of ['overview', 'record']) {
    $(`#branch-${tab}-tab`).setAttribute('aria-selected', String(branchDetailTab === tab));
    $(`#branch-${tab}-tab`).tabIndex = branchDetailTab === tab ? 0 : -1;
    $(`#branch-${tab}-panel`).hidden = branchDetailTab !== tab;
  }
}
function openBranchDetail(branch) {
  state.selectedKey = branchKey(branch.projectId, branch.name);
  branchDetailTab = 'overview';
  branchCommitCache.delete(branchCommitKey(branch));
  const dialog = $('#branch-detail-dialog');
  if (!dialog.open) dialog.showModal();
  renderBranches();
  dialog.scrollTop = 0;
  $('#branch-detail-close').focus();
}
function closeBranchDetail() {
  const dialog = $('#branch-detail-dialog');
  if (dialog.open) dialog.close();
}
window.openBranchDetail = openBranchDetail;
window.closeBranchDetail = closeBranchDetail;
let releaseBranch = null, releaseBusy = false, releaseOperation = '';
function openBranchRelease(branch) {
  if (branch.is_baseline || branchActionDisabled(branch)) { toast('该分支已上线，无需重复操作', true); return; }
  releaseBranch = branch;
  const project = state.projects.find(project => project.id === branch.projectId);
  if (!project) return;
  let names = [project.dev_branch, project.test_branch].filter(name => name && name !== branch.name);
  const custom = project.workflow_mode === 'simple';
  releaseOperation = custom ? branch.workflow_actions?.[0] : '';
  if (custom) names = [releaseOperation === 'submit' ? project.dev_branch : project.test_branch];
  $('#branch-release-title').textContent = custom ? WORKFLOW_ACTION_LABELS[releaseOperation] : '分支上线';
  $('#branch-release-target').hidden = false;
  $('#branch-release-target').required = true;
  $('#branch-release-target-label').hidden = false;
  $('#branch-release-hint').textContent = releaseOperation === 'submit' ? '将当前需求分支合并并推送到测试分支。' : '将当前需求分支合并并推送到生产分支，合并成功后阶段自动变为生产。';
  $('#branch-release-summary').textContent = `${branch.projectName} · ${branch.name}`;
  $('#branch-release-target').innerHTML = names.map(name => `<option value="${escapeHtml(name)}">${escapeHtml(name)}${name === project.test_branch ? (custom ? '（生产分支）' : '（测试分支）') : name === project.dev_branch && custom ? '（测试分支）' : name === project.prod_branch ? '（生产分支）' : ''}</option>`).join('');
  $('#branch-release-status').textContent = '';
  $('#branch-release-submit').disabled = false;
  $('#branch-release-submit').textContent = '确认合并并推送';
  $('#branch-release-cancel').textContent = '取消';
  $('#branch-release-dialog').showModal();
  $('#branch-release-target').focus();
}
function initBranchWorkspace() {
  $('#branch-detail').addEventListener('click', event => {
    if (!event.target.closest('[data-retry-commits]')) return;
    const branch = selectedBranch();
    if (!branch) return;
    branchCommitCache.delete(branchCommitKey(branch));
    $('#branch-recent-commits').innerHTML = recentCommitsHtml(branch);
    loadBranchCommits(branch);
  });
  const releaseDialog = $('#branch-release-dialog');
  const closeRelease = () => { if (!releaseBusy) releaseDialog.close(); };
  $('#branch-release-close').addEventListener('click', closeRelease);
  $('#branch-release-cancel').addEventListener('click', closeRelease);
  $('#branch-release-target').addEventListener('change', () => {
    $('#branch-release-status').textContent = '';
    $('#branch-release-submit').disabled = false;
    $('#branch-release-submit').textContent = '确认合并并推送';
  });
  releaseDialog.addEventListener('cancel', event => { if (releaseBusy) event.preventDefault(); });
  $('#branch-release-form').addEventListener('submit', async event => {
    event.preventDefault();
    if (releaseBusy || !releaseBranch) return;
    const branch = releaseBranch, target = $('#branch-release-target').value;
    const expected = branch.workflow_oid || (branch.local || branch.remote)?.oid;
    if (!expected) { $('#branch-release-status').textContent = '分支提交信息缺失，请重新扫描'; return; }
    releaseBusy = true;
    let completed = false;
    $('#branch-release-status').dataset.state = 'pending';
    $('#branch-release-status').textContent = `正在拉取 ${target}、合并并推送…`;
    releaseDialog.querySelectorAll('button, select').forEach(control => control.disabled = true);
    try {
      const result = await save('/api/branches/release', {project_id:branch.projectId, branch_name:branch.name, target_branch:target, expected_oid:expected, operation:releaseOperation});
      completed = true;
      $('#branch-release-submit').textContent = '已完成';
      $('#branch-release-cancel').textContent = '关闭';
      $('#branch-release-status').dataset.state = 'success';
      $('#branch-release-status').textContent = result.warning || `已合并并推送到 origin/${target} · ${result.stage === '已上线' ? '生产' : '测试'}`;
      if (result.release_note_id && window.openReleaseNote) { releaseDialog.close(); window.openReleaseNote(result.release_note_id, true); }
      const draftKey = branchKey(branch.projectId, branch.name);
      if (state.drafts.has(draftKey)) state.drafts.get(draftKey).work_stage = result.stage;
      try { await loadData({force:true}); await window.loadRequirements?.(); } catch (error) { toast(`推送已成功，页面刷新失败：${error.message}`, true); }
    } catch (error) {
      $('#branch-release-status').dataset.state = 'error';
      $('#branch-release-status').textContent = error.message;
    } finally {
      releaseBusy = false;
      releaseDialog.querySelectorAll('button, select').forEach(control => control.disabled = false);
      $('#branch-release-submit').disabled = completed;
    }
  });
  $('#branch-detail-close').addEventListener('click', closeBranchDetail);
  $('#branch-detail-dialog').addEventListener('click', event => {
    if (event.target !== event.currentTarget) return;
    const box = event.currentTarget.getBoundingClientRect();
    if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) closeBranchDetail();
  });
  $('#branch-detail-dialog').addEventListener('close', () => {
    if (state.view !== 'branches') return;
    const index = state.filtered.findIndex(branch => branchKey(branch.projectId, branch.name) === state.selectedKey);
    const row = $(`#branch-list [data-view-index="${index}"]`);
    (row || $('#branch-search')).focus();
  });
  $('#branch-detail-tabs').addEventListener('click', event => {
    const tab = event.target.closest('[data-branch-tab]');
    if (!tab) return;
    branchDetailTab = tab.dataset.branchTab;
    applyBranchDetailTab();
  });
  $('#branch-detail-tabs').addEventListener('keydown', event => {
    if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
    event.preventDefault();
    branchDetailTab = event.key === 'Home' ? 'overview' : event.key === 'End' ? 'record' : branchDetailTab === 'overview' ? 'record' : 'overview';
    applyBranchDetailTab();
    $(`#branch-${branchDetailTab}-tab`).focus();
  });
  $('#project-filter').addEventListener('change', (event) => { state.projectFilter = event.target.value; renderBranches(); });
  $('#attention-filter').addEventListener('change', (event) => { state.attentionFilter = event.target.value; renderBranches(); });
  let searchTimer;
  $('#branch-search').addEventListener('input', (event) => {
    clearTimeout(searchTimer);
    const value = event.target.value;
    searchTimer = setTimeout(() => { state.query = value; renderBranches(); }, 150);
  });
  $('#metric-row').addEventListener('click', event => {
    const button = event.target.closest('[data-branch-status]');
    if (!button) return;
    state.attentionFilter = button.dataset.branchStatus;
    $('#attention-filter').value = state.attentionFilter;
    renderBranches();
  });
  $('#branch-clear').addEventListener('click', () => {
    clearTimeout(searchTimer);
    state.projectFilter = 'all'; state.attentionFilter = 'all'; state.query = '';
    $('#project-filter').value = 'all'; $('#attention-filter').value = 'all'; $('#branch-search').value = '';
    renderBranches();
  });
  $('#branch-list').addEventListener('click', (event) => {
    const pageButton = event.target.closest('[data-page-project]');
    if (pageButton) {
      const projectId = Number(pageButton.dataset.pageProject);
      branchPages.set(projectId, Number(pageButton.dataset.page));
      renderBranches();
      document.querySelector(`[data-toggle="${projectId}"]`)?.scrollIntoView({ block: 'start' });
      return;
    }
    const groupHead = event.target.closest('[data-toggle]');
    if (groupHead) {
      const projectId = Number(groupHead.dataset.toggle);
      if (state.openGroups.has(projectId)) state.openGroups.delete(projectId);
      else state.openGroups.add(projectId);
      renderBranches();
      return;
    }
    const releaseButton = event.target.closest('[data-release-index]');
    if (releaseButton) {
      const branch = state.filtered[Number(releaseButton.dataset.releaseIndex)];
      if (branch && !branch.is_baseline && !branchAlreadyReleased(branch)) openBranchRelease(branch);
      return;
    }
    const deleteButton = event.target.closest('[data-delete-index]');
    if (deleteButton) {
      const branch = state.filtered[Number(deleteButton.dataset.deleteIndex)];
      if (branch?.attention === '核对清理' && branch.local_safe_to_delete !== false) openDeleteBranchDialog(branch);
      return;
    }
    const copy = event.target.closest('[data-copy-index]');
    if (copy) {
      const branch = state.filtered[Number(copy.dataset.copyIndex)];
      if (branch) copyBranchName(branch.name);
      return;
    }
    const button = event.target.closest('[data-view-index]');
    if (!button) return;
    const branch = state.filtered[Number(button.dataset.viewIndex)];
    if (!branch) return;
    openBranchDetail(branch);
  });
}

async function copyBranchName(name) {
  try {
    await (window.copyWorkbenchText || navigator.clipboard.writeText.bind(navigator.clipboard))(name);
    toast('分支名已复制');
  } catch (error) { toast('复制失败：' + error.message, true); }
}
