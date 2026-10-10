(() => {
  let month = today().slice(0, 7), selected = today(), data = null, request = 0;
  const e = escapeHtml;
  const dayDrafts = new Map();
  const copyButton = $('#git-copy-content');
  function updateContent(resetScroll = false) {
    const text = $('#git-worklog-text');
    copyButton.disabled = !text.value.trim();
    text.style.height = 'auto';
    text.style.height = Math.min(640, Math.max(240, text.scrollHeight + 2)) + 'px';
    if (resetScroll) text.scrollTop = 0;
  }
  const dateInput = $('#git-day-date');
  dateInput.value = selected;
  const monthInput = $('#git-calendar-month');
  monthInput.value = month;
  window.loadGitWorklogs = async () => {
    const id = ++request;
    data = null;
    $('#git-calendar-summary').textContent = '所有项目 · 正在读取提交…';
    $('#git-calendar-errors').innerHTML = '';
    $('#git-day-count').textContent = '';
    $('#git-day-commits').innerHTML = '<div class="empty-state">正在读取当天提交…</div>';
    $('#git-worklog-text').value = '';
    updateContent(true);
    $('#git-day-previous').disabled = true;
    renderCalendar();
    try {
      const result = await api('/api/git-worklogs?month=' + encodeURIComponent(month));
      if (id !== request) return;
      data = result;
      $('#git-calendar-summary').textContent = `${data.author} · 所有 ${data.project_count} 个项目 · ${data.commits.length} 次提交${data.errors.length ? '（部分项目读取失败）' : ''}`;
      $('#git-calendar-errors').innerHTML = data.errors.map(err => `<div class="git-read-error">${e(err.project_name)}：${e(err.error)}</div>`).join('');
      renderCalendar(); renderDay();
    } catch (err) {
      if (id !== request) return;
      $('#git-calendar-summary').textContent = '提交读取失败';
      $('#git-calendar-errors').innerHTML = `<div class="git-read-error">${e(err.message)}</div><button id="git-calendar-retry" class="ghost-btn" type="button">重新读取</button>`;
      $('#git-calendar-retry').onclick = window.loadGitWorklogs;
      $('#git-day-commits').innerHTML = '<div class="empty-state">未能读取提交，请重试。</div>';
    }
  };
  function renderCalendar() {
    const [year, m] = month.split('-').map(Number);
    const count = new Date(year,m,0).getDate(), offset = (new Date(year,m-1,1).getDay()+6)%7;
    const max = Math.max(1,...Object.values(data?.daily || {}));
    $('#git-worklog-calendar').innerHTML = '<span class="git-calendar-blank"></span>'.repeat(offset) + Array.from({length:count},(_,i) => {
      const day = `${month}-${String(i+1).padStart(2,'0')}`, n = data?.daily[day] || 0;
      return `<button type="button" class="git-calendar-day ${day === selected ? 'selected' : ''} ${day === today() ? 'is-today' : ''} ${n ? 'has-commits' : ''}" data-date="${day}" aria-pressed="${day === selected}" aria-label="${day} ${data ? n + ' 次提交' : '正在读取'}" style="--commit-fill:${n ? (0.08 + n/max*.2).toFixed(3) : 0}"><span>${i+1}${day === today() ? '<small>今天</small>' : ''}</span><strong>${data ? (n ? n + '<small> 次</small>' : '—') : '…'}</strong></button>`;
    }).join('');
  }
  function renderDay() {
    $('#git-day-title').textContent = selected + ' 的提交';
    dateInput.value = selected;
    $('#git-copy-status').textContent = '';
    if (!data) return;
    $('#git-day-previous').disabled = !data.commits.some(commit => commit.date < selected);
    const commits = data.commits.map((commit, index) => ({ ...commit, index })).filter(c => c.date === selected);
    const projectIds = [...new Set(commits.map(c => c.project_id))];
    $('#git-day-count').textContent = `${commits.length} 次提交 · ${projectIds.length} 个项目`;
    $('#git-day-commits').innerHTML = commits.length ? projectIds.map(id => {
      const list = commits.filter(c => c.project_id === id);
      return `<section class="git-commit-group"><h3>${e(list[0].project_name)}<span>${list.length} 次提交</span></h3>${list.map(c => {
        const [title, ...bodyLines] = c.message.split(/\r?\n/);
        const body = bodyLines.join('\n').trim();
        const message = body
          ? `<details class="git-commit-details"><summary>${e(title)}</summary><div class="git-commit-body">${e(body)}</div></details>`
          : `<div class="git-commit-title">${e(title)}</div>`;
        return `<article class="git-commit-entry">${message}<button type="button" class="git-copy-entry" data-copy-commit="${c.index}" aria-label="复制报工：${e(title.slice(0, 40))}" title="复制这条报工"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="8" y="8" width="11" height="12" rx="2"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h2"/></svg></button><div class="git-commit-meta"><time>${e(c.committed_at.slice(11,19))}</time><code>${e(c.sha.slice(0,8))}</code>${c.merge ? '<span>合并提交</span>' : ''}</div></article>`;
      }).join('')}</section>`;
    }).join('') : `<div class="empty-state">${data.errors.length ? '已读取的项目中，' : ''}这一天没有你的 Git 提交。</div>`;
    $('#git-worklog-text').value = commits.length ? projectIds.map(id => {
      const list = commits.filter(c => c.project_id === id);
      return `【${list[0].project_name}】\n` + list.map(c => `${c.merge ? '[合并] ' : ''}${c.message}`).join('\n');
    }).join('\n\n') : '';
    if (dayDrafts.has(selected)) { $('#git-worklog-text').value = dayDrafts.get(selected); $('#git-copy-status').textContent = '已保留本次编辑'; }
    updateContent(true);
  }
  function changeMonth(value, day = null) {
    if (!/^\d{4}-\d{2}$/.test(value)) return;
    month = value; monthInput.value = month;
    selected = day || (month === today().slice(0,7) ? today() : month + '-01');
    window.loadGitWorklogs();
  }
  dateInput.onchange = () => {
    const value = dateInput.value;
    if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return;
    if (value.slice(0, 7) !== month) changeMonth(value.slice(0, 7), value);
    else { selected = value; renderCalendar(); renderDay(); }
  };
  $('#git-day-previous').onclick = () => {
    const previous = data?.commits.map(commit => commit.date).filter(day => day < selected).sort().pop();
    if (previous) { selected = previous; renderCalendar(); renderDay(); }
  };
  $('#git-worklog-text').addEventListener('input', event => {
    dayDrafts.set(selected, event.target.value);
    updateContent();
    $('#git-copy-status').textContent = '已保留本次编辑';
  });
  monthInput.onchange = () => changeMonth(monthInput.value);
  for (const [selector, delta] of [['#git-month-prev',-1],['#git-month-next',1]]) {
    $(selector).onclick = () => {
      const [y,m] = month.split('-').map(Number), date = new Date(y,m-1+delta,1);
      changeMonth(`${date.getFullYear()}-${String(date.getMonth()+1).padStart(2,'0')}`);
    };
  }
  $('#git-calendar-today').onclick = () => changeMonth(today().slice(0,7));
  $('#git-worklog-calendar').onclick = ev => {
    const button = ev.target.closest('[data-date]');
    if (button) { selected = button.dataset.date; renderCalendar(); renderDay(); }
  };
  async function copyEntryText(text) {
    try { await (window.copyWorkbenchText || navigator.clipboard.writeText.bind(navigator.clipboard))(text); return true; } catch (_) { /* 本地浏览器可能禁用 Clipboard API */ }
    const input = document.createElement('textarea');
    input.value = text;
    input.style.cssText = 'position:fixed;left:-9999px;top:0';
    document.body.append(input);
    input.select();
    try { return document.execCommand('copy'); }
    catch (_) { return false; }
    finally { input.remove(); }
  }
  $('#git-day-commits').onclick = async ev => {
    const button = ev.target.closest('[data-copy-commit]');
    if (!button) return;
    const commit = data?.commits[Number(button.dataset.copyCommit)];
    if (!commit || commit.date !== selected) return;
    const text = `【${commit.project_name}】\n${commit.message}`;
    if (await copyEntryText(text)) toast('已复制这条报工');
    else toast('复制失败，请展开提交内容后手动复制', true);
  };
  const copyWorklog = async () => {
    const text = $('#git-worklog-text');
    if (!text.value.trim()) return;
    if (await copyEntryText(text.value)) $('#git-copy-status').textContent = '已复制，可以粘贴到报工系统';
    else { text.focus(); text.select(); $('#git-copy-status').textContent = '请按 ⌘C / Ctrl+C 复制已选中的内容'; }
  };
  copyButton.onclick = copyWorklog;
  window.addEventListener?.('resize', () => { if (state.view === 'worklogs') updateContent(); });
})();
