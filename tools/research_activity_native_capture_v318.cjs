"use strict";
// V313-V318 private capture preparation and one-person research pilot.
function pilotAPI(base,prior,trajectory,continuous,cycles){
 const SPLITS=["training","calibration","test"],NEG=["rest","walking","other"],ROW=20;
 const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)])),mean=a=>a.reduce((n,x)=>n+x,0)/a.length;
 const strictPolicy={width:25,maxIdle:125,minLength:250,occupancy:.35};
 function manifest(m){
   if(!m||!["cross-person","personal"].includes(m.study_mode)||!Array.isArray(m.captures)||!m.captures.length)throw Error("study mode or captures");
   if(m.study_mode==="cross-person"){base.validateManifest(m);return m;}
   // Validate all data fields without pretending that recording IDs are
   // participant identities. Personal mode has its own separate split rules.
   base.validateManifest({...m,captures:m.captures.map(c=>({...c,split:"training"}))});
   if(new Set(m.captures.map(c=>c.participant)).size!==1)throw Error("personal mode requires exactly one participant");
   let last=-1,order=0;
   for(const c of m.captures){
     const i=SPLITS.indexOf(c.split);
     if(i<0||i<last||!Number.isSafeInteger(c.session_order)||c.session_order<=order)throw Error("personal recording order/split");
     last=i;order=c.session_order;
   }
   return m;
 }
 function annotationCoverage(s){
   const out={sets:0,fullyQualifiedSets:0,eventAnnotatedSets:0,events:0,negativeSeconds:by(NEG,()=>0),outsideCapture:0};
   for(const a of s.annotations){
     if(!s.originPresent||a.end_ms>s.captureEndMs){out.outsideCapture++;continue;}
     if(NEG.includes(a.label)){
       for(const r of s.runs)out.negativeSeconds[a.label]+=Math.max(0,Math.min(r.end_ms,a.end_ms)-Math.max(r.start_ms,a.start_ms))/1000;
     }else{
       out.sets++;
       if(base.annotationRows(s,a)){
         out.fullyQualifiedSets++;if(Array.isArray(a.rep_events_ms)){out.eventAnnotatedSets++;out.events+=a.rep_events_ms.length;}
       }
     }
   }
   return out;
 }
 function readiness(sessions,targets){
   const metrics=by(SPLITS,split=>{
     const ss=sessions.filter(s=>s.split===split);
     return {recordings:ss.length,participants:new Set(ss.map(s=>s.person)).size,
       labels:by(targets,label=>{
         const a=ss.flatMap(s=>s.annotations.filter(t=>t.label===label&&Array.isArray(t.rep_events_ms)&&base.annotationRows(s,t)).map(t=>({session:s.session,truth:t})));
         return {sets:a.length,recordings:new Set(a.map(r=>r.session)).size};
       }),negatives:by(NEG,label=>{
         const a=ss.map(s=>annotationCoverage(s).negativeSeconds[label]);return {seconds:a.reduce((n,x)=>n+x,0),recordings:a.filter(x=>x>0).length};
       })};
   }),missing=[];
   for(const split of SPLITS){
     const m=metrics[split],min=split==="test"?2:3;
     if(m.recordings<min)missing.push({split,needRecordings:min,have:m.recordings});
     for(const l of targets)if(m.labels[l].recordings<min)missing.push({split,label:l,needEventAnnotatedRecordings:min,have:m.labels[l].recordings});
     for(const l of NEG)if(m.negatives[l].seconds<30||m.negatives[l].recordings<2)missing.push({split,label:l,needSeconds:30,needRecordings:2,have:m.negatives[l]});
   }
   return {ready:!missing.length,metrics,missing};
 }
 function checkCohort(ss){
   if(!ss.length||new Set(ss.map(s=>s.person)).size!==1||new Set(ss.map(s=>s.session)).size!==ss.length)throw Error("personal cohort identity");
   let last=-1,order=0;
   for(const s of ss){
     const i=SPLITS.indexOf(s.split);
     if(i<last||i<0||!Number.isSafeInteger(s.session)||s.session<=order)throw Error("personal chronology");
     last=i;order=s.session;
   }
 }
 function fit(sessions,targets,describe){
   if(sessions.some(s=>s.split!=="training"))throw Error("fit split");
   const rows=[];
   const add=(s,label,raw,reps=null)=>{
     const v=describe(raw,50)?.invariant;
     if(Array.isArray(v)&&v.length&&v.every(Number.isFinite))rows.push({session:s.session,label,v,raw,reps});
   };
   for(const s of sessions)for(const t of s.annotations){
     if(targets.includes(t.label)){const raw=base.annotationRows(s,t);if(raw)add(s,t.label,raw,t.reps);}
     else for(const r of s.runs){
       const lo=Math.max(0,Math.ceil((t.start_ms-r.start_ms)/ROW)),hi=Math.min(r.rows.length,Math.floor((t.end_ms-r.start_ms)/ROW));
       for(let i=lo;i+250<=hi;i+=250)add(s,t.label,r.rows.slice(i,i+250));
     }
   }
   if(targets.some(l=>new Set(rows.filter(r=>r.label===l).map(r=>r.session)).size<3))return null;
   const labels=[...targets,...NEG].filter(l=>rows.some(r=>r.label===l)),n=rows[0].v.length;
   if(rows.some(r=>r.v.length!==n))throw Error("feature width");
   const groups=[...new Set(rows.map(r=>r.session))].map(id=>rows.filter(r=>r.session===id));
   const mu=Array.from({length:n},(_,j)=>mean(groups.map(g=>mean(g.map(r=>r.v[j]))))),sd=mu.map((m,j)=>Math.max(.03,Math.sqrt(mean(groups.map(g=>mean(g.map(r=>(r.v[j]-m)**2)))))));
   const norm=v=>v.map((x,j)=>(x-mu[j])/sd[j]),bank=rows.map(r=>({...r,z:norm(r.v)}));
   const perClass=by(labels,l=>[...new Set(bank.filter(r=>r.label===l).map(r=>r.session))].map(id=>bank.filter(r=>r.session===id&&r.label===l)));
   function rank(v){
     if(!Array.isArray(v)||v.length!==n||v.some(x=>!Number.isFinite(x)))return null;
     const z=norm(v),dist=a=>mean(a.map((x,j)=>(x-z[j])**2));
     const a=labels.map(label=>({label,d:mean(perClass[label].map(g=>Math.min(...g.map(r=>dist(r.z)))).sort((x,y)=>x-y).slice(0,3))})).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));
     return {...a[0],margin:(a[1].d-a[0].d)/Math.max(a[1].d,1e-12)};
   }
   return {rank,rows};
 }
 function collect(ss,targets,model,describe,segment){
   return ss.map(s=>{
     const p=s.runs.flatMap((run,runIndex)=>segment(run.rows,strictPolicy).map(x=>{
       const raw=run.rows.slice(x.start,x.end);return {runIndex,start_ms:run.start_ms+x.start*ROW,end_ms:run.start_ms+x.end*ROW,raw,rank:model.rank(describe(raw,50)?.invariant)};
     }));
     const r=base.paired(s,p,targets);
     return {...r,session:s.session};
   });
 }
 function gates(cal,targets){
   const rows=cal.flatMap(s=>s.rows.filter(r=>r.scored).map(r=>({...r,session:s.session}))),out={};
   for(const l of targets){
     const a=rows.filter(r=>r.rank?.label===l&&r.rank.margin>0),good=a.filter(r=>r.truth?.label===l&&r.completeTruth),bad=a.filter(r=>r.truth?.label!==l||!r.completeTruth);
     let best=null;
     for(const d of [...new Set(good.map(r=>r.rank.d))]){
       const floor=Math.max(0,...bad.filter(r=>r.rank.d<=d).map(r=>r.rank.margin)),ok=good.filter(r=>r.rank.d<=d&&r.rank.margin>floor),recordings=new Set(ok.map(r=>r.session)).size;
       if(ok.length<3||recordings<3)continue;
       const g={d,margin:Math.min(...ok.map(r=>r.rank.margin)),sets:ok.length,recordings};
       if(!best||g.sets>best.sets||g.sets===best.sets&&g.d<best.d)best=g;
     }
     if(best)out[l]=best;
   }
   return out;
 }
 function name(r,g){const p=r.rank,a=p&&g[p.label];return a&&p.margin>0&&p.d<=a.d&&p.margin>=a.margin?p.label:null;}
 function counters(model,cal,g,targets,evidence){
   const keys=["strict","relaxed"],rows=cal.flatMap(s=>s.rows.filter(r=>r.scored).map(r=>({...r,session:s.session,label:name(r,g)})));
   return by(targets,l=>{
     const a=model.rows.filter(r=>r.label===l).map(r=>({...r,e:evidence(r.raw)}));
     const rank=keys.map(key=>({key,recordings:new Set(a.filter(r=>r.e[key]?.events).map(r=>r.session)).size,loss:mean([...new Set(a.map(r=>r.session))].map(id=>mean(a.filter(r=>r.session===id).map(r=>r.e[key]?.events?Math.abs(r.e[key].events.length-r.reps):5))))})).filter(r=>r.recordings>=3).sort((a,b)=>a.loss-b.loss||keys.indexOf(a.key)-keys.indexOf(b.key));
     const p=rank[0];if(!p)return {passed:false,key:null,recordings:0};
     const q=rows.filter(r=>r.label===l).map(r=>({...r,e:evidence(r.raw)[p.key]?.events})).filter(r=>r.e);
     const ok=q.filter(r=>r.truth?.label===l&&r.completeTruth),wrong=q.length-ok.length,misses=ok.filter(r=>Math.abs(r.e.length-r.truth.reps)>1).length,recordings=new Set(ok.map(r=>r.session)).size;
     return {key:p.key,recordings,sets:ok.length,wrong,misses,passed:ok.length>=3&&recordings>=3&&!wrong&&!misses};
   });
 }
 function score(ss,g,cp,evidence){
   const m={sets:0,matched:0,falseSegments:0,unscoredSegments:0,correctNames:0,wrongNames:0,unscoredNames:0,counts:0,exact:0,withinOne:0,wrongOrIncompleteCounts:0,truthEvents:0,matchedEvents:0,predictedEvents:0,matchedEventErrorMs:0};
   for(const s of ss){
     m.sets+=s.truth.length;m.matched+=s.matches.length;m.falseSegments+=s.rows.filter(r=>r.scored).length-s.matches.length;m.unscoredSegments+=s.rows.filter(r=>!r.scored).length;
     m.truthEvents+=s.truth.reduce((n,t)=>n+(t.rep_events_ms?.length??0),0);
     for(const r of s.rows){
       const l=name(r,g);if(l===null)continue;
       if(!r.scored){m.unscoredNames++;continue;}
       const ok=r.truth?.label===l;
       if(ok)m.correctNames++;else m.wrongNames++;
       const p=cp[l],e=p?.passed?evidence(r.raw)[p.key]?.events:null;
       if(!e)continue;
       if(!ok||!r.completeTruth){m.wrongOrIncompleteCounts++;m.predictedEvents+=e.length;continue;}
       m.counts++;m.exact+=Number(e.length===r.truth.reps);m.withinOne+=Number(Math.abs(e.length-r.truth.reps)<=1);
       if(!Array.isArray(r.truth.rep_events_ms))continue;
       const q=base.matchEvents(e.map(x=>r.start_ms+x.end*ROW),r.truth.rep_events_ms);
       m.matchedEvents+=q.matched;m.predictedEvents+=q.predicted;m.matchedEventErrorMs+=q.absoluteErrorMs;
     }
   }
   return {...m,eventToleranceMs:500,eventRecall:m.truthEvents?m.matchedEvents/m.truthEvents:null,eventPrecision:m.predictedEvents?m.matchedEvents/m.predictedEvents:null};
 }
 function personal(sessions,targets){
   checkCohort(sessions);
   const ready=readiness(sessions,targets);
   if(!ready.ready)return {scope:"one-person pilot, not cross-person validation",participants:1,productionEligible:false,modelFitted:false,readiness:ready};
   const splits=by(SPLITS,k=>sessions.filter(s=>s.split===k));
   const arms={baseline:{describe:prior.describe,segment:continuous.motionSegments,evidence:cycles.eventEvidence},trajectory:{describe:trajectory.describe,segment:trajectory.motionSegments,evidence:trajectory.eventEvidence}};
   const results=by(Object.keys(arms),k=>{
     const {describe,segment,evidence}=arms[k],model=fit(splits.training,targets,describe);
     if(!model)return {modelFitted:false,reason:"insufficient valid training descriptors"};
     const cal=collect(splits.calibration,targets,model,describe,segment),g=gates(cal,targets),cp=counters(model,cal,g,targets,evidence);
     const heldout=collect(splits.test,targets,model,describe,segment);
     return {modelFitted:true,trainingRecordings:splits.training.length,trainingDescriptors:model.rows.length,nameGates:g,countGates:cp,calibration:score(cal,g,cp,evidence),test:score(heldout,g,cp,evidence)};
   });
   return {scope:"one-person chronological recording-disjoint pilot, not cross-person validation",participants:1,productionEligible:false,modelFitted:Object.values(results).every(r=>r.modelFitted),readiness:ready,results};
 }
 return {manifest,annotationCoverage,readiness,personal};
}
const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
const base=require("./research_activity_native_strength_v306.cjs"),native=require("./research_activity_native_domain_v300.cjs"),prior=require("./research_activity_orientation_features_v243.cjs"),trajectory=require("./research_activity_native_trajectory_v312.cjs"),continuous=require("./research_activity_continuous_v264.cjs"),cycles=require("./research_activity_events_v276.cjs");
const api=pilotAPI(base,prior,trajectory,continuous,cycles);
const hash=b=>crypto.createHash("sha256").update(Buffer.from(b)).digest("hex");
function inspect(file,seen=new Set()){
 const b=fs.readFileSync(file),records=b.toString("utf8").split(/\r?\n/).filter(x=>x.trim()).map(JSON.parse),q=base.capture(records,seen);
 // Private clock bounds are used only for chronology and annotation coverage.
 // Never write absolute clock ticks or raw vectors in a report.
 const frames=native.reassemble(records),headers=frames.filter(f=>f.bytes[0]===43&&f.bytes[1]===21).map(f=>native.decode(f.bytes)).filter(x=>x.tick!==undefined);
 const first=headers[0]?.tick??null,last=headers.at(-1)?.tick??null,captureEndMs=first===null?0:(last-first)*1000/32768+1000;
 return {sha256:hash(b),first,last,q:{...q,captureEndMs}};
}
function resolve(root,name){
 const file=fs.realpathSync(path.resolve(root,name)),rel=path.relative(root,file);
 if(!rel||rel===".."||rel.startsWith(".."+path.sep)||path.isAbsolute(rel))throw Error("capture outside manifest root");
 return file;
}
function privateLoad(file){
 const root=fs.realpathSync(path.dirname(path.resolve(file))),m=api.manifest(JSON.parse(fs.readFileSync(file,"utf8"))),seen=new Set(),paths=new Set(),ss=[];let last=null;
 for(const [i,c] of m.captures.entries()){
   const p=resolve(root,c.capture);if(paths.has(p))throw Error("duplicate capture path");paths.add(p);
   const x=inspect(p,seen);if(x.sha256!==c.sha256)throw Error("reviewed capture hash mismatch");
   if(m.study_mode==="personal"){
     if(x.first===null||last!==null&&x.first<last+32768)throw Error("personal capture chronology/overlap");
     last=x.last;
   }
   const s={...x.q,session:c.session_order??i+1,person:c.participant,split:c.split,annotations:c.annotations};
   if(api.annotationCoverage(s).outsideCapture)throw Error("annotation outside observed capture clock");
   ss.push(s);
 }
 return {m,ss};
}
function inventory(file){
 const x=inspect(file),q=x.q;
 return {scope:"private acquisition inventory, no activity labels inferred",sha256:x.sha256,clock:"first_live_r21_header_relative_ms",originPresent:q.originPresent,captureEndMs:q.captureEndMs,qualifiedRows:q.totalRows,qualification:q.counts,
   qualifiedRuns:q.runs.map(r=>({start_ms:r.start_ms,end_ms:r.end_ms,rows:r.rows.length})),annotations:[]};
}
function prepare(file,output){
 const {m,ss}=privateLoad(file),coverage=ss.map(s=>api.annotationCoverage(s));
 // Keep the reviewed manifest local and do not overwrite it or another file.
 // A cross-person result is compatible with V306/V312 directly. A personal
 // result must use this module, never fake participant IDs in V306.
 const a=path.resolve(output),b=path.resolve(file);
 if(path.dirname(a)!==path.dirname(b))throw Error("output must share private manifest directory");
 fs.writeFileSync(a,JSON.stringify(m,null,2)+"\n",{flag:"wx",mode:0o600});
 return {scope:"reviewed private manifest validated; no labels inferred",studyMode:m.study_mode,captures:ss.length,participants:new Set(ss.map(s=>s.person)).size,coverage:coverage.reduce((o,r)=>({sets:o.sets+r.sets,fullyQualifiedSets:o.fullyQualifiedSets+r.fullyQualifiedSets,eventAnnotatedSets:o.eventAnnotatedSets+r.eventAnnotatedSets,events:o.events+r.events}),{sets:0,fullyQualifiedSets:0,eventAnnotatedSets:0,events:0}),ready:m.study_mode==="personal"?api.readiness(ss,m.targets):base.ready(ss,m.targets)};
}
function run(file){
 const {m,ss}=privateLoad(file);
 return m.study_mode==="personal"?api.personal(ss,m.targets):trajectory.compare(ss,m.targets);
}
module.exports={...api,inventory,prepare,run,privateLoad};
if(require.main===module){
 const [mode,file,out]=process.argv.slice(2);
 if(!file||!["inventory","prepare","evaluate"].includes(mode)||mode==="prepare"&&!out||mode!=="prepare"&&out||process.argv.length>5)throw Error("usage: node tools/research_activity_native_capture_v318.cjs inventory CAPTURE.jsonl | prepare REVIEWED.json OUTPUT.json | evaluate MANIFEST.json");
 console.log(JSON.stringify(mode==="inventory"?inventory(file):mode==="prepare"?prepare(file,out):run(file),null,2));
}
