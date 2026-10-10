const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const source=fs.readFileSync(require('node:path').join(__dirname,'../main.js'),'utf8');
function render(data, releases=[]) {
  const nodes=new Map();
  const context={state:{codeEquivalent:data},window:{homeCalendarRequirements:releases},Date,
    today:()=> '2026-10-08',daySchedule:()=>({workday:true,label:'工作日'}),
    metricNumber:String,compactMetricNumber:String,escapeHtml:s=>String(s).replaceAll('&','&amp;').replaceAll('"','&quot;').replaceAll('<','&lt;'),
    $:key=>{if(!nodes.has(key))nodes.set(key,{innerHTML:'',textContent:'',setAttribute(){}});return nodes.get(key);}};
  vm.createContext(context);
  vm.runInContext(source.slice(source.indexOf('function renderCodeCalendar()'),source.indexOf('function renderProjectAdditions()')),context);
  context.window.renderWorkCalendar();
  return nodes.get('#code-calendar').innerHTML;
}
const release=(id,date,stage='待开发')=>({id,title:'需求 '+id,release_date:date,stage});
test('calendar shows future release milestones alongside past code equivalents',()=>{
  const html=render({available:true,project_count:1,as_of:'2026-10-08',daily:{'2026-10-08':231}},[release('a','2026-10-09'),release('b','2026-10-17')]);
  assert.equal((html.match(/class="calendar-day /g)||[]).length,31);
  assert.match(html,/calendar-equivalent[^>]*>231/);
  assert.match(html,/data-home-release="2026-10-09"/);
  assert.match(html,/data-home-release="2026-10-17"/);
  assert.match(html,/尚未到来/);
});
test('missing activity does not hide release milestones or invent zero equivalents',()=>{
  const html=render(null,[release('a','2026-10-09')]);
  assert.match(html,/data-home-release="2026-10-09"/);
  assert.match(html,/当量暂不可用/);
  assert.doesNotMatch(html,/calendar-equivalent[^>]*>0</);
});
test('same-day releases use one clickable cell and expose count and completion accessibly',()=>{
  const html=render(null,[release('a','2026-10-09'),release('b','2026-10-09'),release('c','2026-10-07','已上线'),release('outside','2026-11-09')]);
  assert.equal((html.match(/data-home-release="2026-10-09"/g)||[]).length,1);
  assert.match(html,/2 项计划上线需求/);
  assert.match(html,/<button type="button" class="calendar-day [^"]*has-release" data-home-release="2026-10-09"/);
  assert.doesNotMatch(html,/calendar-release-slot|>上线/);
  assert.match(html,/1 项已上线需求/);
  assert.match(html,/calendar-release-marker is-completed/);
  assert.doesNotMatch(html,/data-home-release="2026-11-09"/);
});

test('400 is a fixed light-color threshold and higher equivalents deepen gradually',()=>{
  const data={available:true,project_count:1,as_of:'2026-10-08',daily:{'2026-10-01':231,'2026-10-02':279,'2026-10-03':400,'2026-10-04':800,'2026-10-05':1200,'2026-10-06':1600,'2026-10-07':-1000}};
  const levels=html=>[...html.matchAll(/code-heat-(\d+)/g)].map(match=>Number(match[1]));
  const html=render(data);
  assert.deepEqual(levels(html),[17,21,30,53,77,100]);
  delete data.daily['2026-10-06'];
  assert.deepEqual(levels(render(data)),[17,21,30,53,77]);
  assert.doesNotMatch(html,/style=/);
});
