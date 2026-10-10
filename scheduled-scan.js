/* 本机时间：工作日 09:30、13:30、16:00 扫描；软件关闭时不唤醒。 */
(function (root) {
  const times = ['09:30', '13:30', '16:00'];
  const dateKey = date => `${date.getFullYear()}-${String(date.getMonth()+1).padStart(2,'0')}-${String(date.getDate()).padStart(2,'0')}`;
  function dueSlot(date, isWorkday) {
    const key = dateKey(date);
    const time = `${String(date.getHours()).padStart(2,'0')}:${String(date.getMinutes()).padStart(2,'0')}`;
    return isWorkday(key) && times.includes(time) ? `${key} ${time}` : null;
  }
  function startScheduledScan({ isWorkday, scan, now = () => new Date(), storage = root.localStorage, timer = root.setTimeout.bind(root) }) {
    let running = false, lastDate = '', completed = new Set();
    async function check() {
      const date = now(), key = dateKey(date);
      if (key !== lastDate) {
        lastDate = key;
        try {
          const saved = JSON.parse(storage.getItem('workbench-scheduled-scans') || '{}');
          completed = new Set(saved.date === key && Array.isArray(saved.slots) ? saved.slots : []);
        } catch (_) { completed = new Set(); }
      }
      const slot = dueSlot(date, isWorkday);
      if (!slot || completed.has(slot) || running) return;
      running = true;
      try {
        const result = await scan();
        if (result !== false) {
          completed.add(slot);
          try { storage.setItem('workbench-scheduled-scans', JSON.stringify({ date: key, slots: [...completed] })); } catch (_) { /* 无存储权限时仍在当前窗口去重。 */ }
        }
      } finally { running = false; }
    }
    async function tick() {
      try { await check(); }
      finally { timer(tick, 30000); }
    }
    tick();
    return check;
  }
  root.startScheduledScan = startScheduledScan;
  if (typeof module !== 'undefined' && module.exports) module.exports = { dueSlot, startScheduledScan };
})(typeof window !== 'undefined' ? window : globalThis);
