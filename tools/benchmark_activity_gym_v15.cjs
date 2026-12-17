// V15 research-only: independent work/rest and exercise-only temporal models.
// A score uses only the completed, ordered 250-sample window; no future windows.
"use strict";
const {aggregate,calibrateSetDecoder}=require("./activity_gym_set_decoder.cjs");
const CLASSES=15, REST=15, N=25;
function features(v) {
  if(!v||v.length!==N*3||!Array.from(v).every(Number.isFinite))throw Error("invalid temporal window");
  const a=Array.from({length:3},(_,j)=>Array.from({length:N},(_,i)=>v[i*3+j]));
  a.push(Array.from({length:N},(_,i)=>Math.hypot(a[0][i],a[1][i],a[2][i])));
  const f=[];
  for(const x of a){
    const mean=x.reduce((s,z)=>s+z,0)/N, d=x.map(z=>z-mean);
    const energy=d.reduce((s,z)=>s+z*z,0);
    f.push(mean,Math.sqrt(energy/N),Math.min(...x),Math.max(...x),
      Math.sqrt(x.slice(1).reduce((s,z,i)=>s+(z-x[i])**2,0)/(N-1)));
    for(const lag of [2,5,10]){
      let c=0;for(let i=lag;i<N;i++)c+=d[i]*d[i-lag];
      f.push(energy>1e-12?c/energy:0);
    }
    for(const [lo,hi] of [[0,5],[5,10],[10,15],[15,20],[20,25]])
      f.push(x.slice(lo,hi).reduce((s,z)=>s+z,0)/(hi-lo)-mean);
  }
  for(const [i,j] of [[0,1],[0,2],[1,2]]){
    const x=a[i],y=a[j],mx=x.reduce((s,z)=>s+z,0)/N,my=y.reduce((s,z)=>s+z,0)/N;
    let xx=0,yy=0,xy=0;for(let t=0;t<N;t++){const u=x[t]-mx,w=y[t]-my;xx+=u*u;yy+=w*w;xy+=u*w;}
    f.push(xx*yy>1e-12?xy/Math.sqrt(xx*yy):0);
  }
  if(!f.every(Number.isFinite))throw Error("nonfinite temporal feature");
  return f;
}
function fitSoftmax(rows, classes, seed){
  const groups=Array.from({length:classes},(_,i)=>rows.filter(r=>r.y===i));
  if(groups.some(g=>!g.length))throw Error("missing training class");
  const p=rows[0].f.length,mean=new Float64Array(p),sd=new Float64Array(p);
  for(const r of rows)for(let j=0;j<p;j++)mean[j]+=r.f[j]/rows.length;
  for(const r of rows)for(let j=0;j<p;j++)sd[j]+=(r.f[j]-mean[j])**2/rows.length;
  for(let j=0;j<p;j++)sd[j]=Math.max(1e-6,Math.sqrt(sd[j]));
  const normalize=f=>Float64Array.from(f,(z,j)=>Math.max(-8,Math.min(8,(z-mean[j])/sd[j])));
  const weights=Array.from({length:classes},()=>new Float64Array(p+1));
  const rng=()=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed/4294967296;};
  const predict=x=>{
    const logits=weights.map(w=>{let s=w[p];for(let j=0;j<p;j++)s+=w[j]*x[j];return s;});
    const m=Math.max(...logits),probs=logits.map(z=>Math.exp(z-m)),sum=probs.reduce((s,z)=>s+z,0);
    return probs.map(z=>z/sum);
  };
  const training=groups.map(g=>g.map(r=>normalize(r.f)));
  let steps=0;
  for(let epoch=0;epoch<60;epoch++){
    const order=[];for(let c=0;c<classes;c++)for(let k=0;k<24;k++)order.push(c);
    for(let i=order.length-1;i>0;i--){const j=Math.floor(rng()*(i+1));[order[i],order[j]]=[order[j],order[i]];}
    const lr=.025/(1+epoch/20);
    for(const y of order){
      const g=training[y],x=g[Math.floor(rng()*g.length)],prob=predict(x);
      for(let c=0;c<classes;c++){
        const w=weights[c],e=prob[c]-Number(c===y);
        for(let j=0;j<p;j++)w[j]-=lr*(e*x[j]+.002*w[j]);
        w[p]-=lr*e;
      }
      steps++;
    }
  }
  return {steps,prob:f=>predict(normalize(f))};
}
function checkSessions(sessions){
  if(!Array.isArray(sessions)||!sessions.length)throw Error("empty cohort");
  for(const s of sessions){
    if(!Number.isSafeInteger(s.id)||s.id<1||!Array.isArray(s.windows)||!s.windows.length||!Array.isArray(s.truth))throw Error("invalid session");
    for(const w of s.windows)if(w.id!==s.id||!Number.isInteger(w.y)||w.y< -1||w.y>REST)throw Error("invalid window participant or label");
  }
}
function rows(sessions){return sessions.flatMap(s=>s.windows.map(w=>({...w,f:features(w.v)})));}
function binary(rows,threshold){
  let tp=0,tn=0,fp=0,fn=0;
  for(const w of rows){if(w.y<0)continue;const actual=w.y!==REST,work=w.work>=threshold;
    if(actual){if(work)tp++;else fn++;}else if(work)fp++;else tn++;}
  return {tp,tn,fp,fn,balanced:tp+fn&&tn+fp?(tp/(tp+fn)+tn/(tn+fp))/2:null};
}
function rank(p){const order=p.map((_,i)=>i).sort((a,b)=>p[b]-p[a]||a-b);return {pred:order[0],margin:p[order[0]]-p[order[1]]};}
function fit(original){
  checkSessions(original);
  if(original.length!==10||new Set(original.map(s=>s.id)).size!==10||original.some(s=>s.id>10))throw Error("requires pinned original ten participants");
  const trainIds=[3,4,5,8,9,10],calIds=[2,7],testIds=[1,6];
  const subset=ids=>original.filter(s=>ids.includes(s.id));
  const training=rows(subset(trainIds)).filter(w=>w.y>=0);
  // Separate fitting and normalization: rest never becomes an exercise class.
  const workModel=fitSoftmax(training.map(w=>({f:w.f,y:Number(w.y!==REST)})),2,20261215);
  const exerciseModel=fitSoftmax(training.filter(w=>w.y!==REST),CLASSES,20261216);
  const infer=v=>{const f=features(v);return {work:workModel.prob(f)[1],...rank(exerciseModel.prob(f))};};
  const scored=sessions=>sessions.map(s=>({...s,windows:s.windows.map(w=>({...w,...infer(w.v)}))}));
  const cal=scored(subset(calIds)),test=scored(subset(testIds)),crows=cal.flatMap(s=>s.windows);
  const candidates=[.3,.4,.5,.6,.7,.8,.9,.94,.97,.99].map(t=>({t,...binary(crows,t)}));
  if(candidates.some(c=>c.balanced===null))throw Error("missing calibration work or rest");
  candidates.sort((a,b)=>b.balanced-a.balanced||b.t-a.t);
  const threshold=candidates[0].t;
  // Per-predicted-class precision gate; rest and mixed windows count as errors.
  // No unsupported class is accepted merely because it has a large margin.
  const gates=Array.from({length:CLASSES},(_,c)=>{
    const g=crows.filter(w=>w.work>=threshold&&w.pred===c);
    const choices=[0,.05,.1,.2,.3,.4,.5,.6,.7,.8,.9].map(t=>{
      const accepted=g.filter(w=>w.margin>0&&w.margin>=t);
      const correct=accepted.filter(w=>w.y===c).length;
      return {t,n:accepted.length,correct};
    }).filter(x=>x.n>=3&&x.correct/x.n>=.7)
      .sort((a,b)=>b.correct-a.correct||a.n-b.n||b.t-a.t);
    return choices.length?choices[0].t:null;
  });
  const policy=calibrateSetDecoder(cal,test,threshold).selected.policy;
  const accept=w=>w.work<threshold?REST:gates[w.pred]!==null&&w.margin>0&&w.margin>=gates[w.pred]?w.pred:-1;
  function evaluate(sessions){
    checkSessions(sessions);
    if(sessions.some(s=>trainIds.includes(s.id)||calIds.includes(s.id)))throw Error("evaluation overlaps fitting or calibration");
    const score=scored(sessions),ws=score.flatMap(s=>s.windows);
    const classes=Array.from({length:16},()=>({n:0,forcedCorrect:0,accepted:0,acceptedCorrect:0,wrongAccepted:0}));
    const confusion=Array.from({length:16},()=>Array(17).fill(0));let mixed=0,mixedUnknown=0;
    for(const w of ws){
      const label=accept(w);
      if(w.y<0){mixed++;mixedUnknown+=Number(label===-1);continue;}
      const c=classes[w.y];c.n++;c.forcedCorrect+=Number((w.work<threshold?REST:w.pred)===w.y);
      c.accepted+=Number(label>=0);c.acceptedCorrect+=Number(label===w.y);
      c.wrongAccepted+=Number(label>=0&&label!==w.y);confusion[w.y][label===-1?16:label]++;
    }
    return {subjects:new Set(score.map(s=>s.id)).size,sessions:score.length,windows:ws.length,
      binary:binary(ws,threshold),sets:aggregate(score,policy),classes,confusion,mixed,mixedUnknown};
  }
  return {infer,accept,evaluate,threshold,gates,policy,trainIds,calIds,testIds,
    steps:{work:workModel.steps,exercise:exerciseModel.steps},calibration:candidates[0]};
}
function selectCohort(manifest,entries,mode){
  const {selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
  if(mode==="development")return selectFresh(manifest,entries);
  if(mode==="final"){
    const final=selectFresh(manifest,entries,true).filter(f=>f.id>=21);
    if(new Set(final.map(f=>f.id)).size!==15)throw Error("final participant census mismatch");
    return final;
  }
  if(mode==="original")return [];
  throw Error("invalid cohort mode");
}
function main(){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const {entries,parseSession,pilot}=require("./benchmark_activity_gym_pilot.cjs");
  const manifest=require("./activity_gym_ulift_manifest.json");
  const [root,mode="original"]=process.argv.slice(2);
  if(!root||process.argv.length>4)throw Error("usage: node tools/benchmark_activity_gym_v15.cjs DATA_ROOT [original|development|final]");
  const selected=selectCohort(manifest,entries,mode);
  function load(name,sha,id){
    const raw=fs.readFileSync(path.join(root,name));
    const actual=crypto.createHash("sha1").update("blob "+raw.length+"\0").update(raw).digest("hex");
    if(actual!==sha)throw Error("source hash mismatch: "+name);
    return parseSession(raw.toString("utf8"),id);
  }
  const original=entries.map(([name,sha],i)=>load(name,sha,i+1));
  const model=fit(original);
  const external=selected.map(f=>load(f.path,f.sha,f.id));
  const evaluation=external.length?external:original.filter(s=>model.testIds.includes(s.id));
  const result=model.evaluate(evaluation);
  const prior=pilot(original,external);
  console.log(JSON.stringify({mode,sourceHashesVerified:original.length+external.length,
    training:{trainIds:model.trainIds,calIds:model.calIds,steps:model.steps,threshold:model.threshold,
      gates:model.gates,policy:model.policy,calibration:model.calibration},
    v15:result,v14:external.length?prior.freshResult:{classification:prior.perClass,sets:prior.setDecoderV13.selected.test}},null,2));
}
module.exports={features,fit,selectCohort};
if(require.main===module)main();
