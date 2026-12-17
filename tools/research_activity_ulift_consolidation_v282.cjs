"use strict";
// V281-V282: same genuine continuous uLift sessions and strict IoU 0.5.
// Train original models as before; select decoder only on extra calibration.
const v40=require("./benchmark_activity_gym_variable_cycle_v40.cjs");
const fusion=require("./benchmark_activity_gym_v17.cjs");
const v37=require("./activity_gym_variable_cycle_v37.cjs");
const v264=require("./research_activity_continuous_v264.cjs");
const decoder=require("./activity_gym_set_decoder.cjs");
const previousMotion=require("./research_activity_ulift_stream_v276.cjs");
const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)]));
function geometry(sessions,policy){
 const x=fusion.withWork(sessions,policy.mix);
 let truth=0,predicted=0,matched=0,censored=0,restWindows=0,falseRest=0,startError=0,endError=0;
 for(const s of x){
   const d=decoder.decodeSets(s.windows,policy),a=d.events.map(t=>({...t,end:t.end+1})),b=s.truth.filter(t=>t.block===t.endBlock).map(t=>({...t,end:t.end+1}));
   const pairs=v264.match(a,b);
   truth+=b.length;predicted+=a.length;matched+=pairs.length;censored+=d.censored.length;
   restWindows+=s.windows.filter(w=>w.y===15).length;falseRest+=s.windows.filter(w=>w.y===15&&w.work>=policy.enter).length;
   for(const {i,j} of pairs){startError+=Math.abs(a[i].start-b[j].start);endError+=Math.abs(a[i].end-b[j].end);}
 }
 return {truth,predicted,matched,censored,falseSets:predicted-matched,missed:truth-matched,restWindows,falseRest,
   f1:truth+predicted?2*matched/(truth+predicted):0,meanStartSampleError:matched?startError/matched:null,meanEndSampleError:matched?endError/matched:null};
}
function choose(cal,base){
 const baseline=geometry(cal,base),variants=[base];
 for(const mix of [.25,.5,.75])for(const enter of [.6,.7,.8,.9])for(const exit of [enter,enter-.1])for(const on of [1,2])for(const off of [1,2,3])
   variants.push({mix,enter,exit,on,off});
 const candidates=[...new Map(variants.map(x=>[JSON.stringify(x),x])).values()].map(policy=>({policy,metrics:geometry(cal,policy)}));
 const eligible=candidates.filter(x=>x.metrics.matched>=baseline.matched&&x.metrics.falseSets<=baseline.falseSets&&x.metrics.falseRest<=baseline.falseRest);
 eligible.sort((a,b)=>b.metrics.f1-a.metrics.f1||b.metrics.matched-a.metrics.matched||a.metrics.falseRest-b.metrics.falseRest||a.metrics.censored-b.metrics.censored);
 return {selected:eligible[0]??{policy:base,metrics:baseline},baseline,eligible:eligible.length,candidates:candidates.length};
}
function joint(sessions,policy,prepared,p){
 let expected=0,predicted=0,matched=0,correct=0,wrong=0,named=0,annotated=0,matchedAnnotated=0,correctAnnotated=0,qualified=0,exact=0,withinOne=0,wrongOrUnmatchedCount=0;
 for(const s of fusion.withWork(sessions,policy.mix)){
   const raw=p.rawById.get(s.id);if(!raw||raw.length!==s.stats.samples)throw Error("raw alignment");
   const r=v37.predictSession(s.windows,raw,policy,prepared.labeler,prepared.models,true);
   const a=r.predictions.map(x=>({...x,end:x.end+1})),b=s.truth.map((x,i)=>({...x,index:i,end:x.end+1})).filter(x=>x.block===x.endBlock);
   const pairs=v264.match(a,b),map=new Map(pairs.map(q=>[q.i,b[q.j]])),ann=new Map((p.annotations.get(s.id)??[]).map(x=>[x.index,x.reps]));
   expected+=b.length;predicted+=a.length;matched+=pairs.length;annotated+=b.filter(x=>ann.has(x.index)).length;
   for(const [i,x] of a.entries()){
     const t=map.get(i),ok=x.label!==null&&t&&x.label===t.label;
     if(x.label!==null){named++;if(ok)correct++;else wrong++;}
     if(x.reps!==null&&!ok)wrongOrUnmatchedCount++;
     if(!t||!ann.has(t.index))continue;
     matchedAnnotated++;if(!ok)continue;correctAnnotated++;
     if(x.reps!==null){qualified++;exact+=Number(x.reps===ann.get(t.index));withinOne+=Number(Math.abs(x.reps-ann.get(t.index))<=1);}
   }
 }
 return {expected,predicted,matched,correct,wrong,named,annotated,matchedAnnotated,correctAnnotated,qualified,exact,withinOne,wrongOrUnmatchedCount};
}
function run(root,previous){
 const assert=require("node:assert/strict"),p=v40.loadInputs(root);
 const old=previousMotion.replay(root);
 assert.deepEqual(old,previous);
 const prepared=v40.prepare(p.original,p.extra,p.dev,p.rawById,p.annotations);
 const cal=fusion.scores(p.extra,prepared.model,prepared.threshold),dev=fusion.scores(p.dev,prepared.model,prepared.threshold);
 const selection=choose(cal,prepared.policy);
 const baseline=geometry(dev,prepared.policy),selected=geometry(dev,selection.selected.policy);
 assert.equal(baseline.truth,old.eligibleSets);assert.equal(selected.truth,old.eligibleSets);
 const jointBaseline=joint(dev,prepared.policy,prepared,p),jointSelected=joint(dev,selection.selected.policy,prepared,p);
 assert.equal(jointBaseline.matched,baseline.matched);assert.equal(jointSelected.matched,selected.matched);
 return {scope:"Natural uLift development sessions, same 80 marked sets, 0.5 IoU, no gyro or MG inference; decoder fitted only on separate calibration",productionEligible:false,
   verifiedBlobs:p.verifiedInputBlobs,matchedV276:true,samples:old.samples,people:old.people,
   simpleMotion:{truth:old.eligibleSets,predicted:old.predicted,matched:old.matched,falseSets:old.falseSegments,missed:old.missed,f1:2*old.matched/(old.eligibleSets+old.predicted)},
   selection,development:{baseline,selected},joint:{baseline:jointBaseline,selected:jointSelected},priorV40ReportedGate:prepared.report.gate};
}
module.exports={geometry,choose,joint,run};
if(require.main===module){const [root,previous]=process.argv.slice(2);if(!root||!previous||process.argv.length!==4)throw Error("ULIFT_ROOT V276_JSON");console.log(JSON.stringify(run(root,JSON.parse(require("node:fs").readFileSync(previous,"utf8"))),null,2));}
