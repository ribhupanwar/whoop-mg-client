"use strict";
// V271-V276 research-only, observed cycle intervals and new recording trial.
function research(v243,v246,v264,v270,tug){
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
 const median=a=>{const b=[...a].sort((x,y)=>x-y);return b.length?mean([b[(b.length-1)>>1],b[b.length>>1]]):null;};
 const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)]));
 const valid=r=>Array.isArray(r)&&r.length===6&&r.every(Number.isFinite);
 const dot=(a,b)=>a.reduce((s,x,j)=>s+x*b[j],0);
 const overlap=(a,b)=>Math.max(0,Math.min(a.end,b.end)-Math.max(a.start,b.start));
 // V271: cycle intervals from observed threshold crossings in a separately
 // projected physical sensor. A complete low-high-low or high-low-high
 // excursion is required. Incomplete boundary cycles never create events.
 function sensorCycles(rows,offset,{radius=1,threshold=.25}={}){
   if(!Array.isArray(rows)||rows.length<250||rows.some(r=>!valid(r))||![0,3].includes(offset))return [];
   const b=[];
   for(let i=0;i+5<=rows.length;i+=5)b.push([0,1,2].map(j=>mean(rows.slice(i,i+5).map(r=>r[offset+j]))));
   const mu=b[0].map((_,j)=>mean(b.map(r=>r[j])));
   const z=b.map(r=>r.map((v,j)=>v-mu[j]));
   const s=z.map((_,i)=>[0,1,2].map(j=>mean(z.slice(Math.max(0,i-radius),i+radius+1).map(r=>r[j]))));
   const total=s.reduce((n,r)=>n+dot(r,r),0);
   if(total/s.length<(offset===0?.000225:1))return [];
   let axis=s.reduce((a,b)=>dot(a,a)>dot(b,b)?a:b);
   for(let k=0;k<12;k++){
     const a=axis.map((_,j)=>s.reduce((n,r)=>n+dot(r,axis)*r[j],0)),norm=Math.hypot(...a);
     if(!(norm>0))return [];
     axis=a.map(x=>x/norm);
   }
   const x=s.map(r=>dot(r,axis));
   if(x.reduce((n,v)=>n+v*v,0)<.45*total)return [];
   const q=[...x].sort((a,b)=>a-b),lo=q[Math.floor(.15*(q.length-1))],hi=q[Math.floor(.85*(q.length-1))],center=(lo+hi)/2;
   if(hi-lo<1e-5)return [];
   const half=threshold*(hi-lo),extrema=[];let side=0,best=null;
   for(let i=0;i<x.length;i++){
     const next=x[i]<=center-half?-1:x[i]>=center+half?1:0;
     if(!next)continue;
     if(next!==side){
       if(best!==null)extrema.push({side,index:best});
       side=next;best=i;
     }else if(side*x[i]>side*x[best])best=i;
   }
   if(best!==null)extrema.push({side,index:best});
   const all=[];
   for(const sign of [-1,1]){
     const events=[];
     for(let j=0;j+2<extrema.length;j++){
       const [a,m,b]=extrema.slice(j,j+3);
       if(a.side!==sign||b.side!==sign||m.side===sign)continue;
       const span=b.index-a.index;
       if(span<8||span>80||m.index-a.index<2||b.index-m.index<2)continue;
       events.push({start:a.index*5,apex:m.index*5,end:b.index*5});
     }
     if(events.length>=3){
       const spans=events.map(r=>r.end-r.start),med=median(spans);
       const jitter=median(spans.map(x=>Math.abs(x-med)))/med;
       all.push({events,jitter});
     }
   }
   return all;
 }
 // Each event must be matched at most once, by interval overlap and similar
 // duration. Event time is the accelerometer observed opposite extremum,
 // not an invented count-derived timestamp or validated anatomical apex.
 function pairCycles(a,b,minCoverage=.8){
   let best=null;
   for(const x of a)for(const y of b){
     const matched=[];let j=0;
     for(const e of x.events){
       while(j<y.events.length&&y.events[j].end<=e.start)j++;
       let k=-1,score=0;
       for(let n=j;n<y.events.length&&y.events[n].start<e.end;n++){
         const g=y.events[n],d=e.end-e.start,h=g.end-g.start;
         if(Math.min(d,h)/Math.max(d,h)<.65)continue;
         const s=overlap(e,g)/Math.max(d,h);
         if(s>=.50&&s>score){k=n;score=s;}
       }
       if(k>=0){const g=y.events[k];matched.push({...e,gyroApex:g.apex});j=k+1;}
     }
     const coverage=matched.length/Math.max(x.events.length,y.events.length);
     if(matched.length<3||coverage<minCoverage||Math.max(x.jitter,y.jitter)>.40)continue;
     const score=coverage-.1*(x.jitter+y.jitter);
     if(!best||score>best.score||(score===best.score&&matched.length>best.events.length))best={events:matched,coverage,score};
   }
   return best;
 }
 function eventEvidence(raw){
   const strict=pairCycles(sensorCycles(raw,0),sensorCycles(raw,3),.9);
   const relaxed=pairCycles(sensorCycles(raw,0,{radius:2,threshold:.20}),sensorCycles(raw,3,{radius:2,threshold:.20}),.8);
   return {strict,relaxed};
 }
 // V272: local temporal evidence can rescue a name even if a whole-set
 // count abstains. No local window is counted as an independent person.
 function localEvidence(raw){
   if(!Array.isArray(raw)||raw.some(r=>!valid(r)))return {windows:0,qualified:0};
   let windows=0,qualified=0;
   for(let i=0;i+400<=raw.length;i+=400){
     const p=v270.periodic(raw.slice(i,i+400)),q=p.corroboration;
     windows++;
     if(q&&q.score>=.65&&q.completeCycles>=3&&p.phaseFloor!==null&&Math.abs(p.phaseFloor-p.lagRound)<=1)qualified++;
   }
   return {windows,qualified};
 }
 function describe(raw){
   const r=v270.describe(raw);
   if(!r)return null;
   const events=eventEvidence(raw);
   return {...r,events,local:localEvidence(raw),candidates:{...r.candidates,eventStrict:events.strict?.events.length??null,eventRelaxed:events.relaxed?.events.length??null}};
 }
 const countKeys=["eventStrict","eventRelaxed"];
 function fit(groups,labels){
   const old=v270.fit(groups,labels);
   const policies=by(labels,l=>v264.calibrated(groups.train.filter(r=>r.label===l),
     groups.cal.filter(r=>r.label===l&&old.predict(r,l,"combined")===null),countKeys));
   const standalone=by(labels,l=>v264.calibrated(groups.train.filter(r=>r.label===l),groups.cal.filter(r=>r.label===l),countKeys));
   function predict(r,l,arm){
     if(!r||l===null||!labels.includes(l))return null;
     const base=old.predict(r,l,"combined");
     if(arm==="baseline")return base;
     const p=(arm==="standalone"?standalone:policies)[l],n=p.passed?r.candidates[p.key]:null;
     return arm==="standalone"?n:base??n;
   }
   return {old,name:old.name,predict,policies,standalone};
 }
 const countArms=["baseline","standalone","combined"];
 function counts(rows,model,labelOf=model.name){
   return by(countArms,k=>v246.countMetrics(rows,labelOf,(r,l)=>model.predict(r,l,k)));
 }
 function folds(groups,labels){
   const rows=[];
   for(const person of new Set(groups.train.map(r=>r.person))){
     const f={train:groups.train.filter(r=>r.person!==person),cal:groups.cal,dev:groups.train.filter(r=>r.person===person)},m=fit(f,labels);
     for(const r of f.dev){
       const name=m.name(r),p=by(countArms,k=>m.predict(r,name,k));
       if(p.baseline!==null&&p.combined!==p.baseline)throw Error("old count overwritten");
       rows.push({...r,name,p});
     }
   }
   return by(countArms,k=>v246.countMetrics(rows,r=>r.name,r=>r.p[k]));
 }
 const nameArms=["original","recurrence","eventStrict","eventRelaxed","local","eventLocal"];
 function accept(r,name,m,arm){
   if(!r||name===null)return false;
   if(arm==="original")return true;
   if(v270.accepts(r,name,m.old,"recurrence"))return true;
   if(arm==="recurrence")return false;
   if(arm==="eventStrict")return r.events.strict!==null;
   if(arm==="eventRelaxed")return r.events.relaxed!==null;
   const local=r.local.qualified>=2;
   if(arm==="local")return local;
   if(arm==="eventLocal")return r.events.strict!==null||local;
   throw Error("name arm");
 }
 const segmentPolicies={fine:{width:25,maxIdle:125,minLength:250,occupancy:.35},fine175:{width:25,maxIdle:175,minLength:250,occupancy:.35},fine200:{width:25,maxIdle:200,minLength:250,occupancy:.35}};
 function segments(raw,policy){
   return v264.motionSegments(raw,policy);
 }
 function evaluateSessions(sessions,m,policy,negative=false){
   const result=by(nameArms,()=>({named:0,correct:0,wrong:0,unmatchedNamed:0,exact:0,withinOne:0,workouts:0,falsePeople:0,eventSets:0,eventCount:0,eventExact:0,eventWithinOne:0}));
   let expected=0,matched=0,detected=0,startError=0,endError=0,rest=0,intrusion=0;
   for(const {raw,truth=[],rests=[]} of sessions){
     const s=segments(raw,policy),pairs=v264.match(s,truth),used=new Set(pairs.map(p=>p.i));
     expected+=truth.length;detected+=s.length;matched+=pairs.length;
     for(const {i,j} of pairs){startError+=Math.abs(s[i].start-truth[j].start);endError+=Math.abs(s[i].end-truth[j].end);}
     for(const r of rests){rest+=r.end-r.start;for(const a of s)intrusion+=overlap(a,r);}
     const evidence=s.map(x=>{const r=describe(raw.slice(x.start,x.end));return {...x,r,name:m.name(r)};});
     for(const arm of nameArms){
       const a=evidence.map(({r,name,...x})=>{
         const label=accept(r,name,m,arm)?name:null;
         return {...x,label,reps:label===null?null:m.predict(r,label,"combined")};
       }),z=result[arm];
       z.named+=a.filter(x=>x.label!==null).length;
       z.unmatchedNamed+=a.filter((x,i)=>x.label!==null&&!used.has(i)).length;
       for(const {i,j} of pairs){
         const x=a[i],t=truth[j];
         if(x.label===null)continue;
         if(x.label!==t.label){z.wrong++;continue;}
         z.correct++;
         if(x.reps!==null){z.exact+=Number(x.reps===t.reps);z.withinOne+=Number(Math.abs(x.reps-t.reps)<=1);}
         const events=evidence[i].r.events.strict?.events;
         if(events){
           if(events.some((e,k)=>e.start<0||e.start>=e.apex||e.apex>=e.end||e.end>=x.end-x.start||k&&events[k-1].end>e.start))throw Error("invalid event");
           z.eventSets++;z.eventCount+=events.length;z.eventExact+=Number(events.length===t.reps);
           z.eventWithinOne+=Number(Math.abs(events.length-t.reps)<=1);
         }
       }
       const w=v264.workouts(raw,a);z.workouts+=w.length;if(negative)z.falsePeople+=Number(w.length>0);
     }
   }
   return {expected,matched,detected,falseSegments:detected-matched,missed:expected-matched,
     meanStartErrorSeconds:matched?startError/(matched*50):null,meanEndErrorSeconds:matched?endError/(matched*50):null,
     artificialRestSeconds:rest/50,restOverlapSeconds:intrusion/50,result};
 }
 function negative(sessions,m,policy){
   return [1,180/Math.PI].flatMap(scale=>[30,60].map(gap=>{
     const streams=sessions.map(s=>({raw:v264.downsample(tug.grid(s.rows,scale,gap))}));
     return {scale,gap,recordings:sessions.length,rawRows:sessions.reduce((n,s)=>n+s.raw,0),
       validSeconds:streams.reduce((n,s)=>n+s.raw.filter(valid).length,0)/50,...evaluateSessions(streams,m,policy,true)};
   }));
 }
 // V273-V275: compare bridge hypotheses but keep a separate, conservative
 // calibration selection. Prior recurrence is the reference; no additional
 // false workouts on previously observed trial1 or loss of joint hits.
 function select(cal,known){
   const base=cal.recurrence;
   const falseWorkouts=k=>known.reduce((n,r)=>n+r.result[k].workouts,0);
   const eligible=nameArms.filter(k=>k!=="original"&&cal[k].correct>=base.correct&&cal[k].wrong<=base.wrong&&cal[k].withinOne>=base.withinOne&&falseWorkouts(k)<=falseWorkouts("recurrence"));
   const selected=eligible.sort((a,b)=>cal[b].correct-cal[a].correct||falseWorkouts(a)-falseWorkouts(b)||nameArms.indexOf(a)-nameArms.indexOf(b))[0]??"recurrence";
   return {selected,eligible,oldFalseWorkouts:by(nameArms,falseWorkouts)};
 }
 function evaluate(groups,known,second){
   const labels=v246.validate(groups),m=fit(groups,labels),cal=v264.streams(groups.cal),dev=v264.streams(groups.dev);
   const policy=segmentPolicies.fine,calFine=evaluateSessions(cal,m,policy),old=negative(known,m,policy);
   const selection=select(calFine.result,old);
   const devFine=evaluateSessions(dev,m,policy),fresh=negative(second,m,policy);
   const geometry=by(Object.keys(segmentPolicies),k=>({cal:evaluateSessions(cal,m,segmentPolicies[k]),development:evaluateSessions(dev,m,segmentPolicies[k])}));
   return {productionEligible:false,development:counts(groups.dev,m),oracleDevelopment:counts(groups.dev,m,r=>r.label),
     trainingFolds:folds(groups,labels),countPolicies:m.policies,standalonePolicies:m.standalone,
     selection,calibration:calFine,stitchedDevelopment:devFine,bridgeDiagnostics:geometry,trial1:old,trial2:fresh};
 }
 return {sensorCycles,pairCycles,eventEvidence,localEvidence,describe,fit,accept,select,evaluate};
}
const v243=require("./research_activity_orientation_features_v243.cjs");
const v246=require("./research_activity_paired_ablation_v246.cjs");
const v264=require("./research_activity_continuous_v264.cjs");
const v270=require("./research_activity_open_set_v270.cjs");
const tug=require("./research_activity_wrist_tug_v192.cjs");
const api=research(v243,v246,v264,v270,tug);
const firstPins=[["s01/s01_01_sw.csv","9a6708bb7fe5c7ebf7ac71ae98ab4468e223c3b7"],["s02/s02_01_sw.csv","2a3bfd9efe3c46c773b052c85f1b56a250e5dea7"],["s03/s03_01_sw.csv","5f17d3d1a40202686537de7a05514d86831e394b"],["s04/s04_01_sw.csv","fe4e01fac41cf5762ced86ffbf62d01a6252cae2"],["s05/s05_01_sw.csv","3f0fbe631a3b154ae5005107f806447a9d9935e1"],["s06/s06_01_sw.csv","6ec27b6e04519538fbad78a0fd0b41d630a7a2d7"],["s07/s07_01_sw.csv","c4aa1f2bc8df9679b3084b42e0671fc951e8282e"],["s08/s08_01_sw.csv","edb232f9409908e8483f26c84593436e2fcd712f"],["s09/s09_01_sw.csv","6faee5dc0e09663646def59fa6259197a6588378"],["s10/s10_01_sw.csv","460946590fb54d06090c5a98d93a161c1ac90448"],["s11/s11_01_sw.csv","b8e714a300ad9f5d128aef39bd0aa5f64bff0619"],["s12/s12_01_sw.csv","92e404f0fcf1c41439b487b1109c6418349a6aa2"],["s13/s13_01_sw.csv","59e769c976bee5416bdec5b5a8e8e001d50794a2"],["s14/s14_01_sw.csv","b4de46c78234d2e67f10e113f858da596c09b1b6"],["s15/s15_01_sw.csv","2e16eaa935494530452d88141206c5ea3b123db6"],["s16/s16_01_sw.csv","7317d7fdc5088eea468a5f2c97426add8f52506a"],["s17/s17_01_sw.csv","5b5abd53794789824dc5d7796732c4c7b3d58b1e"],["s18/s18_01_sw.csv","7cc4d4645279255cdbd05d2d03360a2acd8568c6"],["s19/s19_01_sw.csv","ea28b33e6e031438d72a9f0c0aeff1f3554978d5"],["s20/s20_01_sw.csv","9da6adc048bec3cf8a02a72707a4557757bcb918"],["s21/s21_01_sw.csv","3b860760ed603979b12fbbc1f9343a386f6a276c"],["s22/s22_01_sw.csv","b2717c7eda9e419227b9e3816134f5abed1579ea"],["s23/s23_01_sw.csv","fdc7e1c782a8295a863819f8f1f1eb606d2591b9"]];
const secondPins=[["s01/s01_02_sw.csv","25055f959dc70c611ca19461d0843a3d013a6593"],["s02/s02_02_sw.csv","b7bc9ebd6656a4d896a00d8f9420b76936728e07"],["s03/s03_02_sw.csv","47ed49becf92c1fb2a3dd78aa06179cc574d3f29"],["s04/s04_02_sw.csv","b9eaf47bb2dcaae0edfa245d23aae5925c0457d7"],["s05/s05_02_sw.csv","9feb2b405c0548efa318a8b1866843aacccbf937"],["s06/s06_02_sw.csv","84ee1f35a7125b707e0d3a2774d7871348be80f6"],["s07/s07_02_sw.csv","aee117231bc794813d2a4c6412fef221a63717e1"],["s08/s08_02_sw.csv","02ba9fed86e9e7b6fd24846e3494c64a5fc6a069"],["s09/s09_02_sw.csv","e934522b76a4b8cb050e6538f190e88017c60630"],["s10/s10_02_sw.csv","dcbab86afdc8789b1f2094b60c3923940852d67f"],["s11/s11_02_sw.csv","f803ce2624ac4f80f75e803fe71e560ecbb35b2b"],["s12/s12_02_sw.csv","26aa3cb9c9d1c68f446e5cdaefbe63a41f2d5579"],["s13/s13_02_sw.csv","3cf29e1825255b03ba1f799ce3ca5228163f2426"],["s14/s14_02_sw.csv","ec2c5c7b7fb0cae166aadc9727e1bf514d84f1c8"],["s15/s15_02_sw.csv","cb2ec3f1c8b66b26d09100d39b8ed50295883b7f"],["s16/s16_02_sw.csv","a1de8a8f926f8f15e118ee5f2b91213005c05680"],["s17/s17_02_sw.csv","00cb427f7366d23ab88723ad0253628d72a7bc76"],["s18/s18_02_sw.csv","9f3c6cc47ef2eaae696903f08c316c6f3fb5092b"],["s19/s19_02_sw.csv","3d255f2a3e4e2b7aede750e1eca9353be1740301"],["s20/s20_02_sw.csv","95a234f4f029a79f0692044a1f2e34a4c358785c"],["s21/s21_02_sw.csv","a998631432714636bb5ea19da949bc87b11fb7d9"],["s22/s22_02_sw.csv","0e2c38ab11366f2dfc3c00152788c2ca359d7075"],["s23/s23_02_sw.csv","3495d520bf4d4d97342fded6745961128066f843"]];
function replay(root,tugRoot,previous){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
 const read=(root,name,sha)=>{
   const b=fs.readFileSync(path.join(root,name));
   if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+name);
   return b.toString("utf8");
 };
 const p=v243.parse(read(root,"recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),
   read(root,"samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),api.describe);
 const {groups,samples,sets,excluded}=p;
 const cohorts=Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}]));
 assert.equal(samples,232046);assert.equal(sets,99);assert.equal(excluded,5);
 assert.deepEqual(cohorts,{train:{sets:58,people:27},cal:{sets:20,people:8},dev:{sets:16,people:8}});
 assert.equal(previous.matchedV264,true);assert.equal(previous.productionEligible,false);assert.deepEqual(cohorts,previous.cohorts);
 const known=firstPins.map(([n,s])=>tug.parse(read(tugRoot,n,s)));
 const second=secondPins.map(([n,s])=>tug.parse(read(tugRoot,n,s)));
 const result=api.evaluate(groups,known,second);
 assert.deepEqual(result.development.baseline,previous.development.combined);
 assert.deepEqual(result.trainingFolds.baseline,previous.trainingFolds.combined);
 assert.equal(result.stitchedDevelopment.result.recurrence.correct,previous.developmentNames.recurrence.correctNames);
 for(let i=0;i<4;i++)assert.equal(result.trial1[i].result.recurrence.workouts,previous.oldTug[i].result.recurrence.workouts+previous.freshTug[i].result.recurrence.workouts);
 return {scope:"RecoFit reused sets; TUG 23 people trial1 selection, same people new trial2 evaluation; observed sensor extrema not annotated anatomical rep timestamps",matchedV270:true,verifiedBlobs:48,samples,sets,excluded,cohorts,...result};
}
module.exports={...api,replay};
if(require.main===module){
 const [root,tugRoot,previous]=process.argv.slice(2);
 if(!root||!tugRoot||!previous||process.argv.length!==5)throw Error("usage: node script.cjs RECOFIT_ROOT TUG_ROOT V270_JSON");
 console.log(JSON.stringify(replay(root,tugRoot,JSON.parse(require("node:fs").readFileSync(previous,"utf8"))),null,2));
}
