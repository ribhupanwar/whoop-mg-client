"use strict";
// V121-V124: exploratory oracle-boundary pooled set naming, not production.
const COHORT=[
 [11,"b1db64bd3b7c719043c21e71bf746afc6e0a288c",3505756],
 [12,"287f3a1f03032571f5057093de96cb5fadd87503",2987027],
 [13,"9c7ad6635e744c0d26d8aaa01f9de1b047b2e32a",2755824],
 [14,"afd76dd6a1c0658f15163af3bd72ff522e06fd53",2458227],
 [15,"3d6b6a7bbf16a2843254ad4637820a2821f1c5d6",3056174]
];
const labels=Array.from({length:15},(_,i)=>i);
const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
const sd=a=>{const m=mean(a);return Math.sqrt(mean(a.map(x=>(x-m)**2)));};
const quant=(a,p)=>{const b=a.slice().sort((x,y)=>x-y);return b[Math.floor((b.length-1)*p)];};
function describe(windows,event){
 if(!Number.isSafeInteger(event?.start)||!Number.isSafeInteger(event?.end)||event.start<0||event.end<event.start||event.block==null||event.block!==event.endBlock)return null;
 const ws=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
 if(ws.length<2||ws.length>256||ws.some((w,i)=>!Number.isSafeInteger(w.start)||w.end-w.start!==249||w.v?.length!==75||!Array.from(w.v).every(Number.isFinite)||(i&&w.start!==ws[i-1].end+1)))return null;
 const xyz=[];for(const w of ws)for(let k=0;k<75;k+=3)xyz.push([w.v[k],w.v[k+1],w.v[k+2]]);
 const n=xyz.length,mag=xyz.map(a=>Math.hypot(...a)),scale=mean(mag);
 if(!Number.isFinite(scale)||scale<=1e-9)return null;
 const a=xyz.map(v=>v.map(x=>x/scale)),m=[0,1,2].map(k=>mean(a.map(v=>v[k]))),c=a.map(v=>v.map((x,k)=>x-m[k]));
 const cov=[];for(let i=0;i<3;i++)for(let j=i;j<3;j++)cov.push(mean(c.map(v=>v[i]*v[j])));
 const [xx,xy,xz,yy,yz,zz]=cov,trace=xx+yy+zz;
 if(!Number.isFinite(trace)||trace<=1e-10)return null;
 const frob=xx*xx+yy*yy+zz*zz+2*(xy*xy+xz*xz+yz*yz),det=xx*yy*zz+2*xy*xz*yz-xx*yz*yz-yy*xz*xz-zz*xy*xy;
 const norms=mag.map(x=>x/scale),motion=c.map(v=>Math.hypot(...v));
 const invariant=[Math.hypot(...m),trace,frob/trace**2,det/trace**3,sd(norms),...[.1,.25,.5,.75,.9].map(p=>quant(norms,p)),...[.25,.5,.75,.9].map(p=>quant(motion,p))];
 for(const lag of [1,2,5,10,20,30]){
  const d=[];let dot=0,aa=0,bb=0;
  for(let i=lag;i<n;i++){const u=c[i],v=c[i-lag];d.push(Math.hypot(...u.map((x,k)=>x-v[k])));for(let k=0;k<3;k++){dot+=u[k]*v[k];aa+=u[k]**2;bb+=v[k]**2;}}
  invariant.push(mean(d),sd(d),aa*bb>1e-20?dot/Math.sqrt(aa*bb):0);
 }
 const directional=[...invariant,...m,...cov.map(x=>x/trace)];
 for(let k=0;k<3;k++){const v=a.map(x=>x[k]);directional.push(quant(v,.1),quant(v,.5),quant(v,.9),sd(v));}
 if(!directional.every(Number.isFinite))return null;
 return {invariant,directional,windows:ws.length};
}
function predict(train,feature,mode){
 if(!train.length||!Array.isArray(feature)||!feature.every(Number.isFinite))throw Error("invalid classifier input");
 const dim=feature.length,spread=Array.from({length:dim},(_,k)=>Math.max(1e-5,sd(train.map(r=>r[mode][k]))));
 const ranked=labels.map(label=>{const group=train.filter(r=>r.label===label);if(!group.length)throw Error("training label missing");
 const centroid=Array.from({length:dim},(_,k)=>mean(group.map(r=>r[mode][k])));
 return {label,d:mean(feature.map((x,k)=>((x-centroid[k])/spread[k])**2))};}).sort((a,b)=>a.d-b.d||a.label-b.label);
 return {label:ranked[0].label,margin:(ranked[1].d-ranked[0].d)/Math.max(1e-12,ranked[1].d),distance:ranked[0].d};
}
function evaluate(sessions){
 if(JSON.stringify(sessions.map(s=>s.id).sort((a,b)=>a-b))!==JSON.stringify(COHORT.map(x=>x[0])))throw Error("only calibration IDs 11-15 permitted");
 const rows=[],missing=[];
 for(const s of sessions){
  if(s.truth.length!==15||JSON.stringify(s.truth.map(t=>t.label).sort((a,b)=>a-b))!==JSON.stringify(labels))throw Error("wrong truth set census");
  for(const t of s.truth){const f=describe(s.windows,t);if(f)rows.push({id:s.id,label:t.label,...f});else missing.push({id:s.id,label:t.label});}
 }
 const results={};
 for(const mode of ["invariant","directional"]){
  const predictions=[];
  for(const row of rows){const train=rows.filter(r=>r.id!==row.id);if(labels.some(l=>!train.some(r=>r.label===l)))throw Error("fold lacks label");
   predictions.push({id:row.id,truth:row.label,...predict(train,row[mode],mode)});}
  const perLabel=labels.map(label=>{const p=predictions.filter(r=>r.truth===label);return {label,total:5,available:p.length,correct:p.filter(r=>r.truth===r.label).length,confusions:p.filter(r=>r.truth!==r.label).map(r=>r.label)};});
  const correct=predictions.filter(r=>r.truth===r.label).length;
  results[mode]={correct,available:predictions.length,total:75,accuracyAll:correct/75,accuracyAvailable:predictions.length?correct/predictions.length:null,perLabel,predictions};
 }
 return {scope:"exploratory LOSO on calibration-only oracle sets; 15-way forced naming; not end-to-end or final",available:rows.length,total:75,missing,results};
}
function selfTest(){
 const assert=(v,m)=>{if(!v)throw Error(m);};
 const w=(start,rotate=false)=>({block:0,start,end:start+249,v:Array.from({length:75},(_,k)=>{const t=(start/10+Math.floor(k/3))/7,p=[Math.sin(t),2*Math.cos(t),1+.3*Math.sin(2*t)];return p[(k%3+(rotate?1:0))%3];})});
 const event={start:0,end:499,block:0,endBlock:0},a=describe([w(0),w(250)],event),b=describe([w(0,true),w(250,true)],event);
 assert(a&&b&&a.invariant.every((x,k)=>Math.abs(x-b.invariant[k])<1e-9),"rotation invariance");
 assert(a.directional.some((x,k)=>Math.abs(x-b.directional[k])>1e-4),"directional discrimination");
 assert(describe([w(0),w(251)],{...event,end:500})===null,"gap rejection");
 assert(describe([w(0),w(250)],{...event,endBlock:1})===null,"boundary rejection");
 const train=labels.map(label=>({label,invariant:[label,label*2]}));
 assert(predict(train,[7,14],"invariant").label===7,"centroid prediction");
 let rejected=false;try{evaluate([{id:21}]);}catch(e){rejected=true;}assert(rejected,"held-out rejection");
 return {passed:6};
}
function main(){
 if(process.argv[2]==="--self-test"){console.log(JSON.stringify(selfTest()));return;}
 const root=process.argv[2];if(!root||process.argv.length!==3)throw Error("usage: node tools/benchmark_activity_gym_oracle_pooled_v124.cjs DATA_ROOT");
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
 const manifest=require("./activity_gym_ulift_manifest.json"),pilot=require("./benchmark_activity_gym_pilot.cjs");
 const sessions=COHORT.map(([id,sha,size])=>{
  const f=manifest.files.find(f=>f.sha===sha&&f.size===size);
  if(!f||!/^Subject[0-9]+\/Subject[0-9]+_[0-9_]+_whole\.csv$/.test(f.path))throw Error("manifest mismatch");
  const b=fs.readFileSync(path.join(root,f.path));if(b.length!==size||crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch");
  return pilot.parseSession(b.toString("utf8"),id);
 });
 console.log(JSON.stringify(evaluate(sessions),null,2));
}
module.exports={COHORT,describe,predict,evaluate,selfTest};
if(require.main===module)main();
