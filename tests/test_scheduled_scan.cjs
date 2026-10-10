const test = require('node:test');
const assert = require('node:assert/strict');
const { dueSlot, startScheduledScan } = require('../scheduled-scan.js');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(require('node:path').join(__dirname, '../main.js'), 'utf8');
const calendar = vm.createContext({ Date });
vm.runInContext(source.slice(source.indexOf('const officialHolidays2026'), source.indexOf('const branchKey')), calendar);
const workday = key => vm.runInContext(`daySchedule(${JSON.stringify(key)}).workday`, calendar);
const at = time => new Date(`2026-10-09T${time}:00`);
test('only the three requested times trigger, excluding holidays and weekends but including makeup workdays', () => {
  for (const time of ['09:30','13:30','16:00']) assert.equal(dueSlot(at(time), workday), `2026-10-09 ${time}`);
  for (const time of ['09:29','09:31','13:31','16:01','18:00']) assert.equal(dueSlot(at(time), workday), null);
  assert.equal(dueSlot(new Date('2026-10-01T09:30:00'), workday), null);
  assert.equal(dueSlot(new Date('2026-10-11T09:30:00'), workday), null);
  assert.equal(dueSlot(new Date('2026-10-10T09:30:00'), workday), '2026-10-10 09:30');
});
test('each slot runs once across checks and reloads; manual busy scans retry within the slot', async () => {
  let date = at('09:29'), count = 0, busy = false;
  const values = new Map(), storage = { getItem:k=>values.get(k), setItem:(k,v)=>values.set(k,v) };
  const options = { isWorkday:workday, now:()=>date, storage, timer:()=>{}, scan:async()=>{ if (busy) return false; count++; } };
  const check = startScheduledScan(options);
  date = at('09:30'); busy = true; await check(); assert.equal(count,0);
  busy = false; await check(); await check(); assert.equal(count,1);
  const reloaded = startScheduledScan(options); await reloaded(); assert.equal(count,1);
  date = at('13:30'); await check(); assert.equal(count,2);
  date = at('16:00'); await check(); assert.equal(count,3);
  date = new Date('2026-10-10T09:30:00'); await check(); assert.equal(count,4);
});
