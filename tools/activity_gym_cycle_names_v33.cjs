"use strict";
// V33-V35: research-only uLift cycle-shape naming fallback. A cycle is
// evidence for a name, never a reported repetition. No production caller.
const v29=require("./benchmark_activity_gym_set_names_v29.cjs");
const v24=require("./benchmark_activity_gym_end_to_end_v24.cjs");
const TARGETS=[0,7,10], CAL=[2,7,11,12,13,14,15];
const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
const PHASES=16, MAX_WINDOWS=256;
function alignCycles(windows,event){
  if(!Number.isSafeInteger(event.start)||!Number.isSafeInteger(event.end)||event.start<0||event.end<event.start)return null;
  const ws=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
  if(ws.length<2||ws.length>MAX_WINDOWS||ws.some((w,i)=>
    !Number.isSafeInteger(w.start)||w.end-w.start!==249||!w.v||w.v.length!==75||
    !Array.from(w.v).every(Number.isFinite)||(i>0&&w.start!==ws[i-1].end+1)))return null;
  const axes=Array.from({length:4},()=>[]);
  for(const w of ws)for(let i=0;i<25;i++){
    const [x,y,z]=[w.v[3*i],w.v[3*i+1],w.v[3*i+2]];
    axes[0].push(x);axes[1].push(y);axes[2].push(z);axes[3].push(Math.hypot(x,y,z));
  }
  const n=axes[0].length,centers=axes.map(mean),centered=axes.map((a,j)=>a.map(x=>x-centers[j]));
  const rms=centered.map(a=>Math.sqrt(mean(a.map(x=>x*x))));
  const scale=Math.hypot(...rms.slice(0,3));
  if(!Number.isFinite(scale)||scale<=1e-9||!rms.every(Number.isFinite))return null;
  const maxLag=Math.min(100,Math.floor(n/3));
  const candidates=[];
  for(let j=0;j<4;j++){
    if(rms[j]<.15*scale)continue;
    const a=centered[j].map(x=>x/rms[j]);
    const corr=lag=>{
      let aa=0,bb=0,ab=0;
      for(let i=lag;i<n;i++){const x=a[i-lag],y=a[i];aa+=x*x;bb+=y*y;ab+=x*y;}
      return aa>0&&bb>0?ab/Math.sqrt(aa*bb):0;
    };
    const c=Array.from({length:maxLag+2},(_,i)=>corr(i));
    for(let lag=5;lag<=maxLag;lag++)if(c[lag]>=.65&&c[lag]>=c[lag-1]&&c[lag]>c[lag+1]){
      // Rising mean crossings anchor observed individual cycles. No label,
      // annotation, expected number of reps, or future set enters this step.
      const cross=[];
      for(let i=1;i<n;i++)if(a[i-1]<=0&&a[i]>0)cross.push(i-1-a[i-1]/(a[i]-a[i-1]));
      const cycles=[];
      for(let k=1;k<cross.length;k++){
        const start=cross[k-1],end=cross[k],duration=end-start;
        if(duration<.65*lag||duration>1.35*lag)continue;
        const from=Math.ceil(start),to=Math.floor(end);
        if(to<=from||Math.max(...a.slice(from,to+1))<.5||Math.min(...a.slice(from,to+1))>-.5)continue;
        cycles.push({start,end,duration});
      }
      // Select only a contiguous run; never stitch valid-looking cycles
      // across rejected cycles, partial motion or missing observations.
      let run=[],best=[];
      for(const cycle of cycles){
        if(run.length&&cycle.start!==run.at(-1).end)run=[];
        run.push(cycle);if(run.length>best.length)best=run.slice();
      }
      const coverage=best.reduce((s,x)=>s+x.duration,0)/n;
      if(best.length>=2&&coverage>=.5)candidates.push({axis:j,lag,correlation:c[lag],coverage,cycles:best});
    }
  }
  if(!candidates.length)return null;
  // Prefer coverage, then periodicity; deterministic tie-breaks favor
  // shorter periods and fixed channel order rather than label-specific tuning.
  candidates.sort((a,b)=>b.coverage-a.coverage||b.correlation-a.correlation||a.lag-b.lag||a.axis-b.axis);
  const q=candidates[0], interp=(a,t)=>{
    const i=Math.floor(t),f=t-i;return a[i]*(1-f)+a[Math.min(i+1,a.length-1)]*f;
  };
  const shapes=q.cycles.map(c=>Array.from({length:4*PHASES},(_,i)=>{
    const t=c.start+c.duration*(i%PHASES)/PHASES;
    return interp(centered[Math.floor(i/PHASES)],t)/scale;
  }));
  const avg=Array.from({length:4*PHASES},(_,i)=>mean(shapes.map(a=>a[i])));
  const spread=avg.map((x,i)=>Math.sqrt(mean(shapes.map(a=>(a[i]-x)**2))));
  const durations=q.cycles.map(c=>c.duration),duration=mean(durations);
  const cv=Math.sqrt(mean(durations.map(d=>(d-duration)**2)))/duration;
  const features=[...centers,...rms.map(Math.log1p),...Array.from({length:4},(_,i)=>Number(i===q.axis)),
    Math.log1p(duration),cv,q.correlation,q.coverage,...avg,...spread];
  return features.every(Number.isFinite)?{features,cycles:q.cycles,axis:q.axis,lag:q.lag,coverage:q.coverage}:null;
}
function describeCycle(windows,event){return alignCycles(windows,event)?.features??null;}
function composeName(windows,event,baseline,temporal,cycle,useCycle=true){
  if(baseline!==null)return {label:baseline,source:"v24"};
  const prior=v29.predict({baseline:null,v:v29.describeTemporal(windows,event)},temporal);
  if(prior!==null)return {label:prior,source:"v31"};
  const label=useCycle?v29.predict({baseline:null,v:describeCycle(windows,event)},cycle):null;
  return {label,source:label===null?"unknown":"v33-cycle"};
}
function fitModels(original,calSessions,policy,labeler){
  if(original.length!==10||new Set(original.map(s=>s.id)).size!==10||original.some(s=>!Number.isInteger(s.id)||s.id<1||s.id>10)||
     calSessions.length!==CAL.length||new Set(calSessions.map(s=>s.id)).size!==CAL.length||calSessions.some(s=>!CAL.includes(s.id)))
    throw Error("original and expanded calibration only");
  const temporalTraining=v29.trainingRows(original,v29.describeTemporal);
  const cycleTraining=v29.trainingRows(original,describeCycle);
  const t=v29.predictedRows(calSessions,policy,labeler,v24.setName,v29.describeTemporal);
  const c=v29.predictedRows(calSessions,policy,labeler,v24.setName,describeCycle);
  const temporal=v29.fitFallback(temporalTraining,t.flatMap(s=>s.rows),CAL);
  // V31's frozen policy is reproduced, not silently retuned.
  const g=temporal.gates[7];
  if(temporal.k!==3||Object.keys(temporal.gates).join(",")!=="7"||
     Math.abs((g?.distance??Infinity)-1.7067375793800776)>1e-9||
     Math.abs((g?.margin??Infinity)-.14481623910477293)>1e-9||
     temporal.calibrationRescued!==3)throw Error("frozen V31 gate mismatch");
  const calRows=[];
  for(let i=0;i<c.length;i++){
    if(c[i].id!==t[i].id||c[i].rows.length!==t[i].rows.length)throw Error("set alignment mismatch");
    for(let j=0;j<c[i].rows.length;j++){
      const a=c[i].rows[j],b=t[i].rows[j];
      if(a.truth!==b.truth||a.baseline!==b.baseline)throw Error("set alignment mismatch");
      calRows.push({...a,baseline:v29.predict(b,temporal)});
    }
  }
  // Keep all unmatched sets and non-target labels as calibration negatives.
  // If alignment provides insufficient training, fail closed without a model.
  const cycle=cycleTraining.length?v29.fitFallback(cycleTraining,calRows,CAL):
    {k:null,labels:[],gates:{},rank:()=>null,calibrationRescued:0};
  return {temporal,cycle,cycleTraining:cycleTraining.length,cycleTrainingByLabel:Object.fromEntries(TARGETS.map(y=>
    [y,new Set(cycleTraining.filter(r=>r.truth===y).map(r=>r.id)).size]))};
}
function predictSession(windows,rows,policy,labeler,models,useCycle=true){
  const base=v24.predictSession(windows,rows,policy,labeler);
  const predictions=base.predictions.map(p=>{
    const {label,source}=composeName(windows,p,p.label,models.temporal,models.cycle,useCycle);
    if(label===p.label)return {...p,nameSource:source};
    // Count only after accepted name and completed V17 set. Reuse exactly
    // the V24/V19 counter and all existing abstention/continuity gates.
    const r=v24.countSet(rows,p,label);
    return {...p,label,nameSource:source,reps:r.count,repReason:r.reason};
  });
  return {...base,predictions};
}
function decision(perSubject){
  const correct=perSubject.reduce((s,r)=>s+r.candidate.correctNames-r.prior.correctNames,0);
  const subjects=perSubject.filter(r=>r.candidate.correctNames>r.prior.correctNames).length;
  const wrong=perSubject.reduce((s,r)=>s+r.candidate.wrongNames-r.prior.wrongNames,0);
  const addedWrongCounts=perSubject.reduce((s,r)=>s+r.candidate.countsOnUnmatchedOrWrongName-r.prior.countsOnUnmatchedOrWrongName,0);
  const safe=perSubject.every(r=>r.candidate.correctNames>=r.prior.correctNames&&
    r.candidate.wrongNames===r.prior.wrongNames&&
    r.candidate.countsOnUnmatchedOrWrongName===r.prior.countsOnUnmatchedOrWrongName&&
    r.candidate.predicted===r.prior.predicted&&r.candidate.matched===r.prior.matched&&
    r.candidate.censored===r.prior.censored&&
    r.candidate.predictedRestIntervals===r.prior.predictedRestIntervals&&
    r.candidate.absoluteRepError-r.prior.absoluteRepError<=r.candidate.qualifiedReps-r.prior.qualifiedReps&&
    r.candidate.withinOneReps-r.prior.withinOneReps===r.candidate.qualifiedReps-r.prior.qualifiedReps);
  return {correct,subjects,wrong,addedWrongCounts,eligible:safe&&correct>=3&&subjects>=2};
}
module.exports={alignCycles,describeCycle,composeName,fitModels,predictSession,decision};
