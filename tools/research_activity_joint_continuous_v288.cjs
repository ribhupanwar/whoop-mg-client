"use strict";
// V283-V288 research only. No final cohort access.
function research(v29,v24,v33,v37,fusion,decoder,v264,base,v17,v16,v19,v240){
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length,by=(ks,f)=>Object.fromEntries(ks.map(k=>[k,f(k)]));
 const TRAIN=[3,4,5,8,9,10],CAL=[11,12,13,14,15],DEV=[16,17,18,19,20],LABELS=Array.from({length:15},(_,i)=>i);
 const modes=["neighbors","centroid","agreement","vote"],keys=["fixed","relative","cadence","adaptive","consensus","consensusPlus"];
 const valid=a=>Array.isArray(a)&&a.length>0&&a.every(Number.isFinite);
 const cohort=(a,ids)=>{if(a.length!==ids.length||new Set(a.map(s=>s.id)).size!==ids.length||a.some(s=>!ids.includes(s.id)))throw Error("cohort mismatch");};
 function splitEvent(e,windows,p,arm){
   if(arm==="original")return [e];
   const ws=windows.filter(w=>w.block===e.block&&w.start>=e.start&&w.end<=e.end);
   if(ws.length<5||ws.some((w,i)=>i&&w.start!==ws[i-1].end+1))return [e];
   const strong=w=>w.agree>=0&&w.agree<15&&Math.min(w.work14,w.work15)>=.75?w.agree:null,proposals=[];
   for(let i=2;i+2<ws.length;i++){
     const a=strong(ws[i-2]);if(a===null||strong(ws[i-1])!==a||ws[i].work>=p.exit)continue;
     let j=i;while(j<ws.length&&ws[j].work<p.exit)j++;
     if(j+1>=ws.length||j-i>2)continue;
     const b=strong(ws[j]);if(b===null||strong(ws[j+1])!==b)continue;
     if(a!==b||arm==="pause"&&j-i>=2)proposals.push({i,j});
   }
   if(proposals.length!==1)return [e];
   const {i,j}=proposals[0];
   return [{...e,end:ws[i].start-1,endT:ws[i].startT,endConfirmT:ws[j+1].endT},{...e,start:ws[j].start,startT:ws[j].startT,confirmT:ws[j+1].endT}];
 }
 const arms=["original","transition","pause"];
 function events(s,p,arm){
   const windows=fusion.withWork([s],p.mix)[0].windows,d=decoder.decodeSets(windows,p),a=d.events.flatMap(e=>splitEvent(e,windows,p,arm));
   if(a.some((e,i)=>e.start>e.end||i&&e.start<=a[i-1].end))throw Error("split overlap");
   const truth=s.truth.map((t,i)=>({...t,index:i,end:t.end+1})).filter(t=>t.block===t.endBlock),pairs=v264.match(a.map(t=>({...t,end:t.end+1})),truth);
   return {windows,a,truth,pairs,map:new Map(pairs.map(q=>[q.i,truth[q.j]])),censored:d.censored.length};
 }
 function geom(sessions,p,arm){
   let expected=0,predicted=0,matched=0,censored=0,falseRest=0;
   for(const s of sessions){const d=events(s,p,arm);expected+=d.truth.length;predicted+=d.a.length;matched+=d.pairs.length;censored+=d.censored;falseRest+=d.windows.filter(w=>w.y===15&&w.work>=p.enter).length;}
   return {expected,predicted,matched,censored,falseSets:predicted-matched,missed:expected-matched,falseRest,f1:2*matched/(expected+predicted||1)};
 }
 function selectSplit(cal,p){
   const metrics=by(arms,k=>geom(cal,p,k)),b=metrics.original,eligible=arms.filter(k=>metrics[k].matched>=b.matched&&metrics[k].falseSets<=b.falseSets&&metrics[k].falseRest<=b.falseRest);
   return {selected:eligible.sort((a,b)=>metrics[b].f1-metrics[a].f1||metrics[b].matched-metrics[a].matched||arms.indexOf(a)-arms.indexOf(b))[0],eligible,metrics};
 }
 function fitBank(training){
   if(training.some(r=>!TRAIN.includes(r.id)||!LABELS.includes(r.label)||!valid(r.v)))throw Error("training provenance");
   const labels=LABELS.filter(l=>new Set(training.filter(r=>r.label===l).map(r=>r.id)).size>=3),rows=training.filter(r=>labels.includes(r.label));
   if(labels.length<2)return {labels,rank:()=>null};
   const n=rows[0].v.length;if(rows.some(r=>r.v.length!==n))throw Error("feature width");
   const people=[...new Set(rows.map(r=>r.id))].map(id=>rows.filter(r=>r.id===id));
   const center=Array.from({length:n},(_,j)=>mean(people.map(rs=>mean(rs.map(r=>r.v[j]))))),scale=center.map((x,j)=>Math.max(.01,Math.sqrt(mean(people.map(rs=>mean(rs.map(r=>(r.v[j]-x)**2)))))));
   const norm=v=>v.map((x,j)=>(x-center[j])/scale[j]),bank=rows.map(r=>({...r,z:norm(r.v)}));
   const groups=by(labels,l=>[...new Set(bank.filter(r=>r.label===l).map(r=>r.id))].map(p=>bank.filter(r=>r.label===l&&r.id===p)));
   const centroids=by(labels,l=>Array.from({length:n},(_,j)=>mean(groups[l].map(rs=>mean(rs.map(r=>r.z[j]))))));
   function rank(v,mode){if(!valid(v)||v.length!==n)return null;const z=norm(v),d=a=>mean(a.map((x,j)=>(x-z[j])**2));
     const a=labels.map(label=>({label,d:mode==="centroid"?d(centroids[label]):mean(groups[label].map(rs=>Math.min(...rs.map(r=>d(r.z)))).sort((a,b)=>a-b).slice(0,3))})).sort((a,b)=>a.d-b.d||a.label-b.label);
     return {label:a[0].label,d:a[0].d,margin:(a[1].d-a[0].d)/Math.max(1e-12,a[1].d)};}
   return {labels,rank};
 }
 function proposals(w,e,p,bank){
   const v=v29.describeTemporal(w,e),a=bank.rank(v,"neighbors"),b=bank.rank(v,"centroid");
   const ws=w.filter(x=>x.block===e.block&&x.start>=e.start&&x.end<=e.end&&x.work>=p.exit);
   const ballots=ws.filter(x=>x.agree>=0&&x.agree<15&&Math.min(x.work14,x.work15)>=.65);
   const r=LABELS.map(label=>({label,n:ballots.filter(x=>x.agree===label).length})).sort((a,b)=>b.n-a.n||a.label-b.label);
   const vote=r[0].n>=2&&r[0].n>r[1].n&&r[0].n/ws.length>=.5?{label:r[0].label,d:1-r[0].n/ws.length,margin:(r[0].n-r[1].n)/ws.length}:null;
   return {neighbors:a,centroid:b,agreement:a&&b&&a.label===b.label?{label:a.label,d:Math.max(a.d,b.d),margin:Math.min(a.margin,b.margin)}:null,vote};
 }
 function priorName(w,e,p,prepared){
   const label=v24.setName(w,e,prepared.labeler,p.exit),a=v33.composeName(w,e,label,prepared.models.temporal,prepared.models.cycle,false).label;
   return a!==null?a:v29.predict({baseline:null,v:v37.combineDescriptors(v33.describeCycle(w,e),v37.describeCycle(w,e))},prepared.models.cycle);
 }
 function fitNames(rows){
   if(rows.some(r=>!CAL.includes(r.id)))throw Error("calibration provenance");
   const rules={};
   for(const label of LABELS){let best=null;
     for(const mode of modes){const a=rows.filter(r=>r.baseline===null&&r.proposals[mode]?.label===label&&r.proposals[mode].margin>0),good=a.filter(r=>r.truth===label),bad=a.filter(r=>r.truth!==label);
       for(const d of [...new Set(good.map(r=>r.proposals[mode].d))]){
         const floor=Math.max(0,...bad.filter(r=>r.proposals[mode].d<=d).map(r=>r.proposals[mode].margin)),ok=good.filter(r=>r.proposals[mode].d<=d&&r.proposals[mode].margin>floor),people=new Set(ok.map(r=>r.id)).size;
         if(ok.length<3||people<2)continue;
         const g={mode,d,margin:Math.min(...ok.map(r=>r.proposals[mode].margin)),support:ok.length,people};
         if(!best||g.support>best.support||g.support===best.support&&g.people>best.people)best=g;
       }}if(best)rules[label]=best;
   }
   for(const r of rows)if(r.baseline===null&&applyName(r,rules)!==null&&applyName(r,rules)!==r.truth)throw Error("false calibration rescue");
   return rules;
 }
 function applyName(r,rules){if(r.baseline!==null)return r.baseline;
   const a=Object.entries(rules).filter(([k,g])=>{const p=r.proposals[g.mode];return p&&p.label===Number(k)&&p.d<=g.d&&p.margin>=g.margin&&p.margin>0;});
   return a.length===1?Number(a[0][0]):null;}
 function evidence(sessions,p,arm,bank,prepared,rawById,ann){
   return sessions.map(s=>{const d=events(s,p,arm),links=new Map((ann.get(s.id)??[]).map(x=>[x.index,x.reps])),raw=rawById.get(s.id);if(!raw||raw.length!==s.stats.samples)throw Error("raw alignment");
     return {id:s.id,expected:d.truth.length,predicted:d.a.length,matched:d.pairs.length,annotated:d.truth.filter(t=>links.has(t.index)).length,rows:d.a.map((e,i)=>{const t=d.map.get(i);return {id:s.id,e,raw,baseline:priorName(d.windows,e,p,prepared),truth:t?.label??null,reps:t?links.get(t.index)??null:null,proposals:proposals(d.windows,e,p,bank)};})};});
 }
 function countCandidates(raw,e,label){
   const out=by(keys,()=>null);
   if(!base.LABELS.includes(label)||!e||e.start<0||e.end>=raw.length||e.end-e.start<29)return out;
   const lines=raw.slice(e.start,e.end+1);let prev=null;
   for(const line of lines){const t=Number(line.split(",")[1]);if(!Number.isSafeInteger(t)||prev!==null&&(t<prev||t-prev>1000))return out;prev=t;}
   const p=base.parseSegment(lines.join("\n"));if(p.blocks.length!==1)return out;
   const q=v17.P[label],f=base.count(p.blocks,q.fixed),r=v16.relativeCycles(p.blocks,q.relative).n,d=v19.independentCadence(p.blocks)?.count??null,a=v240.adaptive(p.blocks).count;
   const positive=n=>Number.isSafeInteger(n)&&n>=3?n:null,vs=[f,r,d,a].map(positive).filter(n=>n!==null).sort((a,b)=>a-b);
   const consensus=vs.length>=3&&vs.at(-1)-vs[0]<=1?vs[vs.length>>1]:null;
   return {fixed:positive(f),relative:positive(r),cadence:positive(d),adaptive:positive(a),consensus,consensusPlus:consensus===null?null:consensus+1};
 }
 function withCounts(rows,rules){return rows.map(r=>{const label=applyName(r,rules);return {...r,label,old:v24.countSet(r.raw,r.e,label).count,candidates:countCandidates(r.raw,r.e,label)};});}
 function calibrateCounts(rows,mode){
   if(rows.some(r=>!CAL.includes(r.id)))throw Error("count calibration provenance");
   return by(base.LABELS,label=>{
     const all=rows.filter(r=>r.label===label&&r.old===null),known=all.filter(r=>r.truth===label&&r.reps!==null);
     const arms=keys.map(key=>{const a=known.filter(r=>Number.isSafeInteger(r.candidates[key]));return {key,returned:a.length,people:new Set(a.map(r=>r.id)).size,errors:a.filter(r=>Math.abs(r.candidates[key]-r.reps)>1).length,wrong:all.filter(r=>r.truth!==label&&Number.isSafeInteger(r.candidates[key])).length,exact:a.filter(r=>r.candidates[key]===r.reps).length};});
     const eligible=arms.filter(a=>a.returned>=3&&a.people>=3&&!a.errors&&!a.wrong).sort((a,b)=>b.returned-a.returned||b.exact-a.exact||keys.indexOf(a.key)-keys.indexOf(b.key));
     return {mode,eligible:eligible[0]??null,annotated:known.length,arms};
   });
 }
 function count(r,p){return r.label===null?null:r.old??(p[r.label]?.eligible?r.candidates[p[r.label].eligible.key]:null);}
 function joint(sessions,rules,policies){
   const m={expected:0,predicted:0,matched:0,correct:0,wrong:0,named:0,annotated:0,matchedAnnotated:0,correctAnnotated:0,qualified:0,exact:0,withinOne:0,wrongOrUnmatchedCount:0};
   for(const s of sessions){for(const k of ["expected","predicted","matched","annotated"])m[k]+=s[k];
     for(const r of withCounts(s.rows,rules)){const ok=r.label!==null&&r.label===r.truth,n=count(r,policies);
       if(r.label!==null){m.named++;if(ok)m.correct++;else m.wrong++;}if(n!==null&&!ok)m.wrongOrUnmatchedCount++;
       if(r.reps===null)continue;m.matchedAnnotated++;if(!ok)continue;m.correctAnnotated++;
       if(n!==null){m.qualified++;m.exact+=Number(n===r.reps);m.withinOne+=Number(Math.abs(n-r.reps)<=1);}
     }}return m;
 }
 function oracleRows(sessions,rawById,annotations){return sessions.flatMap(s=>(annotations.get(s.id)??[]).map(a=>{const e=s.truth[a.index],raw=rawById.get(s.id);return {id:s.id,label:e.label,truth:e.label,reps:a.reps,old:v24.countSet(raw,e,e.label).count,candidates:countCandidates(raw,e,e.label)};}));}
 function oracleMetrics(rows,p){const a=rows.map(r=>({...r,combined:count(r,p)}));return by(["old","combined"],k=>({eligible:a.length,qualified:a.filter(r=>r[k]!==null).length,exact:a.filter(r=>r[k]!==null&&r[k]===r.reps).length,withinOne:a.filter(r=>r[k]!==null&&Math.abs(r[k]-r.reps)<=1).length}));}
 function evaluate(p,prepared,policy,calRaw,calAnnotations){
   cohort(p.extra,CAL);cohort(p.dev,DEV);const train=p.original.filter(s=>TRAIN.includes(s.id));cohort(train,TRAIN);
   const training=train.flatMap(s=>s.truth.filter(t=>t.block===t.endBlock&&LABELS.includes(t.label)).map(t=>({id:s.id,label:t.label,v:v29.describeTemporal(s.windows,t)})).filter(r=>r.v!==null)),bank=fitBank(training);
   const cal=fusion.scores(p.extra,prepared.model,prepared.threshold),split=selectSplit(cal,policy);
   const ce=evidence(cal,policy,split.selected,bank,prepared,calRaw,calAnnotations),names=fitNames(ce.flatMap(s=>s.rows));
   const cp=calibrateCounts(withCounts(ce.flatMap(s=>s.rows),names),"inferred"),oc=oracleRows(p.extra,calRaw,calAnnotations),op=calibrateCounts(oc,"oracle");
   const dev=fusion.scores(p.dev,prepared.model,prepared.threshold),baseline=evidence(dev,policy,"original",bank,prepared,p.rawById,p.annotations),selected=evidence(dev,policy,split.selected,bank,prepared,p.rawById,p.annotations),od=oracleRows(p.dev,p.rawById,p.annotations);
   return {productionEligible:false,training:{people:TRAIN.length,sets:training.length,classes:bank.labels},split:{...split,development:by(arms,k=>geom(dev,policy,k))},nameRules:names,countPolicy:cp,oraclePolicy:op,
    calibration:{baseline:joint(ce,{},{}),names:joint(ce,names,{}),combined:joint(ce,names,cp),oracle:oracleMetrics(oc,op)},
    development:{baseline:joint(baseline,{},{}),split:joint(selected,{},{}),names:joint(selected,names,{}),combined:joint(selected,names,cp),oracle:oracleMetrics(od,op)},countAnnotations:{calibration:oc.length,development:od.length}};
 }
 return {splitEvent,fitBank,fitNames,applyName,calibrateCounts,count,evaluate};
}
const v40=require("./benchmark_activity_gym_variable_cycle_v40.cjs"),v29=require("./benchmark_activity_gym_set_names_v29.cjs"),v24=require("./benchmark_activity_gym_end_to_end_v24.cjs"),v33=require("./activity_gym_cycle_names_v33.cjs"),v37=require("./activity_gym_variable_cycle_v37.cjs"),fusion=require("./benchmark_activity_gym_v17.cjs"),decoder=require("./activity_gym_set_decoder.cjs"),v264=require("./research_activity_continuous_v264.cjs"),base=require("./benchmark_activity_gym_reps.cjs"),v17=require("./benchmark_activity_gym_reps_v17.cjs"),v16=require("./benchmark_activity_gym_reps_v16.cjs"),v19=require("./benchmark_activity_gym_v19.cjs"),v240=require("./research_activity_rep_consensus_v240.cjs"),v282=require("./research_activity_ulift_consolidation_v282.cjs");
const api=research(v29,v24,v33,v37,fusion,decoder,v264,base,v17,v16,v19,v240);
async function run(root,previous){
 const fs=require("node:fs"),path=require("node:path"),assert=require("node:assert/strict");
 const {prepare,verifyBlob}=require("./prepare_activity_gym_v40_data.cjs");
 const manifest=require("./activity_gym_ulift_manifest.json"),entries=require("./benchmark_activity_gym_pilot.cjs").entries;
 const selected=require("./benchmark_activity_gym_fresh.cjs").selectFresh(manifest,entries).filter(s=>s.id>=11&&s.id<=15);
 const plan=v17.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json")).filter(s=>s.id>=11&&s.id<=15);
 assert.equal(selected.length,5);assert.equal(plan.length,15);
 const files=plan.flatMap(s=>{const f=selected.find(x=>x.id===s.id);if(!f||!s.csv.startsWith(f.path.replace(/_whole\.csv$/,"_segment")))throw Error("annotation session mismatch");return [{id:s.id,path:s.csv,sha:s.csvSha},{id:s.id,path:s.info,sha:s.infoSha}];});
 assert.equal(new Set(files.map(f=>f.path)).size,30);
 const downloaded=await prepare(root,files,true,fetch,"raw");assert.equal(downloaded.verifiedInputBlobs,30);
 const p=v40.loadInputs(root),calRaw=new Map(),calAnnotations=new Map();
 for(const f of selected)calRaw.set(f.id,v24.sampleRows(verifyBlob(f,fs.readFileSync(path.join(root,f.path))).toString("utf8")));
 for(const s of plan){const read=n=>verifyBlob(files.find(f=>f.path===n),fs.readFileSync(path.join(root,n))).toString("utf8");
   const reps=base.parseInfo(read(s.info),s.csv.split("/")[0],s.label),link=v24.linkAnnotation(calRaw.get(s.id),p.extra.find(x=>x.id===s.id).truth,read(s.csv),s.label,reps);
   if(link){if(!calAnnotations.has(s.id))calAnnotations.set(s.id,[]);calAnnotations.get(s.id).push(link);}
 }
 const prepared=v40.prepare(p.original,p.extra,p.dev,p.rawById,p.annotations),cal=fusion.scores(p.extra,prepared.model,prepared.threshold),selection=v282.choose(cal,prepared.policy);
 assert.deepEqual(selection.selected.policy,previous.selection.selected.policy);assert.equal(previous.matchedV276,true);assert.equal(previous.productionEligible,false);
 const result=api.evaluate(p,prepared,selection.selected.policy,calRaw,calAnnotations);
 assert.deepEqual(result.development.baseline,previous.joint.selected);
 return {scope:"Natural uLift development 16-20, calibration 11-15; full 15-class naming, strict IoU 0.5, inferred vs oracle counter calibration; no final or MG",matchedV282:true,verifiedBlobs:p.verifiedInputBlobs+downloaded.verifiedInputBlobs,calibrationAnnotationBlobs:30,policy:selection.selected.policy,...result};
}
module.exports={...api,run};
if(require.main===module){const [root,previous]=process.argv.slice(2);if(!root||!previous||process.argv.length!==4)throw Error("ULIFT_ROOT V282_JSON");run(root,JSON.parse(require("node:fs").readFileSync(previous,"utf8"))).then(r=>console.log(JSON.stringify(r,null,2))).catch(e=>{console.error(e.stack);process.exitCode=1;});}
