const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const source = name => fs.readFileSync(path.join(__dirname, '..', name), 'utf8');
const tick = () => new Promise(resolve => setImmediate(resolve));
function deferred() { let resolve, reject; const promise = new Promise((a,b) => {resolve=a;reject=b;}); return {promise, resolve, reject}; }

function dataContext() {
  const requests = [];
  const context = {state:{}, dataRequestId:0, api:() => {const pending=deferred();requests.push(pending);return pending.promise;},
    $:() => ({}), renderMetrics(){}, renderProjectSelectors(){}, renderBranches(){}, renderSettings(){}, window:{}};
  vm.createContext(context);
  const code=source('main.js');
  vm.runInContext(code.slice(code.indexOf('async function loadData('), code.indexOf('async function loadActivity(')), context);
  return {context, requests};
}

test('bootstrap accepts only the newest response', async () => {
  const {context,requests}=dataContext();
  const older=context.loadData(), newer=context.loadData();
  requests[1].resolve({projects:[{name:'new'}]});await newer;
  requests[0].resolve({projects:[{name:'old'}]});await older;
  assert.equal(context.state.projects[0].name,'new');
});

test('obsolete bootstrap failures do not replace a successful new page', async () => {
  const {context,requests}=dataContext();
  const older=context.loadData(), newer=context.loadData();
  requests[1].resolve({projects:[{name:'new'}]});await newer;
  requests[0].reject(new Error('old failed'));await older;
  assert.equal(context.state.projects[0].name,'new');
});

function reportContext() {
  const nodes=new Map(), requests=[], copied=[];
  const element = id => {
    if(!nodes.has(id)) nodes.set(id,{id, value:id==='task-report-project'?'all':'', hidden:false, disabled:false, options:[], textContent:'', innerHTML:'', handlers:{},
      setAttribute(){},focus(){},showModal(){},close(){},querySelectorAll(){return [];},
      addEventListener(type,handler){this.handlers[type]=handler;}});
    return nodes.get(id);
  };
  const context={window:{}, state:{projects:[]}, URLSearchParams, Date, console,
    document:{getElementById:element,querySelectorAll:()=>[],addEventListener(){}},
    navigator:{clipboard:{writeText:async text=>{copied.push(text);}}},
    api:(url)=>{const pending=deferred();requests.push({url,...pending});return pending.promise;},
    save:(url,body)=>{const pending=deferred();requests.push({url,body,...pending});return pending.promise;}};
  vm.createContext(context);vm.runInContext(source('task-reports.js'),context);
  const generate=()=>element('task-report-controls').handlers.submit({preventDefault(){}});
  const report=(title,id='snapshot')=>({report_id:id,headers:[],errors:[],author:'作者',rows:[{project_id:1,title_source:'提交主题草稿',commits:[],cells:['项目',title,'作者','','','开发中','feature/a','']} ]});
  return {context,element,requests,generate,report,copied};
}

test('filter change discards an in-flight local report', async()=>{
  const {element,requests,generate,report}=reportContext();
  const pending=generate();element('task-report-controls').handlers.change();
  requests[0].resolve(report('old'));await pending;
  assert.equal(element('task-report-copy').disabled,true);
  assert.match(element('task-report-body').innerHTML,/筛选已变更/);
});

test('AI uses the displayed snapshot, leaves copying available and preserves selection', async()=>{
  const {element,requests,generate,report}=reportContext();
  const local=generate();requests[0].resolve(report('local'));await local;
  const refining=element('task-report-ai').handlers.click();
  assert.equal(requests[1].body.report_id,'snapshot');
  assert.equal(element('task-report-copy').disabled,false);
  assert.equal(element('task-report-project').disabled,false);
  element('task-report-body').handlers.change({target:{type:'checkbox',checked:false,closest:()=>({dataset:{row:'0'}})}});
  requests[1].resolve({...report('refined'),ai_status:'success'});await refining;
  assert.equal(element('task-report-copy').disabled,true);
  assert.match(element('task-report-body').innerHTML,/refined/);
  assert.match(element('task-report-message').textContent,/0 \/ 1/);
});

test('a late AI response cannot replace a newly generated draft', async()=>{
  const {element,requests,generate,report}=reportContext();
  const local=generate();requests[0].resolve(report('first','first-id'));await local;
  const refining=element('task-report-ai').handlers.click();
  const next=generate();requests[2].resolve(report('new','new-id'));await next;
  requests[1].resolve({...report('obsolete','first-id'),ai_status:'success'});await refining;
  assert.match(element('task-report-body').innerHTML,/new/);
  assert.doesNotMatch(element('task-report-body').innerHTML,/obsolete/);
});

test('failed AI refinement leaves the local draft usable', async()=>{
  const {element,requests,generate,report}=reportContext();
  const local=generate();requests[0].resolve(report('local'));await local;
  const refining=element('task-report-ai').handlers.click();requests[1].reject(new Error('offline'));await refining;
  assert.match(element('task-report-body').innerHTML,/local/);
  assert.equal(element('task-report-copy').disabled,false);
  assert.match(element('task-report-errors').textContent,/本地草稿仍可复制/);
});


test('compact report keeps eight export columns and bulk selection controls the copied rows', async () => {
  const {element, requests, generate, report, copied} = reportContext();
  const data = report('需求标题');
  data.headers = ['系统/项目','需求标题','负责人员','开始时间','完成时间','状态','代码分支','备注(遗留问题)'];
  data.rows[0].cells = ['项目','需求标题','作者','2026-09-21','2026-09-24','开发中','feature/a','等待接口'];
  data.rows.push({...data.rows[0], cells:['项目','另一个需求','作者','2026-09-22','2026-09-24','待发布','feature/b','']});
  const pending = generate(); requests[0].resolve(data); await pending;
  assert.equal(element('task-report-select-all').checked, true);
  await element('task-report-copy').handlers.click();
  assert.equal(copied[0].split('\n').length, 2);
  assert.equal(copied[0].split('\n')[0].split('\t').length, 8);
  assert.match(copied[0], /作者\t2026-09-21\t2026-09-24\t开发中\tfeature\/a\t等待接口/);
  element('task-report-select-all').handlers.change({target:{checked:false}});
  assert.equal(element('task-report-copy').disabled, true);
  assert.equal(element('task-report-select-all').checked, false);
  element('task-report-body').handlers.change({target:{type:'checkbox',checked:true,closest:()=>({dataset:{row:'1'}})}});
  assert.equal(element('task-report-select-all').indeterminate, true);
  await element('task-report-copy').handlers.click();
  assert.equal(copied[1].split('\n').length, 1);
  assert.match(copied[1], /另一个需求/);
  assert.equal(copied[0].split('\n')[0], data.rows[0].cells.join('\t'));
  assert.equal(copied[1], data.rows[1].cells.join('\t'));
  assert.ok(!copied[0].includes(data.headers.join('\t')));
});
