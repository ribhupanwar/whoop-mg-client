"use strict";
// V319-V324: real external data, strictly separate from native MG validation.
function realAPI(v243,v246,v264,v282,v312,tug){
 const by=(ks,f)=>Object.fromEntries(ks.map(k=>[k,f(k)])),keys=["trajectoryStrict","trajectoryRelaxed"],arms=["baseline","rescue"],policy={width:25,maxIdle:125,minLength:250,occupancy:.35};
 const people=rs=>new Set(rs.map(r=>r.person)).size;
 function describe(raw){
   const r=v282.describe(raw);if(!r)return null;
   const q=v312.describe(raw),a=v312.eventEvidence(raw);
   return {...r,shape:q?.invariant??null,candidates:{...r.candidates,trajectoryStrict:a.strict?.events.length??null,trajectoryRelaxed:a.relaxed?.events.length??null}};
 }
 function train(groups,labels){
   const previous=v282.fit(groups,labels),valid=by(["train","cal","dev"],k=>groups[k].filter(r=>r.shape).map(r=>({...r,invariant:r.shape})));
   const rank=v243.fit(valid,"invariant","neighbors");
   const standalone=by(labels,l=>v264.calibrated(groups.train.filter(r=>r.label===l),groups.cal.filter(r=>r.label===l),keys));
   const chosen=by(labels,l=>v264.trainingChoice(groups.train.filter(r=>r.label===l),keys));
   function name(r,arm){
     if(!r)return null;
     const old=previous.name(r,"recurrence");if(old!==null||arm==="baseline")return old;
     if(!r.shape||!keys.some(k=>Number.isSafeInteger(r.candidates[k])))return null;
     const n=rank.accept({invariant:r.shape}),original=previous.old.name(r);
     return n!==null&&(original===null||original===n)?n:null;
   }
   return {previous,rank,standalone,chosen,name};
 }
 function sessions(ss,m){
   return ss.map(s=>{
     const a=v264.motionSegments(s.raw,policy),truth=s.truth??[],pairs=v264.match(a,truth),map=new Map(pairs.map(p=>[p.i,truth[p.j]]));
     return {person:s.person,raw:s.raw,expected:truth.length,matched:pairs.length,rows:a.map((e,i)=>({...e,r:describe(s.raw.slice(e.start,e.end)),truth:map.get(i)??null}))};
   });
 }
 function countGate(ss,m,labels,arm){
   const rows=ss.flatMap(s=>s.rows.map(x=>({...x,person:s.person,label:m.name(x.r,arm)})));
   return by(labels,l=>{
     const p=m.chosen[l];if(!p)return {passed:false,key:null,support:0,people:0,wrong:0,misses:0};
     const eligible=rows.filter(x=>x.label===l&&m.previous.predict(x.r,l,"baseline")===null&&Number.isSafeInteger(x.r.candidates[p.key]));
     const ok=eligible.filter(x=>x.truth?.label===l),wrong=eligible.length-ok.length,misses=ok.filter(x=>Math.abs(x.r.candidates[p.key]-x.truth.reps)>1).length,n=people(ok);
     return {key:p.key,support:ok.length,people:n,wrong,misses,passed:ok.length>=3&&n>=3&&!wrong&&!misses};
   });
 }
 function count(r,l,m,gates){
   if(!r||l===null)return null;
   const old=m.previous.predict(r,l,"baseline");
   return old??(gates[l]?.passed?r.candidates[gates[l].key]:null);
 }
 function score(ss,m,arm,gates){
   const z={expected:0,matched:0,detected:0,falseSegments:0,named:0,correct:0,wrong:0,unmatchedNamed:0,exact:0,withinOne:0,wrongOrUnmatchedCounts:0,workouts:0,falsePeople:0};
   for(const s of ss){
     z.expected+=s.expected;z.matched+=s.matched;z.detected+=s.rows.length;z.falseSegments+=s.rows.length-s.matched;
     const a=s.rows.map(x=>{
       const label=m.name(x.r,arm),reps=count(x.r,label,m,gates);
       if(label!==null){
         z.named++;if(x.truth?.label===label){z.correct++;if(reps!==null){z.exact+=Number(reps===x.truth.reps);z.withinOne+=Number(Math.abs(reps-x.truth.reps)<=1);}}
         else{if(x.truth)z.wrong++;else z.unmatchedNamed++;if(reps!==null)z.wrongOrUnmatchedCounts++;}
       }
       return {start:x.start,end:x.end,label,reps};
     });
     const w=v264.workouts(s.raw,a);z.workouts+=w.length;z.falsePeople+=Number(!s.expected&&w.length>0);
   }
   return z;
 }
 function negatives(ss,m,gates){
   return [1,180/Math.PI].flatMap(scale=>[30,60].map(gap=>{
     const streams=ss.map((s,i)=>({person:i+1,raw:v264.downsample(tug.grid(s.rows,scale,gap)),truth:[]}));
     const a=sessions(streams,m);
     return {scale,gap,recordings:ss.length,rawRows:ss.reduce((n,s)=>n+s.raw,0),result:by(arms,k=>score(a,m,k,gates[k]))};
   }));
 }
 function choose(cal,neg){
   const b=cal.baseline,r=cal.rescue;
   const noNegativeRegression=neg.every(n=>n.result.rescue.workouts<=n.result.baseline.workouts&&n.result.rescue.named<=n.result.baseline.named);
   const passed=r.correct>b.correct&&r.wrong<=b.wrong&&r.unmatchedNamed<=b.unmatchedNamed&&r.withinOne>=b.withinOne&&r.wrongOrUnmatchedCounts<=b.wrongOrUnmatchedCounts&&noNegativeRegression;
   return {selected:passed?"rescue":"baseline",passed,noNegativeRegression};
 }
 function isolated(rows,m){
   const get=r=>m.previous.old.name(r),oracle=r=>r.label;
   const out=(nameOf)=>({
     baseline:v246.countMetrics(rows,nameOf,(r,l)=>m.previous.predict(r,l,"baseline")),
     priorBias:v246.countMetrics(rows,nameOf,(r,l)=>m.previous.predict(r,l,"standalone")),
     trajectory:v246.countMetrics(rows,nameOf,(r,l)=>m.standalone[l]?.passed?r.candidates[m.standalone[l].key]:null)
   });
   return {predictedNames:out(get),suppliedNames:out(oracle),rawCycleEvidence:by(["eventStrict","eventRelaxed",...keys],k=>{
     const a=rows.filter(r=>Number.isSafeInteger(r.candidates[k]));return {eligible:rows.length,emitted:a.length,exact:a.filter(r=>r.candidates[k]===r.reps).length,withinOne:a.filter(r=>Math.abs(r.candidates[k]-r.reps)<=1).length};
   })};
 }
 function evaluate(groups,first,fourth){
   const labels=v246.validate(groups),m=train(groups,labels);
   const ce=sessions(v264.streams(groups.cal),m),gates={baseline:{},rescue:countGate(ce,m,labels,"rescue")};
   const cal=by(arms,k=>score(ce,m,k,gates[k])),neg=negatives(first,m,gates),selection=choose(cal,neg);
   const de=sessions(v264.streams(groups.dev),m);
   return {productionEligible:false,shapeTraining:{train:groups.train.filter(r=>r.shape).length,cal:groups.cal.filter(r=>r.shape).length,dev:groups.dev.filter(r=>r.shape).length},nameGates:m.rank.gates,countPolicies:m.standalone,countFallback:gates.rescue,
     calibration:cal,selection,isolated:isolated(groups.dev,m),byExercise:by(labels,l=>isolated(groups.dev.filter(r=>r.label===l),m)),stitchedDevelopment:by(arms,k=>score(de,m,k,gates[k])),trial1:neg,trial4:negatives(fourth,m,gates)};
 }
 return {describe,choose,evaluate,train,sessions,countGate,count,score};
}
const v243=require("./research_activity_orientation_features_v243.cjs"),v246=require("./research_activity_paired_ablation_v246.cjs"),v264=require("./research_activity_continuous_v264.cjs"),v282=require("./research_activity_consolidation_v282.cjs"),v312=require("./research_activity_native_trajectory_v312.cjs"),tug=require("./research_activity_wrist_tug_v192.cjs");
const api=realAPI(v243,v246,v264,v282,v312,tug);
const pins=[[["s01/s01_01_sw.csv","9a6708bb7fe5c7ebf7ac71ae98ab4468e223c3b7"],["s02/s02_01_sw.csv","2a3bfd9efe3c46c773b052c85f1b56a250e5dea7"],["s03/s03_01_sw.csv","5f17d3d1a40202686537de7a05514d86831e394b"],["s04/s04_01_sw.csv","fe4e01fac41cf5762ced86ffbf62d01a6252cae2"],["s05/s05_01_sw.csv","3f0fbe631a3b154ae5005107f806447a9d9935e1"],["s06/s06_01_sw.csv","6ec27b6e04519538fbad78a0fd0b41d630a7a2d7"],["s07/s07_01_sw.csv","c4aa1f2bc8df9679b3084b42e0671fc951e8282e"],["s08/s08_01_sw.csv","edb232f9409908e8483f26c84593436e2fcd712f"],["s09/s09_01_sw.csv","6faee5dc0e09663646def59fa6259197a6588378"],["s10/s10_01_sw.csv","460946590fb54d06090c5a98d93a161c1ac90448"],["s11/s11_01_sw.csv","b8e714a300ad9f5d128aef39bd0aa5f64bff0619"],["s12/s12_01_sw.csv","92e404f0fcf1c41439b487b1109c6418349a6aa2"],["s13/s13_01_sw.csv","59e769c976bee5416bdec5b5a8e8e001d50794a2"],["s14/s14_01_sw.csv","b4de46c78234d2e67f10e113f858da596c09b1b6"],["s15/s15_01_sw.csv","2e16eaa935494530452d88141206c5ea3b123db6"],["s16/s16_01_sw.csv","7317d7fdc5088eea468a5f2c97426add8f52506a"],["s17/s17_01_sw.csv","5b5abd53794789824dc5d7796732c4c7b3d58b1e"],["s18/s18_01_sw.csv","7cc4d4645279255cdbd05d2d03360a2acd8568c6"],["s19/s19_01_sw.csv","ea28b33e6e031438d72a9f0c0aeff1f3554978d5"],["s20/s20_01_sw.csv","9da6adc048bec3cf8a02a72707a4557757bcb918"],["s21/s21_01_sw.csv","3b860760ed603979b12fbbc1f9343a386f6a276c"],["s22/s22_01_sw.csv","b2717c7eda9e419227b9e3816134f5abed1579ea"],["s23/s23_01_sw.csv","fdc7e1c782a8295a863819f8f1f1eb606d2591b9"]],[["s01/s01_04_sw.csv","b8bab9e8b2f776a8d85753fd603250de844d1661"],["s02/s02_04_sw.csv","311294e6c9fa9fee45da28bf8fdc646186289f60"],["s03/s03_04_sw.csv","a60cc110d1ea6e0eec3bfdafcbfec837852fcb2a"],["s04/s04_04_sw.csv","c62842530f1c2321161da2eb329c28cc25fae9e3"],["s05/s05_04_sw.csv","fda3b6917186f8f326697e07ed8caa58f4a0b149"],["s06/s06_04_sw.csv","d477eece2e7e54ab4fc325545696e6e61419b383"],["s07/s07_04_sw.csv","c7cf23ff1c70c90deed7d7ef13b0d9225f91e75d"],["s08/s08_04_sw.csv","5b9365e13f3be4581c5bcc2459ffa9fd72e0f83a"],["s09/s09_04_sw.csv","ba0b5ee62aa8a9c8561fad6fe04d34aa11b7b11a"],["s10/s10_04_sw.csv","8aa27ce70da3dc6b3d53adfbe181deb050364007"],["s11/s11_04_sw.csv","a5fd45baabc74aee07d633cff67babcb1c82a4e8"],["s12/s12_04_sw.csv","8389f3a004431c988eae3684f321a982d4724b49"],["s13/s13_04_sw.csv","a1aa0805d1180feb2152d1e23213a23ad46a7589"],["s14/s14_04_sw.csv","fd7e8c181705a98ed7ddc262bbf161c03a249739"],["s15/s15_04_sw.csv","6b3668a1eaf3798c2a9808872c2c937a793c0372"],["s16/s16_04_sw.csv","a5e11f048f4494eeef370bbff5d477e2700ddca7"],["s17/s17_04_sw.csv","70fcfd57bd9d3400521d5d45eda7c909b66cbe06"],["s18/s18_04_sw.csv","0892527d62cba6e2c3dca584b45da02e6cc73a05"],["s19/s19_04_sw.csv","825c66f250354d25e45412c486b50a7a289d91b5"],["s20/s20_04_sw.csv","a7b14e02f946c6ff047ba6b81142b7d26157534f"],["s21/s21_04_sw.csv","a97e7f2e8493bfc55a827eb9b592ca4fa1140b76"],["s22/s22_04_sw.csv","906a3eed1c58afe95e05ea0f9a48f6e3adc675c2"],["s23/s23_04_sw.csv","c797b9c6e931798541102a019f3ace00f12a7702"]]];
function run(root,tugRoot){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
 const read=(root,file,sha)=>{const b=fs.readFileSync(path.join(root,file));if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+file);return b.toString("utf8");};
 const p=v243.parse(read(root,"recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read(root,"samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),api.describe);
 const cohorts=Object.fromEntries(Object.entries(p.groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}]));
 assert.equal(p.samples,232046);assert.equal(p.sets,99);assert.equal(p.excluded,5);
 assert.deepEqual(cohorts,{train:{sets:58,people:27},cal:{sets:20,people:8},dev:{sets:16,people:8}});
 const [first,fourth]=pins.map(a=>a.map(([n,h])=>tug.parse(read(tugRoot,n,h))));
 const r=api.evaluate(p.groups,first,fourth);
 assert.equal(r.isolated.predictedNames.baseline.exact,4);assert.equal(r.isolated.predictedNames.baseline.withinOne,6);
 assert.equal(r.isolated.predictedNames.priorBias.exact,7);assert.equal(r.stitchedDevelopment.baseline.correct,7);
 assert.equal(r.trial1.reduce((n,t)=>n+t.result.baseline.workouts,0),0);
 return {scope:"Real RecoFit reused development sets and TUG same 23 people fourth new recording; no native MG or anatomical rep-event truth",verifiedBlobs:48,samples:p.samples,sets:p.sets,excluded:p.excluded,cohorts,matchedV282:true,...r};
}
module.exports={...api,run};
if(require.main===module){const [a,b]=process.argv.slice(2);if(!a||!b||process.argv.length!==4)throw Error("RECOFIT_ROOT TUG_ROOT");console.log(JSON.stringify(run(a,b),null,2));}
