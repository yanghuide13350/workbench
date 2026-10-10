(() => {
  const dialog = $('#project-order-dialog'), list = $('#project-order-list'), status = $('#project-order-status');
  let order = [], savedOrder = [], dragging = null, busy = false;
  const same = (a,b) => a.length === b.length && a.every((id,i) => id === b[i]);
  function render() {
    list.innerHTML = order.map(id => {
      const project = state.projects.find(p => p.id === id);
      return `<div class="project-order-item" role="listitem" data-project-order="${id}"><span>${escapeHtml(project.name)}${project.archived ? '（已停用）' : ''}</span><button class="project-order-handle" type="button" data-order-handle="${id}" aria-label="拖动排序 ${escapeHtml(project.name)}" title="按住拖动；也可用上下方向键调整"><svg viewBox="0 0 20 20" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true"><path d="M4 6h12M4 10h12M4 14h12"/></svg></button></div>`;
    }).join('');
  }
  async function persist() {
    if (same(order,savedOrder)) return;
    busy = true; list.classList.add('is-saving'); status.textContent = '正在保存…';
    $('#project-order-close').disabled = $('#project-order-done').disabled = true;
    try {
      await save('/api/projects/reorder', {project_ids:order, expected_order:savedOrder});
      savedOrder = [...order];
      state.projects.sort((a,b) => order.indexOf(a.id) - order.indexOf(b.id));
      renderProjectSelectors(); renderBranches(); renderSettings();
      window.prepareTaskReports?.();
      status.textContent = '顺序已保存';
      window.loadRequirements?.(true);
    } catch (error) {
      order = [...savedOrder]; render();
      status.textContent = '保存失败：' + error.message;
    } finally {
      busy = false; list.classList.remove('is-saving');
      $('#project-order-close').disabled = $('#project-order-done').disabled = false;
    }
  }
  $('#project-order-open').addEventListener('click', async () => {
    if (!state.branchesLoaded) { toast('项目正在加载，请稍后重试'); return; }
    savedOrder = state.projects.map(p => p.id); order = [...savedOrder];
    status.textContent = ''; render(); dialog.showModal();
  });
  const close = () => { if (!busy && !dragging) dialog.close(); };
  $('#project-order-close').addEventListener('click', close);
  $('#project-order-done').addEventListener('click', close);
  dialog.addEventListener('cancel', event => { if (busy || dragging) event.preventDefault(); });
  const motion = !window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const animations = new WeakMap();
  const rows = () => [...list.querySelectorAll('[data-project-order]')];
  function lift() {
    const d = dragging;
    if (!d || d.started) return;
    clearTimeout(d.timer); d.started = true;
    const box = d.row.getBoundingClientRect(), panel = dialog.getBoundingClientRect();
    d.height = box.height; d.originTop = box.top; d.grab = d.startY - box.top;
    d.floating = d.row.cloneNode(true);
    d.floating.removeAttribute('data-project-order');
    d.floating.setAttribute('aria-hidden','true');
    d.floating.classList.add('project-order-floating');
    Object.assign(d.floating.style, {left:`${box.left-panel.left}px`, top:`${box.top-panel.top}px`, width:`${box.width}px`, height:`${box.height}px`});
    dialog.append(d.floating);
    d.row.classList.add('is-placeholder');
    list.classList.add('is-sorting');
    d.frame = requestAnimationFrame(frame);
  }
  function update() {
    const d = dragging;
    if (!d?.started || d.settling) return;
    const bounds = list.getBoundingClientRect();
    const scrollSpeed = d.y < bounds.top+32 ? -7 : d.y > bounds.bottom-32 ? 7 : 0;
    if (scrollSpeed) list.scrollTop += scrollSpeed;
    // The lifted row stays under the pointer; only its empty slot changes position.
    d.delta = d.y - d.grab - d.originTop;
    d.floating.style.transform = `translate3d(0,${d.delta}px,0)`;
    const center = d.y - d.grab + d.height/2;
    const siblings = rows().filter(row => row !== d.row);
    const target = siblings.find(row => center < bounds.top + row.offsetTop - list.scrollTop + row.offsetHeight/2);
    if (d.row.nextElementSibling === (target || null)) return;
    const before = new Map(siblings.map(row => [row,row.getBoundingClientRect().top]));
    list.insertBefore(d.row,target || null);
    for (const row of siblings) {
      animations.get(row)?.cancel();
      const to = bounds.top + row.offsetTop - list.scrollTop;
      const shift = before.get(row) - to;
      if (motion && Math.abs(shift)>1) {
        animations.set(row,row.animate([{transform:`translateY(${shift}px)`},{transform:'translateY(0)'}],{duration:180,easing:'cubic-bezier(.2,.8,.2,1)'}));
      }
    }
  }
  function frame() {
    if (!dragging?.started || dragging.settling) return;
    update(); dragging.frame = requestAnimationFrame(frame);
  }
  list.addEventListener('pointerdown', event => {
    const handle = event.target.closest('[data-order-handle]');
    if (!handle || busy || dragging || event.button !== 0) return;
    event.preventDefault();
    dragging = {row:handle.closest('[data-project-order]'), pointer:event.pointerId, started:false, startY:event.clientY, y:event.clientY};
    list.setPointerCapture(event.pointerId);
    dragging.timer = setTimeout(lift,180);
  });
  list.addEventListener('pointermove', event => {
    if (!dragging || event.pointerId !== dragging.pointer || dragging.settling) return;
    dragging.y = event.clientY;
    if (!dragging.started && event.pointerType === 'mouse' && Math.abs(event.clientY-dragging.startY)>3) lift();
    if (dragging.started) event.preventDefault();
  });
  async function end(event, cancel = false) {
    const d = dragging;
    if (!d || event.pointerId !== d.pointer || d.settling) return;
    clearTimeout(d.timer);
    if (d.started) {
      if (!cancel) { d.y = event.clientY; update(); }
      cancelAnimationFrame(d.frame); d.settling = true;
      if (cancel) {
        for (const id of order) list.append(rows().find(row => Number(row.dataset.projectOrder)===id));
      }
      const targetTop = d.row.getBoundingClientRect().top - d.originTop;
      if (motion) await d.floating.animate([{transform:`translate3d(0,${d.delta || 0}px,0)`},{transform:`translate3d(0,${targetTop}px,0)`}],{duration:150,easing:'cubic-bezier(.2,.8,.2,1)',fill:'forwards'}).finished.catch(()=>{});
      d.floating.remove(); d.row.classList.remove('is-placeholder'); list.classList.remove('is-sorting');
    }
    dragging = null;
    if (list.hasPointerCapture(d.pointer)) list.releasePointerCapture(d.pointer);
    if (cancel) return;
    order = rows().map(row => Number(row.dataset.projectOrder));
    await persist();
  }
  list.addEventListener('pointerup', event => end(event));
  list.addEventListener('pointercancel', event => end(event,true));
  list.addEventListener('lostpointercapture', event => end(event,true));
  list.addEventListener('keydown', async event => {
    const handle = event.target.closest('[data-order-handle]');
    if (!handle || busy || !['ArrowUp','ArrowDown'].includes(event.key)) return;
    event.preventDefault();
    const id = Number(handle.dataset.orderHandle), from = order.indexOf(id), to = from + (event.key === 'ArrowUp' ? -1 : 1);
    if (to < 0 || to >= order.length) return;
    [order[from],order[to]] = [order[to],order[from]]; render();
    list.querySelector(`[data-order-handle="${id}"]`).focus();
    await persist();
  });
})();
