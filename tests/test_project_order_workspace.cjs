const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

function workspace({fail=false}={}) {
  const nodes=new Map(), frames=new Map(), requests=[];
  let sequence=0;
  function node(selector) {
    if(!nodes.has(selector)) nodes.set(selector,{handlers:{},children:[],style:{},dataset:{},
      classList:{add(){},remove(){}},setAttribute(){},removeAttribute(){},focus(){},
      addEventListener(name,fn){this.handlers[name]=fn;},showModal(){this.open=true;},close(){this.open=false;},
      getBoundingClientRect(){return {top:0,left:0,width:300,height:400,bottom:400};},
      append(child){if(child.parent){child.parent.children=child.parent.children.filter(r=>r!==child);} this.children.push(child);child.parent=this;},
      insertBefore(child,target){this.children=this.children.filter(r=>r!==child); const i=target?this.children.indexOf(target):this.children.length;this.children.splice(i,0,child);child.parent=this;},
      querySelectorAll(){return this.children;},querySelector(){return {focus(){}};},
      setPointerCapture(){this.captured=true;},hasPointerCapture(){return this.captured;},releasePointerCapture(){this.captured=false;},scrollTop:0,
      set innerHTML(html){this.children=[...html.matchAll(/data-project-order="(\d+)"/g)].map(m=>row(Number(m[1]),this));}});
    return nodes.get(selector);
  }
  function row(id,parent) {
    return {dataset:{projectOrder:String(id)},parent,style:{},classList:{add(){},remove(){}},
      get offsetTop(){return this.parent.children.indexOf(this)*56;},offsetHeight:56,
      get nextElementSibling(){return this.parent.children[this.parent.children.indexOf(this)+1]||null;},
      getBoundingClientRect(){return {top:this.offsetTop,left:0,width:300,height:56};},
      cloneNode(){const clone=row(id,parent);clone.dataset={};return clone;},
      setAttribute(){},removeAttribute(){},
      animate(){return {finished:Promise.resolve(),cancel(){}};},
      remove(){this.parent.children=this.parent.children.filter(r=>r!==this);}};
  }
  const state={branchesLoaded:true,projects:[1,2,3].map(id=>({id,name:'项目'+id}))};
  const context={state,$:node,window:{matchMedia:()=>({matches:false})},escapeHtml:String,toast(){},
    renderProjectSelectors(){},renderBranches(){},renderSettings(){},setTimeout(){return 1;},clearTimeout(){},
    requestAnimationFrame(fn){frames.set(++sequence,fn);return sequence;},cancelAnimationFrame(id){frames.delete(id);},
    save:async(url,body)=>{requests.push({url,body});if(fail)throw Error('failed');}};
  vm.createContext(context);vm.runInContext(fs.readFileSync('project-order.js','utf8'),context);
  node('#project-order-open').handlers.click();
  const list=node('#project-order-list'),dialog=node('#project-order-dialog');
  const down=(id,y)=>{const r=list.children.find(r=>Number(r.dataset.projectOrder)===id);const handle={closest:()=>r};list.handlers.pointerdown({button:0,pointerId:1,clientY:y,preventDefault(){},target:{closest:()=>handle}});};
  const move=y=>list.handlers.pointermove({pointerId:1,clientY:y,pointerType:'mouse',preventDefault(){}});
  const frame=()=>{const [id,fn]=frames.entries().next().value;frames.delete(id);fn();};
  const ids=()=>list.children.map(r=>Number(r.dataset.projectOrder));
  return {list,dialog,node,state,requests,down,move,frame,ids};
}

test('drag follows the pointer on animation frames and saves only on drop',async()=>{
  const w=workspace();w.down(1,28);w.move(140);
  assert.deepEqual(w.ids(),[1,2,3]);assert.equal(w.requests.length,0);
  w.frame();assert.deepEqual(w.ids(),[2,3,1]);
  const lifted=w.dialog.children[0];assert.equal(lifted.style.transform,'translate3d(0,112px,0)');
  w.move(80);w.frame();assert.deepEqual(w.ids(),[2,1,3]);
  await w.list.handlers.pointerup({pointerId:1,clientY:80});
  assert.deepEqual(Array.from(w.requests[0].body.project_ids),[2,1,3]);
  assert.deepEqual(w.state.projects.map(p=>p.id),[2,1,3]);
  assert.equal(w.dialog.children.length,0);
});
test('cancelled drag restores original order without saving',async()=>{
  const w=workspace();w.down(1,28);w.move(140);w.frame();
  await w.list.handlers.pointercancel({pointerId:1});
  assert.deepEqual(w.ids(),[1,2,3]);assert.equal(w.requests.length,0);assert.equal(w.dialog.children.length,0);
});
test('failed save rolls back visible order and preserves saved state',async()=>{
  const w=workspace({fail:true});w.down(1,28);w.move(140);w.frame();
  await w.list.handlers.pointerup({pointerId:1,clientY:140});
  assert.deepEqual(w.ids(),[1,2,3]);assert.deepEqual(w.state.projects.map(p=>p.id),[1,2,3]);
  assert.match(w.node('#project-order-status').textContent,/保存失败/);
});
