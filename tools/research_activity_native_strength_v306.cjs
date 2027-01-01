"use strict";
// V301-V306 research only. Private capture inputs and native-only fitted data.
function research(native,features,continuous,cycles,digest){
 const STRENGTH=["squat","chest_press","shoulder_press","lateral_raise"],NEGATIVE=["rest","walking","other"],SPLITS=["training","calibration","test"];
 const Q=32768,ROW=20,TOL=500;
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length,by=(ks,f)=>Object.fromEntries(ks.map(k=>[k,f(k)]));
 const safeInt=x=>Number.isSafeInteger(x),nonempty=x=>typeof x==="string"&&x.length>0&&x===x.trim();
 function validateManifest(m){
   if(!m||m.format!=="strap-mg-labelled-strength-v1"||m.clock!=="first_live_r21_header_relative_ms"||m.annotation_source!=="independent"||m.rep_event_kind!=="completion"||m.consent_confirmed!==true)throw Error("manifest format, consent or annotation provenance");
   if(!Array.isArray(m.targets)||m.targets.length<2||new Set(m.targets).size!==m.targets.length||m.targets.some(x=>!STRENGTH.includes(x)))throw Error("target classes");
   if(!Array.isArray(m.captures)||!m.captures.length)throw Error("capture census");
   const participants=new Map(),paths=new Set(),hashes=new Set();
   for(const c of m.captures){
     if(!c||!nonempty(c.participant)||!SPLITS.includes(c.split)||!nonempty(c.capture)||!(/^[a-zA-Z0-9_. -]+(?:\/[a-zA-Z0-9_. -]+)*\.jsonl$/i.test(c.capture))||c.capture.split("/").some(x=>x==="."||x==="..")||!(/^[a-f0-9]{64}$/.test(c.sha256)))throw Error("capture identity");
     if(paths.has(c.capture)||hashes.has(c.sha256))throw Error("duplicate capture identity");
     paths.add(c.capture);hashes.add(c.sha256);
     if(participants.has(c.participant)&&participants.get(c.participant)!==c.split)throw Error("participant leakage");
     participants.set(c.participant,c.split);
     if(!Array.isArray(c.annotations))throw Error("annotations required");
     let last=0;
     for(const a of c.annotations){
       if(!a||!safeInt(a.start_ms)||!safeInt(a.end_ms)||a.start_ms<last||a.end_ms<=a.start_ms||a.end_ms>86400000||![...m.targets,...NEGATIVE].includes(a.label))throw Error("annotation bounds/order/label");
       if(m.targets.includes(a.label)){
         if(!safeInt(a.reps)||a.reps<1||a.reps>1000)throw Error("repetition count");
         if(a.rep_events_ms!==undefined&&(!Array.isArray(a.rep_events_ms)||a.rep_events_ms.length!==a.reps||a.rep_events_ms.some((x,i)=>!safeInt(x)||x<a.start_ms||x>=a.end_ms||i&&x<=a.rep_events_ms[i-1])))throw Error("rep completion annotations");
       }else if(a.reps!==undefined||a.rep_events_ms!==undefined)throw Error("negative interval cannot contain reps");
       last=a.end_ms;
     }
   }
   return m;
 }
 function capture(records,seen=new Set()){
   if(!Array.isArray(records)||records.some(r=>!r||r.type==="marker"||Object.prototype.hasOwnProperty.call(r,"marker")))throw Error("split recording markers first");
   const frames=native.reassemble(records),counts={},runs=[];let origin=null,last=null,lastHeaderTick=null,current=null,totalRows=0;
   for(const f of frames){
     if(f.bytes[0]!==43||f.bytes[1]!==21)continue;
     const h=digest(f.bytes);if(seen.has(h))throw Error("duplicate live R21 frame across or within captures");seen.add(h);
     const x=native.decode(f.bytes);counts[x.reason]=(counts[x.reason]??0)+1;
     if(x.tick===undefined){current=null;last=null;continue;}
     if(origin===null)origin=x.tick;
     if(x.tick<origin||lastHeaderTick!==null&&x.tick<=lastHeaderTick)throw Error("nonmonotonic native clock");
     lastHeaderTick=x.tick;
     if(x.reason!=="qualified"){current=null;last=x;continue;}
     if(!current||!last||last.reason!=="qualified"||x.tick!==last.tick+Q||x.index!==((last.index+1)>>>0)){
       current={start_ms:(x.tick-origin)*1000/Q,rows:[]};runs.push(current);
     }
     const rows=native.downsample(x.samples);if(rows.length!==50)throw Error("native row conservation");
     current.rows.push(...rows);totalRows+=rows.length;last=x;
   }
   return {frames:frames.length,counts,runs:runs.map(r=>({...r,end_ms:r.start_ms+r.rows.length*ROW})),totalRows,originPresent:origin!==null};
 }
 function intersection(a,b){return Math.max(0,Math.min(a.end_ms,b.end_ms)-Math.max(a.start_ms,b.start_ms));}
 function completeRows(a,run){
   if(a.start_ms<run.start_ms||a.end_ms>run.end_ms)return null;
   const start=Math.ceil((a.start_ms-run.start_ms)/ROW),end=Math.floor((a.end_ms-run.start_ms)/ROW);
   return end-start>=250?run.rows.slice(start,end):null;
 }
 function annotationRows(s,a){
   for(const r of s.runs){const rows=completeRows(a,r);if(rows)return rows;}return null;
 }
 function feature(rows){return features.describe(rows,50)?.invariant??null;}
 function ready(sessions,targets){
   const metrics=by(SPLITS,split=>{
     const ss=sessions.filter(s=>s.split===split);
     return {people:new Set(ss.map(s=>s.person)).size,sessions:ss.length,qualifiedSeconds:ss.reduce((n,s)=>n+s.totalRows/50,0),
       strength:by(targets,l=>{
         const all=ss.flatMap(s=>s.annotations.filter(a=>a.label===l).map(a=>({s,a,rows:annotationRows(s,a)})));
         const ok=all.filter(x=>x.rows&&feature(x.rows));
         return {annotated:all.length,qualified:ok.length,people:new Set(ok.map(x=>x.s.person)).size,
           eventAnnotated:ok.filter(x=>Array.isArray(x.a.rep_events_ms)).length,eventPeople:new Set(ok.filter(x=>Array.isArray(x.a.rep_events_ms)).map(x=>x.s.person)).size};
       }),
       negatives:by(NEGATIVE,l=>{
         let ms=0;const people=new Set();
         for(const s of ss)for(const a of s.annotations.filter(a=>a.label===l))for(const r of s.runs){const n=intersection(a,r);if(n){ms+=n;people.add(s.person);}}
         return {seconds:ms/1000,people:people.size};
       })};
   });
   const missing=[];
   for(const split of SPLITS){
     const m=metrics[split],min=split==="test"?2:3;
     for(const l of targets){
       if(m.strength[l].people<min)missing.push({split,label:l,needQualifiedPeople:min,have:m.strength[l].people});
       if(m.strength[l].eventPeople<min)missing.push({split,label:l,needEventAnnotatedPeople:min,have:m.strength[l].eventPeople});
     }
     for(const l of NEGATIVE)if(m.negatives[l].seconds<30||m.negatives[l].people<2)missing.push({split,label:l,needSeconds:30,needPeople:2,have:m.negatives[l]});
   }
   return {ready:missing.length===0,metrics,missing};
 }
 // Only native labelled training rows enter the fitted parameters.
 function train(sessions,targets){
   if(sessions.some(s=>s.split!=="training"))throw Error("training leakage");
   const rows=[];
   for(const s of sessions)for(const a of s.annotations){
     if(targets.includes(a.label)){
       const raw=annotationRows(s,a),v=raw&&feature(raw);if(v)rows.push({person:s.person,label:a.label,v,raw,reps:a.reps});
     }else for(const r of s.runs){
       const lo=Math.max(0,Math.ceil((a.start_ms-r.start_ms)/ROW)),hi=Math.min(r.rows.length,Math.floor((a.end_ms-r.start_ms)/ROW));
       for(let i=lo;i+250<=hi;i+=250){const v=feature(r.rows.slice(i,i+250));if(v)rows.push({person:s.person,label:a.label,v});}
     }
   }
   const labels=[...targets,...NEGATIVE].filter(l=>rows.some(r=>r.label===l)),people=[...new Set(rows.map(r=>r.person))],groups=people.map(p=>rows.filter(r=>r.person===p));
   if(targets.some(l=>new Set(rows.filter(r=>r.label===l).map(r=>r.person)).size<3))throw Error("training support");
   const n=rows[0].v.length,mu=Array.from({length:n},(_,j)=>mean(groups.map(g=>mean(g.map(r=>r.v[j]))))),sd=mu.map((m,j)=>Math.max(.03,Math.sqrt(mean(groups.map(g=>mean(g.map(r=>(r.v[j]-m)**2)))))));
   const norm=v=>v.map((x,j)=>(x-mu[j])/sd[j]),bank=rows.map(r=>({...r,z:norm(r.v)}));
   const perClass=by(labels,l=>[...new Set(bank.filter(r=>r.label===l).map(r=>r.person))].map(p=>bank.filter(r=>r.person===p&&r.label===l)));
   function rank(v){
     if(!Array.isArray(v)||v.length!==n||v.some(x=>!Number.isFinite(x)))return null;
     const z=norm(v),dist=a=>mean(a.map((x,j)=>(x-z[j])**2));
     const a=labels.map(label=>({label,d:mean(perClass[label].map(rs=>Math.min(...rs.map(r=>dist(r.z)))).sort((a,b)=>a-b).slice(0,3))})).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));
     return {...a[0],margin:(a[1].d-a[0].d)/Math.max(a[1].d,1e-12)};
   }
   return {rank,rows,people:people.length,trainingRows:rows.length};
 }
 // Candidate detection is annotation-blind and never bridges an invalid run.
 const policies={short:{width:25,maxIdle:50,minLength:250,occupancy:.35},fine:{width:25,maxIdle:125,minLength:250,occupancy:.35},dense:{width:25,maxIdle:100,minLength:350,occupancy:.55}};
 function predictions(s,policy,model){
   return s.runs.flatMap((run,runIndex)=>continuous.motionSegments(run.rows,policy).map(x=>{
     const raw=run.rows.slice(x.start,x.end);
     return {runIndex,start_ms:run.start_ms+x.start*ROW,end_ms:run.start_ms+x.end*ROW,raw,rank:model.rank(feature(raw))};
   }));
 }
 function fullyAnnotated(p,annotations){
   let at=p.start_ms;
   for(const a of annotations){
     if(a.end_ms<=at)continue;
     if(a.start_ms>at)return false;
     at=Math.max(at,a.end_ms);if(at>=p.end_ms)return true;
   }
   return false;
 }
 function paired(s,p,targets){
   const truth=s.annotations.filter(a=>targets.includes(a.label));
   const toRange=x=>({start:x.start_ms,end:x.end_ms});
   const matches=continuous.match(p.map(toRange),truth.map(toRange)),map=new Map(matches.map(x=>[x.i,truth[x.j]]));
   return {truth,rows:p.map((x,i)=>{
     const t=map.get(i)??null,run=s.runs[x.runIndex];
     const completeTruth=!!(t&&run&&completeRows(t,run));
     const negativeOnly=!t&&fullyAnnotated(x,s.annotations.filter(a=>NEGATIVE.includes(a.label)));
     return {...x,truth:t,completeTruth,negativeOnly,scored:!!t||fullyAnnotated(x,s.annotations)};
   }),matches};
 }
 function collect(sessions,policy,model,targets){return sessions.map(s=>({person:s.person,...paired(s,predictions(s,policy,model),targets)}));}
 function geometry(collected){
   let expected=0,matched=0,scored=0,unscored=0;
   for(const s of collected){expected+=s.truth.length;matched+=s.matches.length;scored+=s.rows.filter(r=>r.scored).length;unscored+=s.rows.filter(r=>!r.scored).length;}
   return {expected,matched,scoredPredictions:scored,unscoredPredictions:unscored,falseSegments:scored-matched,missed:expected-matched,f1:2*matched/(expected+scored||1)};
 }
 function fitGates(collected,targets){
   const rows=collected.flatMap(s=>s.rows.filter(r=>r.scored).map(r=>({...r,person:s.person})));
   const gates={};
   for(const label of targets){
     const a=rows.filter(r=>r.rank?.label===label&&r.rank.margin>0),good=a.filter(r=>r.truth?.label===label&&r.completeTruth),bad=a.filter(r=>r.truth?.label!==label||!r.completeTruth);
     let best=null;
     for(const d of [...new Set(good.map(r=>r.rank.d))]){
       const floor=Math.max(0,...bad.filter(r=>r.rank.d<=d).map(r=>r.rank.margin)),ok=good.filter(r=>r.rank.d<=d&&r.rank.margin>floor),people=new Set(ok.map(r=>r.person)).size;
       if(ok.length<3||people<3)continue;
       const g={d,margin:Math.min(...ok.map(r=>r.rank.margin)),support:ok.length,people};
       if(!best||g.support>best.support||g.support===best.support&&g.d<best.d)best=g;
     }
     if(best)gates[label]=best;
   }
   return gates;
 }
 function name(p,gates){const r=p.rank,g=r&&gates[r.label];return g&&r.margin>0&&r.d<=g.d&&r.margin>=g.margin?r.label:null;}
 const arms=["strict","relaxed"];
 function countEvidence(raw){
   const c=cycles.eventEvidence(raw);
   return by(arms,k=>c[k]?.events??null);
 }
 function trainCounters(model,targets){
   return by(targets,l=>{
     const rs=model.rows.filter(r=>r.label===l&&r.raw);
     const a=rs.map(r=>({...r,c:countEvidence(r.raw)}));
     const ranked=arms.map(key=>({key,people:new Set(a.filter(r=>r.c[key]).map(r=>r.person)).size,
       loss:mean([...new Set(a.map(r=>r.person))].map(p=>mean(a.filter(r=>r.person===p).map(r=>r.c[key]?Math.abs(r.c[key].length-r.reps):5))))})).filter(r=>r.people>=3).sort((a,b)=>a.loss-b.loss||arms.indexOf(a.key)-arms.indexOf(b.key));
     return ranked[0]??null;
   });
 }
 function qualifyCounts(collected,gates,trained,targets){
   const rows=collected.flatMap(s=>s.rows.filter(r=>r.scored).map(r=>({...r,person:s.person,label:name(r,gates)})));
   return by(targets,l=>{
     const p=trained[l];if(!p)return {passed:false,support:0,people:0,wrong:0,misses:0,key:null};
     const a=rows.filter(r=>r.label===l).map(r=>({...r,c:countEvidence(r.raw)[p.key]})).filter(r=>r.c);
     const ok=a.filter(r=>r.truth?.label===l&&r.completeTruth),people=new Set(ok.map(r=>r.person)).size,wrong=a.filter(r=>r.truth?.label!==l).length,incomplete=a.filter(r=>r.truth?.label===l&&!r.completeTruth).length,misses=ok.filter(r=>Math.abs(r.c.length-r.truth.reps)>1).length;
     return {key:p.key,support:ok.length,people,wrong,incomplete,misses,passed:ok.length>=3&&people>=3&&!wrong&&!incomplete&&!misses};
   });
 }
 // Rep completion alignment is monotonic, one-to-one and fixed tolerance.
 // Sensor cycle end is a candidate completion time, not an anatomical event.
 function matchEvents(predicted,truth,tolerance=TOL){
   if(!Array.isArray(predicted)||!Array.isArray(truth)||!Number.isFinite(tolerance)||tolerance<0||[predicted,truth].some(a=>a.some((x,i)=>!Number.isFinite(x)||i&&x<=a[i-1])))throw Error("event order");
   let i=0,j=0,matched=0,error=0;
   while(i<predicted.length&&j<truth.length){
     const d=predicted[i]-truth[j];
     if(d< -tolerance)i++;else if(d>tolerance)j++;else{matched++;error+=Math.abs(d);i++;j++;}
   }
   return {matched,predicted:predicted.length,truth:truth.length,absoluteErrorMs:error};
 }
 function score(collected,gates,counts){
   const g=geometry(collected);
   const m={...g,named:0,correctNames:0,wrongOrUnmatchedNames:0,unscoredNames:0,qualifiedCounts:0,exact:0,withinOne:0,wrongOrUnmatchedCounts:0,
     annotatedRepEvents:0,matchedRepEvents:0,predictedRepEventsOnCorrectName:0,eventTimingAbsoluteErrorMs:0,negativeNamedSegments:0,countsOnIncompleteTruth:0};
   for(const s of collected){
     m.annotatedRepEvents+=s.truth.reduce((n,t)=>n+(t.rep_events_ms?.length??0),0);
     for(const p of s.rows){
       const l=name(p,gates);if(l===null)continue;
       if(!p.scored){m.unscoredNames++;continue;}
       m.named++;const ok=p.truth?.label===l;
       if(ok)m.correctNames++;else{m.wrongOrUnmatchedNames++;if(p.negativeOnly)m.negativeNamedSegments++;}
       const gate=counts[l],e=gate?.passed?countEvidence(p.raw)[gate.key]:null;
       if(!e)continue;
       if(!ok){m.wrongOrUnmatchedCounts++;continue;}
       if(!p.completeTruth){m.countsOnIncompleteTruth++;continue;}
       m.qualifiedCounts++;m.exact+=Number(e.length===p.truth.reps);m.withinOne+=Number(Math.abs(e.length-p.truth.reps)<=1);
       if(Array.isArray(p.truth.rep_events_ms)){
         const z=matchEvents(e.map(x=>p.start_ms+x.end*ROW),p.truth.rep_events_ms);
         m.matchedRepEvents+=z.matched;m.predictedRepEventsOnCorrectName+=z.predicted;m.eventTimingAbsoluteErrorMs+=z.absoluteErrorMs;
       }
     }
   }
   return {...m,eventToleranceMs:TOL,eventRecall:m.annotatedRepEvents?m.matchedRepEvents/m.annotatedRepEvents:null,eventPrecisionOnCorrectName:m.predictedRepEventsOnCorrectName?m.matchedRepEvents/m.predictedRepEventsOnCorrectName:null,meanMatchedEventErrorMs:m.matchedRepEvents?m.eventTimingAbsoluteErrorMs/m.matchedRepEvents:null};
 }
 function evaluate(sessions,targets){
   const readiness=ready(sessions,targets);
   if(!readiness.ready)return {productionEligible:false,modelFitted:false,readiness,reason:"insufficient independently labelled native coverage"};
   const groups=by(SPLITS,k=>sessions.filter(s=>s.split===k)),model=train(groups.training,targets);
   const trainGeometry=by(Object.keys(policies),k=>geometry(collect(groups.training,policies[k],model,targets)));
   const cal=by(Object.keys(policies),k=>collect(groups.calibration,policies[k],model,targets)),calGeometry=by(Object.keys(policies),k=>geometry(cal[k])),base=calGeometry.fine;
   const eligible=Object.keys(policies).filter(k=>calGeometry[k].matched>=base.matched&&calGeometry[k].falseSegments<=base.falseSegments);
   const selected=eligible.sort((a,b)=>trainGeometry[b].f1-trainGeometry[a].f1||trainGeometry[b].matched-trainGeometry[a].matched||a.localeCompare(b))[0]??"fine";
   const gates=fitGates(cal[selected],targets),trained=trainCounters(model,targets),counts=qualifyCounts(cal[selected],gates,trained,targets);
   // Test scoring starts only after boundaries, names and counts are frozen.
   const heldout=collect(groups.test,policies[selected],model,targets);
   return {productionEligible:false,modelFitted:true,readiness,training:{people:model.people,rows:model.trainingRows},selection:{policy:selected,trainGeometry,calGeometry,eligible,nameGates:gates,trainedCounters:trained,countGates:counts},
     calibration:score(cal[selected],gates,counts),test:score(heldout,gates,counts)};
 }
 return {validateManifest,capture,completeRows,annotationRows,ready,fullyAnnotated,paired,matchEvents,evaluate};
}
const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
const native=require("./research_activity_native_domain_v300.cjs"),features=require("./research_activity_orientation_features_v243.cjs"),continuous=require("./research_activity_continuous_v264.cjs"),cycles=require("./research_activity_events_v276.cjs");
const digest=b=>crypto.createHash("sha256").update(Buffer.from(b)).digest("hex");
const api=research(native,features,continuous,cycles,digest);
function loadPrivate(file){
 const m=api.validateManifest(JSON.parse(fs.readFileSync(file,"utf8"))),root=fs.realpathSync(path.dirname(path.resolve(file))),seen=new Set(),sessions=[];
 for(const c of m.captures){
   const p=fs.realpathSync(path.resolve(root,c.capture)),relative=path.relative(root,p);
   if(!relative||relative===".."||relative.startsWith(".."+path.sep)||path.isAbsolute(relative))throw Error("capture outside private manifest root");
   const bytes=fs.readFileSync(p);if(digest(bytes)!==c.sha256)throw Error("capture SHA-256 mismatch");
   const records=bytes.toString("utf8").split(/\r?\n/).filter(x=>x.trim()).map(JSON.parse);
   const q=api.capture(records,seen);
   sessions.push({...q,person:c.participant,split:c.split,annotations:c.annotations});
 }
 const acquisition={captures:sessions.length,crcValidFrames:sessions.reduce((n,s)=>n+s.frames,0),qualifiedRows:sessions.reduce((n,s)=>n+s.totalRows,0),
   qualification:sessions.reduce((o,s)=>{for(const [k,v] of Object.entries(s.counts))o[k]=(o[k]??0)+v;return o;},{})};
 return {sessions,targets:m.targets,acquisition};
}
function run(file,qualifyOnly=false){
 const {sessions,targets,acquisition}=loadPrivate(file);
 const result=qualifyOnly?{productionEligible:false,modelFitted:false,readiness:api.ready(sessions,targets)}:api.evaluate(sessions,targets);
 return {scope:"Private native WHOOP MG strength research; no public fitted weights, no persistence; independent annotation provenance declared by author",acquisition,...result};
}
module.exports={...api,run,loadPrivate,createResearch:research};
if(require.main===module){
 const [file,mode]=process.argv.slice(2);
 if(!file||![undefined,"--qualify-only"].includes(mode)||process.argv.length>4)throw Error("usage: node tools/research_activity_native_strength_v306.cjs PRIVATE_MANIFEST.json [--qualify-only]");
 console.log(JSON.stringify(run(file,mode==="--qualify-only"),null,2));
}
