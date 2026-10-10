(() => {
  let draft = null, requestId = 0, generating = false, refining = false;
  const el = id => document.getElementById(id);
  const html = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const localDate = date => `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
  const monday = date => { const day = new Date(date); day.setDate(day.getDate() - ((day.getDay() + 6) % 7)); return day; };
  const weekValue = date => {
    const day = monday(date), thursday = new Date(day);
    thursday.setDate(thursday.getDate() + 3);
    const year = thursday.getFullYear(), first = monday(new Date(year, 0, 4, 12));
    return `${year}-W${String(1 + Math.round((day - first) / 604800000)).padStart(2, '0')}`;
  };
  const weekStart = value => {
    if (!/^\d{4}-W\d{2}$/.test(value)) return null;
    const first = monday(new Date(Number(value.slice(0, 4)), 0, 4, 12));
    first.setDate(first.getDate() + (Number(value.slice(6)) - 1) * 7);
    return weekValue(first) === value ? first : null;
  };
  let periodMode = 'week';
  const weekInput = el('task-report-week');
  const weekTrigger = el('task-report-week-trigger');
  const weekOptions = el('task-report-week-options');
  const today = new Date();
  weekInput.value = weekValue(today);
  function weekLabel(value) {
    const match = /^(\d{4})-W(\d{2})$/.exec(value);
    return match ? `${match[1]} 年第 ${Number(match[2])} 周` : '选择周';
  }
  let calendarStart = null;
  const calendarDate = (start, weeks, days = 0) => {
    const date = new Date(start);
    date.setDate(date.getDate() + weeks * 7 + days);
    return date;
  };
  function calendarRows(start) {
    return Array.from({length: 105}, (_, index) => {
      const day = calendarDate(start, index), end = calendarDate(day, 0, 6);
      const value = weekValue(day);
      const days = Array.from({length: 7}, (_, offset) => {
        const date = calendarDate(day, 0, offset);
        return `<span class="task-report-calendar-day" data-month="${date.getFullYear()}-${date.getMonth()}">${date.getDate()}</span>`;
      }).join('');
      return `<button type="button" class="task-report-calendar-week" data-week="${value}" aria-label="${weekLabel(value)}，${localDate(day)} 至 ${localDate(end)}" ${value === weekInput.value ? 'aria-current="date"' : ''}><span class="task-report-calendar-number">${Number(value.slice(6))}</span>${days}</button>`;
    }).join('');
  }
  function updateCalendarHeading(list) {
    const rowHeight = list.firstElementChild.offsetHeight;
    if (!rowHeight) return;
    const firstIndex = Math.floor(list.scrollTop / rowHeight);
    const lastIndex = Math.min(104, Math.ceil((list.scrollTop + list.clientHeight) / rowHeight) - 1);
    const first = calendarDate(calendarStart, firstIndex);
    const last = calendarDate(calendarStart, lastIndex, 6);
    weekOptions.querySelector('.task-report-calendar-heading strong').textContent = first.getFullYear() === last.getFullYear()
      ? `${first.getFullYear()} 年 ${first.getMonth() + 1} 月${first.getMonth() === last.getMonth() ? '' : ` — ${last.getMonth() + 1} 月`}`
      : `${first.getFullYear()} 年 ${first.getMonth() + 1} 月 — ${last.getFullYear()} 年 ${last.getMonth() + 1} 月`;
    const focal = calendarDate(calendarStart, Math.floor((firstIndex + lastIndex) / 2), 3);
    const month = `${focal.getFullYear()}-${focal.getMonth()}`;
    list.querySelectorAll('[data-month]').forEach(day => day.classList.toggle('is-other-month', day.dataset.month !== month));
  }
  function scrollCalendar(event) {
    const list = event.currentTarget, rowHeight = list.firstElementChild.offsetHeight;
    if (!rowHeight) return;
    // Recenter the loaded weeks before reaching either edge, preserving the visible dates.
    const shift = list.scrollTop < rowHeight * 10 ? -26
      : list.scrollTop + list.clientHeight > list.scrollHeight - rowHeight * 10 ? 26 : 0;
    if (shift) {
      const previousTop = list.scrollTop;
      calendarStart = calendarDate(calendarStart, shift);
      list.innerHTML = calendarRows(calendarStart);
      list.scrollTop = previousTop - shift * rowHeight;
    }
    updateCalendarHeading(list);
  }
  function renderWeekPicker() {
    weekTrigger.textContent = `${weekLabel(weekInput.value)}  ▾`;
    const center = weekStart(weekInput.value);
    if (!center) return;
    calendarStart = calendarDate(center, -52);
    weekOptions.innerHTML = `<div class="task-report-calendar-heading"><strong></strong></div><div class="task-report-calendar-weekdays" aria-hidden="true"><span>周</span><span>一</span><span>二</span><span>三</span><span>四</span><span>五</span><span>六</span><span>日</span></div><div class="task-report-calendar-list" tabindex="0" role="group" aria-label="上下滚动选择周">${calendarRows(calendarStart)}</div><div class="task-report-calendar-footer"><span>上下滚动选择更多周</span><button type="button" data-week="${weekValue(new Date())}">本周</button></div>`;
  }
  function closeWeekPicker() {
    weekOptions.hidden = true;
    weekTrigger.setAttribute('aria-expanded', 'false');
  }
  weekTrigger.addEventListener('click', () => {
    if (weekOptions.hidden) {
      renderWeekPicker(); weekOptions.hidden = false; weekTrigger.setAttribute('aria-expanded', 'true');
      const list = weekOptions.querySelector('.task-report-calendar-list');
      list.scrollTop = 50 * list.firstElementChild.offsetHeight;
      updateCalendarHeading(list);
      list.addEventListener('scroll', scrollCalendar);
    }
    else closeWeekPicker();
  });
  weekOptions.addEventListener('click', event => {
    const option = event.target.closest('[data-week]');
    if (!option) return;
    weekInput.value = option.dataset.week;
    renderWeekPicker(); closeWeekPicker(); showRange(); invalidate(); weekTrigger.focus();
  });
  document.addEventListener('pointerdown', event => {
    if (!weekOptions.hidden && !event.target.closest('.task-report-week-picker')) closeWeekPicker();
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !weekOptions.hidden) { closeWeekPicker(); weekTrigger.focus(); }
  });
  renderWeekPicker();
  el('task-report-month').value = `${today.getFullYear()}-${String(today.getMonth() + 1).padStart(2, '0')}`;
  el('task-report-start').value = localDate(monday(today));
  el('task-report-end').value = localDate(today);
  function periodRange() {
    if (periodMode === 'week') {
      const start = weekStart(weekInput.value);
      if (!start || Number.isNaN(start.getTime())) return null;
      const end = new Date(start); end.setDate(end.getDate() + 6);
      return [localDate(start), localDate(end)];
    }
    if (periodMode === 'month') {
      const value = el('task-report-month').value;
      if (!/^\d{4}-\d{2}$/.test(value)) return null;
      const year = Number(value.slice(0, 4)), month = Number(value.slice(5));
      if (month < 1 || month > 12) return null;
      return [`${value}-01`, localDate(new Date(year, month, 0, 12))];
    }
    const start = el('task-report-start').value, end = el('task-report-end').value;
    return start && end && start <= end ? [start, end] : null;
  }
  function showRange() {
    renderWeekPicker();
    const range = periodRange();
    el('task-report-range').textContent = range ? `${range[0]} 至 ${range[1]}${range[0] > localDate(new Date()) ? ' · 晚于本机日期' : ''}` : periodMode === 'custom' && el('task-report-start').value && el('task-report-end').value ? '结束日期不能早于开始日期' : '请选择有效日期';
    el('task-report-generate').disabled = !range;
  }
  function setPeriodMode(mode) {
    periodMode = mode;
    closeWeekPicker();
    document.querySelectorAll('[data-period-mode]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.periodMode === mode)));
    for (const name of ['week', 'month', 'custom']) {
      const panel = el(`task-report-${name}-fields`), active = name === mode;
      panel.hidden = !active;
      panel.querySelectorAll('input').forEach(input => { input.disabled = !active; input.required = active; });
    }
    weekTrigger.disabled = mode !== 'week';
    showRange();
  }
  setPeriodMode('week');
  document.querySelectorAll('[data-period-mode]').forEach(button => button.addEventListener('click', () => { if (periodMode !== button.dataset.periodMode) { setPeriodMode(button.dataset.periodMode); invalidate(); } }));
  document.querySelectorAll('[data-period-step]').forEach(button => button.addEventListener('click', () => {
    const step = Number(button.dataset.periodStep);
    if (periodMode === 'week') {
      const day = weekStart(weekInput.value);
      if (!day) return;
      day.setDate(day.getDate() + step * 7);
      weekInput.value = weekValue(day);
    } else {
      const input = el('task-report-month'), [year, month] = input.value.split('-').map(Number);
      const day = new Date(year, month - 1 + step, 1, 12);
      input.value = `${day.getFullYear()}-${String(day.getMonth() + 1).padStart(2, '0')}`;
    }
    showRange(); invalidate();
  }));
  window.prepareTaskReports = () => {
    const previous = el('task-report-project').value;
    el('task-report-project').innerHTML = '<option value="all">全部项目</option>' + state.projects.filter(p => !p.archived).map(p => `<option value="${p.id}">${html(p.name)}</option>`).join('');
    if ([...el('task-report-project').options].some(o => o.value === previous)) el('task-report-project').value = previous;
    if (el('task-report-project').value !== previous) invalidate();
  };
  function selected() { return draft ? draft.rows.filter(r => r.selected) : []; }
  function update() {
    const rows = selected();
    el('task-report-copy').disabled = !rows.length;
    const selectAll = el('task-report-select-all');
    selectAll.disabled = !draft?.rows.length;
    selectAll.checked = !!draft?.rows.length && rows.length === draft.rows.length;
    selectAll.indeterminate = rows.length > 0 && rows.length < (draft?.rows.length || 0);
    el('task-report-ai').disabled = !draft?.report_id || !draft.rows.length || refining;
    el('task-report-ai').textContent = refining ? '正在整理标题…' : 'AI 整理标题';
    el('task-report-generate').disabled = generating;
    el('task-report-message').textContent = draft
      ? `${rows.length} / ${draft.rows.length} 条 · ${new Set(rows.map(r => r.project_id)).size} 个项目 · ${draft.author}${draft.ai_status === 'success' ? ' · AI 标题待复核' : ''}${draft.ai_error ? ' · 本地草稿标题' : ''}`
      : '筛选已变更，请重新生成报表。';
  }
  function rowMarkup(row, index) {
    const [project, title, , start, end, status, branch, remarks] = row.cells;
    const date = start === end ? html(start || '—') : `${html(start || '—')}<span>至 ${html(end || '—')}</span>`;
    return `<tr data-row="${index}">
      <td><input type="checkbox" ${row.selected ? 'checked' : ''} aria-label="选用 ${html(title)}"></td>
      <td class="report-title-cell"><span class="task-report-title">${html(title)}</span><span class="task-report-project-name">${html(project)}</span>${row.attribution_pending ? '<small class="task-report-attribution">归属待确认</small>' : ''}${remarks ? `<small class="task-report-remarks">${html(remarks)}</small>` : ''}<span class="report-mobile-meta">${html(status)} · ${html(start || '—')}${start !== end ? ` 至 ${html(end || '—')}` : ''}</span></td>
      <td class="report-status-cell"><span class="task-report-status">${html(status || '—')}</span></td>
      <td class="report-date-cell"><span class="report-date-range">${date}</span></td>
      <td class="report-branch-cell"><span class="task-report-branch">${html(branch || '—')}</span></td>
      <td><button type="button" class="report-detail-trigger" data-detail="${index}" aria-label="查看 ${html(title)} 的 ${row.commits.length} 条提交">查看<span>${row.commits.length} 条提交</span></button></td>
    </tr>`;
  }
  function draw() {
    const emptyMessage = draft.period_start > localDate(new Date())
      ? `所选范围晚于本机日期 ${localDate(new Date())}；工作台目前未从已登记仓库的本机 Git 引用生成记录。若你已提交，请检查项目仓库和远端引用是否更新。`
      : '所选时间内没有符合作者及业务文件范围的分支。可检查日期、项目、Git 作者名称及远端引用是否更新。';
    el('task-report-body').innerHTML = draft.rows.length ? draft.rows.map(rowMarkup).join('') : `<tr><td colspan="6" class="empty-state">${emptyMessage}</td></tr>`;
    update();
  }
  function invalidate() {
    ++requestId; generating = false; refining = false;
    draft = null; el('task-report-body').innerHTML = '<tr><td colspan="6" class="empty-state">筛选已变更，请重新生成。</td></tr>'; update();
  }
  window.invalidateTaskReport = invalidate;
  el('task-report-controls').addEventListener('change', () => { showRange(); invalidate(); });
  el('task-report-controls').addEventListener('submit', async event => {
    event.preventDefault(); const range = periodRange(); if (!range) { showRange(); return; }
    invalidate();
    const id = ++requestId;
    generating = true; update();
    el('task-report-body').innerHTML = '<tr><td colspan="6" class="empty-state">正在读取本机 Git 提交…</td></tr>';
    el('task-report-errors').textContent = '';
    el('task-report-message').textContent = '正在读取本机 Git 提交…';
    try {
      const query = new URLSearchParams({start:range[0], end:range[1], project:el('task-report-project').value});
      const result = await api('/api/task-reports?' + query);
      if (id !== requestId) return;
      draft = result; draft.rows.forEach(r => {r.selected = true;});
      el('task-report-errors').textContent = result.errors.map(e => `${e.project}：${e.error}`).join('；'); draw();
    } catch(error) { if (id === requestId) el('task-report-message').textContent = error.message; }
    finally {if (id === requestId) {generating = false; el('task-report-generate').disabled = false;}}
  });
  el('task-report-ai').addEventListener('click', async () => {
    if (!draft?.report_id || refining) return;
    const id = ++requestId, snapshot = draft;
    refining = true; update();
    try {
      const result = await save('/api/task-reports/ai', {report_id:snapshot.report_id});
      if (id !== requestId || draft !== snapshot) return;
      // Keep checkbox changes made while AI was working. The server refines
      // this exact snapshot and does not rescan Git or accept client evidence.
      result.rows.forEach((row, index) => {row.selected = snapshot.rows[index].selected;});
      draft = result;
      el('task-report-errors').textContent = [...result.errors.map(e => `${e.project}：${e.error}`), ...(result.ai_error ? [`AI 拟题未完成：${result.ai_error}`] : [])].join('；');
      draw();
    } catch(error) {if (id === requestId) el('task-report-errors').textContent = `AI 拟题未完成：${error.message}；本地草稿仍可复制。`;}
    finally {if (id === requestId) {refining = false; update();}}
  });
  el('task-report-body').addEventListener('change', event => {
    const tr = event.target.closest('tr[data-row]'); if (!tr || !draft) return;
    if (event.target.type !== 'checkbox') return;
    draft.rows[Number(tr.dataset.row)].selected = event.target.checked;
    update();
  });
  el('task-report-select-all').addEventListener('change', event => {
    if (!draft) return;
    draft.rows.forEach(row => { row.selected = event.target.checked; });
    draw();
  });
  const detail = el('task-report-detail');
  ['report-detail-close', 'report-detail-done'].forEach(id => el(id).addEventListener('click', () => detail.close()));
  el('task-report-body').addEventListener('click', event => {
    const button = event.target.closest('[data-detail]'); if (!button || !draft) return;
    const row = draft.rows[Number(button.dataset.detail)];
    el('report-detail-title').textContent = row.cells[1];
    el('report-detail-content').innerHTML = `<div class="report-detail-facts"><div><span>系统 / 项目</span><strong>${html(row.cells[0])}</strong></div><div><span>负责人员</span><strong>${html(row.cells[2])}</strong></div><div><span>备注 / 遗留问题</span><strong>${html(row.cells[7] || '—')}</strong></div><div><span>真实分支</span><strong>${html(row.cells[6])}</strong></div><div><span>标题依据</span><strong>${html(row.title_source || '提交主题')}</strong></div><div><span>报表状态</span><strong>${html(row.cells[5])}</strong></div><div><span>提交起止日期</span><strong>${html(row.cells[3])} — ${html(row.cells[4])}</strong></div></div><section class="report-detail-evidence"><h3>统计依据</h3><p>${html(row.evidence)}</p></section><section><div class="report-commit-heading"><h3>相关提交</h3><span>${row.commits.length} 条</span></div><ol class="report-commit-list">${row.commits.map(c => `<li><time>${html(c.date)} · ${html(c.sha?.slice(0, 10) || '')}</time><p>${html(c.subject)}</p>${c.body ? `<div class="report-commit-body">${html(c.body)}</div>` : ''}<details class="report-commit-files"><summary>变更文件 ${c.files?.length || 0} 个</summary><ul>${(c.files || []).map(path => `<li>${html(path)}</li>`).join('')}</ul></details></li>`).join('')}</ol></section>`;
    detail.showModal();
  });
  function tsv() {
    const safe = value => { let text = String(value).replace(/[\t\r\n]+/g, ' '); return /^[=+@-]/.test(text.trimStart()) ? "'" + text : text; };
    return selected().map(r => r.cells).map(row => row.map(safe).join('\t')).join('\n');
  }
  el('task-report-copy').addEventListener('click', async () => {
    try {await (window.copyWorkbenchText || navigator.clipboard.writeText.bind(navigator.clipboard))(tsv()); el('task-report-message').textContent = '已复制报表内容（不含表头），可直接粘贴到 Excel。';}
    catch {el('task-report-message').textContent = '复制失败，请检查浏览器剪贴板权限后重试。';}
  });
})();
