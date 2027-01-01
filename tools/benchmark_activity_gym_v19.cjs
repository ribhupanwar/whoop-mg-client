"use strict";
// V19 research-only; no production inference or physiology changes.
function axisPeriod(x,min=3,max=80){
  if(x.length<3*min||!x.every(Number.isFinite))return null;
  const mean=x.reduce((s,v)=>s+v,0)/x.length;
  const z=x.map(v=>v-mean);
  if(z.reduce((s,v)=>s+v*v,0)/x.length<.0025)return null;
  const limit=Math.min(max,Math.floor(x.length/3)),corr=[];
  for(let lag=1;lag<=limit+1;lag++){
    let ab=0,aa=0,bb=0;
    for(let i=lag;i<z.length;i++){const a=z[i],b=z[i-lag];ab+=a*b;aa+=a*a;bb+=b*b;}
    corr[lag]=aa*bb>1e-12?ab/Math.sqrt(aa*bb):-1;
  }
  const peaks=[];
  for(let lag=min;lag<=limit;lag++)
    if(corr[lag]>=.65&&corr[lag]>corr[lag-1]&&corr[lag]>=corr[lag+1])peaks.push({lag,correlation:corr[lag]});
  if(!peaks.length)return null;
  const best=Math.max(...peaks.map(p=>p.correlation));
  // Prefer the first credible fundamental rather than a later harmonic.
  return peaks.find(p=>p.correlation>=best-.08);
}
function independentCadence(blocks){
  if(!Array.isArray(blocks)||!blocks.length)return null;
  let count=0;const periods=[];
  for(const b of blocks){
    if(!Array.isArray(b)||b.length<12||b.some(v=>!Array.isArray(v)||v.length<3||!v.slice(0,3).every(Number.isFinite)))return null;
    const p=[0,1,2].map(axis=>axisPeriod(b.map(v=>v[axis]))).filter(Boolean);
    if(p.length<2)return null;
    // Reject conflicting physical-axis periods; do not count magnitude as a fourth independent axis.
    const lo=Math.min(...p.map(x=>x.lag)),hi=Math.max(...p.map(x=>x.lag));
    if(hi-lo>Math.max(1,.1*lo))return null;
    const lag=p.reduce((s,x)=>s+x.lag,0)/p.length,n=Math.round(b.length/lag);
    if(n<3)return null;
    count+=n;periods.push(lag);
  }
  return {count,periods};
}
function reconcile(fixed,relative,baseline,third){
  if(!Number.isSafeInteger(fixed)||fixed<0||!Number.isSafeInteger(relative.n)||relative.n<0||
    (baseline!==null&&(!Number.isSafeInteger(baseline)||baseline<1)))throw Error("invalid counter evidence");
  if(baseline!==null)return {count:baseline,reason:"preserved-v17"};
  if(!third||!Number.isSafeInteger(third.count)||third.count<3||fixed<1||relative.n<1||
      Math.abs(fixed-relative.n)<=Math.min(1,.25*Math.max(fixed,relative.n)))return {count:null,reason:"unresolved"};
  // This is an end-of-set research proposal, not a production count. A third
  // estimator may corroborate exactly one candidate, never invent a new count.
  if(third.count===relative.n&&relative.n>=3&&Number.isFinite(relative.madRatio)&&relative.madRatio<=.2)
    return {count:relative.n,reason:"cadence-relative"};
  if(third.count===fixed)return {count:fixed,reason:"cadence-fixed"};
  return {count:null,reason:"unresolved"};
}
function proposal(w,mode){
  if(!Number.isFinite(w.work14)||!Number.isFinite(w.work15)||Math.min(w.work14,w.work15)<.8)return [-1,0];
  if(mode==="agreement")return [w.agree,w.margin15];
  if(mode==="repeat14")return [w.consensus14,w.margin14];
  if(mode==="repeat15")return [w.consensus15,w.margin15];
  return [-1,0];
}
function applyNaming(w,baseline,rules){
  if(baseline!==-1)return baseline;
  const eligible=rules.filter(r=>{const [c,m]=proposal(w,r.mode);return c===r.label&&Number.isFinite(m)&&m>=r.gate;});
  const labels=[...new Set(eligible.map(r=>r.label))];
  return labels.length===1?labels[0]:-1;
}
function fitNaming(sessions,baselineLabel){
  if(sessions.length!==5||new Set(sessions.map(s=>s.id)).size!==5||
     sessions.some(s=>s.id<11||s.id>15||!s.windows.length))throw Error("requires development fitting IDs 11-15");
  const rows=sessions.flatMap(s=>s.windows.map(w=>({id:s.id,w,baseline:baselineLabel(w)})));
  const named=rows.filter(x=>x.baseline>=0&&x.baseline<15);
  const target=Math.max(.8,named.length?named.filter(x=>x.w.y===x.baseline).length/named.length:0);
  const rules=[];
  for(const label of [0,7,10]){
    let best=null;
    for(const mode of ["agreement","repeat14","repeat15"])for(const gate of [.05,.1,.2,.3,.4,.5,.6,.8,1,1.5,2]){
      const accepted=rows.filter(x=>{const [c,m]=proposal(x.w,mode);return x.baseline===-1&&c===label&&Number.isFinite(m)&&m>=gate;});
      const good=accepted.filter(x=>x.w.y===label).length,subjects=[...new Set(accepted.map(x=>x.id))];
      if(accepted.length<6||subjects.length<3||good/accepted.length<target||
        subjects.some(id=>{const a=accepted.filter(x=>x.id===id);return a.filter(x=>x.w.y===label).length/a.length<.75;}))continue;
      const rule={label,mode,gate,good,n:accepted.length,subjects:subjects.length};
      if(!best||good>best.good||(good===best.good&&rule.n<best.n))best=rule;
    }
    if(best)rules.push(best);
  }
  // Joint check after arbitration: no aggregate precision loss on the fit cohort.
  const output=rows.map(x=>({y:x.w.y,p:applyNaming(x.w,x.baseline,rules)})).filter(x=>x.p>=0&&x.p<15);
  const correct=output.filter(x=>x.y===x.p).length,baselineCorrect=named.filter(x=>x.w.y===x.baseline).length;
  if(!output.length||correct/output.length<target||correct<baselineCorrect)return [];
  return rules;
}
function runNaming(original,dev){
  const v17=require("./benchmark_activity_gym_v17.cjs"),{pilot}=require("./benchmark_activity_gym_pilot.cjs"),{fit}=require("./benchmark_activity_gym_v15.cjs");
  if(dev.length!==10||new Set(dev.map(s=>s.id)).size!==10||dev.some(s=>s.id<11||s.id>20))throw Error("development only; final IDs forbidden");
  const p=pilot(original,dev),m=fit(original);
  const cal=v17.scores(original.filter(s=>[2,7].includes(s.id)),m,p.threshold);
  const prior=v17.fitName(cal).policy,base=w=>v17.nameLabel(w,prior);
  const scored=v17.scores(dev,m,p.threshold),fitting=scored.filter(s=>s.id<=15),evaluation=scored.filter(s=>s.id>=16);
  const rules=fitNaming(fitting,base),report=s=>({v17:v17.metrics(s,base),v19:v17.metrics(s,w=>applyNaming(w,base(w),rules))});
  return {scope:"development fit 11-15; already-seen development comparison 16-20; final 21-35 untouched",rules,fit:report(fitting),evaluation:report(evaluation)};
}
function evaluateReps(row){
  const b=require("./benchmark_activity_gym_reps.cjs"),v16=require("./benchmark_activity_gym_reps_v16.cjs"),v17=require("./benchmark_activity_gym_reps_v17.cjs");
  const old=v17.evaluate(row),relative=v16.relativeCycles(row.blocks,v17.P[row.label].relative),third=independentCadence(row.blocks);
  const newCount=reconcile(old.fixed,relative,old.qualified,third);
  return {...old,v19:newCount.count,v19Reason:newCount.reason,third:third?.count??null};
}
function summarizeReps(rows){
  const out={};
  for(const label of [0,7,10]){
    const a=rows.filter(x=>x.label===label);
    const metric=k=>{const q=a.filter(x=>x[k]!==null);return {coverage:q.length,total:a.length,absoluteError:q.reduce((n,x)=>n+Math.abs(x[k]-x.actual),0),exact:q.filter(x=>x[k]===x.actual).length,withinOne:q.filter(x=>Math.abs(x[k]-x.actual)<=1).length};};
    out[label]={v17:metric("qualified"),v19:metric("v19"),rescued:a.filter(x=>x.qualified===null&&x.v19!==null).length};
  }
  return out;
}
function selfTest(a){
  const wave=(n,p)=>Array.from({length:n},(_,i)=>[Math.sin(i*2*Math.PI/p),2*Math.cos(i*2*Math.PI/p),0,0]);
  a.equal(independentCadence([wave(200,20)]).count,10);
  a.equal(independentCadence([Array.from({length:200},()=>[1,1,1])]),null);
  a.equal(independentCadence([wave(200,20).map(v=>[v[0],0,0])]),null);
  a.equal(independentCadence([wave(200,20),[[0,0,0]]]),null);
  a.equal(reconcile(5,{n:10,madRatio:.05},null,{count:10}).count,10);
  a.equal(reconcile(5,{n:10,madRatio:.5},null,{count:10}).count,null);
  a.equal(reconcile(5,{n:10,madRatio:.05},null,{count:5}).count,5);
  a.equal(reconcile(5,{n:10,madRatio:.05},null,{count:8}).count,null);
  a.equal(reconcile(9,{n:10,madRatio:.05},9,{count:10}).count,9);
  a.equal(reconcile(0,{n:10,madRatio:.05},null,{count:10}).count,null);
  const w={y:0,work14:.9,work15:.9,agree:0,consensus14:0,consensus15:7,margin14:1,margin15:1};
  const s=Array.from({length:5},(_,i)=>({id:11+i,windows:[w,w]}));
  const rules=fitNaming(s,()=>-1);a.equal(rules.length,1);
  a.equal(applyNaming(w,-1,rules),0);
  a.equal(applyNaming(w,5,rules),5);
  a.equal(applyNaming(w,15,rules),15);
  a.equal(applyNaming({...w,work14:.2},-1,rules),-1);
  a.equal(applyNaming(w,-1,[...rules,{label:7,mode:"repeat15",gate:.5}]),-1);
  a.equal(fitNaming(s.map((x,i)=>({...x,windows:i===0?[w,w]:[{...w,y:15},{...w,y:15}]})),()=>-1).length,0);
  a.throws(()=>fitNaming(s.map((x,i)=>({...x,id:21+i})),()=>-1));
  return 18;
}
function main(){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const [root,mode]=process.argv.slice(2);
  if(!root||!["naming","reps"].includes(mode)||process.argv.length!==4)throw Error("usage: node tools/benchmark_activity_gym_v19.cjs DATA_ROOT naming|reps");
  function load(file,sha){const raw=fs.readFileSync(path.join(root,file));if(crypto.createHash("sha1").update("blob "+raw.length+"\0").update(raw).digest("hex")!==sha)throw Error("hash mismatch "+file);return raw.toString("utf8");}
  if(mode==="naming"){
    const {entries,parseSession}=require("./benchmark_activity_gym_pilot.cjs"),{selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
    const original=entries.map(([p,h],i)=>parseSession(load(p,h),i+1));
    const dev=selectFresh(require("./activity_gym_ulift_manifest.json"),entries).map(s=>parseSession(load(s.path,s.sha),s.id));
    console.log(JSON.stringify({verifiedBlobs:original.length+dev.length,...runNaming(original,dev)},null,2));
  }else{
    const b=require("./benchmark_activity_gym_reps.cjs"),v17=require("./benchmark_activity_gym_reps_v17.cjs");
    const rows=v17.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json")).map(s=>evaluateReps({...b.parseSegment(load(s.csv,s.csvSha)),id:s.id,label:s.label,reps:b.parseInfo(load(s.info,s.infoSha),s.csv.split("/")[0],s.label)}));
    console.log(JSON.stringify({scope:"oracle boundaries and exercise names; development-only end-of-set cadence proposal",verifiedBlobs:rows.length*2,rows,summary:summarizeReps(rows)},null,2));
  }
}
module.exports={axisPeriod,independentCadence,reconcile,applyNaming,fitNaming,runNaming,evaluateReps,summarizeReps,selfTest};
if(require.main===module)main();
