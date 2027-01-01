"use strict";
// Research-only set-level naming fallback. Never overrides an accepted V24
// name, supplies a count, or changes set boundaries/physiology.
const {features}=require("./benchmark_activity_gym_v15.cjs");
const {decodeSets,matchSets}=require("./activity_gym_set_decoder.cjs");
const TARGETS=[0,7,10],TRAIN=[3,4,5,8,9,10],CAL=[2,7],TEST=[1,6];
const EXPANDED_CAL=[2,7,11,12,13,14,15];
const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;

function describe(windows,event){
  const selected=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
  if(selected.length<2||selected.some((w,i)=>i&&w.start!==selected[i-1].end+1))return null;
  const rows=selected.map(w=>features(w.v)),n=rows[0].length;
  const center=Array.from({length:n},(_,i)=>mean(rows.map(r=>r[i])));
  const spread=center.map((x,i)=>Math.sqrt(mean(rows.map(r=>(r[i]-x)**2))));
  return [...center,...spread];
}

// V31: full observed set sequence, not pooled independent window features.
// Lags are downsampled uLift positions, not assumed MG seconds. Retain raw
// orientation and amplitude plus phase-independent recurrence and axis coupling.
function describeTemporal(windows,event){
  const selected=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
  if(selected.length<2||selected.length>256||selected.some((w,i)=>
    !Number.isSafeInteger(w.start)||w.end-w.start!==249||!w.v||w.v.length!==75||
    !Array.from(w.v).every(Number.isFinite)||(i>0&&w.start!==selected[i-1].end+1)))return null;
  const axes=Array.from({length:4},()=>[]);
  for(const w of selected)for(let i=0;i<25;i++){
    const x=w.v[3*i],y=w.v[3*i+1],z=w.v[3*i+2];
    axes[0].push(x);axes[1].push(y);axes[2].push(z);axes[3].push(Math.hypot(x,y,z));
  }
  const n=axes[0].length,centers=axes.map(mean);
  const rms=axes.map((a,j)=>Math.sqrt(mean(a.map(x=>(x-centers[j])**2))));
  if(!rms.every(Number.isFinite)||Math.hypot(...rms.slice(0,3))<=1e-9)return null;
  const unit=axes.map((a,j)=>a.map(x=>rms[j]>1e-9?(x-centers[j])/rms[j]:0));
  const corr=(a,b,lag)=>{
    let ab=0,aa=0,bb=0;
    for(let i=lag;i<n;i++){const x=a[i-lag],y=b[i];ab+=x*y;aa+=x*x;bb+=y*y;}
    return aa>1e-12&&bb>1e-12?Math.max(-1,Math.min(1,ab/Math.sqrt(aa*bb))):0;
  };
  const out=[];
  for(let j=0;j<4;j++){
    const a=unit[j],d=a.slice(1).map((x,i)=>x-a[i]);
    const speed=Math.sqrt(mean(d.map(x=>x*x)));
    const jerk=Math.sqrt(mean(d.slice(1).map((x,i)=>(x-d[i])**2)));
    out.push(centers[j],Math.log1p(rms[j]),speed,jerk);
    for(const lag of [2,5,10,15,20,30,40])out.push(corr(a,a,lag));
  }
  // Relative phase / lead-lag asymmetry between directional and magnitude
  // channels helps distinguish a dip-drive from a more isolated press.
  for(let i=0;i<4;i++)for(let j=i+1;j<4;j++){
    out.push(corr(unit[i],unit[j],0));
    for(const lag of [5,15])out.push(corr(unit[i],unit[j],lag)-corr(unit[j],unit[i],lag));
  }
  return out.every(Number.isFinite)?out:null;
}

function trainingRows(original,descriptor=describe){
  return original.filter(s=>TRAIN.includes(s.id)).flatMap(s=>s.truth
    .filter(t=>t.block===t.endBlock&&TARGETS.includes(t.label))
    .map(t=>({id:s.id,truth:t.label,v:descriptor(s.windows,t)}))
    .filter(r=>r.v!==null));
}

function predictedRows(sessions,policy,labeler,setName,descriptor=describe){
  return sessions.map(s=>{
    const windows=s.windows.map(w=>({...w,work:(1-policy.mix)*w.work14+policy.mix*w.work15}));
    const {events,coverage}=decodeSets(windows,policy);
    const truth=s.truth.filter(t=>t.block===t.endBlock&&
      coverage.some(c=>c.block===t.block&&c.start<=t.start&&c.end>=t.end));
    const pairs=matchSets(events,truth);
    const matched=new Map(pairs.map(q=>[q.i,truth[q.j].label]));
    return {id:s.id,truth:truth.map(t=>t.label),matched:pairs.length,
      rows:events.map((e,i)=>({id:s.id,truth:matched.get(i)??null,
        baseline:setName(windows,e,labeler,policy.exit),v:descriptor(windows,e)}))};
  });
}

function valid(v,n){return Array.isArray(v)&&v.length===n&&v.every(Number.isFinite);}
function pass(r,g){return !!(g&&r.margin>0&&r.distance<=g.distance&&r.margin>=g.margin);}
function fitFallback(training,calibration,calibrationIds=CAL){
  const ids=[...new Set(calibrationIds)].sort((a,b)=>a-b);
  const expected=JSON.stringify(ids);
  if((expected!==JSON.stringify(CAL)&&expected!==JSON.stringify(EXPANDED_CAL))||
     ids.length!==calibrationIds.length||!training.length||!calibration.length||
     training.some(r=>!TRAIN.includes(r.id))||calibration.some(r=>!ids.includes(r.id))||
     new Set(calibration.map(r=>r.id)).size!==ids.length)
    throw Error("invalid frozen train/calibration participants");
  const n=training[0].v.length;
  if(!n||training.some(r=>!TARGETS.includes(r.truth)||!valid(r.v,n))||
     calibration.some(r=>r.v!==null&&!valid(r.v,n)))throw Error("invalid descriptor");
  const labels=TARGETS.filter(y=>new Set(training.filter(r=>r.truth===y).map(r=>r.id)).size>=3);
  const none={k:null,labels,gates:{},rank:()=>null,calibrationRescued:0};
  if(labels.length<2)return none;
  const rows=training.filter(r=>labels.includes(r.truth));
  const center=Array.from({length:n},(_,i)=>mean(rows.map(r=>r.v[i])));
  const scale=center.map((x,i)=>Math.max(1e-6,Math.sqrt(mean(rows.map(r=>(r.v[i]-x)**2)))));
  const norm=v=>v.map((x,i)=>(x-center[i])/scale[i]);
  const groups=Object.fromEntries(labels.map(y=>[y,rows.filter(r=>r.truth===y).map(r=>norm(r.v))]));
  const eligible=calibration.filter(r=>r.baseline===null&&r.v!==null);
  if(!eligible.length)return none;
  let best=null;
  for(const k of [1,3,5]){
    if(labels.some(y=>groups[y].length<k))continue;
    const rank=v=>{
      if(!valid(v,n))return null;
      const z=norm(v);
      const scores=labels.map(y=>({label:y,d:mean(groups[y].map(a=>mean(a.map((x,i)=>(x-z[i])**2)))
        .sort((a,b)=>a-b).slice(0,k))})).sort((a,b)=>a.d-b.d||a.label-b.label);
      return {label:scores[0].label,distance:scores[0].d,
        margin:(scores[1].d-scores[0].d)/Math.max(scores[1].d,1e-12)};
    };
    const scored=eligible.map(r=>({...r,...rank(r.v)})),gates={};
    for(const y of labels){
      if(!eligible.some(r=>r.truth!==y))continue;
      const correct=scored.filter(r=>r.label===y&&r.truth===y&&r.margin>0);
      const errors=scored.filter(r=>r.label===y&&r.truth!==y&&r.margin>0);
      let winner=null;
      for(const distance of [...new Set(correct.map(r=>r.distance))].sort((a,b)=>a-b)){
        const floor=Math.max(0,...errors.filter(r=>r.distance<=distance).map(r=>r.margin));
        const accepted=correct.filter(r=>r.distance<=distance&&r.margin>floor);
        const subjects=new Set(accepted.map(r=>r.id)).size;
        if(accepted.length<3||subjects<2)continue;
        const g={distance,margin:Math.min(...accepted.map(r=>r.margin)),support:accepted.length,subjects};
        if(!winner||g.support>winner.support||(g.support===winner.support&&
           (g.distance<winner.distance||(g.distance===winner.distance&&g.margin>winner.margin))))winner=g;
      }
      if(winner)gates[y]=winner;
    }
    const accepted=scored.filter(r=>pass(r,gates[r.label]));
    if(accepted.some(r=>r.label!==r.truth))throw Error("false calibration rescue");
    const candidate={k,labels,gates,rank,calibrationRescued:accepted.length};
    if(!best||candidate.calibrationRescued>best.calibrationRescued)best=candidate;
  }
  return best?.calibrationRescued?best:none;
}

function predict(row,model){
  if(row.baseline!==null)return row.baseline;
  if(row.v===null)return null;
  const r=model.rank(row.v);
  return r&&pass(r,model.gates[r.label])?r.label:null;
}

function report(sessions,model){
  const out={subjects:sessions.length,truth:0,matched:0,predicted:0,baselineNamed:0,
    baselineCorrect:0,baselineWrong:0,named:0,correct:0,wrong:0,rescuedCorrect:0,rescuedWrong:0,
    targets:Object.fromEntries(TARGETS.map(y=>[y,{truth:0,baselineCorrect:0,correct:0}]))};
  for(const s of sessions){
    out.truth+=s.truth.length;out.matched+=s.matched;out.predicted+=s.rows.length;
    for(const y of s.truth)if(TARGETS.includes(y))out.targets[y].truth++;
    for(const r of s.rows){
      const b=r.baseline,p=predict(r,model),correct=p!==null&&p===r.truth;
      if(b!==null){
        out.baselineNamed++;out.baselineCorrect+=Number(b===r.truth);out.baselineWrong+=Number(b!==r.truth);
        if(b===r.truth&&TARGETS.includes(b))out.targets[b].baselineCorrect++;
      }
      if(p!==null){out.named++;out.correct+=Number(correct);out.wrong+=Number(!correct);}
      if(correct&&TARGETS.includes(p))out.targets[p].correct++;
      if(b===null&&p!==null){out.rescuedCorrect+=Number(correct);out.rescuedWrong+=Number(!correct);}
    }
  }
  return out;
}

function run(original,development,calibrationDevelopment=[],descriptor=describe){
  if(original.length!==10||new Set(original.map(s=>s.id)).size!==10||
     original.some(s=>s.id<1||s.id>10)||new Set(development.map(s=>s.id)).size!==development.length||
     development.some(s=>s.id<16||s.id>20)||
     (calibrationDevelopment.length!==0&&(calibrationDevelopment.length!==5||
      new Set(calibrationDevelopment.map(s=>s.id)).size!==5||
      calibrationDevelopment.some(s=>s.id<11||s.id>15))))
    throw Error("frozen cohorts required; final reserved");
  const {pilot}=require("./benchmark_activity_gym_pilot.cjs");
  const {fit}=require("./benchmark_activity_gym_v15.cjs");
  const fusion=require("./benchmark_activity_gym_v17.cjs");
  const {setName}=require("./benchmark_activity_gym_end_to_end_v24.cjs");
  const p=pilot(original,[...calibrationDevelopment,...development]),m=fit(original);
  const cal=fusion.scores(original.filter(s=>CAL.includes(s.id)),m,p.threshold);
  const policy=fusion.chooseSets(cal,{mix:1,...m.policy}).policy;
  const naming=fusion.fitName(cal).policy;
  const name=w=>fusion.nameLabel(w,naming);
  const training=trainingRows(original,descriptor);
  const ids=calibrationDevelopment.length?EXPANDED_CAL:CAL;
  const fitSessions=cal.concat(fusion.scores(calibrationDevelopment,m,p.threshold));
  const c=predictedRows(fitSessions,policy,name,setName,descriptor);
  const calRows=c.flatMap(s=>s.rows);
  const model=fitFallback(training,calRows,ids);
  const potential=Object.fromEntries(TARGETS.map(y=>{
    const rows=calRows.filter(r=>r.truth===y&&r.baseline===null&&r.v!==null);
    return [y,{sets:rows.length,participants:new Set(rows.map(r=>r.id)).size}];
  }));
  const score=s=>predictedRows(fusion.scores(s,m,p.threshold),policy,name,setName,descriptor);
  return {scope:descriptor===describeTemporal?"V31 temporal set-level fallback, prior observed development only; no MG accuracy or promotion":"V29 set-level fallback, prior observed development only; no MG accuracy or promotion",
    training:training.length,trainingParticipants:Object.fromEntries(TARGETS.map(y=>[y,new Set(training.filter(r=>r.truth===y).map(r=>r.id)).size])),
    calibration:{...report(c,model)},selection:{k:model.k,labels:model.labels,gates:model.gates,calibrationRescued:model.calibrationRescued,calibrationIds:ids,potential},
    policy,namingMode:naming.mode,original:report(score(original.filter(s=>TEST.includes(s.id))),model),
    development:report(score(development),model)};
}

module.exports={describe,describeTemporal,trainingRows,predictedRows,fitFallback,predict,report,run};
if(require.main===module){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const {entries,parseSession}=require("./benchmark_activity_gym_pilot.cjs");
  const {selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
  const root=process.argv[2],flags=process.argv.slice(3),expanded=flags.includes("--expanded-calibration"),temporal=flags.includes("--temporal");
  if(!root||new Set(flags).size!==flags.length||flags.some(x=>!["--expanded-calibration","--temporal"].includes(x))||(temporal&&!expanded))
    throw Error("usage: node tools/benchmark_activity_gym_set_names_v29.cjs DATA_ROOT [--expanded-calibration] [--temporal (requires expanded calibration)]");
  let verifiedBlobs=0;
  function load(p,sha,id){
    const b=fs.readFileSync(path.join(root,p));
    if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("source hash mismatch");
    verifiedBlobs++;return parseSession(b.toString("utf8"),id);
  }
  const original=entries.map(([p,h],i)=>load(p,h,i+1));
  const selected=selectFresh(require("./activity_gym_ulift_manifest.json"),entries);
  const dev=selected.filter(s=>s.id>=16).map(s=>load(s.path,s.sha,s.id));
  const extra=expanded?selected.filter(s=>s.id>=11&&s.id<=15).map(s=>load(s.path,s.sha,s.id)):[];
  console.log(JSON.stringify({verifiedBlobs,...run(original,dev,extra,temporal?describeTemporal:describe)},null,2));
}
