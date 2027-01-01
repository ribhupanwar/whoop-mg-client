"use strict";
// V307-V312 native strength trajectory research; all input files private.
function trajectoryAPI(base,prior,continuous,cycles,hash){
 const ROW=20,N=24,CHANNELS=5,MAX=15000;
 const valid=r=>Array.isArray(r)&&r.length>=250&&r.length<=MAX&&r.every(v=>Array.isArray(v)&&v.length===6&&v.every(Number.isFinite));
 const sum=a=>a.reduce((n,v)=>n+v,0),mean=a=>sum(a)/a.length;
 const median=a=>{const b=[...a].sort((a,b)=>a-b);return b.length?mean([b[(b.length-1)>>1],b[b.length>>1]]):null;};
 const dot=(a,b)=>sum(a.map((v,i)=>v*b[i]));
 // V307: measured accel and gyro vector summaries, invariant under a
 // single rigid rotation of the sensor coordinate system. No quaternion
 // integration, displacement or absolute anatomical orientation claim.
 function series(raw){
   if(!valid(raw))return null;
   const center=[0,1,2].map(j=>mean(raw.map(r=>r[j]))),g=Math.hypot(...center);
   if(g<.1)return null;
   const unit=center.map(x=>x/g);
   return raw.map(r=>{
     const a=r.slice(0,3),w=r.slice(3),ap=dot(a,unit),wp=dot(w,unit);
     return [ap-g,Math.sqrt(Math.max(0,dot(a,a)-ap*ap)),wp/100,Math.sqrt(Math.max(0,dot(w,w)-wp*wp))/100,Math.hypot(...a)-g];
   });
 }
 function resample(rows,n=N){
   if(!Array.isArray(rows)||rows.length<2||rows.some(r=>r.length!==CHANNELS||r.some(x=>!Number.isFinite(x)))||!Number.isSafeInteger(n)||n<2||n>128)return null;
   return Array.from({length:n},(_,i)=>{
     const t=i*(rows.length-1)/(n-1),lo=Math.floor(t),hi=Math.min(rows.length-1,lo+1);
     return rows[lo].map((v,j)=>v+(rows[hi][j]-v)*(t-lo));
   });
 }
 function normalize(path){
   const center=Array.from({length:CHANNELS},(_,j)=>mean(path.map(r=>r[j]))),amp=center.map((m,j)=>Math.sqrt(mean(path.map(r=>(r[j]-m)**2))));
   // Floor in measured units so low-energy channels cannot be amplified
   // into apparent strong independent motion.
   const scale=amp.map((v,j)=>Math.max(v,j===2||j===3?.08:.025));
   return {path:path.map(r=>r.map((v,j)=>(v-center[j])/scale[j])),amp};
 }
 // V308: constrained DTW; no unlimited warping and no cyclic reordering.
 function dtw(a,b,band=4){
   if(!Array.isArray(a)||!Array.isArray(b)||a.length!==N||b.length!==N||[a,b].some(x=>x.some(r=>r.length!==CHANNELS||r.some(v=>!Number.isFinite(v))))||!Number.isInteger(band)||band<0||band>8)return null;
   let prev=Array(N+1).fill(Infinity);prev[0]=0;
   for(let i=1;i<=N;i++){
     const cur=Array(N+1).fill(Infinity);
     for(let j=Math.max(1,i-band);j<=Math.min(N,i+band);j++){
       const cost=mean(a[i-1].map((v,k)=>(v-b[j-1][k])**2));
       cur[j]=cost+Math.min(prev[j-1],prev[j]+.05,cur[j-1]+.05);
     }
     prev=cur;
   }
   return Math.sqrt(prev[N]/N);
 }
 function shape(raw,events){
   const s=series(raw);if(!s||!Array.isArray(events))return null;
   if(events.some((e,i)=>!Number.isInteger(e.start)||!Number.isInteger(e.end)||e.start<0||e.end>=raw.length||e.end-e.start<20||e.end-e.start>400||i&&events[i-1].end>e.start))return null;
   return events.map(e=>({...e,...normalize(resample(s.slice(e.start,e.end+1)))}));
 }
 // V309: repeated measured cycles must resemble one another. Select
 // the medoid of the complete cycles; reject outliers rather than fill
 // a missing cycle or create a timestamp. Variable tempo is not a count
 // multiplier; cycle duration stays in its original observed samples.
 function consensus(raw,priorEvents,threshold=.85){
   const all=shape(raw,priorEvents);if(!all||all.length<3||all.length>80)return null;
   const distances=all.map((a,i)=>all.map((b,j)=>i===j?0:dtw(a.path,b.path)));
   let medoid=0;
   for(let i=1;i<all.length;i++)if(median(distances[i])<median(distances[medoid]))medoid=i;
   const accepted=all.filter((_,i)=>distances[medoid][i]<=threshold);
   if(accepted.length<3||accepted.length/all.length<.8)return null;
   const intervals=accepted.map(e=>e.end-e.start);
   return {events:accepted.map(({start,apex,end,gyroApex})=>({start,apex,end,gyroApex})),support:accepted.length,coverage:accepted.length/all.length,medianDuration:median(intervals),medianDistance:median(distances[medoid]),prototype:all[medoid].path,amp:all[medoid].amp};
 }
 // V310: temporal invariance features augment the existing extractor.
 // A fixed-width feature vector with explicit presence bit; no synthetic
 // waveform when trajectory evidence is absent. Counts are not features.
 function describe(raw,hz=50){
   if(hz!==50||!valid(raw))return null;
   const b=prior.describe(raw,hz);if(!b)return null;
   const e=cycles.eventEvidence(raw),q=e.strict??e.relaxed;
   const z=q?consensus(raw,q.events):null;
   const tail=z?[1,...z.amp.map(Math.log1p),z.medianDistance,...z.prototype.flat()]:Array(7+N*CHANNELS).fill(0);
   return {invariant:[...b.invariant,...tail]};
 }
 function eventEvidence(raw){
   if(!valid(raw))return {strict:null,relaxed:null};
   const e=cycles.eventEvidence(raw);
   return {strict:e.strict?consensus(raw,e.strict.events,.65):null,relaxed:e.relaxed?consensus(raw,e.relaxed.events,.85):null};
 }
 // V311: rest-aware segmentation candidate. Only split an existing segment
 // at a sustained measured quiet interval, not at a data gap. Both sides
 // must independently satisfy the original minimum segment evidence.
 function motionSegments(raw,policy){
   const initial=continuous.motionSegments(raw,policy),out=[];
   for(const e of initial){
     const min=policy.minLength,quiet=[];
     let start=null;
     for(let i=e.start;i+25<=e.end;i+=25){
       const x=raw.slice(i,i+25);
       const ok=x.every(r=>Array.isArray(r)&&r.length===6&&r.every(Number.isFinite))&&Math.sqrt(mean(x.map(r=>dot(r.slice(3),r.slice(3)))))<7&&
         Math.sqrt(mean([0,1,2].map(j=>{const m=mean(x.map(r=>r[j]));return mean(x.map(r=>(r[j]-m)**2));})))<.018;
       if(ok){if(start===null)start=i;}else if(start!==null){if(i-start>=100)quiet.push({start,end:i});start=null;}
     }
     if(start!==null&&e.end-start>=100)quiet.push({start,end:e.end});
     let cursor=e.start;
     for(const q of quiet){
       if(q.start-cursor<min||e.end-q.end<min)continue;
       const left=continuous.motionSegments(raw.slice(cursor,q.start),policy),right=continuous.motionSegments(raw.slice(q.end,e.end),policy);
       if(!left.length||!right.length)continue;
       out.push(...left.map(x=>({start:x.start+cursor,end:x.end+cursor})));cursor=q.end;
     }
     if(cursor===e.start)out.push(e);
     else out.push(...continuous.motionSegments(raw.slice(cursor,e.end),policy).map(x=>({start:x.start+cursor,end:x.end+cursor})));
   }
   return out;
 }
 function compare(sessions,targets){
   const readiness=base.ready(sessions,targets);
   if(!readiness.ready)return {productionEligible:false,modelFitted:false,readiness,reason:"native labelled cohort incomplete"};
   // Same input cohort and prior support floors. No public fitted weights,
   // and no selection based on the test metrics. Each arm independently
   // freezes its native training/calibration before scoring the same test.
   const native=requireNative(),candidate=base.createResearch(native,{describe}, {...continuous,motionSegments},{eventEvidence},hash);
   const baseline=base.evaluate(sessions,targets),trajectory=candidate.evaluate(sessions,targets);
   return {productionEligible:false,modelFitted:baseline.modelFitted&&trajectory.modelFitted,scope:"paired native-only baseline versus trajectory candidate; no production selection",baseline,trajectory};
 }
 // factory reference injected separately to keep the core deterministic
 let nativeAPI=null;
 function configureNative(n){nativeAPI=n;}
 function requireNative(){if(!nativeAPI)throw Error("native dependency missing");return nativeAPI;}
 return {series,resample,normalize,dtw,shape,consensus,describe,eventEvidence,motionSegments,compare,configureNative};
}
const base=require("./research_activity_native_strength_v306.cjs"),prior=require("./research_activity_orientation_features_v243.cjs"),continuous=require("./research_activity_continuous_v264.cjs"),cycles=require("./research_activity_events_v276.cjs"),native=require("./research_activity_native_domain_v300.cjs"),crypto=require("node:crypto");
const api=trajectoryAPI(base,prior,continuous,cycles,b=>crypto.createHash("sha256").update(Buffer.from(b)).digest("hex"));api.configureNative(native);
function run(file){
 const {sessions,targets,acquisition}=base.loadPrivate(file);
 return {scope:"Private native MG trajectory comparison; baseline and alternative; no promotion",acquisition,...api.compare(sessions,targets)};
}
module.exports={...api,run};
if(require.main===module){if(process.argv.length!==3)throw Error("usage: node tools/research_activity_native_trajectory_v312.cjs PRIVATE_MANIFEST.json");console.log(JSON.stringify(run(process.argv[2]),null,2));}
