"use strict";
// V125-V128 research-only: oracle set naming, calibration IDs 11-15,
// fixed development evaluation IDs 16-20. No final participant access.
const pooled=require("./benchmark_activity_gym_oracle_pooled_v124.cjs");
const DEV=[
 [16,"2ad2185a40ce9d931926898959b9320a6624c4e2",2854278],
 [17,"270aafa794b9b740a614b52f926383f85e56f613",4073663],
 [18,"9595a54ddd84fe4adebbd9c51e428ad423e900e6",3107680],
 [19,"5390f57e3cdc0fe14f9ad9224185cd3c087b5c5f",3456402],
 [20,"3c6cc390d1b1d032259713550ea13c7d330c46f8",3432234]
];
const labels=Array.from({length:15},(_,i)=>i),mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
const median=a=>{const v=a.slice().sort((x,y)=>x-y),i=Math.floor(v.length/2);return v.length%2?v[i]:(v[i-1]+v[i])/2;};
const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
function trajectory(windows,event){
 const p=pooled.describe(windows,event);if(!p)return null;
 const ws=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
 // Eight equal phase bins per local window. No assumed sensor clock or true cycle.
 const scale=mean(ws.flatMap(w=>Array.from({length:25},(_,i)=>Math.hypot(w.v[3*i],w.v[3*i+1],w.v[3*i+2]))));
 if(!Number.isFinite(scale)||scale<=1e-9)return null;
 const seq=ws.map(w=>Array.from({length:8},(_,i)=>{
   const a=Math.floor(i*25/8),b=Math.floor((i+1)*25/8);
   const v=[0,1,2].map(k=>mean(Array.from({length:b-a},(_,j)=>w.v[(a+j)*3+k]))/scale);
   const mag=mean(Array.from({length:b-a},(_,j)=>Math.hypot(w.v[(a+j)*3],w.v[(a+j)*3+1],w.v[(a+j)*3+2])))/scale;
   return [...v,mag];
 }));
 return {...p,seq};
}
function dtw(a,b){
 if(a.length!==8||b.length!==8)throw Error("invalid trajectory width");
 let prev=new Float64Array(9).fill(Infinity);prev[0]=0;
 for(let i=1;i<=8;i++){const cur=new Float64Array(9).fill(Infinity);
  for(let j=Math.max(1,i-2);j<=Math.min(8,i+2);j++){
   let d=0;for(let k=0;k<4;k++)d+=(a[i-1][k]-b[j-1][k])**2;
   cur[j]=d/4+Math.min(prev[j],cur[j-1],prev[j-1]);
  }prev=cur;
 }
 return prev[8]/8;
}
function setDistance(a,b){
 const aa=new Float64Array(a.length).fill(Infinity),bb=new Float64Array(b.length).fill(Infinity);
 for(let i=0;i<a.length;i++)for(let j=0;j<b.length;j++){
  const d=dtw(a[i],b[j]);aa[i]=Math.min(aa[i],d);bb[j]=Math.min(bb[j],d);
 }
 return (mean(Array.from(aa))+mean(Array.from(bb)))/2;
}
function rows(sessions,cohort){
 if(!same(sessions.map(x=>x.id).sort((a,b)=>a-b),cohort.map(x=>x[0])))throw Error("wrong participant cohort");
 const out=[];
 for(const s of sessions){
  if(!s.truth.length||s.truth.some(t=>!labels.includes(t.label))||labels.some(l=>!s.truth.some(t=>t.label===l)))throw Error("unexpected set census");
  for(const t of s.truth){const v=trajectory(s.windows,t);if(v)out.push({id:s.id,label:t.label,...v});}
 }
 return out;
}
function ranks(train,row){
 const width=row.directional.length;
 const center=Array.from({length:width},(_,k)=>mean(train.map(x=>x.directional[k])));
 const spread=center.map((c,k)=>Math.max(1e-5,Math.sqrt(mean(train.map(x=>(x.directional[k]-c)**2)))));
 const distances=train.map(x=>({label:x.label,d:setDistance(x.seq,row.seq)}));
 return labels.map(label=>{
  const group=train.filter(x=>x.label===label);if(!group.length)throw Error("missing training class");
  const center=Array.from({length:width},(_,k)=>mean(group.map(x=>x.directional[k])));
  const p=mean(row.directional.map((x,k)=>((x-center[k])/spread[k])**2));
  const candidates=distances.filter(x=>x.label===label).map(x=>x.d).sort((a,b)=>a-b);
  const t=mean(candidates.slice(0,3));return {label,p,t};
 });
}
function predict(train,row){
 const r=ranks(train,row),pScale=Math.max(1e-12,median(r.map(x=>x.p))),tScale=Math.max(1e-12,median(r.map(x=>x.t)));
 const choose=fn=>r.slice().sort((a,b)=>fn(a)-fn(b)||a.label-b.label)[0].label;
 // Fixed equal-weight normalized distance fusion; no target-label or development tuning.
 return {pooled:choose(x=>x.p),temporal:choose(x=>x.t),fusion:choose(x=>x.p/pScale+x.t/tScale)};
}
function summarize(predictions,truth){
 const total=truth.length;
 const modes=["pooled","temporal","fusion"];
 return Object.fromEntries(modes.map(mode=>[mode,{correct:predictions.filter(x=>x[mode]===x.truth).length,total,available:predictions.length,
  byLabel:labels.map(label=>{const p=predictions.filter(x=>x.truth===label);return {label,total:truth.filter(t=>t.label===label).length,available:p.length,correct:p.filter(x=>x[mode]===label).length,confusions:p.filter(x=>x[mode]!==label).map(x=>x[mode])};}),
  perSubject:[...new Set(truth.map(x=>x.id))].map(id=>{const p=predictions.filter(x=>x.id===id);return {id,total:truth.filter(t=>t.id===id).length,available:p.length,correct:p.filter(x=>x[mode]===x.truth).length};})}]));
}
function evaluate(cal,dev){
 const train=rows(cal,pooled.COHORT),test=rows(dev,DEV);
 const calPred=train.map(row=>({id:row.id,truth:row.label,...predict(train.filter(x=>x.id!==row.id),row)}));
 const devPred=test.map(row=>({id:row.id,truth:row.label,...predict(train,row)}));
 return {scope:"oracle set naming; calibration LOSO and fixed independent development; not automatic boundary/reps/native or final",
  trainingSets:train.length,calibration:summarize(calPred,cal.flatMap(s=>s.truth.map(t=>({id:s.id,label:t.label})))),development:summarize(devPred,dev.flatMap(s=>s.truth.map(t=>({id:s.id,label:t.label})))),finalAccess:false,productionEligible:false};
}
function selfTest(){
 const assert=(v,m)=>{if(!v)throw Error(m);};
 const a=Array.from({length:8},(_,i)=>[i,0,0,0]),b=a.map(x=>x.map(y=>y+2));
 assert(dtw(a,a)===0,"identity");assert(dtw(a,b)>0,"distance");assert(Math.abs(dtw(a,b)-dtw(b,a))<1e-12,"symmetry");
 assert(setDistance([a,b],[b,a])===0,"window permutation");
 assert(setDistance([a],[b])>0,"set difference");
 let rejected=false;try{rows([{id:21}],DEV);}catch(e){rejected=true;}assert(rejected,"final cohort reject");
 const result=summarize([{id:17,truth:0,pooled:0,temporal:1,fusion:0}],[{id:17,label:0},{id:17,label:0},{id:19,label:1}]);
 assert(result.pooled.total===3&&result.pooled.byLabel[0].total===2&&result.pooled.perSubject[1].available===0,"repeat and missing descriptor accounting");
 return {passed:7};
}
function main(){
 if(process.argv[2]==="--self-test"){console.log(JSON.stringify(selfTest()));return;}
 const root=process.argv[2];if(!root||process.argv.length!==3)throw Error("usage: node tools/benchmark_activity_gym_oracle_dtw_v128.cjs DATA_ROOT");
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
 const manifest=require("./activity_gym_ulift_manifest.json"),pilot=require("./benchmark_activity_gym_pilot.cjs");
 const load=cohort=>cohort.map(([id,sha,size])=>{
  const f=manifest.files.find(f=>f.sha===sha&&f.size===size);
  if(!f||!/^Subject[0-9]+\/Subject[0-9]+_[0-9_]+_whole\.csv$/.test(f.path))throw Error("manifest mismatch");
  const b=fs.readFileSync(path.join(root,f.path));
  if(b.length!==size||crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch");
  return pilot.parseSession(b.toString("utf8"),id);
 });
 console.log(JSON.stringify(evaluate(load(pooled.COHORT),load(DEV)),null,2));
}
module.exports={DEV,trajectory,dtw,setDistance,rows,predict,evaluate,selfTest};
if(require.main===module)main();
