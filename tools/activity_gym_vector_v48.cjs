"use strict";
// V45-V48 research-only: uLift observed motion shapes, not native MG or repetition truth.
const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
const quantile=(a,q)=>{const b=a.slice().sort((x,y)=>x-y),p=(b.length-1)*q,i=Math.floor(p);return b[i]+(b[Math.min(i+1,b.length-1)]-b[i])*(p-i);};
function recurrence(points){
  if(points.length<15)return {reason:"short",period:null,score:0,harmonic:false};
  const n=points.length,center=[0,1,2].map(j=>mean(points.map(p=>p[j]))),a=points.map(p=>p.map((v,j)=>v-center[j]));
  const max=Math.min(100,Math.floor(n/3)),corr=lag=>{let aa=0,bb=0,ab=0;for(let i=lag;i<n;i++)for(let j=0;j<3;j++){const x=a[i][j],y=a[i-lag][j];aa+=x*x;bb+=y*y;ab+=x*y;}return aa>1e-12&&bb>1e-12?Math.max(-1,Math.min(1,ab/Math.sqrt(aa*bb))):0;};
  const scores=Array.from({length:max+2},(_,i)=>corr(i)),peaks=[];
  for(let k=5;k<=max;k++)if(scores[k]>=.60&&scores[k]>=scores[k-1]&&scores[k]>scores[k+1])peaks.push({lag:k,score:scores[k]});
  if(!peaks.length)return {reason:"no-recurrence",period:null,score:0,harmonic:false};
  const best=Math.max(...peaks.map(p=>p.score)),near=peaks.filter(p=>p.score>=best-.08),shortest=near[0];
  const ratios=near.slice(1).map(p=>p.lag/shortest.lag),harmonic=ratios.some(r=>Math.abs(r-Math.round(r))<=.15);
  if(ratios.some(r=>Math.abs(r-Math.round(r))>.15))return {reason:"competing-periods",period:null,score:best,harmonic};
  return {reason:"recurrence",period:shortest.lag,score:shortest.score,harmonic};
}
function evidence(windows,event){
  const reject=reason=>({reason,descriptor:null});
  if(!Array.isArray(windows)||!Number.isSafeInteger(event?.start)||!Number.isSafeInteger(event?.end)||event.start<0||event.end<event.start||event.block==null)return reject("invalid-event");
  const ws=windows.filter(w=>w.block===event.block&&w.start>=event.start&&w.end<=event.end);
  if(ws.length<2||ws.length>256)return reject("window-count");
  if(ws.some((w,i)=>!Number.isSafeInteger(w.start)||!Number.isSafeInteger(w.end)||w.end-w.start!==249||!w.v||w.v.length!==75||!Array.from(w.v).every(Number.isFinite)||(i&&w.start!==ws[i-1].end+1)))return reject("invalid-or-gapped-windows");
  const points=ws.flatMap(w=>Array.from({length:25},(_,i)=>[w.v[3*i],w.v[3*i+1],w.v[3*i+2]])),n=points.length;
  const mag=points.map(p=>Math.hypot(...p)),axes=[0,1,2].map(j=>points.map(p=>p[j])).concat([mag]);
  const center=axes.map(mean),rms=axes.map((a,j)=>Math.sqrt(mean(a.map(x=>(x-center[j])**2)))),scale=Math.hypot(...rms.slice(0,3));
  if(!Number.isFinite(scale)||scale<=1e-9||!rms.every(Number.isFinite))return reject("no-motion");
  const normalized=axes.map((a,j)=>a.map(x=>(x-center[j])/scale));
  const descriptor=[];
  for(let j=0;j<4;j++){
    const a=normalized[j],d=a.slice(1).map((x,i)=>x-a[i]),acc=d.slice(1).map((x,i)=>x-d[i]);
    descriptor.push(center[j],Math.log1p(rms[j]),quantile(a,.1),quantile(a,.5),quantile(a,.9),Math.sqrt(mean(d.map(x=>x*x))),Math.sqrt(mean(acc.map(x=>x*x))));
  }
  for(let j=0;j<3;j++)for(let k=j+1;k<3;k++){
    const a=normalized[j],b=normalized[k];
    descriptor.push(mean(a.map((x,i)=>x*b[i])));
  }
  const mid=Math.floor(n/2),periods=[recurrence(points),recurrence(points.slice(0,mid)),recurrence(points.slice(mid))];
  for(const p of periods)descriptor.push(Number(p.period!==null),p.period===null?0:Math.log1p(p.period),p.score,Number(p.harmonic),Number(p.reason==="competing-periods"));
  const left=periods[1],right=periods[2],localTempoRatio=left.period!==null&&right.period!==null?right.period/left.period:null;
  descriptor.push(Number(localTempoRatio!==null),localTempoRatio===null?0:Math.log(localTempoRatio));
  if(!descriptor.every(Number.isFinite))return reject("nonfinite-features");
  return {reason:"qualified-motion-shape",descriptor,recurrence:periods,localTempoRatio,observedPositions:n};
}
function describe(w,e){return evidence(w,e).descriptor;}
function appendUnknown(base,windows,rows,model,predict,countSet,describeFn=describe){
  return {...base,predictions:base.predictions.map(p=>{
    if(p.label!==null)return p;
    const label=predict({baseline:null,v:describeFn(windows,p)},model);
    if(label===null)return p;
    if(![0,7,10].includes(label))throw Error("unexpected rescue label");
    const r=countSet(rows,p,label);
    return {...p,label,nameSource:"v48-vector",reps:r.count,repReason:r.reason};
  })};
}
module.exports={recurrence,evidence,describe,appendUnknown};
