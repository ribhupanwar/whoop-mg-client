"use strict";
const v40=require("./benchmark_activity_gym_variable_cycle_v40.cjs");
const v264=require("./research_activity_continuous_v264.cjs");
const mean=a=>a.reduce((n,x)=>n+x,0)/a.length;
function parseRows(lines){
 return lines.map(s=>{const a=s.split(",").map(Number);if(a.length!==5||a[0]!==1||!a.every(Number.isFinite))throw Error("sample");return {t:a[1],v:a.slice(2)};});
}
function segment(rows){
 const out=[];let start=null,end=null,active=0,previous=null;
 function finish(){if(start!==null&&end-start>=500&&active/(end-start)>=.35)out.push({start,end});start=null;end=null;active=0;}
 for(let i=0;i<rows.length;i+=100){
   const w=rows.slice(i,i+100);
   const broken=w.length!==100||w.some((r,j)=>{const t=j?w[j-1].t:previous;return t!==null&&(r.t<t||r.t-t>1000);});
   previous=w.at(-1).t;
   if(broken){finish();continue;}
   const mu=[0,1,2].map(j=>mean(w.map(r=>r.v[j])));
   const rms=Math.sqrt(mean(w.map(r=>r.v.reduce((n,v,j)=>n+(v-mu[j])**2,0))));
   const on=rms>=.35;
   if(!on){if(start!==null&&i+100-end>300)finish();continue;}
   if(start!==null&&i-end>300)finish();
   if(start===null)start=i;
   end=i+100;active+=100;
 }
 finish();return out;
}
function replay(root){
 const p=v40.loadInputs(root),result={people:p.dev.length,samples:0,eligibleSets:0,excludedClockSets:0,predicted:0,matched:0,annotatedSets:0,matchedAnnotated:0,startSampleError:0,endSampleError:0};
 for(const s of p.dev){
   const raw=parseRows(p.rawById.get(s.id)),guess=segment(raw),truth=s.truth.map((t,i)=>({...t,index:i,end:t.end+1})).filter(t=>t.block===t.endBlock);
   const pairs=v264.match(guess,truth),ann=new Set((p.annotations.get(s.id)??[]).map(a=>a.index));
   result.samples+=raw.length;result.eligibleSets+=truth.length;result.excludedClockSets+=s.truth.length-truth.length;
   result.predicted+=guess.length;result.matched+=pairs.length;result.annotatedSets+=truth.filter(t=>ann.has(t.index)).length;
   for(const {i,j} of pairs){result.startSampleError+=Math.abs(guess[i].start-truth[j].start);result.endSampleError+=Math.abs(guess[i].end-truth[j].end);result.matchedAnnotated+=Number(ann.has(truth[j].index));}
 }
 return {scope:"Actual uLift continuous development workouts, accelerometer only; fixed sample-order motion detector, no name or count transfer, no physical time accuracy claim",productionEligible:false,verifiedInputBlobs:p.verifiedInputBlobs,...result,
   falseSegments:result.predicted-result.matched,missed:result.eligibleSets-result.matched,
   meanStartSampleError:result.matched?result.startSampleError/result.matched:null,meanEndSampleError:result.matched?result.endSampleError/result.matched:null};
}
module.exports={parseRows,segment,replay};
if(require.main===module){if(process.argv.length!==3)throw Error("DATA_ROOT");console.log(JSON.stringify(replay(process.argv[2]),null,2));}
