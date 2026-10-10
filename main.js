function recoveryText(record) {
  if (!record.recover_until) return '删除后 30 天内可恢复';
  const remaining = Math.max(0, Math.ceil((new Date(record.recover_until) - Date.now()) / 86400000));
  return `剩余 ${remaining} 天可恢复 · ${record.recover_until.slice(0,10)} 到期彻底删除`;
}

const state = { projects: [], deletedProjects: [], codeEquivalent: null, author: '', branchesLoaded: false, lastScan: '', view: 'home', projectFilter: 'all', attentionFilter: 'all', query: '', selectedKey: '', filtered: [], openGroups: new Set(), drafts: new Map(), deleteTarget: null };
let activityRequestId = 0;
let dataRequestId = 0;
const branchPages = new Map();
let branchFilterSignature = '';
const BRANCH_PAGE_SIZE = 30;
const $ = (selector) => document.querySelector(selector);
const escapeHtml = (value) => String(value ?? '').replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);
const today = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
const shortDate = (value) => value ? String(value).slice(0, 10) : '—';
const metricNumber = (value) => Number(value).toLocaleString('zh-CN');
const compactMetricNumber = (value) => Math.abs(value) >= 10000 ? `${value < 0 ? '-' : ''}${(Math.abs(value) / 10000).toLocaleString('zh-CN', { maximumFractionDigits: 2 })}万` : metricNumber(value);
// 国务院办公厅 2026 年部分节假日安排：国办发明电〔2025〕7号。
const officialHolidays2026 = [
  ['2026-01-01', '2026-01-03', '元旦'],
  ['2026-02-15', '2026-02-23', '春节'],
  ['2026-04-04', '2026-04-06', '清明节'],
  ['2026-05-01', '2026-05-05', '劳动节'],
  ['2026-06-19', '2026-06-21', '端午节'],
  ['2026-09-25', '2026-09-27', '中秋节'],
  ['2026-10-01', '2026-10-07', '国庆节'],
];
const makeupWorkdays2026 = new Set(['2026-01-04', '2026-02-14', '2026-02-28', '2026-05-09', '2026-09-20', '2026-10-10']);
function daySchedule(key) {
  const [year, month, day] = key.split('-').map(Number);
  const weekday = new Date(year, month - 1, day).getDay();
  if (makeupWorkdays2026.has(key)) return { workday: true, kind: 'makeup', label: '调休上班' };
  const holiday = officialHolidays2026.find(([start, end]) => key >= start && key <= end);
  if (holiday) return { workday: false, kind: 'holiday', label: `${holiday[2]}假期` };
  return weekday === 0 || weekday === 6
    ? { workday: false, kind: 'rest', label: '周末休息' }
    : { workday: true, kind: 'regular', label: '工作日' };
}
const branchKey = (projectId, name) => `${projectId}\u0000${name}`;
const activeProjects = () => state.projects.filter((project) => !project.archived);
const allBranches = () => state.projects.flatMap((project) => (project.branches || []).map((branch) => ({ ...branch, projectId: project.id, projectName: project.name })));
const selectedBranch = () => allBranches().find((branch) => branchKey(branch.projectId, branch.name) === state.selectedKey);
const greetingWord = () => { const hour = new Date().getHours(); return hour < 11 ? '早上好' : hour < 14 ? '中午好' : hour < 19 ? '下午好' : '晚上好'; };
const greeting = () => `${greetingWord()}，${state.author || '用户'}`;

function renderProfile() {
  if (state.view === 'home') renderHomeTitle();
  $('#brand-user-name').textContent = state.author || '用户';
  $('#brand-user').title = `${state.author || '用户'} · 编辑用户信息`;
  $('#daily-average-label').textContent = '日均当量';
  $('#code-month-label').textContent = '本月当量';
  $('.code-metrics').setAttribute('aria-label', `${state.author || '当前用户'}已进入远端引用的 Git 当量：日均与本月`);
}

function toast(message, error = false) {
  const box = $('#toast');
  box.textContent = message;
  box.setAttribute('role', error ? 'alert' : 'status');
  box.classList.toggle('error', error);
  box.classList.add('show');
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => box.classList.remove('show'), 3600);
}

let petPendingRequests = 0;
async function api(path, options = {}) {
  document.dispatchEvent(new CustomEvent('workbench:pet-context', {detail: {pending: ++petPendingRequests}}));
  try {
    const response = await fetch(path, { cache: 'no-store', ...options });
    const data = await response.json();
    if (!response.ok) throw new Error(data.error || '操作失败');
    return data;
  } finally {
    document.dispatchEvent(new CustomEvent('workbench:pet-context', {detail: {pending: --petPendingRequests}}));
  }
}

async function save(path, value) {
  return api(path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(value) });
}

function setView(view) {
  state.view = view;
  $('.main-area').scrollTop = 0;
  $('#context-rail').scrollTop = 0;
  document.querySelector('.app-shell').dataset.currentView = view;
  document.querySelector('.calendar-card').hidden = view !== 'home';
  if (view !== 'requirements' && window.closeRequirementDetail) window.closeRequirementDetail();
  if (view !== 'branches') window.closeBranchDetail?.();
  const railLabels = { worklogs: '提交日历' };
  const hasRail = Object.hasOwn(railLabels, view);
  document.querySelector('.app-shell').classList.toggle('with-context', hasRail);
  $('#context-rail').hidden = !hasRail;
  if (hasRail) $('#context-rail').setAttribute('aria-label', railLabels[view]);
  $('.git-calendar-panel').hidden = view !== 'worklogs';
  document.querySelectorAll('.view').forEach((el) => el.classList.toggle('active', el.id === `view-${view}`));
  document.querySelectorAll('.nav-item').forEach((el) => {
    const active = el.dataset.view === view;
    el.classList.toggle('active', active);
    if (active) el.setAttribute('aria-current', 'page');
    else el.removeAttribute('aria-current');
  });
  $('.top-actions').hidden = view !== 'settings';
  $('#settings-add-project').hidden = view !== 'settings';
  if (view === 'home') renderHomeTitle();
  else $('#page-title').textContent = ({ requirements: '需求跟踪', branches: '分支清单', worklogs: '报工记录', reports: '统计报表', settings: '项目设置' })[view];
  $('.home-subtitle').hidden = view !== 'home';
  if (view === 'reports') { if (window.prepareTaskReports) window.prepareTaskReports(); }
  if (view === 'worklogs' && window.loadGitWorklogs) window.loadGitWorklogs();
  if ((view === 'requirements' || view === 'home') && window.loadRequirements) window.loadRequirements();
}

// 首页卡片展示数字，标题只根据日均是否达标给一句提示。
const PACE_TARGET = 300;
const PACE_LOW_WARNING = 150;
const PACE_EARLY_END_DAY = 5;

function monthPace() {
  const data = state.codeEquivalent;
  if (!data?.available || !data.project_count) return null;
  const asOf = String(data.as_of).slice(0, 10);
  const [year, month, day] = asOf.split('-').map(Number);
  const key = (value) => `${year}-${String(month).padStart(2, '0')}-${String(value).padStart(2, '0')}`;
  const days = Array.from({ length: day }, (_, index) => {
    const date = key(index + 1);
    return { day: index + 1, date, value: Number(data.daily[date] || 0), workday: daySchedule(date).workday };
  });
  const workdays = days.filter((item) => item.workday).length;
  return {
    year, month, day, days, workdays,
    total: Number(data.month),
    average: workdays ? Number(data.month) / workdays : null,
  };
}

// 首页标题只给一句鼓励，数字和月份交给下面的卡片展示。
function paceClause(pace) {
  if (pace.average >= PACE_TARGET) return '表现不错，继续保持这个劲头。';
  if (pace.day > PACE_EARLY_END_DAY && pace.average < PACE_LOW_WARNING) return '<span class="headline-warning">代码量明显偏低，接下来要抓紧开发了。</span>';
  return '再加把劲，继续努力。';
}

// 名字是用户填进数据库的，拼进 innerHTML 前必须转义
function homeHeadline() {
  const hello = `${greetingWord()}，${escapeHtml(state.author || '用户')}`;
  const pace = monthPace();
  const clause = pace && pace.average !== null ? paceClause(pace) : null;
  return clause ? `${hello}，${clause}` : hello;
}

function renderHomeTitle() {
  if (state.view !== 'home') return;
  $('#page-title').innerHTML = homeHeadline();
}

function renderCodeEquivalent() {
  renderProfile();
  const data = state.codeEquivalent;
  const available = data?.project_count > 0 && data?.available;
  $('#code-month').textContent = available ? metricNumber(data.month) : '—';
  renderDailyLine();
  renderCodeCalendar();
  renderProjectAdditions();
}

function renderDailyLine() {
  const pace = monthPace();
  const chart = $('#daily-line-chart');
  if (!pace) {
    $('#daily-average').textContent = '—';
    chart.innerHTML = '<div class="capacity-empty">暂无可展示的完整数据。</div>';
    return;
  }
  const { year, month, day, days, average } = pace;
  $('#daily-average').textContent = average === null ? '—' : average.toLocaleString('zh-CN', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  chart.setAttribute('aria-label', `${year}年${month}月每天当量：${days.map((item) => `${item.day}日 ${metricNumber(item.value)} 当量`).join('；')}`);
  // 高度按趋势卡的可视高度定：日均搬去首屏后卡片只剩标题+曲线，210 的扁比例撑不满，与右侧日历卡并排会显空
  const width = 720, height = 370, left = 46, right = 15, top = 16, bottom = 31;
  const plotWidth = width - left - right, plotHeight = height - top - bottom;
  const max = Math.max(1, ...days.map((item) => item.value));
  const min = Math.min(0, ...days.map((item) => item.value));
  const x = (index) => left + (days.length === 1 ? 0 : index * plotWidth / (days.length - 1));
  const y = (value) => top + plotHeight * (max - value) / (max - min);
  const ticks = [...new Set([min, 0, max])].map((value) => {
    const position = y(value);
    return `<line class="${value === 0 ? 'daily-zero' : 'daily-grid'}" x1="${left}" y1="${position}" x2="${width - right}" y2="${position}"/><text class="daily-axis" x="${left - 9}" y="${position + 4}" text-anchor="end">${Math.round(value).toLocaleString('zh-CN')}</text>`;
  }).join('');
  const labels = [...new Set([1, 7, 14, 21, day].filter((value) => value <= day))].map((value) => `<text class="daily-axis" x="${x(value - 1)}" y="${height - 8}" text-anchor="middle">${value}日</text>`).join('');
  let curve = `M ${x(0)} ${y(days[0].value)}`;
  for (let index = 1; index < days.length; index++) {
    const middle = (x(index - 1) + x(index)) / 2;
    curve += ` C ${middle} ${y(days[index - 1].value)}, ${middle} ${y(days[index].value)}, ${x(index)} ${y(days[index].value)}`;
  }
  const area = `${curve} L ${x(days.length - 1)} ${y(0)} L ${x(0)} ${y(0)} Z`;
  const dots = days.map((item, index) => item.value ? `<circle class="daily-dot${item.value < 0 ? ' negative' : ''}" cx="${x(index)}" cy="${y(item.value)}" r="4"><title>${item.date}：${metricNumber(item.value)} 当量</title></circle>` : '').join('');
  const negativeClip = min < 0 ? `<clipPath id="daily-negative-clip"><rect x="${left}" y="${y(0)}" width="${plotWidth}" height="${height - bottom - y(0)}"/></clipPath>` : '';
  chart.innerHTML = `<svg viewBox="0 0 ${width} ${height}" aria-hidden="true" focusable="false"><defs><linearGradient id="daily-area-gradient" x1="0" x2="0" y1="0" y2="1"><stop offset="0%" stop-color="#686868" stop-opacity=".18"/><stop offset="100%" stop-color="#686868" stop-opacity="0"/></linearGradient>${negativeClip}</defs>${ticks}${min < 0 ? '' : `<path class="daily-area" d="${area}"/>`}<path class="daily-line" d="${curve}"/>${min < 0 ? `<path class="daily-line negative" d="${curve}" clip-path="url(#daily-negative-clip)"/>` : ''}${dots}${labels}</svg>`;
}

function renderCodeCalendar() {
  const data = state.codeEquivalent;
  const calendar = $('#code-calendar');
  const date = today(), [year, month, todayDay] = date.split('-').map(Number);
  const available = !!(data?.available && data.project_count && String(data.as_of).startsWith(date.slice(0,7)));
  const releases = window.homeCalendarRequirements || [];
  const count = new Date(year, month, 0).getDate();
  const offset = (new Date(year, month - 1, 1).getDay() + 6) % 7;
  const values = Array.from({length:count}, (_,index) => {
    const day=index+1, key=`${year}-${String(month).padStart(2,'0')}-${String(day).padStart(2,'0')}`;
    return {day,key,value:available?Number(data.daily?.[key] || 0):0,future:key>date,known:available && key<=String(data.as_of).slice(0,10),schedule:daySchedule(key),releases:releases.filter(r=>r.release_date===key)};
  });
  const max = Math.max(1,...values.filter(item=>item.known).map(item=>Math.max(0,item.value)));
  $('#work-calendar-month').textContent = `${year}年${month}月`;
  calendar.setAttribute('aria-label', `${year}年${month}月工作日历，数字为当量，上线提示可点击查看需求`);
  const weekdays=['一','二','三','四','五','六','日'].map(name=>`<span class="calendar-weekday">周${name}</span>`).join('');
  const blanks='<span class="calendar-blank" aria-hidden="true"></span>'.repeat(offset);
  const cells=values.map(item=>{
    const level=!item.known?'future':item.value<0?'negative':item.value===0?'zero':item.value>=max*.6?'high':item.value>=max*.15?'medium':'low';
    const hasCode = item.known && item.value > 0;
    // 400 当量为固定浅色节点，超过后逐渐加深，不受当月最大值影响。
    const intensity = Math.min(1, Math.max(0, item.value <= 400 ? item.value / 400 * .3 : .3 + (item.value - 400) / 1200 * .7));
    const heatClass = hasCode ? ` code-heat-${Math.max(1,Math.round(intensity*100))}` : '';
    const valueLabel=item.future?'尚未到来':item.known?`${metricNumber(item.value)} 当量`:'当量暂不可用';
    const completed=item.releases.length && item.releases.every(r=>r.stage==='已上线');
    const risk=item.releases.some(r=>r.stage!=='已上线' && (r.blocked || item.key<date));
    const hasRelease=item.releases.length>0;
    const marker=hasRelease?`<span class="calendar-release-marker${completed?' is-completed':''}${risk?' has-risk':''}" aria-hidden="true"></span>`:'';
    const content=`<span class="calendar-date">${item.day}</span><strong class="calendar-equivalent" aria-label="${escapeHtml(valueLabel)}">${item.known?compactMetricNumber(item.value):'—'}</strong>${marker}`;
    const className=`calendar-day ${level}${hasCode?' has-code':''}${heatClass}${item.day===todayDay?' today':''}${item.schedule.workday?'':' offday'}${hasRelease?' has-release':''}`;
    const title=`${month}月${item.day}日，${item.schedule.label}：${valueLabel}${hasRelease?'；'+item.releases.map(r=>r.title+' · '+(r.stage_label || r.stage)).join('；'):''}`;
    return hasRelease?`<button type="button" class="${className}" data-home-release="${item.key}" aria-label="${item.key}，${valueLabel}，${item.releases.length} 项${completed ? (item.releases.every(r=>r.workflow_mode==='simple') ? '生产需求' : '已上线需求') : '计划上线需求'}，点击查看详情" title="${escapeHtml(title)}">${content}</button>`:`<div class="${className}" title="${escapeHtml(title)}">${content}</div>`;

  }).join('');
  calendar.innerHTML=`${weekdays}${blanks}${cells}`;
}
window.renderWorkCalendar = renderCodeCalendar;

function renderProjectAdditions() {
  const data = state.codeEquivalent;
  const chart = $('#project-additions-chart');
  const projects = data?.available ? [...data.projects].sort((a, b) => b.month - a.month) : [];
  $('#project-additions-count').textContent = projects.length ? `${projects.length} 个项目` : '';
  if (!projects.length) {
    chart.innerHTML = '<div class="capacity-empty">暂无可展示的完整项目数据。</div>';
    return;
  }
  const max = Math.max(...projects.map((project) => Math.abs(project.month)), 1);
  chart.setAttribute('aria-label', `${state.author}各项目本月当量：${projects.map((project) => `${project.name} ${metricNumber(project.month)} 当量`).join('；')}`);
  chart.innerHTML = projects.map((project) => `<div class="capacity-bar-row"><span class="capacity-bar-label" title="${escapeHtml(project.name)}">${escapeHtml(project.name)}</span><progress class="capacity-progress${project.month < 0 ? ' negative' : ''}" value="${Math.abs(project.month)}" max="${max}" aria-label="${escapeHtml(project.name)}本月 ${metricNumber(project.month)} 当量"></progress><strong>${metricNumber(project.month)}</strong></div>`).join('');
}

function renderProjectSelectors() {
  const options = activeProjects().map((p) => `<option value="${p.id}">${escapeHtml(p.name)}</option>`).join('');
  $('#project-filter').innerHTML = `<option value="all">全部项目</option>${options}`;
  $('#project-filter').value = state.projectFilter;
  if ($('#project-filter').value !== state.projectFilter) { state.projectFilter = 'all'; $('#project-filter').value = 'all'; }
}

function renderSettings() {
  $('#project-settings-count').textContent = `${state.projects.length} 个项目`;
  $('#project-settings-list').innerHTML = state.projects.length ? state.projects.map((p) => `<article class="project-setting-item${p.archived ? ' is-archived' : ''}"><div class="project-setting-main"><div class="project-setting-title"><strong>${escapeHtml(p.name)}</strong><span class="badge ${p.archived || p.scan_error ? 'stale' : 'main'}">${p.archived ? '已停用' : p.scan_error ? '扫描异常' : `${p.branches?.length || 0} 分支`}</span></div><div class="project-setting-path" title="${escapeHtml(p.path)}">${escapeHtml(p.path)}</div><div class="project-setting-branches"><span>基线 <b>${escapeHtml(p.base_branch || p.test_branch)}</b></span><span>${p.workflow_mode === 'simple' ? '测试' : '开发'} <b>${escapeHtml(p.dev_branch)}</b></span><span>${p.workflow_mode === 'simple' ? '生产' : '测试'} <b>${escapeHtml(p.test_branch)}</b></span>${p.workflow_mode === 'simple' ? '' : `<span>生产 <b>${escapeHtml(p.prod_branch)}</b></span>`}</div></div><div class="project-setting-actions"><button class="ghost-btn" type="button" data-edit-project="${p.id}">编辑</button><button class="ghost-btn" type="button" data-archive-project="${p.id}" data-archived="${p.archived ? '0' : '1'}">${p.archived ? '启用' : '停用'}</button><button class="ghost-btn project-remove-btn" type="button" data-delete-project="${p.id}">删除</button></div></article>`).join('') : '<div class="empty-state">尚未添加项目。点击右上角“添加项目”开始。</div>';
  $('#deleted-projects').hidden = state.deletedProjects.length === 0;
  $('#deleted-projects-count').textContent = `(${state.deletedProjects.length})`;
  $('#deleted-projects-list').innerHTML = state.deletedProjects.map((p) => `<div class="deleted-project-row"><div><strong>${escapeHtml(p.name)}</strong><div class="project-setting-path">${escapeHtml(p.path)}</div><div class="project-setting-path">${escapeHtml(recoveryText(p))}</div></div><button class="ghost-btn" type="button" data-restore-project="${p.id}">恢复</button></div>`).join('');
}

function openProjectDialog(project = null) {
  const form = $('#project-form');
  form.reset();
  form.dataset.projectId = project?.id || '';
  $('#project-dialog-title').textContent = project ? '编辑项目' : '添加项目';
  $('#project-submit').textContent = project ? '保存设置' : '添加项目';
  if (project) for (const key of ['path', 'name', 'dev_branch', 'test_branch', 'prod_branch']) form.elements[key].value = project[key];
  form.elements.workflow_mode.value = 'simple';
  form.elements.base_branch.value = project?.base_branch || project?.test_branch || 'test';
  updateProjectWorkflow();
  $('#project-dialog').showModal();
  form.elements[project ? 'name' : 'path'].focus();
}

function updateProjectWorkflow() {
  const custom = $('#project-form').elements.workflow_mode.value === 'simple';
  $('#project-dev-label').textContent = custom ? '测试分支' : '开发主线';
  $('#project-test-label').textContent = custom ? '生产分支' : '测试主线';
  $('#project-prod-field').hidden = custom;
  $('#project-prod-label').textContent = '其他主线';
  $('#project-workflow-hint').textContent = custom ? '所有项目统一：需求分支上开发，合并到测试分支算测试，合并到生产分支算生产。' : '按开发、测试和生产主线核对提交状态。';
}

async function loadData(options = {}) {
  const requestId = ++dataRequestId;
  let data;
  try { data = await api(`/api/bootstrap${options.force ? '?force=1' : ''}`); }
  catch (error) { if (requestId !== dataRequestId) return; throw error; }
  if (requestId !== dataRequestId) return;
  state.projects = data.projects;
  state.deletedProjects = data.deleted_projects || [];
  state.branchesLoaded = true;
  state.lastScan = state.projects.map((p) => p.scanned_at).filter(Boolean).sort()[0] || '';  // 取最早一次，避免把旧数据说成刚扫过
  $('#refresh-btn').title = state.lastScan ? `上次扫描：${state.lastScan.slice(0, 19).replace('T', ' ')}` : '扫描本机项目';
  $('#global-scan-status').textContent = state.lastScan ? `上次扫描 ${state.lastScan.slice(11,16)}` : '';
  renderMetrics();
  renderProjectSelectors();
  renderBranches();
  if (window.prepareTaskReports) window.prepareTaskReports();
  renderSettings();
}

async function loadActivity() {
  const requestId = ++activityRequestId;
  const activity = await api('/api/activity');
  if (requestId !== activityRequestId) return;
  state.codeEquivalent = activity;
  state.author = state.codeEquivalent.author;
  if (!state.branchesLoaded) $('#overview-projects').textContent = state.codeEquivalent.project_count ? `已连接 ${state.codeEquivalent.project_count} 个本机项目，正在扫描分支` : '尚未添加项目';
  renderCodeEquivalent();
}

async function loadProfile() {
  const profile = await api('/api/profile');
  state.author = profile.author;
  renderProfile();
}

async function scanWorkspace({ automatic = false } = {}) {
    const button = $('#refresh-btn');
    if (button.disabled) return false;
    const label = $('#refresh-label').textContent;
    const hadResult = Boolean(state.lastScan);
    state.branchesLoaded = false;
    button.disabled = true;
    $('#refresh-label').textContent = '扫描中…';
    button.setAttribute('aria-busy','true');
    $('#global-scan-status').textContent = '正在扫描';
    renderBranchLoading();
    try {
      const results = await Promise.allSettled([loadActivity(), loadData({ force: true })]);
      results.push(...await Promise.allSettled([window.loadRequirements?.(), ...(state.view === 'worklogs' ? [window.loadGitWorklogs?.()] : [])]));
      const failure = results.find((result) => result.status === 'rejected');
      if (failure) throw failure.reason;
      if (!automatic) toast('已重新扫描本机仓库');
    } catch (error) {
      if (hadResult) { state.branchesLoaded = true; renderBranches(); }
      else renderScanError(error.message);
      $('#global-scan-status').textContent = '扫描失败，请重试';
      toast(error.message, true);
    } finally {
      button.disabled = false;
      button.removeAttribute('aria-busy');
      $('#refresh-label').textContent = label;
    }
}

document.addEventListener('DOMContentLoaded', () => {
  document.addEventListener('click', (event) => {
    const input = event.target.closest?.('input[type="date"], input[type="month"], input[type="week"], input[type="datetime-local"]');
    if (!input || input.disabled || input.readOnly || typeof input.showPicker !== 'function') return;
    try { input.showPicker(); }
    catch (error) {
      if (!(error instanceof DOMException)) throw error;
    }
  });
  renderProfile();
  const profileDialog = $('#profile-dialog');
  $('#brand-user').addEventListener('click', () => {
    $('#profile-author').value = state.author;
    profileDialog.showModal();
    $('#profile-author').focus();
  });
  $('#profile-cancel').addEventListener('click', () => profileDialog.close());
  $('#profile-dismiss').addEventListener('click', () => profileDialog.close());
  $('#profile-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const submit = $('#profile-save');
    submit.disabled = true;
    let saved = false;
    try {
      const profile = await save('/api/profile', { author: $('#profile-author').value });
      saved = true;
      state.author = profile.author;
      window.invalidateTaskReport?.();
      renderProfile();
      profileDialog.close();
      $('#code-month').textContent = '—';
      $('#page-title').textContent = greeting();
      $('#daily-average').textContent = '—';
      $('#daily-line-chart').innerHTML = '<div class="capacity-empty">正在按新用户统计…</div>';
      $('#code-calendar').innerHTML = '<div class="capacity-empty">正在按新用户统计…</div>';
      $('#project-additions-chart').innerHTML = '';
      await loadActivity();
      toast(`已按“${state.author}”重新统计`);
    } catch (error) { toast(saved ? `用户已保存，统计刷新失败：${error.message}` : error.message, true); }
    submit.disabled = false;
  });
  const deleteDialog = $('#delete-branch-dialog');
  $('#delete-branch-close').addEventListener('click', () => deleteDialog.close());
  $('#delete-branch-cancel').addEventListener('click', () => deleteDialog.close());
  deleteDialog.addEventListener('close', () => { state.deleteTarget = null; });
  const updateDeleteConfirmation = () => {
    const target = state.deleteTarget;
    const scope = $('#delete-branch-form input[name="scope"]:checked')?.value;
    $('#delete-branch-confirm').disabled = !target || !scope || $('#delete-branch-confirm-name').value !== target.name;
  };
  $('#delete-branch-confirm-name').addEventListener('input', updateDeleteConfirmation);
  $('#delete-branch-form').addEventListener('change', updateDeleteConfirmation);
  $('#delete-branch-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const branch = state.deleteTarget;
    const scope = $('#delete-branch-form input[name="scope"]:checked')?.value;
    if (!branch || !scope || $('#delete-branch-confirm-name').value !== branch.name) return;
    const submit = $('#delete-branch-confirm');
    submit.disabled = true;
    try {
      const result = await save('/api/branches/delete', {
        project_id: branch.projectId, branch_name: branch.name, confirm_name: branch.name, scope,
        expected_local_oid: branch.local?.oid || null, expected_remote_oid: branch.remote?.oid || null,
      });
      deleteDialog.close();
      toast(result.warning || '分支已删除，本机已保留恢复点', Boolean(result.warning));
      await Promise.all([loadData(), loadActivity()]);
    } catch (error) { toast(error.message, true); }
    submit.disabled = false;
  });
  document.querySelectorAll('.nav-item').forEach((button) => button.addEventListener('click', () => setView(button.dataset.view)));
  $('#refresh-btn').addEventListener('click', () => scanWorkspace());
  window.startScheduledScan({ isWorkday: key => daySchedule(key).workday, scan: () => scanWorkspace({ automatic: true }) });
  initBranchWorkspace();
  $('#project-settings-list').addEventListener('click', async (event) => {
    const edit = event.target.closest('[data-edit-project]');
    if (edit) {
      const project = state.projects.find((p) => p.id === Number(edit.dataset.editProject));
      if (project) openProjectDialog(project);
      return;
    }
    const remove = event.target.closest('[data-delete-project]');
    if (remove) {
      const project = state.projects.find((p) => p.id === Number(remove.dataset.deleteProject));
      if (!project) return;
      $('#project-delete-confirm').dataset.projectId = project.id;
      $('#project-delete-message').textContent = `确定从工作台移除“${project.name}”？`;
      $('#project-delete-dialog').showModal();
      return;
    }
    const button = event.target.closest('[data-archive-project]');
    if (!button) return;
    button.disabled = true;
    try {
      await save('/api/projects/archive', { project_id: Number(button.dataset.archiveProject), archived: button.dataset.archived === '1' });
      toast(button.dataset.archived === '1' ? '项目已停用，历史记录保留' : '项目已启用');
      await Promise.all([loadData(), loadActivity()]);
    } catch (error) { toast(error.message, true); }
    finally { button.disabled = false; }
  });
  $('#settings-add-project').addEventListener('click', () => openProjectDialog());
  $('#project-dialog-close').addEventListener('click', () => $('#project-dialog').close());
  $('#project-dialog-cancel').addEventListener('click', () => $('#project-dialog').close());
  $('#project-delete-close').addEventListener('click', () => $('#project-delete-dialog').close());
  $('#project-delete-cancel').addEventListener('click', () => $('#project-delete-dialog').close());
  $('#project-delete-confirm').addEventListener('click', async (event) => {
    const button = event.currentTarget;
    button.disabled = true;
    try {
      await save('/api/projects/delete', { project_id: Number(button.dataset.projectId) });
      $('#project-delete-dialog').close();
      toast('项目已移除，30 天内可恢复');
      await Promise.all([loadData(), loadActivity()]);
    } catch (error) { toast(error.message, true); }
    finally { button.disabled = false; }
  });
  $('#deleted-projects-list').addEventListener('click', async (event) => {
    const button = event.target.closest('[data-restore-project]');
    if (!button) return;
    button.disabled = true;
    try {
      await save('/api/projects/restore', { project_id: Number(button.dataset.restoreProject) });
      toast('项目已恢复');
      await Promise.all([loadData(), loadActivity()]);
    } catch (error) { toast(error.message, true); }
    finally { button.disabled = false; }
  });
  $('#project-workflow-mode').addEventListener('change', updateProjectWorkflow);
  $('#project-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const submit = form.querySelector('[type="submit"]');
    const values = Object.fromEntries(new FormData(form));
    const editing = Boolean(form.dataset.projectId);
    if (!values.name.trim() && !editing) delete values.name;
    if (editing) values.project_id = Number(form.dataset.projectId);
    submit.disabled = true;
    try { await save(editing ? '/api/projects/update' : '/api/projects', values); }
    catch (error) { submit.disabled = false; toast(error.message, true); return; }
    $('#project-dialog').close();
    toast(editing ? '项目设置已保存' : '项目已添加');
    try { await Promise.all([loadActivity(), loadData(), window.loadRequirements?.()]); }
    catch (error) { toast(`操作成功，页面刷新失败：${error.message}`, true); }
    submit.disabled = false;
  });
  renderBranchLoading();
  loadProfile().catch((error) => toast(`用户信息读取失败：${error.message}`, true)).finally(() => loadActivity().catch((error) => toast(`代码统计读取失败：${error.message}`, true)));
  loadData().catch((error) => { renderScanError(error.message); toast(`分支扫描失败：${error.message}`, true); });
});
