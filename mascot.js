(() => {
  const pet = document.getElementById('home-mascot');
  if (!pet) return;
  const shell = document.querySelector('.app-shell');
  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  const poseNames = ['sleep', 'work', 'think', 'dizzy', 'fish', 'game', 'butterfly'];
  const sheets = new Set(['dizzy','game']);
  const poseFiles = {sleep:'mascot-sleep-v3.png',think:'mascot-think-v3.png',work:'mascot-work.png',dizzy:'mascot-dizzy-v3.png',fish:'mascot-fish-v3.png',game:'mascot-game-v4.png'};
  const sleepAfter = 60000;
  const labels = {idle:'自己玩',sleep:'偷懒睡觉',work:'拿电脑工作',think:'思考',tail:'甩尾巴',run:'左右小跑',dizzy:'转圈转晕',fish:'偷偷吃鱼',game:'拿游戏机打游戏',butterfly:'追蝴蝶',attention:'吸引注意'};
  const durations = {idle:9000,sleep:25000,work:17000,think:18000,tail:4800,run:5200,dizzy:8500,fish:11000,game:19000,butterfly:12100,attention:3200};
  const loaded = new Set();
  let blinkTimer, openTimer, actionTimer, pointerFrame, frameTimer;
  const frameSequences = {
    dizzy: [0,1,2,3,4,1,2,3,4,5,6,7],
    fish: [0,1,2,3,4,5,4,5,4,5,6,7],
    game: [0,1,2,3,4,5,6,7]
  };
  const frameDelay = (mood,step) => mood==='dizzy'?(step<9?320:1000):mood==='fish'?(step<4?550:step<10?620:1200):(step<4?450:360);
  const stepFrames = (pose,step=0) => {
    clearTimeout(frameTimer);
    const mood=pose.dataset.state;
    if(!active() || !sheets.has(mood))return;
    const frames=frameSequences[mood];
    if(step>=frames.length){
      if(mood==='game')step=4;
      else return;
    }
    const frame=frames[step];
    pose.dataset.frameStep=String(step);
    pose.dataset.dazed=String(mood==='dizzy' && frame>=5);
    pose.style.setProperty('--pet-frame-x',`${(frame%4)*100/3}%`);
    pose.style.setProperty('--pet-frame-y',`${Math.floor(frame/4)*100}%`);
    frameTimer=setTimeout(()=>stepFrames(pose,step+1),frameDelay(mood,step));
  };
  let lastActivity = Date.now(), ready = false, slot = -1, sleepTimer;
  const poses = Array.from(pet.querySelectorAll('.pet-pose'));
  const active = () => ready && !document.hidden && !reduced.matches;
  const look = (x=0,y=0,angle=0) => {
    pet.style.setProperty('--pet-x',`${x}px`); pet.style.setProperty('--pet-y',`${y}px`); pet.style.setProperty('--pet-turn',`${angle}deg`);
  };
  const blink = () => {
    if (!active() || pet.hasAttribute('data-pose')) return;
    clearTimeout(openTimer); pet.classList.add('is-blinking');
    openTimer=setTimeout(()=>pet.classList.remove('is-blinking'),170);
  };
  const scheduleBlink = () => {
    clearTimeout(blinkTimer);
    if(active()) blinkTimer=setTimeout(()=>{blink();scheduleBlink();},2600+Math.random()*3600);
  };
  const show = mood => {
    if(pet.dataset.mood === mood) return;
    clearTimeout(frameTimer);
    pet.dataset.mood=mood;
    pet.setAttribute('aria-label',`毛绒小伙伴，正在${labels[mood] || labels.idle}`);
    pet.classList.remove('is-blinking'); look();
    window.WorkbenchPetVideo?.stop();
    if(window.WorkbenchPetVideo?.has(mood)) {
      poses.forEach(pose=>pose.classList.remove('is-current'));
      pet.dataset.pose=mood;
      window.WorkbenchPetVideo.start(mood);
      return;
    }
    if(loaded.has(mood)) {
      slot=(slot+1)%poses.length;
      const incoming=poses[slot];
      incoming.dataset.state=mood;
      incoming.dataset.sheet=sheets.has(mood)?'true':'false';
      incoming.style.setProperty('--pet-sheet',`url('/${poseFiles[mood]}?v=3')`);
      incoming.querySelectorAll('img').forEach(image=>{image.src=`/${poseFiles[mood]}?v=3`;});
      poses.forEach((pose,index)=>pose.classList.toggle('is-current',index===slot));
      pet.dataset.pose=mood;
      if(sheets.has(mood))stepFrames(incoming);
    } else { poses.forEach(pose=>pose.classList.remove('is-current')); pet.removeAttribute('data-pose'); }
  };
  const randomAwakeAction = () => {
    const available = ['work','think','tail','run','dizzy','fish','game','butterfly'].filter(name =>
      name !== pet.dataset.mood && (!poseNames.includes(name) || loaded.has(name)));
    return available[Math.floor(Math.random()*available.length)] || 'idle';
  };
  const next = () => {
    if(!active()) return;
    // Activity only postpones sleep; it never restarts the current animation.
    const mood = (Date.now()-lastActivity>=sleepAfter && loaded.has('sleep')) || pet.dataset.mood==='sleep'
      ? 'sleep' : randomAwakeAction();
    if(pet.dataset.mood===mood) scheduleNext(durations[mood]);
    else perform(mood);
  };
  const scheduleNext = ms => {
    clearTimeout(actionTimer);
    if(active()) actionTimer=setTimeout(next,ms);
  };
  const perform = mood => {
    if(!active() || pet.dataset.mood===mood) return;
    if(poseNames.includes(mood) && !loaded.has(mood)) return;
    show(mood);
    scheduleNext(durations[mood]+(mood==='work' || mood==='idle' ? Math.random()*3500 : 0));
  };
  const checkSleep = () => {
    clearTimeout(sleepTimer);
    if(!active())return;
    const remaining=sleepAfter-(Date.now()-lastActivity);
    if(remaining<=0 && loaded.has('sleep')) perform('sleep');
    else sleepTimer=setTimeout(checkSleep,Math.max(remaining,500));
  };
  const sync = () => {
    [blinkTimer,openTimer,actionTimer,sleepTimer,frameTimer].forEach(clearTimeout);cancelAnimationFrame(pointerFrame);
    pet.classList.remove('is-blinking');if(!pet.dataset.mood)show('idle');
    pet.classList.toggle('is-paused',!active());
    window.WorkbenchPetVideo?.sync(!active());
    if(active()){scheduleBlink();checkSleep();scheduleNext(durations[pet.dataset.mood]||9000);if(sheets.has(pet.dataset.mood)&&slot>=0)stepFrames(poses[slot],Number(poses[slot].dataset.frameStep||0));}
  };
  const preload = (name,url) => new Promise((resolve,reject)=>{
    const image=new Image();image.onload=()=>resolve(name);image.onerror=reject;image.src=url;
  });
  Promise.all(['body','open','closed'].map(name=>preload(name,`/mascot-mint-${name}.png?v=1`)))
    .then(()=>{ready=true;sync();}).catch(()=>pet.classList.add('pet-fallback'));
  pet.addEventListener('pet-video-ready',event=>{
    loaded.add(event.detail.mood);
    if(!event.detail.loop)durations[event.detail.mood]=event.detail.duration+100;
  });
  pet.addEventListener('pet-video-ended',next);
  pet.addEventListener('pet-video-error',event=>{loaded.delete(event.detail?.mood||'fish');perform('idle');});
  ['sleep','work','think'].forEach(name=>preload(name,`/${poseFiles[name]}?v=3`).then(()=>{
    loaded.add(name);
  }).catch(()=>{}));
  document.addEventListener('visibilitychange',sync);reduced.addEventListener('change',sync);
  const activity = (wake=true) => {
    lastActivity=Date.now();
    checkSleep();
    if(wake && active() && pet.dataset.mood==='sleep') perform(randomAwakeAction());
  };
  new MutationObserver(activity).observe(shell,{attributes:true,attributeFilter:['data-current-view']});
  document.addEventListener('input',activity,{passive:true});
  document.addEventListener('scroll',activity,{passive:true,capture:true});
  document.addEventListener('keydown',event=>activity(!pet.contains(event.target)),{passive:true});
  document.addEventListener('change',activity,{passive:true});
  // Background requests deliberately do not count as user activity or select an action.

  document.addEventListener('pointermove',event=>{
    if(!active() || pet.dataset.mood!=='idle')return;
    cancelAnimationFrame(pointerFrame);pointerFrame=requestAnimationFrame(()=>{
      const r=pet.getBoundingClientRect();const x=Math.max(-1,Math.min(1,(event.clientX-r.left-r.width/2)/300));
      const y=Math.max(-1,Math.min(1,(event.clientY-r.top-r.height/2)/250));look(x*2.5,y*1.5,x*5);
    });
  },{passive:true});

  pet.addEventListener('click',()=>{
    activity(false);
    blink();
    perform(randomAwakeAction());
  });
  pet.addEventListener('contextmenu',event=>event.preventDefault());
  document.addEventListener('pointerdown',event=>{
    // A pet click records activity and chooses exactly one new action in its click handler.
    if(!pet.contains(event.target))activity();
  });
  sync();
})();
