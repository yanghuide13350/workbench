const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

test('date changes retain edited daily text and the previous-commit shortcut skips empty days', async () => {
  const nodes = new Map();
  const node = selector => {
    if (!nodes.has(selector)) nodes.set(selector,{value:'',innerHTML:'',textContent:'',disabled:false,style:{},scrollHeight:300,scrollTop:0,handlers:{},addEventListener(type,fn){this.handlers[type]=fn;}});
    return nodes.get(selector);
  };
  const copied = [];
  const commits = ['2026-09-22','2026-09-24'].map((date,index)=>({date,project_id:1,project_name:'项目',message:`完成事项${index}`,committed_at:`${date}T10:00:00`,sha:'12345678'}));
  const context = {window:{}, document:{}, $:node, today:()=> '2026-09-30', escapeHtml:value=>String(value), Date,
    state:{view:'worklogs'}, api:async()=>({author:'作者',project_count:1,daily:{'2026-09-22':1,'2026-09-24':1},errors:[],commits}),
    navigator:{clipboard:{writeText:async text=>copied.push(text)}}, toast(){}};
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(__dirname,'../git-worklogs.js'),'utf8'),context);
  await context.window.loadGitWorklogs();
  node('#git-day-previous').onclick();
  assert.equal(node('#git-day-date').value,'2026-09-24');
  node('#git-worklog-text').value='整理后的日报';
  node('#git-worklog-text').handlers.input({target:node('#git-worklog-text')});
  node('#git-day-previous').onclick();
  assert.equal(node('#git-day-date').value,'2026-09-22');
  assert.match(node('#git-worklog-text').value,/完成事项0/);
  node('#git-day-date').value='2026-09-24';
  node('#git-day-date').onchange();
  assert.equal(node('#git-worklog-text').value,'整理后的日报');
  assert.equal(node('#git-copy-status').textContent,'已保留本次编辑');
  await node('#git-copy-content').onclick();
  assert.deepEqual(copied,['整理后的日报']);
  assert.equal(node('#git-worklog-text').scrollTop,0);
  assert.equal(node('#git-worklog-text').style.height,'302px');
  node('#git-worklog-text').scrollHeight=1200;
  node('#git-worklog-text').handlers.input({target:node('#git-worklog-text')});
  assert.equal(node('#git-worklog-text').style.height,'640px');
  node('#git-worklog-text').value='  ';
  node('#git-worklog-text').handlers.input({target:node('#git-worklog-text')});
  assert.equal(node('#git-copy-content').disabled,true);
});
