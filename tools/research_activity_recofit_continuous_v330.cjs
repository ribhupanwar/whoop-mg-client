"use strict";
// V329-V330: original natural session replay, frozen prior models only.
function replayAPI(v243,v264,v324){
 const labels=["Chest Press (rack)","Lateral Raise","Squat Rack Shoulder Press"];
 const arms=["baseline","rescue"],by=(a,f)=>Object.fromEntries(a.map(k=>[k,f(k)]));
 const policy={width:25,maxIdle:125,minLength:250,occupancy:.35};
 function covered(a,annotations,predicate=()=>true){
   let at=a.start;
   for(const b of annotations){
     if(b.end<=at)continue;
     if(b.start>at+1e-6||!predicate(b))return false;
     at=Math.max(at,b.end);if(at>=a.end-1e-6)return true;
   }
   return false;
 }
 function fullTruth(t,run){return run.times[0]<=t.start+.025&&run.times.at(-1)+.02>=t.end-.025;}
 function predict(s,m,gates){
   const truth=s.annotations.filter(a=>labels.includes(a.label)),all=[];
   for(const r of s.runs){
     if(r.rows.length!==r.times.length||r.rows.some(x=>x.length!==6||x.some(v=>!Number.isFinite(v)))||r.times.some((x,i)=>!Number.isFinite(x)||i&&(x-r.times[i-1]<.014999||x-r.times[i-1]>.025001)))throw Error("run clock/shape");
     for(const e of v264.motionSegments(r.rows,policy)){
       const a={start:r.times[e.start],end:r.times[e.end-1]+.02,run:r};
       // Resource bound; long mixed motion remains a false or unknown
       // generic segment, never a confidently named exercise.
       const z=e.end-e.start<=15000?v324.describe(r.rows.slice(e.start,e.end)):null;
       a.pred=by(arms,k=>{const l=m.name(z,k);return {label:l,count:v324.count(z,l,m,gates[k])};});all.push(a);
     }
   }
   const pairs=v264.match(all,truth),map=new Map(pairs.map(p=>[p.i,truth[p.j]]));
   return {truth,pairs,rows:all.map((a,i)=>({...a,truth:map.get(i)??null,scored:map.has(i)||covered(a,s.annotations),
      nonExercise:covered(a,s.annotations,b=>b.label.toLowerCase()==="non-exercise"),
      otherExercise:covered(a,s.annotations,b=>!labels.includes(b.label)&&b.label.toLowerCase()!=="non-exercise")}))};
 }
 function score(result,k){
   const z={sets:result.truth.length,matched:result.pairs.length,fullyCoveredTruth:0,segments:result.rows.length,unscoredSegments:0,scoredFalseSegments:0,correctNames:0,wrongOrUnmatchedNames:0,negativeNames:0,otherExerciseNames:0,unscoredNames:0,qualifiedCounts:0,exact:0,withinOne:0,wrongOrIncompleteCounts:0,eligibleCountTruth:result.truth.filter(t=>Number.isSafeInteger(t.reps)&&t.reps>0).length};
   for(const a of result.rows){
     const p=a.pred[k],ok=a.truth?.label===p.label&&p.label!==null;
     if(a.truth&&fullTruth(a.truth,a.run))z.fullyCoveredTruth++;
     if(!a.scored){z.unscoredSegments++;z.unscoredNames+=Number(p.label!==null);continue;}
     if(!a.truth)z.scoredFalseSegments++;
     if(p.label===null)continue;
     if(ok)z.correctNames++;else{z.wrongOrUnmatchedNames++;z.negativeNames+=Number(a.nonExercise);z.otherExerciseNames+=Number(a.otherExercise);}
     if(p.count===null)continue;
     if(!ok||!fullTruth(a.truth,a.run)||!Number.isSafeInteger(a.truth.reps)||a.truth.reps<1){z.wrongOrIncompleteCounts++;continue;}
     z.qualifiedCounts++;z.exact+=Number(p.count===a.truth.reps);z.withinOne+=Number(Math.abs(p.count-a.truth.reps)<=1);
   }
   return z;
 }
 function evaluate(groups,visits){
   const m=v324.train(groups,labels),cal=v324.sessions(v264.streams(groups.cal),m),gates={baseline:{},rescue:v324.countGate(cal,m,labels,"rescue")};
   const trainCal=new Set([...groups.train,...groups.cal].map(r=>r.person)),priorDev=new Set(groups.dev.map(r=>r.person)),prior=new Set([...trainCal,...priorDev]),ids=new Set();
   let mode=null;
   const totals=by(arms,()=>null),people=new Set(),perClass=by(labels,()=>0);let count=0;
   for(const s of visits){
     const id=s.person+"/"+s.visit;
     if(!["unseen","reused-development"].includes(s.cohortMode)||mode!==null&&mode!==s.cohortMode)throw Error("mixed or missing cohort mode");
     mode=s.cohortMode;
     if(trainCal.has(s.person)||mode==="unseen"&&prior.has(s.person)||mode==="reused-development"&&s.person%5!==0||ids.has(id))throw Error("overlap or duplicate visit");
     ids.add(id);people.add(s.person);count++;
     const r=predict(s,m,gates);for(const t of r.truth)perClass[t.label]++;
     for(const k of arms){const z=score(r,k);if(!totals[k])totals[k]=z;else for(const [key,v] of Object.entries(z))totals[k][key]+=v;}
   }
   if(!count)throw Error("empty original replay");
   return {productionEligible:false,selectionFrozenBeforeOriginalReplay:true,cohortMode:mode,people:people.size,visits:count,targetClasses:perClass,metrics:totals};
 }
 return {covered,fullTruth,score,evaluate};
}
const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
const v243=require("./research_activity_orientation_features_v243.cjs"),v264=require("./research_activity_continuous_v264.cjs"),v324=require("./research_activity_real_trajectory_v324.cjs");
const api=replayAPI(v243,v264,v324);
function run(root,file){
 const read=(n,sha)=>{const b=fs.readFileSync(path.join(root,n));assert.equal(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex"),sha);return b.toString("utf8");};
 const p=v243.parse(read("recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read("samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),v324.describe);
 assert.equal(p.samples,232046);assert.equal(p.sets,99);assert.equal(p.excluded,5);
 const visits=fs.readFileSync(file,"utf8").trim().split(/\r?\n/).map(JSON.parse);
 return {scope:"Original continuous RecoFit; explicit unseen or reused-development cohort; no per-rep timing truth or native MG",...api.evaluate(p.groups,visits)};
}
module.exports={...api,run};
if(require.main===module){if(process.argv.length!==4)throw Error("RECOFIT_ROOT PRIVATE_VISITS_JSONL");console.log(JSON.stringify(run(process.argv[2],process.argv[3]),null,2));}
