const test=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const context={window:{},document:{getElementById:()=>null},Uint8Array,Uint32Array,Math};
vm.runInNewContext(fs.readFileSync('pet-video.js','utf8'),context);
const correct=context.window.WorkbenchPetCorrectFrame;
test('connected red background is removed but enclosed pink cheeks remain opaque',()=>{
 const pixels=new Uint8ClampedArray(7*7*4);
 for(let i=0;i<49;i++)pixels.set([178,65,83,255],i*4);
 for(let y=1;y<6;y++)for(let x=1;x<6;x++)pixels.set([222,204,198,255],(y*7+x)*4);
 pixels.set([245,170,175,255],(3*7+3)*4);
 correct(pixels,7,7);
 assert.equal(pixels[3],0);assert.equal(pixels[(3*7+3)*4+3],255);
});
test('ivory fur matches reference work pose while mint colors and black eyes stay unchanged',()=>{
 const pixels=new Uint8ClampedArray([222,204,198,255,120,190,190,255,30,25,25,255]);
 correct(pixels,3,1);
 assert.deepEqual([...pixels.slice(0,3)],[241,228,222]);
 assert.deepEqual([...pixels.slice(4,7)],[120,190,190]);
 assert.deepEqual([...pixels.slice(8,11)],[30,25,25]);
});
test('the small blue butterfly remains visible against the removed backdrop',()=>{
 const pixels=new Uint8ClampedArray(7*7*4);
 for(let i=0;i<49;i++)pixels.set([178,65,83,255],i*4);
 pixels.set([90,190,235,255],(2*7+3)*4);
 correct(pixels,7,7);
 assert.equal(pixels[3],0);
 assert.deepEqual([...pixels.slice((2*7+3)*4,(2*7+3)*4+4)],[90,190,235,255]);
});
test('all videos preload, ongoing loops retain their timeline, and transitions use two canvases',async()=>{
 const nodes=[],events=[],canvases=[];
 const pet={dataset:{},querySelector:()=>({append:node=>canvases.push(node)}),append:node=>nodes.push(node),dispatchEvent:e=>events.push(e)};
 const frames=new Map();let nextFrame=0;
 const createElement=tag=>{
  const classes=new Set();const listeners={};
  const node={dataset:{},readyState:2,currentTime:0,duration:8,paused:true,classList:{add:n=>classes.add(n),remove:n=>classes.delete(n),contains:n=>classes.has(n)},setAttribute(){},getContext:()=>({drawImage(){},getImageData:()=>({data:new Uint8ClampedArray(224*224*4)}),putImageData(){}}),addEventListener:(name,fn)=>listeners[name]=fn,pause(){this.paused=true;},play(){this.paused=false;return Promise.resolve();}};
  Object.defineProperty(node,'src',{set(){queueMicrotask(()=>listeners.loadeddata());}});
  return node;
 };
 const scope={window:{},document:{hidden:false,getElementById:()=>pet,createElement},Uint8Array,Uint32Array,Math,fetch:()=>Promise.resolve({json:()=>Promise.resolve({})}),CustomEvent:class{constructor(type,init={}){this.type=type;this.detail=init.detail;}},requestAnimationFrame:fn=>{frames.set(++nextFrame,fn);return nextFrame;},cancelAnimationFrame:id=>frames.delete(id)};
 vm.runInNewContext(fs.readFileSync('pet-video.js','utf8'),scope);
 await new Promise(resolve=>setImmediate(resolve));
 const player=scope.window.WorkbenchPetVideo;
 assert.equal(nodes.length,7);assert.equal(events.filter(e=>e.type==='pet-video-ready').length,7);
 const work=nodes.find(n=>n.dataset.petAction==='work'),think=nodes.find(n=>n.dataset.petAction==='think'),game=nodes.find(n=>n.dataset.petAction==='game');
 assert(work.loop);assert(think.loop);assert(!game.loop);
 assert(!nodes.find(n=>n.dataset.petAction==='butterfly').loop);
 player.start('think');think.currentTime=3;player.start('think');assert.equal(think.currentTime,3);
 const outgoing=canvases.find(c=>c.classList.contains('is-current'));
 player.start('work');assert(think.paused);assert(!work.paused);assert(!outgoing.classList.contains('is-current'));
 assert(canvases.find(c=>c.classList.contains('is-current'))!==outgoing);
 work.currentTime=4;player.sync(true);assert(work.paused);player.sync(false);assert.equal(work.currentTime,4);
 player.stop();assert(work.paused);assert.equal(pet.dataset.video,undefined);
});
