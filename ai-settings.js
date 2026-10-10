(() => {
  const form = document.querySelector('#ai-settings-form');
  const status = document.querySelector('#ai-settings-status');
  let loading = false;
  function show(config) {
    for (const name of ['protocol', 'base_url', 'model', 'thinking_mode']) form.elements[name].value = config[name] || (name === 'thinking_mode' ? 'disabled' : '');
    form.elements.api_key.value = '';
    form.elements.api_key.placeholder = config.has_key ? '已保存密钥，留空保留' : '输入 API 密钥';
  }
  function setStatus(kind, text) {
    status.hidden = !text;
    status.dataset.state = kind;
    status.querySelector('.ai-status-icon').textContent = {pending: '◌', success: '✓', error: '!'}[kind] || '';
    status.querySelector('.ai-status-text').textContent = text;
  }
  async function run(action, pendingText) {
    if (loading || modelLoading) return;
    loading = true; form.querySelectorAll('button').forEach(b => b.disabled = true);
    setStatus('pending', pendingText);
    try { await action(); } catch (err) { setStatus('error', err.message); }
    finally { loading = false; form.querySelectorAll('button').forEach(b => b.disabled = false); }
  }
  form.addEventListener('submit', event => {
    event.preventDefault(); run(async () => {
      const config = await save('/api/ai/settings', Object.fromEntries(new FormData(form)));
      show(config); setStatus('success', '配置已保存');
    }, '正在保存…');
  });
  document.querySelector('#ai-test').addEventListener('click', () => run(async () => {
    show(await save('/api/ai/settings', Object.fromEntries(new FormData(form))));
    await save('/api/ai/test', {}); setStatus('success', '连接成功');
  }, '正在测试连接…'));
  form.addEventListener('input', () => { if (!loading) setStatus('', ''); });
  form.addEventListener('change', () => { if (!loading) setStatus('', ''); });
  api('/api/ai/settings').then(show).catch(err => setStatus('error', err.message));
  const modelInput = document.querySelector('#ai-model');
  const modelFetch = document.querySelector('#ai-model-fetch');
  const modelOptions = document.querySelector('#ai-model-options');
  const modelPicker = document.querySelector('.ai-model-picker');
  let models = [], modelLoading = false, modelRequest = 0, activeModel = -1;
  function closeModels() {
    modelOptions.hidden = true;
    modelInput.setAttribute('aria-expanded', 'false');
    modelInput.removeAttribute('aria-activedescendant');
    activeModel = -1;
  }
  function renderModels(filter = '') {
    modelOptions.replaceChildren();
    const filtered = models.filter(name => name.toLowerCase().includes(filter.toLowerCase()));
    for (const [index, name] of filtered.entries()) {
      const option = document.createElement('button');
      option.type = 'button'; option.role = 'option'; option.id = 'ai-model-option-' + index;
      option.textContent = name; option.title = name;
      option.setAttribute('aria-selected', String(name === modelInput.value));
      option.addEventListener('click', () => {
        modelInput.value = name; closeModels(); setStatus('', ''); modelInput.focus();
      });
      modelOptions.append(option);
    }
    if (!filtered.length) {
      const empty = document.createElement('span'); empty.textContent = '没有匹配模型，可手动输入';
      modelOptions.append(empty);
    }
    modelOptions.hidden = false; modelInput.setAttribute('aria-expanded', 'true'); activeModel = -1;
  }
  modelFetch.addEventListener('click', async () => {
    if (modelLoading || loading) return;
    if (models.length && !modelOptions.hidden) { closeModels(); return; }
    modelLoading = true; form.querySelectorAll('button').forEach(button => button.disabled = true); modelFetch.classList.add('is-loading');
    closeModels(); setStatus('pending', '正在获取模型…');
    const requestId = ++modelRequest;
    try {
      const result = await save('/api/ai/models', Object.fromEntries(new FormData(form)));
      if (requestId !== modelRequest) return;
      models = result.models; renderModels(); setStatus('', ''); modelInput.focus();
    } catch (err) { if (requestId === modelRequest) setStatus('error', err.message); }
    finally {
      modelLoading = false; form.querySelectorAll('button').forEach(button => button.disabled = loading); modelFetch.classList.remove('is-loading');
    }
  });
  modelInput.addEventListener('input', () => { if (models.length) renderModels(modelInput.value); });
  modelInput.addEventListener('keydown', event => {
    if (event.key === 'Escape') { closeModels(); return; }
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      if (!models.length) return;
      event.preventDefault(); if (modelOptions.hidden) renderModels();
      const options = [...modelOptions.querySelectorAll('button')];
      if (!options.length) return;
      activeModel = (activeModel + (event.key === 'ArrowDown' ? 1 : -1) + options.length) % options.length;
      options.forEach((option, index) => option.setAttribute('aria-selected', String(index === activeModel)));
      modelInput.setAttribute('aria-activedescendant', options[activeModel].id);
      options[activeModel].scrollIntoView({block:'nearest'});
    } else if (event.key === 'Enter' && !modelOptions.hidden && activeModel >= 0) {
      event.preventDefault(); modelOptions.querySelectorAll('button')[activeModel].click();
    }
  });
  form.addEventListener('input', event => {
    if (['protocol', 'base_url', 'api_key'].includes(event.target.name)) { ++modelRequest; models = []; closeModels(); }
  });
  form.addEventListener('change', event => {
    if (event.target.name === 'protocol') { ++modelRequest; models = []; closeModels(); }
  });
  document.addEventListener('click', event => { if (!modelPicker.contains(event.target)) closeModels(); });
  modelPicker.addEventListener('focusout', event => { if (!modelPicker.contains(event.relatedTarget)) closeModels(); });
  let branchRequest = 0;
  for (const [buttonId, inputId, formId] of [
    ['#req-branch-ai', '#req-branch-name', '#req-form'],
    ['#req-link-ai', '#req-link-name', '#req-link-form']
  ]) {
    const button = document.querySelector(buttonId), input = document.querySelector(inputId);
    const message = document.querySelector(buttonId + '-status');
    button.addEventListener('click', async () => {
      const current = window.requirementAIBrief?.(formId);
      if (!current?.title?.trim()) { message.textContent = '先填写需求标题，再生成分支名。'; return; }
      const id = ++branchRequest, previous = input.value;
      button.disabled = true; message.textContent = '正在生成…';
      try {
        const result = await save('/api/ai/branch-name', current);
        if (id !== branchRequest || input.value !== previous || JSON.stringify(window.requirementAIBrief?.(formId)) !== JSON.stringify(current) || !document.querySelector(formId).closest('dialog').open) {
          message.textContent = '需求或分支名已变化，请重新生成。'; return;
        }
        input.value = result.branch_name; message.textContent = '已生成，可修改后保存。';
      } catch (err) { message.textContent = /Load failed|Failed to fetch/i.test(err.message) ? 'AI 请求未完成，请检查连接后重试。' : err.message; }
      finally { button.disabled = false; }
    });
  }
})();
