"use strict";
// V277-V280 research only. Correction is an estimate, never a rep timestamp.
function research(v243,v246,v264,v276,tug){
 const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)]));
 const mean=a=>a.reduce((n,x)=>n+x,0)/a.length;
 const median=a=>{const b=[...a].sort((a,b)=>a-b);return b.length?mean([b[(b.length-1)>>1],b[b.length>>1]]):null;};
 const valid=r=>Array.isArray(r)&&r.length===6&&r.every(Number.isFinite);
 const names=["original","recurrence","event","agreement","agreementEvent"];
 // V277: observed complete cycles omit a partial cycle spanning both ends.
 // An explicitly calibrated set-level estimate can use edge coverage.
 // Never convert a correction into a synthetic timestamp.
 function edgeEstimate(events,length){
   if(!Array.isArray(events)||events.length<3||!Number.isSafeInteger(length)||length<1)return null;
   if(events.some((r,i)=>!Number.isSafeInteger(r.start)||!Number.isSafeInteger(r.end)||r.start<0||r.end<=r.start||r.end>=length||i&&events[i-1].end>r.start))return null;
   const span=median(events.map(r=>r.end-r.start)),leading=events[0].start,trailing=length-1-events.at(-1).end;
   const internal=events.slice(1).reduce((n,r,i)=>n+r.start-events[i].end,0);
   if(span<=0||leading>span||trailing>span||internal>.2*span)return null;
   const edge=(leading+trailing)/span;
   return edge>=.65&&edge<=1.35?events.length+1:null;
 }
 function describe(raw){
   const r=v276.describe(raw);if(!r)return null;
   const a=r.events.strict?.events,b=r.events.relaxed?.events;
   return {...r,candidates:{...r.candidates,edgeStrict:edgeEstimate(a,raw.length),edgeRelaxed:edgeEstimate(b,raw.length),
     biasStrict:a?a.length+1:null,biasRelaxed:b?b.length+1:null}};
 }
 const keys=["eventStrict","eventRelaxed","edgeStrict","edgeRelaxed","biasStrict","biasRelaxed"];
 function fit(groups,labels){
   const old=v276.fit(groups,labels);
   const standalone=by(labels,l=>v264.calibrated(groups.train.filter(r=>r.label===l),groups.cal.filter(r=>r.label===l),keys));
   const fallback=by(labels,l=>v264.calibrated(groups.train.filter(r=>r.label===l),groups.cal.filter(r=>r.label===l&&old.predict(r,l,"combined")===null),keys));
   // V278: independent feature/ranker family, no replacement of a prior
   // accepted label. Both candidate rankers must agree on the same name.
   const invariant=v243.fit(groups,"invariant","neighbors"),sensor=v243.fit(groups,"sensor","centroid");
   const consensus=r=>{const a=invariant.accept(r),b=sensor.accept(r);return a!==null&&a===b?a:null;};
   function predict(r,l,arm){
     if(!r||l===null||!labels.includes(l))return null;
     const base=old.predict(r,l,"combined");
     if(arm==="baseline")return base;
     const p=(arm==="standalone"?standalone:fallback)[l],n=p.passed?r.candidates[p.key]:null;
     return arm==="standalone"?n:base??n;
   }
   function name(r,arm){
     if(!r)return null;
     const b=old.name(r);
     if(arm==="original")return b;
     const recurring=v276.accept(r,b,old,"recurrence");
     if(recurring)return b;
     if(arm==="recurrence")return null;
     if(arm==="event")return v276.accept(r,b,old,"eventStrict")?b:null;
     // Recovery of rejected original names needs consensus and movement
     // corroboration; disagreement with an original label stays unknown.
     const a=consensus(r);
     if(a===null||b!==null&&a!==b)return null;
     const gate=arm==="agreementEvent"?"eventStrict":"recurrence";
     return v276.accept(r,a,old,gate)?a:null;
   }
   return {old,standalone,fallback,predict,name,gates:{invariant:invariant.gates,sensor:sensor.gates}};
 }
 const countArms=["baseline","standalone","combined"];
 function counts(rows,m,oracle=false){
   const label=r=>oracle?r.label:m.old.name(r);
   return by(countArms,k=>v246.countMetrics(rows,label,(r,l)=>m.predict(r,l,k)));
 }
 function folds(groups,labels){
   const all=[];
   for(const person of new Set(groups.train.map(r=>r.person))){
     const fold={train:groups.train.filter(r=>r.person!==person),cal:groups.cal,dev:groups.train.filter(r=>r.person===person)},m=fit(fold,labels);
     for(const r of fold.dev){
       const l=m.old.name(r),p=by(countArms,k=>m.predict(r,l,k));
       if(p.baseline!==null&&p.baseline!==p.combined)throw Error("count overwritten");
       all.push({...r,l,p});
     }
   }
   return by(countArms,k=>v246.countMetrics(all,r=>r.l,r=>r.p[k]));
 }
 const policies={fine:{width:25,maxIdle:125,minLength:250,occupancy:.35},fine175:{width:25,maxIdle:175,minLength:250,occupancy:.35},fine200:{width:25,maxIdle:200,minLength:250,occupancy:.35}};
 // V280: boundary policy stress at several prespecified artificial rests.
 // Same-person recordings only; markers used exclusively for evaluation.
 function streams(rows,restSeconds=6){
   return [...new Set(rows.map(r=>r.person))].map(person=>{
     const raw=[],truth=[],rests=[];
     for(const r of rows.filter(x=>x.person===person)){
       if(raw.length){
         const a=raw.at(-1).slice(0,3),start=raw.length;
         for(let i=0;i<restSeconds*50;i++)raw.push([...a,0,0,0]);
         rests.push({start,end:raw.length});
       }
       const start=raw.length;raw.push(...r.raw);truth.push({start,end:raw.length,label:r.label,reps:r.reps});
     }
     return {raw,truth,rests};
   });
 }
 function geometry(ss,policy){
   let expected=0,detected=0,matched=0,startError=0,endError=0,intrusion=0,rest=0;
   for(const {raw,truth,rests} of ss){
     const a=v264.motionSegments(raw,policy),pairs=v264.match(a,truth);
     expected+=truth.length;detected+=a.length;matched+=pairs.length;
     for(const {i,j} of pairs){startError+=Math.abs(a[i].start-truth[j].start);endError+=Math.abs(a[i].end-truth[j].end);}
     for(const r of rests){rest+=r.end-r.start;for(const x of a)intrusion+=Math.max(0,Math.min(r.end,x.end)-Math.max(r.start,x.start));}
   }
   return {expected,detected,matched,missed:expected-matched,falseSegments:detected-matched,
     meanStartErrorSeconds:matched?startError/(50*matched):null,meanEndErrorSeconds:matched?endError/(50*matched):null,
     artificialRestSeconds:rest/50,restOverlapSeconds:intrusion/50};
 }
 function selectGeometry(groups){
   const times=[4,6,8],diag=by(Object.keys(policies),k=>by(["train","cal"],role=>times.map(s=>({rest:s,...geometry(streams(groups[role],s),policies[k])}))));
   const loss=rs=>rs.reduce((n,r)=>n+2*r.missed+r.falseSegments,0);
   const boundary=rs=>rs.reduce((n,r)=>n+(r.meanStartErrorSeconds??Infinity)+(r.meanEndErrorSeconds??Infinity),0);
   const rank=Object.keys(policies).sort((a,b)=>loss(diag[a].train)-loss(diag[b].train)||boundary(diag[a].train)-boundary(diag[b].train));
   const eligible=rank.filter(k=>diag[k].cal.every((r,i)=>{
     const b=diag.fine.cal[i];
     return r.missed<=b.missed&&r.falseSegments<=b.falseSegments&&r.restOverlapSeconds<=b.restOverlapSeconds&&
       boundary([r])<=boundary([b]);
   }));
   return {selected:eligible[0]??"fine",diagnostics:diag,eligible};
 }
 function replay(ss,m,policy,negative=false){
   const result=by(names,()=>({named:0,correct:0,wrong:0,unmatchedNamed:0,exact:0,withinOne:0,workouts:0,falsePeople:0}));
   for(const {raw,truth=[]} of ss){
     const a=v264.motionSegments(raw,policy),pairs=v264.match(a,truth),used=new Set(pairs.map(p=>p.i));
     const r=a.map(x=>({...x,evidence:describe(raw.slice(x.start,x.end))}));
     for(const arm of names){
       const z=result[arm],out=r.map(({evidence,...x})=>{
         const label=m.name(evidence,arm);
         return {...x,label,reps:label===null?null:m.predict(evidence,label,"combined")};
       });
       z.named+=out.filter(x=>x.label!==null).length;
       z.unmatchedNamed+=out.filter((x,i)=>x.label!==null&&!used.has(i)).length;
       for(const {i,j} of pairs){
         const x=out[i],t=truth[j];if(x.label===null)continue;
         if(x.label!==t.label){z.wrong++;continue;}
         z.correct++;
         if(x.reps!==null){z.exact+=Number(x.reps===t.reps);z.withinOne+=Number(Math.abs(x.reps-t.reps)<=1);}
       }
       const w=v264.workouts(raw,out);z.workouts+=w.length;if(negative)z.falsePeople+=Number(w.length>0);
     }
   }
   return result;
 }
 function negatives(ss,m,policy){
   return [1,180/Math.PI].flatMap(scale=>[30,60].map(gap=>{
     const streams=ss.map(s=>({raw:v264.downsample(tug.grid(s.rows,scale,gap))}));
     return {scale,gap,recordings:ss.length,rawRows:ss.reduce((n,s)=>n+s.raw,0),
       validSeconds:streams.reduce((n,s)=>n+s.raw.filter(valid).length,0)/50,result:replay(streams,m,policy,true)};
   }));
 }
 function chooseNames(cal,negative){
   const b=cal.recurrence;
   const falseWorkouts=k=>negative.reduce((n,r)=>n+r.result[k].workouts,0);
   const eligible=names.filter(k=>k!=="original"&&cal[k].correct>=b.correct&&cal[k].wrong<=b.wrong&&cal[k].withinOne>=b.withinOne&&falseWorkouts(k)<=falseWorkouts("recurrence"));
   const selected=eligible.sort((a,b)=>cal[b].correct-cal[a].correct||falseWorkouts(a)-falseWorkouts(b)||names.indexOf(a)-names.indexOf(b))[0]??"recurrence";
   return {selected,eligible,falseWorkouts:by(names,falseWorkouts)};
 }
 function evaluate(groups,first,second,third){
   const labels=v246.validate(groups),m=fit(groups,labels),policy=policies.fine;
   const cal=replay(streams(groups.cal),m,policy),seen=negatives(first,m,policy),selection=chooseNames(cal,seen);
   const boundary=selectGeometry(groups);
   // All selection happens before any development or newer trial metrics.
   return {productionEligible:false,development:counts(groups.dev,m),oracleDevelopment:counts(groups.dev,m,true),
     trainingFolds:folds(groups,labels),countPolicies:m.fallback,standalonePolicies:m.standalone,rankerGates:m.gates,
     nameSelection:selection,calibrationNames:cal,developmentNames:replay(streams(groups.dev),m,policy),
     boundary:{...boundary,development:by(Object.keys(policies),k=>[4,6,8].map(s=>({rest:s,...geometry(streams(groups.dev,s),policies[k])})))},
     trial1:seen,trial2:negatives(second,m,policy),trial3:negatives(third,m,policy)};
 }
 return {edgeEstimate,describe,fit,chooseNames,streams,evaluate};
}
const v243=require("./research_activity_orientation_features_v243.cjs");
const v246=require("./research_activity_paired_ablation_v246.cjs");
const v264=require("./research_activity_continuous_v264.cjs");
const v276=require("./research_activity_events_v276.cjs");
const tug=require("./research_activity_wrist_tug_v192.cjs");
const api=research(v243,v246,v264,v276,tug);
const pins=[[["s01/s01_01_sw.csv","9a6708bb7fe5c7ebf7ac71ae98ab4468e223c3b7"],["s02/s02_01_sw.csv","2a3bfd9efe3c46c773b052c85f1b56a250e5dea7"],["s03/s03_01_sw.csv","5f17d3d1a40202686537de7a05514d86831e394b"],["s04/s04_01_sw.csv","fe4e01fac41cf5762ced86ffbf62d01a6252cae2"],["s05/s05_01_sw.csv","3f0fbe631a3b154ae5005107f806447a9d9935e1"],["s06/s06_01_sw.csv","6ec27b6e04519538fbad78a0fd0b41d630a7a2d7"],["s07/s07_01_sw.csv","c4aa1f2bc8df9679b3084b42e0671fc951e8282e"],["s08/s08_01_sw.csv","edb232f9409908e8483f26c84593436e2fcd712f"],["s09/s09_01_sw.csv","6faee5dc0e09663646def59fa6259197a6588378"],["s10/s10_01_sw.csv","460946590fb54d06090c5a98d93a161c1ac90448"],["s11/s11_01_sw.csv","b8e714a300ad9f5d128aef39bd0aa5f64bff0619"],["s12/s12_01_sw.csv","92e404f0fcf1c41439b487b1109c6418349a6aa2"],["s13/s13_01_sw.csv","59e769c976bee5416bdec5b5a8e8e001d50794a2"],["s14/s14_01_sw.csv","b4de46c78234d2e67f10e113f858da596c09b1b6"],["s15/s15_01_sw.csv","2e16eaa935494530452d88141206c5ea3b123db6"],["s16/s16_01_sw.csv","7317d7fdc5088eea468a5f2c97426add8f52506a"],["s17/s17_01_sw.csv","5b5abd53794789824dc5d7796732c4c7b3d58b1e"],["s18/s18_01_sw.csv","7cc4d4645279255cdbd05d2d03360a2acd8568c6"],["s19/s19_01_sw.csv","ea28b33e6e031438d72a9f0c0aeff1f3554978d5"],["s20/s20_01_sw.csv","9da6adc048bec3cf8a02a72707a4557757bcb918"],["s21/s21_01_sw.csv","3b860760ed603979b12fbbc1f9343a386f6a276c"],["s22/s22_01_sw.csv","b2717c7eda9e419227b9e3816134f5abed1579ea"],["s23/s23_01_sw.csv","fdc7e1c782a8295a863819f8f1f1eb606d2591b9"]],[["s01/s01_02_sw.csv","25055f959dc70c611ca19461d0843a3d013a6593"],["s02/s02_02_sw.csv","b7bc9ebd6656a4d896a00d8f9420b76936728e07"],["s03/s03_02_sw.csv","47ed49becf92c1fb2a3dd78aa06179cc574d3f29"],["s04/s04_02_sw.csv","b9eaf47bb2dcaae0edfa245d23aae5925c0457d7"],["s05/s05_02_sw.csv","9feb2b405c0548efa318a8b1866843aacccbf937"],["s06/s06_02_sw.csv","84ee1f35a7125b707e0d3a2774d7871348be80f6"],["s07/s07_02_sw.csv","aee117231bc794813d2a4c6412fef221a63717e1"],["s08/s08_02_sw.csv","02ba9fed86e9e7b6fd24846e3494c64a5fc6a069"],["s09/s09_02_sw.csv","e934522b76a4b8cb050e6538f190e88017c60630"],["s10/s10_02_sw.csv","dcbab86afdc8789b1f2094b60c3923940852d67f"],["s11/s11_02_sw.csv","f803ce2624ac4f80f75e803fe71e560ecbb35b2b"],["s12/s12_02_sw.csv","26aa3cb9c9d1c68f446e5cdaefbe63a41f2d5579"],["s13/s13_02_sw.csv","3cf29e1825255b03ba1f799ce3ca5228163f2426"],["s14/s14_02_sw.csv","ec2c5c7b7fb0cae166aadc9727e1bf514d84f1c8"],["s15/s15_02_sw.csv","cb2ec3f1c8b66b26d09100d39b8ed50295883b7f"],["s16/s16_02_sw.csv","a1de8a8f926f8f15e118ee5f2b91213005c05680"],["s17/s17_02_sw.csv","00cb427f7366d23ab88723ad0253628d72a7bc76"],["s18/s18_02_sw.csv","9f3c6cc47ef2eaae696903f08c316c6f3fb5092b"],["s19/s19_02_sw.csv","3d255f2a3e4e2b7aede750e1eca9353be1740301"],["s20/s20_02_sw.csv","95a234f4f029a79f0692044a1f2e34a4c358785c"],["s21/s21_02_sw.csv","a998631432714636bb5ea19da949bc87b11fb7d9"],["s22/s22_02_sw.csv","0e2c38ab11366f2dfc3c00152788c2ca359d7075"],["s23/s23_02_sw.csv","3495d520bf4d4d97342fded6745961128066f843"]],[["s01/s01_03_sw.csv","4e31ed31b360daba92b84068e78b0100186af674"],["s02/s02_03_sw.csv","0b3f3a0f7ee510a5991a7e3289b234d7c01a5475"],["s03/s03_03_sw.csv","3a4e5008f44ad52663aac923ef48270b272c7eea"],["s04/s04_03_sw.csv","23655fa3f159a1b2a3b3c2043b7b06bb27f50da1"],["s05/s05_03_sw.csv","5e89aa640999810673cc8da5749e90369fcfbd87"],["s06/s06_03_sw.csv","e726045eafdf66ec7e5432955dd1324b0eeaf7f4"],["s07/s07_03_sw.csv","fcf38dc64e14bc7d938ad934c304f4fcda1ed9eb"],["s08/s08_03_sw.csv","a191095e828cac4572ed123ba9a281cc35174d16"],["s09/s09_03_sw.csv","2b87512a84133628e621df77b2923fefcce8fbcb"],["s10/s10_03_sw.csv","90a742df5ee7176287c706f40354875f2e74b4f5"],["s11/s11_03_sw.csv","5b5d1ac5cecee4eb3375bee50994e5632d6ab699"],["s12/s12_03_sw.csv","ba5c14588a16f613e1b1be30b06f08e6c752e797"],["s13/s13_03_sw.csv","e1094864f2b7bf5c2f768c6beb5af85312dcd0d5"],["s14/s14_03_sw.csv","1a7568e62cb977c11328e4d1b26ddd47ffecb96f"],["s15/s15_03_sw.csv","c9b0256e016ca92b2e263d1753b40b8b232a8545"],["s16/s16_03_sw.csv","908d4397242bf3c8de924b01431bda99f132f148"],["s17/s17_03_sw.csv","3dc27780b162a370236011b706ea6326e3069daa"],["s18/s18_03_sw.csv","889202b903ef973b4a298110eed73df91a92e291"],["s19/s19_03_sw.csv","c4953a951549dce1c1b37a836138ffb5fa0e47a7"],["s20/s20_03_sw.csv","4e47076ccd557106770396c37378eb1542c0c5f3"],["s21/s21_03_sw.csv","7da8d3543b5d8690e9d4aa6e9c5a938f75bd7786"],["s22/s22_03_sw.csv","e2aec0740b12e81cff1039f29c3bec8576d236b8"],["s23/s23_03_sw.csv","121fe439a5ccc7a6bbd78ac696c442461f901a26"]]];
function run(root,tugRoot,previous){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
 const read=(root,name,sha)=>{const b=fs.readFileSync(path.join(root,name));if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+name);return b.toString("utf8");};
 const p=v243.parse(read(root,"recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read(root,"samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),api.describe);
 const {groups,samples,sets,excluded}=p;
 const cohorts=Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}]));
 assert.equal(samples,232046);assert.equal(sets,99);assert.equal(excluded,5);
 assert.deepEqual(cohorts,{train:{sets:58,people:27},cal:{sets:20,people:8},dev:{sets:16,people:8}});
 assert.equal(previous.matchedV270,true);assert.equal(previous.productionEligible,false);assert.deepEqual(cohorts,previous.cohorts);
 const trials=pins.map(a=>a.map(([n,h])=>tug.parse(read(tugRoot,n,h))));
 const r=api.evaluate(groups,...trials);
 assert.deepEqual(r.development.baseline,previous.development.combined);
 assert.deepEqual(r.trainingFolds.baseline,previous.trainingFolds.combined);
 assert.equal(r.developmentNames.recurrence.correct,previous.stitchedDevelopment.result.recurrence.correct);
 for(const [i,t] of [r.trial1,r.trial2].entries())for(let j=0;j<4;j++)assert.equal(t[j].result.recurrence.workouts,previous["trial"+(i+1)][j].result.recurrence.workouts);
 return {scope:"RecoFit reused development, TUG same 23 people third new trial, edge-corrected count estimates not timestamps",matchedV276:true,verifiedBlobs:71,samples,sets,excluded,cohorts,...r};
}
module.exports={...api,run};
if(require.main===module){const [a,b,c]=process.argv.slice(2);if(!a||!b||!c||process.argv.length!==5)throw Error("RECOFIT_ROOT TUG_ROOT V276_JSON");console.log(JSON.stringify(run(a,b,JSON.parse(require("node:fs").readFileSync(c,"utf8"))),null,2));}
