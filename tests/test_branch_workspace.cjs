const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

function workspace(projects) {
  const requests = [];
  const nodes = new Map();
  const node = selector => {
    if (!nodes.has(selector)) nodes.set(selector, {innerHTML:'', textContent:'', open:false, handlers:{}, addEventListener(type,fn){this.handlers[type]=fn;}, classList:{toggle(){}}, setAttribute(){}, close(){this.open=false;}, showModal(){this.open=true;}});
    return nodes.get(selector);
  };
  const state = {projects, branchesLoaded:true, projectFilter:'all', attentionFilter:'all', query:'', selectedKey:'', openGroups:new Set(projects.map(p=>p.id)), openInitialized:true, drafts:new Map()};
  const key = (id, name) => `${id}\u0000${name}`;
  const all = () => projects.flatMap(p=>p.branches.map(b=>({...b,projectId:p.id,projectName:p.name})));
  const context = {state, window:{}, URLSearchParams, api:url=>new Promise((resolve,reject)=>requests.push({url,resolve,reject})), document:{querySelectorAll:()=>[], activeElement:null}, $:node,
    allBranches:all, activeProjects:()=>projects, branchKey:key, selectedBranch:()=>all().find(b=>key(b.projectId,b.name)===state.selectedKey),
    escapeHtml:value=>String(value ?? ''), shortDate:value=>value, branchPages:new Map(), branchFilterSignature:'', BRANCH_PAGE_SIZE:30};
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(path.join(__dirname,'../branches.js'),'utf8'),context);
  return {context,state,node,key,requests};
}
const branch = (name, attention='等待测试') => ({name,attention,sync_status:'仅本地存在',modified:'2026-09-22',days_idle:9,in_dev:true,in_test:false,in_prod:false});

test('loading the branch list leaves the drawer closed and no row selected', () => {
  const w = workspace([{id:1,name:'项目',branches:[branch('feature/a')]}]);
  w.context.renderBranches();
  assert.equal(w.state.selectedKey,'');
  assert.equal(w.node('#branch-detail-dialog').open,false);
  assert.match(w.node('#branch-list').innerHTML,/feature\/a/);
  assert.doesNotMatch(w.node('#branch-list').innerHTML,/aria-current="true"/);
});

test('project pagination retains global row indexes, and filtering closes an obsolete detail without dropping drafts', () => {
  const w = workspace([
    {id:1,name:'项目一',branches:[branch('first')]},
    {id:2,name:'项目二',branches:Array.from({length:35},(_,i)=>branch(`branch-${i}`))},
  ]);
  w.context.renderBranches();
  w.context.branchPages.set(2,1);
  w.context.renderBranches();
  assert.match(w.node('#branch-list').innerHTML,/data-index="31"/);
  assert.match(w.node('#branch-list').innerHTML,/branch-30/);
  assert.doesNotMatch(w.node('#branch-list').innerHTML,/class="branch-name">branch-0</);
  w.state.selectedKey=w.key(1,'first');
  w.state.drafts.set(w.state.selectedKey,{purpose:'未保存的编辑'});
  w.node('#branch-detail-dialog').open=true;
  w.state.query='branch-34';
  w.context.renderBranches();
  assert.equal(w.state.filtered.length,1);
  assert.equal(w.node('#branch-detail-dialog').open,false);
  assert.equal(w.state.drafts.get(w.key(1,'first')).purpose,'未保存的编辑');
});


test('late commits from a previously selected branch cannot replace the current history', async () => {
  const w=workspace([{id:1,name:'项目',branches:[branch('feature/a'),branch('feature/b')]}]);
  w.node('#branch-detail-dialog').open=true;
  const all=w.context.allBranches();
  w.state.selectedKey=w.key(1,'feature/a'); const first=w.context.loadBranchCommits(all[0]);
  w.state.selectedKey=w.key(1,'feature/b'); const second=w.context.loadBranchCommits(all[1]);
  const commit=subject=>({sha:'a'.repeat(40),author:'Tester',committed_at:'2026-10-08T12:00:00+08:00',subject,body:'说明'});
  w.requests[1].resolve({commits:[commit('B 最新提交')]}); await second;
  assert.match(w.node('#branch-recent-commits').innerHTML,/B 最新提交/);
  w.requests[0].resolve({commits:[commit('A 旧请求')]}); await first;
  assert.doesNotMatch(w.node('#branch-recent-commits').innerHTML,/A 旧请求/);
  assert.match(w.requests[0].url,/branch_name=feature%2Fa/);
});

test('history read errors are contained in the history section and a changed tip is read again', async () => {
  const w=workspace([{id:1,name:'项目',branches:[branch('feature/a')]}]);
  w.node('#branch-detail-dialog').open=true;w.state.selectedKey=w.key(1,'feature/a');
  const current=w.context.allBranches()[0];
  const first=w.context.loadBranchCommits(current);w.requests[0].reject(new Error('仓库不可用'));await first;
  assert.match(w.node('#branch-recent-commits').innerHTML,/仓库不可用/);
  assert.match(w.node('#branch-recent-commits').innerHTML,/重新读取/);
  await w.context.loadBranchCommits(current);assert.equal(w.requests.length,1);
  const changed={...current,local:{oid:'b'.repeat(40)}};
  const second=w.context.loadBranchCommits(changed);assert.equal(w.requests.length,2);
  w.requests[1].resolve({commits:[]});await second;
});

test('row actions are grouped and production or manually released branches cannot be released', () => {
  const w=workspace([]);
  const waiting={...branch('feature/waiting'),projectId:1};
  const html=w.context.branchRowHtml(waiting,0);
  assert.match(html,/branch-row-actions/);
  assert.match(html,/data-view-index="0"/);
  assert.doesNotMatch(html,/role="button" tabindex="0"/);
  assert.equal(w.context.branchAlreadyReleased(waiting),false);
  for (const released of [{...waiting,in_prod:true},{...waiting,note:{work_stage:'已发布'}}]) {
    assert.equal(w.context.branchAlreadyReleased(released),true);
    assert.match(w.context.branchRowHtml(released,1),/disabled title="已进入生产分支，无需重复上线"/);
    assert.match(w.context.branchRowHtml(released,1),/>已上线<\/button>/);
  }
  assert.doesNotMatch(w.context.branchRowHtml({...waiting,is_baseline:true},2),/data-release-index/);
});

test('all project branches expose development testing and production without delivery', () => {
  const w=workspace([]);
  const testing={...branch('feature/test'),projectId:1,workflow_mode:'simple',stage:'测试中',in_dev:true,in_test:false,in_prod:false,has_work_branch:true,workflow_actions:['release']};
  assert.equal(w.context.branchAlreadyReleased(testing),false);
  assert.match(w.context.branchRowHtml(testing,0),/>发布到生产<\/button>/);
  const gates=w.context.gatesHtml(testing);
  assert.match(gates,/>开<\/span>/);
  assert.match(gates,/>测<\/span>/);
  assert.match(gates,/>产<\/span>/);
  assert.doesNotMatch(gates,/>交<|交付/);
  assert.equal(w.context.branchStatusLabel(testing),'测试');
  const production={...testing,in_test:true,in_prod:true,stage:'已上线',workflow_actions:[]};
  assert.equal(w.context.branchAlreadyReleased(production),true);
  assert.match(w.context.branchRowHtml(production,0),/disabled>生产<\/button>/);
  const developing={...testing,in_dev:false,stage:'开发中',workflow_actions:['submit']};
  assert.equal(w.context.branchStatusLabel(developing),'开发');
  assert.match(w.context.branchRowHtml(developing,0),/>提测<\/button>/);
});


test('row clicks do not open details; explicit details and copy buttons are independent', async () => {
  const w=workspace([{id:1,name:'项目',branches:[branch('feature/copy-me')]}]);
  let opened=0, copied='';
  w.context.openBranchDetail=()=>{opened++;};
  w.context.window.copyWorkbenchText=async name=>{copied=name;};
  w.context.toast=()=>{};
  w.context.renderBranches(); w.context.initBranchWorkspace();
  const click=(selector,dataset)=>w.node('#branch-list').handlers.click({target:{closest:q=>q===selector?{dataset}:null}});
  click('[data-index]',{index:'0'}); assert.equal(opened,0);
  click('[data-copy-index]',{copyIndex:'0'}); await new Promise(resolve=>setImmediate(resolve));
  assert.equal(copied,'feature/copy-me'); assert.equal(opened,0);
  click('[data-view-index]',{viewIndex:'0'}); assert.equal(opened,1);
});
