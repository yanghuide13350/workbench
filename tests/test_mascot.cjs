const test=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
async function setup(allVideos=false){
  let time=0,sequence=0,random=0;const timers=new Map(),events={},classes=new Set(),attrs=new Map();
  const images=[{},{},{}];
  const poses=[0,1].map(()=>({dataset:{},style:{setProperty(){}},classList:{toggle(){},remove(){}},querySelectorAll:()=>images}));
  const pet={dataset:{},style:{setProperty(){}},classList:{add:x=>classes.add(x),remove:(...xs)=>xs.forEach(x=>classes.delete(x)),toggle:(x,on)=>on?classes.add(x):classes.delete(x)},setAttribute:(k,v)=>attrs.set(k,v),hasAttribute:k=>k==='data-pose'?!!pet.dataset.pose:attrs.has(k),removeAttribute:k=>{if(k==='data-pose')delete pet.dataset.pose;else attrs.delete(k);},querySelectorAll:s=>s==='.pet-pose'?poses:images,addEventListener:(e,f)=>events['pet:'+e]=f,contains:target=>target===pet,focus(){},getBoundingClientRect:()=>({left:0,top:0,width:100,height:100})};
  const shell={dataset:{currentView:'home'}};
  const reduced={matches:false,addEventListener:(e,f)=>events.reduced=f};
  const doc={hidden:false,getElementById:id=>id==='home-mascot'?pet:null,querySelector:()=>shell,addEventListener:(e,f)=>events['doc:'+e]=f};
  let videoStarts=0;
  const video={has:name=>allVideos?['sleep','work','think','dizzy','fish','game','butterfly'].includes(name):name==='fish',isLoop:name=>allVideos&&['sleep','work','think'].includes(name),stop(){},sync(){},start(){videoStarts++;}};
  vm.runInNewContext(fs.readFileSync('mascot.js','utf8'),{document:doc,window:{matchMedia:()=>reduced,WorkbenchPetVideo:video},Image:class{set src(v){queueMicrotask(()=>this.onload());}},MutationObserver:class{constructor(f){events.view=f}observe(){}},Date:{now:()=>time},Math:Object.assign(Object.create(Math),{random:()=>random}),setTimeout:(f,ms)=>{timers.set(++sequence,{f,at:time+ms});return sequence;},clearTimeout:id=>timers.delete(id),requestAnimationFrame:f=>{f();return 1;},cancelAnimationFrame(){}});
  await new Promise(resolve=>setImmediate(resolve));
  for(const mood of ['fish','dizzy','game','butterfly'])events['pet:pet-video-ready']({detail:{mood,duration:mood==='fish'?8000:mood==='dizzy'?8400:mood==='butterfly'?12000:18900}});
  if(allVideos)for(const mood of ['sleep','work','think'])events['pet:pet-video-ready']({detail:{mood,duration:8000,loop:true}});
  const advance=ms=>{const end=time+ms;while(true){const entry=[...timers].filter(([,t])=>t.at<=end).sort((a,b)=>a[1].at-b[1].at)[0];if(!entry)break;time=entry[1].at;timers.delete(entry[0]);entry[1].f();}time=end;};
  const select=name=>{
    if(name==='sleep'){advance(60000);return;}
    const options=['work','think','tail','run','dizzy','fish','game','butterfly'].filter(n=>n!==pet.dataset.mood);
    random=(options.indexOf(name)+.5)/options.length;events['pet:click']();random=0;
  };
  return {pet,events,shell,reduced,classes,timers,advance,select,images,doc,poses,videoStarts:()=>videoStarts,setRandom:value=>{random=value;},context:pending=>events['doc:workbench:pet-context']?.({detail:{pending}})};
}
test('right-click menu and popup semantics have been removed',async()=>{
 const c=await setup(true);let prevented=false;c.events['pet:contextmenu']({preventDefault(){prevented=true;}});
 assert(prevented);assert.equal(c.events['menu:click'],undefined);
 const html=fs.readFileSync('index.html','utf8');assert(!html.includes('id="pet-actions"'));
 const button=html.match(/<button id="home-mascot"[^>]+>/)[0];assert(!button.includes('aria-haspopup'));assert(!button.includes('aria-expanded'));
});
test('every click immediately chooses a different non-sleep action',async()=>{
 const c=await setup(true);const choices=['work','think','tail','run','dizzy','fish','game','butterfly'];
 for(const action of choices){const previous=c.pet.dataset.mood;c.select(action);assert.equal(c.pet.dataset.mood,action);assert.notEqual(c.pet.dataset.mood,previous);assert.notEqual(c.pet.dataset.mood,'sleep');}
});
test('sleeping pet wakes once on a pet click without selecting sleep',async()=>{
 const c=await setup(true);c.advance(60000);assert.equal(c.pet.dataset.mood,'sleep');const starts=c.videoStarts();
 c.setRandom(.2);c.events['doc:pointerdown']({target:c.pet});assert.equal(c.pet.dataset.mood,'sleep');
 c.events['pet:click']();assert.equal(c.pet.dataset.mood,'think');assert.equal(c.videoStarts(),starts+1);
});
test('keyboard activation also wakes once and chooses an awake action',async()=>{
 const c=await setup(true);c.advance(60000);const starts=c.videoStarts();
 c.events['doc:keydown']({target:c.pet});assert.equal(c.pet.dataset.mood,'sleep');
 c.events['pet:click']();assert.equal(c.pet.dataset.mood,'work');assert.equal(c.videoStarts(),starts+1);
});
test('navigation and typing keep the current video and timer intact',async()=>{
 const c=await setup(true);c.select('think');const starts=c.videoStarts();const timer=[...c.timers].find(([,t])=>t.at===18000)?.[0];assert(timer);
 c.advance(3000);c.events['doc:pointerdown']({target:{}});c.events.view();c.events['doc:input']();c.events['doc:change']();
 assert.equal(c.pet.dataset.mood,'think');assert.equal(c.videoStarts(),starts);assert(c.timers.has(timer));
 c.advance(15000);assert.notEqual(c.pet.dataset.mood,'think');assert.notEqual(c.pet.dataset.mood,'sleep');
});
test('one minute without real input sleeps despite background requests and pointer movement',async()=>{
 const c=await setup(true);c.advance(59000);c.context(1);c.events['doc:pointermove']({clientX:300,clientY:100});c.advance(1000);
 assert.equal(c.pet.dataset.mood,'sleep');c.context(0);c.advance(10000);assert.equal(c.pet.dataset.mood,'sleep');
 c.events['doc:input']();assert.notEqual(c.pet.dataset.mood,'sleep');
});
test('click restarts the sleep deadline and automatic actions continue after the chosen action',async()=>{
 const c=await setup(true);c.advance(59000);c.select('fish');c.advance(1000);assert.equal(c.pet.dataset.mood,'fish');
 c.events['pet:pet-video-ended']();assert.notEqual(c.pet.dataset.mood,'fish');assert.notEqual(c.pet.dataset.mood,'sleep');
 c.advance(59000);assert.equal(c.pet.dataset.mood,'sleep');
});
test('active use automatically rotates non-sleep actions and respects reduced motion',async()=>{
 const c=await setup(true);for(let i=0;i<20;i++){c.events['doc:keydown']({target:{}});c.advance(5000);assert.notEqual(c.pet.dataset.mood,'sleep');}
 c.reduced.matches=true;c.events.reduced();const mood=c.pet.dataset.mood;c.events['pet:click']();assert.equal(c.pet.dataset.mood,mood);assert(c.classes.has('is-paused'));
});
test('image fallback and articulated actions remain available without a menu',async()=>{
 const c=await setup();for(const action of ['work','think']){c.select(action);assert.equal(c.pet.dataset.pose,action);assert(c.images[0].src.includes(action));}
 for(const action of ['tail','run']){c.select(action);assert.equal(c.pet.dataset.mood,action);assert.equal(c.pet.dataset.pose,undefined);}
});

test('butterfly chase plays its whole story without navigation restarting it',async()=>{
 const c=await setup(true);c.select('butterfly');const starts=c.videoStarts();
 c.advance(4000);c.events.view();c.events['doc:input']();assert.equal(c.pet.dataset.mood,'butterfly');assert.equal(c.videoStarts(),starts);
 c.advance(7000);assert.equal(c.pet.dataset.mood,'butterfly');
 c.events['pet:pet-video-ended']();assert.notEqual(c.pet.dataset.mood,'butterfly');assert.notEqual(c.pet.dataset.mood,'sleep');
});
