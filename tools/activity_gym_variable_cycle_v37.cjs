"use strict";
// V37–V39 research only. uLift mean-10 positions, not native MG samples or true repetition boundaries.
function alignment(windows,event) {
  const reject=reason=>({reason,descriptor:null});
  if(!Number.isSafeInteger(event?.start)||!Number.isSafeInteger(event?.end)||event.start<0||event.end<event.start||event.block==null)return reject("invalid-event");
  const ws=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
  if(ws.length<2||ws.length>256)return reject("window-count");
  if(ws.some((w,i)=>!Number.isSafeInteger(w.start)||!Number.isSafeInteger(w.end)||w.end-w.start!==249||!w.v||w.v.length!==75||!Array.from(w.v).every(Number.isFinite)||(i&&w.start!==ws[i-1].end+1)))return reject("invalid-or-gapped-windows");
  const mean=a=>a.reduce((s,x)=>s+x,0)/a.length, median=a=>{const b=a.slice().sort((x,y)=>x-y),m=Math.floor(b.length/2);return b.length%2?b[m]:(b[m-1]+b[m])/2;};
  const a=[[],[],[],[]];
  for(const w of ws)for(let i=0;i<25;i++){const [x,y,z]=[w.v[3*i],w.v[3*i+1],w.v[3*i+2]];a[0].push(x);a[1].push(y);a[2].push(z);a[3].push(Math.hypot(x,y,z));}
  const n=a[0].length,centers=a.map(mean),c=a.map((v,j)=>v.map(x=>x-centers[j])),rms=c.map(v=>Math.sqrt(mean(v.map(x=>x*x)))),scale=Math.hypot(...rms.slice(0,3));
  if(!Number.isFinite(scale)||scale<=1e-9||!rms.every(Number.isFinite))return reject("no-motion");
  const active=rms.slice(0,3).map((r,j)=>r>=.20*scale?j:-1).filter(j=>j>=0);
  const interp=(v,t)=>{const i=Math.floor(t),f=t-i;return v[i]*(1-f)+v[Math.min(i+1,n-1)]*f;};
  const shape=(v,start,end)=>Array.from({length:16},(_,i)=>interp(v,start+(end-start)*i/16)/scale);
  const cosine=(u,v)=>{const m=mean(u),q=mean(v);let ab=0,aa=0,bb=0;for(let i=0;i<u.length;i++){const x=u[i]-m,y=v[i]-q;ab+=x*y;aa+=x*x;bb+=y*y;}return aa>1e-12&&bb>1e-12?ab/Math.sqrt(aa*bb):0;};
  const candidates=[];let crossingCount=0,tempoCount=0;
  // A physical directional axis anchors the cycle; magnitude is a feature,
  // never an independent vote (it can double the underlying frequency).
  for(const j of active)for(const sign of [1,-1]){
    const u=c[j].map(x=>sign*x/rms[j]),cross=[];
    let armed=false,zero=null;
    for(let i=1;i<n;i++){
      if(u[i]<=-.30){armed=true;zero=null;}
      if(armed&&u[i-1]<=0&&u[i]>0)zero=i-1-u[i-1]/(u[i]-u[i-1]);
      if(armed&&zero!==null&&u[i]>=.30){cross.push(zero);armed=false;zero=null;}
    }
    crossingCount+=cross.length;
    let run=[];
    const qualify=()=>{
      if(run.length<2)return;
      const coverage=run.reduce((s,x)=>s+x.duration,0)/n;
      if(coverage<.50)return;
      const votes=active.map(k=>{
        const shapes=run.map(x=>x.shapes[k]);
        const pair=shapes.slice(1).map((x,i)=>cosine(shapes[i],x));
        // Require each supporting axis to have meaningful within-cycle energy.
        const energy=shapes.every(s=>Math.sqrt(mean(s.map(x=>(x-mean(s))**2)))>=.10);
        return {axis:k,coherence:Math.min(...pair),supported:energy&&pair.every(x=>x>=.55)};
      });
      const support=votes.filter(x=>x.supported);
      const anchor=votes.find(x=>x.axis===j);
      if(!anchor?.supported||anchor.coherence<.72)return;
      if(active.length>=2&&support.length<2)return;
      if(active.length===1&&(run.length<3||coverage<.65||anchor.coherence<.85))return;
      const score=mean(support.map(x=>x.coherence));
      candidates.push({axis:j,sign,cycles:run.slice(),coverage,support:support.length,score});
    };
    for(let i=1;i<cross.length;i++){
      const start=cross[i-1],end=cross[i],duration=end-start,from=Math.ceil(start),to=Math.floor(end);
      const valid=duration>=5&&duration<=100&&to>from&&Math.max(...u.slice(from,to+1))>=.5&&Math.min(...u.slice(from,to+1))<=-.5;
      if(!valid){qualify();run=[];continue;}
      const shapes=c.map(v=>shape(v,start,end));
      const previous=run.at(-1);
      if(previous&&(previous.end!==start||duration/previous.duration<.5||duration/previous.duration>2||cosine(previous.shapes[j],shapes[j])<.72)){
        qualify();run=[];
      }
      tempoCount++;
      run.push({start,end,duration,shapes});
    }
    qualify();
  }
  if(!candidates.length)return reject(crossingCount<3?"insufficient-crossings":tempoCount<2?"invalid-tempo":"insufficient-coherent-coverage");
  candidates.sort((x,y)=>y.coverage-x.coverage||y.support-x.support||y.score-x.score||x.axis-y.axis||y.sign-x.sign);
  const best=candidates[0],dur=best.cycles.map(x=>x.duration),med=median(dur),avg=mean(dur);
  const shapes=best.cycles.map(x=>x.shapes.flat()),center=Array.from({length:64},(_,i)=>mean(shapes.map(s=>s[i]))),spread=center.map((x,i)=>Math.sqrt(mean(shapes.map(s=>(s[i]-x)**2))));
  const features=[...centers,...rms.map(Math.log1p),...Array.from({length:3},(_,i)=>Number(i===best.axis)),best.sign,Math.log1p(med),Math.sqrt(mean(dur.map(x=>(x-avg)**2)))/avg,Math.min(...dur)/med,Math.max(...dur)/med,best.coverage,best.support,best.score,...center,...spread];
  if(!features.every(Number.isFinite))return reject("nonfinite-features");
  return {reason:"qualified",descriptor:features,axis:best.axis,cycles:best.cycles.map(({start,end,duration})=>({start,end,duration})),coverage:best.coverage,support:best.support,coherence:best.score};
}

function describeCycle(windows,event){return alignment(windows,event).descriptor;}

function combineDescriptors(fixed,variable){
  if(fixed!==null&&(!Array.isArray(fixed)||fixed.length!==144||!fixed.every(Number.isFinite)))throw Error("invalid V33 descriptor");
  if(variable!==null&&(!Array.isArray(variable)||variable.length!==147||!variable.every(Number.isFinite)))throw Error("invalid V37 descriptor");
  if(fixed===null&&variable===null)return null;
  return [Number(fixed!==null),Number(variable!==null),...(fixed??Array(144).fill(0)),...(variable??Array(147).fill(0))];
}

function modelAPI(v29,v24,v33){
  // Fixed and variable evidence are separate masked feature blocks, never counted as true reps.
  const descriptor=(w,e)=>combineDescriptors(v33.describeCycle(w,e),describeCycle(w,e));
  const TARGETS=[0,7,10],CAL=[2,7,11,12,13,14,15],TRAIN=[3,4,5,8,9,10];
  function fitModels(original,calSessions,policy,labeler){
    const prior=v33.fitModels(original,calSessions,policy,labeler);
    if(Object.keys(prior.cycle.gates).length!==0)throw Error("V33 baseline no longer matches frozen rejected candidate");
    const training=v29.trainingRows(original,descriptor);
    const old=v29.predictedRows(calSessions,policy,labeler,v24.setName,v29.describeTemporal);
    const next=v29.predictedRows(calSessions,policy,labeler,v24.setName,descriptor);
    const calRows=[];
    for(let i=0;i<next.length;i++){
      if(next[i].id!==old[i].id||next[i].rows.length!==old[i].rows.length)throw Error("set alignment mismatch");
      for(let j=0;j<next[i].rows.length;j++){
        const a=next[i].rows[j],b=old[i].rows[j];
        if(a.truth!==b.truth||a.baseline!==b.baseline)throw Error("set alignment mismatch");
        calRows.push({...a,baseline:v29.predict(b,prior.temporal)});
      }
    }
    const cycle=training.length?v29.fitFallback(training,calRows,CAL):{k:null,labels:[],gates:{},rank:()=>null,calibrationRescued:0};
    const diagnostics={};
    for(const s of original.filter(x=>TRAIN.includes(x.id)))for(const t of s.truth.filter(x=>x.block===x.endBlock&&TARGETS.includes(x.label))){
      const k=String(t.label),r=alignment(s.windows,t);diagnostics[k]??={};diagnostics[k][r.reason]=(diagnostics[k][r.reason]??0)+1;
    }
    return {temporal:prior.temporal,cycle,cycleTraining:training.length,cycleTrainingByLabel:Object.fromEntries(TARGETS.map(y=>[y,new Set(training.filter(r=>r.truth===y).map(r=>r.id)).size])),diagnostics,previousCycleTrainingByLabel:prior.cycleTrainingByLabel};
  }
  function predictSession(windows,rows,policy,labeler,models,useCycle=true){
    const base=v33.predictSession(windows,rows,policy,labeler,{temporal:models.temporal,cycle:models.cycle},false);
    if(!useCycle)return base;
    return {...base,predictions:base.predictions.map(p=>{
      if(p.label!==null)return p;
      const label=v29.predict({baseline:null,v:descriptor(windows,p)},models.cycle);
      if(label===null)return p;
      const r=v24.countSet(rows,p,label);
      return {...p,label,nameSource:"v37-cycle",reps:r.count,repReason:r.reason};
    })};
  }
  return {fitModels,predictSession,decision:v33.decision};
}
module.exports={alignment,describeCycle,combineDescriptors,...modelAPI(require("./benchmark_activity_gym_set_names_v29.cjs"),require("./benchmark_activity_gym_end_to_end_v24.cjs"),require("./activity_gym_cycle_names_v33.cjs"))};
