/* Decode the real animation locally; composite only at the pet's display size. */
(() => {
  const correctFrame = (p, width, height, gains=[.58,.47,.42]) => {
    const count=width*height, visited=new Uint8Array(count), queue=new Uint32Array(count);
    let head=0,tail=0;
    const visit=i=>{
      if(visited[i])return;
      visited[i]=1;
      const j=i*4;
      const excess=p[j]-Math.max(p[j+1],p[j+2]);
      const backdrop=excess>22 && excess/Math.max(1,p[j])>.26;
      const topHalo=i<width*height*.22 && Math.max(p[j],p[j+1],p[j+2])<110;
      if(backdrop||topHalo)queue[tail++]=i;
    };
    for(let x=0;x<width;x++){visit(x);visit((height-1)*width+x);}
    for(let y=1;y<height-1;y++){visit(y*width);visit(y*width+width-1);}
    while(head<tail){
      const i=queue[head++],j=i*4,x=i%width;
      // Flood-filled background must be fully clear; partial alpha leaves gray boxes on dark clips.
      p[j+3]=0;
      if(x>0)visit(i-1);if(x<width-1)visit(i+1);
      if(i>=width)visit(i-width);if(i<count-width)visit(i+width);
    }
    const edgeAlpha=new Uint8Array(count);
    for(let i=0;i<count;i++)edgeAlpha[i]=p[i*4+3];
    // Feather dark backdrop residue only on the outermost edge, preserving enclosed eyes and props.
    for(let i=width+1;i<count-width-1;i++){
      const j=i*4;
      if(!edgeAlpha[i] || Math.max(p[j],p[j+1],p[j+2])>=110)continue;
      let clear=0;
      for(const delta of [-width-1,-width,-width+1,-1,1,width-1,width,width+1])if(!edgeAlpha[i+delta])clear++;
      if(clear>=3)p[j+3]=Math.round(255*Math.max(0,1-clear/5));
    }
    for(let j=0;j<p.length;j+=4){
      if(!p[j+3])continue;
      const low=Math.min(p[j],p[j+1],p[j+2]),high=Math.max(p[j],p[j+1],p[j+2]);
      // Match the neutral ivory fur to the existing work pose. Colored props remain unchanged.
      const weight=Math.max(0,Math.min(1,(low-120)/60))*Math.max(0,Math.min(1,(65-(high-low))/20));
      p[j]+=weight*(255-p[j])*gains[0];
      p[j+1]+=weight*(255-p[j+1])*gains[1];
      p[j+2]+=weight*(255-p[j+2])*gains[2];
    }
    return p;
  };
  window.WorkbenchPetCorrectFrame=correctFrame;
  const pet = document.getElementById('home-mascot');
  if (!pet) return;
  const looping = new Set(['sleep','think','work']);
  const records = new Map();
  const canvases = [0,1].map(()=>{
    const canvas=document.createElement('canvas');
    canvas.className='pet-video';canvas.width=canvas.height=224;
    canvas.setAttribute('aria-hidden','true');
    pet.querySelector('.mascot-motion').append(canvas);
    return {canvas,ctx:canvas.getContext('2d',{willReadFrequently:true})};
  });
  let current=null,frame,lastTime=-1,slot=-1;
  const draw = () => {
    if(!current || document.hidden)return;
    const {video,gains}=current;
    const {canvas,ctx}=canvases[slot];
    const frameIndex=Math.floor(video.currentTime*24);
    if(video.readyState>=2 && frameIndex!==lastTime){
      lastTime=frameIndex;
      ctx.drawImage(video,0,0,224,224);
      const pixels=ctx.getImageData(0,0,224,224);
      correctFrame(pixels.data,224,224,gains);
      ctx.putImageData(pixels,0,0);
    }
    frame=requestAnimationFrame(draw);
  };
  const stop = () => {
    if(current)current.video.pause();
    current=null;cancelAnimationFrame(frame);
    canvases.forEach(({canvas})=>canvas.classList.remove('is-current'));
    delete pet.dataset.video;
  };
  window.WorkbenchPetVideo = {
    has:mood=>records.get(mood)?.available===true,
    isLoop:mood=>looping.has(mood),
    start(mood){
      const incoming=records.get(mood);
      if(!incoming?.available)return false;
      if(current===incoming)return true;
      stop();current=incoming;lastTime=-1;slot=(slot+1)%2;
      incoming.video.currentTime=0;
      pet.dataset.video=mood;
      canvases[slot].canvas.dataset.state=mood;
      draw();
      canvases[slot].canvas.classList.add('is-current');
      incoming.video.play().catch(()=>{
        if(current!==incoming)return;
        stop();pet.dispatchEvent(new CustomEvent('pet-video-error',{detail:{mood}}));
      });
      return true;
    },
    stop,
    sync(paused){
      if(!current)return;
      cancelAnimationFrame(frame);
      if(paused)current.video.pause();
      else current.video.play().then(draw).catch(()=>{});
    }
  };
  // Profiles are measured per clip against the same work-pose ivory reference.
  fetch('/pet-video-profiles.json').then(r=>r.json()).then(profiles=>{
    for(const mood of ['fish','sleep','think','work','dizzy','game','butterfly']){
      const video=document.createElement('video');
      video.dataset.petAction=mood;
      video.muted=true;video.playsInline=true;video.preload='auto';video.hidden=true;
      video.loop=looping.has(mood);pet.append(video);
      const record={video,gains:profiles[mood]||[.58,.47,.42],available:false};
      records.set(mood,record);
      video.addEventListener('loadeddata',()=>{
        record.available=true;
        pet.dispatchEvent(new CustomEvent('pet-video-ready',{detail:{mood,duration:video.duration*1000,loop:video.loop}}));
      },{once:true});
      video.addEventListener('ended',()=>{
        if(current===record)pet.dispatchEvent(new CustomEvent('pet-video-ended'));
      });
      video.src=`/mascot-${mood}.mp4?v=2`;
    }
  }).catch(()=>{});
})();
