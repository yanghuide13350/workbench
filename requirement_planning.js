/* Pure planning rules shared by the UI and regression tests. */
(function(root) {
  const weight = {'普通':1,'重要':2,'紧急':3};
  const day = value => { const [y,m,d]=value.split('-').map(Number); return Date.UTC(y,m-1,d)/86400000; };
  const addDays = (value,n) => new Date((day(value)+n)*86400000).toISOString().slice(0,10);
  const days = (value, reference) => day(value)-day(reference);
  const reminderDue = (r, now) => r.stage !== '已上线' && !!r.remind_at && r.reminder_ack_for !== r.remind_at && new Date(r.remind_at).getTime() <= now.getTime();
  const band = (r, today) => {const n=days(r.release_date,today);return n<=0?0:n<=3?1:n<=7?2:3;};
  const compare = (a,b,today,now,sort='recommended') => {
    const date=a.release_date.localeCompare(b.release_date), priority=weight[b.priority]-weight[a.priority];
    if(sort==='time')return date||priority||a.id.localeCompare(b.id);
    if(sort==='importance')return priority||date||a.id.localeCompare(b.id);
    const risk=r=>!!r.blocked||days(r.release_date,today)<0||reminderDue(r,now);
    const future=r=>!!r.start_date&&days(r.start_date,today)>0;
    return Number(risk(b))-Number(risk(a)) || band(a,today)-band(b,today) || Number(future(a))-Number(future(b)) || priority || date || a.id.localeCompare(b.id);
  };
  const next = (list,today,now) => [...list].filter(r=>r.stage!=='已上线'&&!r.blocked&&(!r.start_date||days(r.start_date,today)<=0)).sort((a,b)=>compare(a,b,today,now))[0] || [...list].filter(r=>r.stage!=='已上线').sort((a,b)=>compare(a,b,today,now))[0];
  const model={addDays,days,reminderDue,band,compare,next};
  if(typeof module!=='undefined'&&module.exports) module.exports=model;
  else root.RequirementPlanning=model;
})(typeof window!=='undefined'?window:this);
