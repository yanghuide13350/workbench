const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const planning = require('../requirement_planning.js');
const tick = () => new Promise(resolve => setImmediate(resolve));

function workspace(requirements) {
  const nodes = new Map();
  function node(id) {
    if (!nodes.has(id)) nodes.set(id, {value: id === '#req-sort' ? 'recommended' : '', innerHTML: '', hidden: false, open: false, handlers: {},
      classList: {toggle(){}}, setAttribute(){}, removeAttribute(){}, contains(){return false;}, focus(){}, reset(){},
      addEventListener(type, fn){this.handlers[type]=fn;},
      showModal(){this.open=true;}, close(){if(!this.open)return;this.open=false;this.handlers.close?.();}});
    return nodes.get(id);
  }
  node('#req-form').elements = Object.fromEntries(['progress','project_id','release_date'].map(key=>[key,{}]));
  const data={requirements,projects:[{id:1,name:'项目'}]};
  const state={view:'requirements'};
  const context={window:{addEventListener(){}},document:{hidden:false,addEventListener(){}},state,Date,FormData,RequirementPlanning:planning,
    $:node,escapeHtml:value=>String(value),today:()=> '2026-09-30',api:async()=>data,setInterval(){},toast(){},renderDetail(){},
    setView(view){state.view=view;},allBranches:()=>[]};
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(require('node:path').join(__dirname,'../requirements.js'),'utf8'),context);
  const click=(selector,dataset={},container='#view-requirements')=>(node(container).handlers.click || node(container).onclick)({target:{closest:query=>query===selector?{dataset}:null}});
  return {node,click,context,data};
}
const row=(id,extra={})=>({id,project_id:1,project_name:'项目',title:id,description:'',stage:'开发中',progress:40,priority:'普通',release_date:'2026-10-09',blocked:'',remind_at:'',history:[],updated_at:'2026-09-30',...extra});

test('loading never opens or selects a detail; polling preserves an open detail',async()=>{
  const w=workspace([row('a')]);await tick();
  assert.equal(w.node('#req-detail-dialog').open,false);
  assert.equal(w.node('#req-selected').innerHTML,'');
  w.click('[data-req]',{req:'a'});
  assert.equal(w.node('#req-detail-dialog').open,true);
  w.node('#req-selected').innerHTML+=' retained history state';
  await w.context.window.loadRequirements(true);
  assert.match(w.node('#req-selected').innerHTML,/retained history state/);
  w.data.requirements[0].progress=75;
  await w.context.window.loadRequirements(true);
  assert.doesNotMatch(w.node('#req-selected').innerHTML,/75%|<progress/);
});

test('scope switching clears additional date and priority constraints, and acknowledgment updates attention',async()=>{
  const w=workspace([row('blocked',{blocked:'等待接口'}),row('done',{stage:'已上线'}),row('reminder',{remind_at:'2026-09-01T09:00'})]);await tick();
  w.node('#req-date-filter').value='soon';w.node('#req-priority-filter').value='紧急';
  w.click('[data-scope]',{scope:'attention'});
  assert.equal(w.node('#req-date-filter').value,'');assert.equal(w.node('#req-priority-filter').value,'');
  assert.match(w.node('#req-list').innerHTML,/等待接口/);assert.match(w.node('#req-list').innerHTML,/data-ack/);
  assert.doesNotMatch(w.node('#req-list').innerHTML,/>done</);
  w.data.requirements[2].reminder_ack_for=w.data.requirements[2].remind_at;
  await w.context.window.loadRequirements(true);
  assert.match(w.node('#req-view-summary').innerHTML,/1 项需求/);
  assert.doesNotMatch(w.node('#req-list').innerHTML,/data-ack/);
});

test('home calendar opens a release detail without switching away from home',async()=>{
  const w=workspace([row('soon',{release_date:'2026-10-02'}),row('later')]);await tick();
  w.context.state.view='home';
  w.node('#req-search').value='stale';
  w.click('[data-home-release]',{homeRelease:'2026-10-02'},'#code-calendar');
  assert.equal(w.context.state.view,'home');
  assert.equal(w.node('#req-detail-dialog').open,true);
  assert.match(w.node('#req-selected').innerHTML,/id="req-detail-title">soon/);
});

test('branch entry clears stale filters and opens an already released linked requirement',async()=>{
  const w=workspace([row('done',{stage:'已上线',branch_name:'feature/done'})]);await tick();
  w.node('#req-search').value='stale';w.node('#req-date-filter').value='soon';
  w.context.window.openRequirementFromBranch(1,'feature/done');
  assert.equal(w.node('#req-detail-dialog').open,true);
  assert.equal(w.node('#req-project-filter').value,'1');
  assert.match(w.node('#req-selected').innerHTML,/id="req-detail-title">done/);
  assert.match(w.node('#req-list').innerHTML,/>done</);
});

test('home calendar keeps all releases and groups same-day items for selection',async()=>{
  const w=workspace([row('a'),row('b'),row('done',{stage:'已上线'})]);await tick();
  assert.equal(w.context.window.homeCalendarRequirements.length,3);
  w.context.state.view='home';
  w.click('[data-home-release]',{homeRelease:'2026-10-09'},'#code-calendar');
  assert.equal(w.node('#home-release-dialog').open,true);
  assert.match(w.node('#home-release-title').textContent,/3 项上线需求/);
  assert.match(w.node('#home-release-list').innerHTML,/data-req="done"/);
  w.click('[data-req]',{req:'b'},'#home-release-list');
  assert.equal(w.node('#home-release-dialog').open,false);
  assert.equal(w.node('#req-detail-dialog').open,true);
  assert.match(w.node('#req-selected').innerHTML,/id="req-detail-title">b/);
  w.data.requirements=[];await w.context.window.loadRequirements(true);
  assert.equal(w.context.window.homeCalendarRequirements.length,0);
});

test('missing branch enters attention while inaccessible repository is not treated as missing',async()=>{
  const w=workspace([row('missing',{branch_name:'old',branch_status:'missing'}),row('unknown',{branch_name:'unreadable',branch_status:'unknown'})]);await tick();
  w.click('[data-scope]',{scope:'attention'});
  assert.match(w.node('#req-list').innerHTML,/>missing</);
  assert.doesNotMatch(w.node('#req-list').innerHTML,/>unknown</);
  w.click('[data-req]',{req:'missing'});
  assert.match(w.node('#req-selected').innerHTML,/未找到/);
  assert.match(w.node('#req-selected').innerHTML,/data-link-branch="missing"/);
  assert.match(w.node('#req-selected').innerHTML,/data-unlink-branch="missing"/);
  assert.doesNotMatch(w.node('#req-selected').innerHTML,/data-jump-branch="missing"/);
  w.click('[data-req]',{req:'unknown'});
  assert.match(w.node('#req-selected').innerHTML,/暂无法核对/);
  assert.doesNotMatch(w.node('#req-selected').innerHTML,/未找到/);
});


test('jumping from a requirement opens the matching branch drawer and its page',async()=>{
  const w=workspace([row('linked',{branch_name:'feature/linked'})]);await tick();
  const branches=Array.from({length:35},(_,index)=>({projectId:1,name:index===34?'feature/linked':`branch-${index}`}));
  w.context.allBranches=()=>branches;
  w.context.branchKey=(id,name)=>`${id}\0${name}`;
  w.context.branchPages=new Map();
  w.context.BRANCH_PAGE_SIZE=30;
  w.context.state.openGroups=new Set();
  w.context.renderBranches=()=>{w.context.state.filtered=branches;};
  let opened;
  w.context.window.openBranchDetail=branch=>{opened=branch;};
  w.click('[data-jump-branch]',{jumpBranch:'linked'});
  assert.equal(w.context.state.view,'branches');
  assert.equal(w.context.branchPages.get(1),1);
  assert.equal(opened.name,'feature/linked');
});

test('branch suggestions filter and select locally without saving the association', async()=>{
  const w=workspace([row('a')]);await tick();
  w.data.branches=['dev','feature/files','feature/items'];
  w.click('[data-link-branch]',{linkBranch:'a'});await tick();
  w.node('#req-link-mode').value='existing';w.node('#req-link-mode').onchange();
  const input=w.node('#req-link-name'),list=w.node('#req-link-options');
  input.handlers.focus();
  assert.equal(list.hidden,false);
  assert.match(list.innerHTML,/feature\/items/);
  input.value='FILES';input.handlers.input();
  assert.match(list.innerHTML,/feature\/files/);
  assert.doesNotMatch(list.innerHTML,/feature\/items/);
  list.handlers.click({preventDefault(){},target:{closest:()=>({dataset:{branchChoice:'0'}})}});
  assert.equal(input.value,'feature/files');
  assert.equal(list.hidden,true);
  assert.equal(w.node('#req-link-dialog').open,true);
  input.value='no-such-branch';input.handlers.input();
  assert.match(list.innerHTML,/没有匹配/);
  input.handlers.blur();assert.equal(list.hidden,true);
});

test('branch keyboard selection prevents submission and suggestions stay closed for new branches', async()=>{
  const w=workspace([row('a')]);await tick();w.data.branches=['dev','feature/items'];
  w.click('[data-link-branch]',{linkBranch:'a'});await tick();
  w.node('#req-link-mode').value='existing';w.node('#req-link-mode').onchange();
  const input=w.node('#req-link-name'),list=w.node('#req-link-options');
  list.querySelectorAll=()=>[0,1].map(index=>({id:'option-'+index,setAttribute(){},scrollIntoView(){}}));
  let prevented=0;
  input.handlers.keydown({key:'ArrowDown',preventDefault(){prevented++;}});
  input.handlers.keydown({key:'Enter',preventDefault(){prevented++;}});
  assert.equal(input.value,'dev');assert.equal(prevented,2);assert.equal(list.hidden,true);
  w.node('#req-link-mode').value='new';w.node('#req-link-mode').onchange();
  input.value='feature/new';input.handlers.focus();assert.equal(list.hidden,true);
  assert.equal(input.value,'feature/new');
});

test('requirement actions expose postpone release delete and a separate recovery area', async()=>{
  const w=workspace([row('a',{branch_name:'feature/a',branch_status:'present'})]);
  w.data.deleted_requirements=[row('removed')];
  await w.context.window.loadRequirements();
  assert.doesNotMatch(w.node('#req-list').innerHTML,/更新进度/);
  for(const action of ['data-postpone','data-release-req','data-delete-req'])assert.match(w.node('#req-list').innerHTML,new RegExp(action));
  assert.equal(w.node('#req-deleted').hidden,false);
  assert.match(w.node('#req-deleted-list').innerHTML,/data-restore-req="removed"/);
  w.click('[data-postpone]',{postpone:'a'});
  assert.equal(w.node('#req-action-dialog').open,true);
  assert.equal(w.node('#req-postpone-date').min,'');
  assert.equal(w.node('#req-postpone-date').required,true);
  w.node('#req-action-dialog').close();
  w.click('[data-delete-req]',{deleteReq:'a'});
  assert.equal(w.node('#req-postpone-field').hidden,true);
  assert.match(w.node('#req-action-description').textContent,/关联的 Git 分支会保留/);
});

test('release is hidden for unlinked missing unknown and completed branches in list and detail', async()=>{
  for (const extra of [{branch_name:''},{branch_name:'feature/a',branch_status:'missing'},{branch_name:'feature/a',branch_status:'unknown'},{branch_name:'feature/a',branch_status:'present',stage:'已上线'}]) {
    const w=workspace([row('a',extra)]); await tick();
    assert.doesNotMatch(w.node('#req-list').innerHTML,/data-release-req/);
    w.click('[data-req]',{req:'a'});
    assert.doesNotMatch(w.node('#req-selected').innerHTML,/data-release-req/);
  }
  const w=workspace([row('ready',{branch_name:'feature/a',branch_status:'present'})]); await tick();
  assert.match(w.node('#req-list').innerHTML,/data-release-req="ready"/);
  w.click('[data-req]',{req:'ready'});
  assert.match(w.node('#req-selected').innerHTML,/req-action-primary/);
});

test('stale release click shows an inline failure inside an open requirement detail', async()=>{
  const w=workspace([row('a',{branch_name:''})]); await tick();
  w.click('[data-req]',{req:'a'});
  w.click('[data-release-req]',{releaseReq:'a'});
  assert.match(w.node('#req-release-feedback').textContent,/尚未关联开发分支/);
  assert.equal(w.node('#req-detail-dialog').open,true);
});

test('all project requirements show three stages and complete on merging production', async()=>{
  const w=workspace([
    row('developing',{workflow_mode:'simple',workflow_actions:['submit'],branch_name:'feature/developing',branch_status:'present',stage:'开发中'}),
    row('testing',{workflow_mode:'simple',workflow_actions:['release'],branch_name:'feature/testing',branch_status:'present',stage:'测试中'}),
    row('production',{workflow_mode:'simple',workflow_actions:[],branch_name:'feature/production',branch_status:'present',stage:'已上线'}),
  ]);await tick();
  assert.match(w.node('#req-list').innerHTML,/提测/);
  assert.match(w.node('#req-list').innerHTML,/发布到生产/);
  assert.doesNotMatch(w.node('#req-list').innerHTML,/确认测试通过|交付|待生产|<progress|req-row-progress|<span>进度<\/span>/);
  assert.match(w.node('#req-list').innerHTML,/调整期限/);
  w.click('[data-scope]',{scope:'completed'});
  assert.match(w.node('#req-list').innerHTML,/>production</);
  assert.match(w.node('#req-list').innerHTML,/req-row-stage">生产</);
  assert.doesNotMatch(w.node('#req-list').innerHTML,/data-release-req="production"/);
  assert.match(w.node('#req-board').innerHTML,/<h3>开发/);
  assert.match(w.node('#req-board').innerHTML,/<h3>测试/);
  assert.match(w.node('#req-board').innerHTML,/<h3>生产/);
});
