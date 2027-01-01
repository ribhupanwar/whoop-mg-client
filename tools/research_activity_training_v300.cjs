"use strict";
// V289-V296 continuous model consolidation, research only.
function research(v288,v29,v37,v24,fusion,v264,base,v17,v16,v19,v240,assembly){
 const TRAIN=[3,4,5,8,9,10],CAL=[2,7,11,12,13,14,15],DEV=[16,17,18,19,20],LABELS=Array.from({length:15},(_,i)=>i);
 const mean=a=>a.reduce((n,x)=>n+x,0)/a.length,by=(ks,f)=>Object.fromEntries(ks.map(k=>[k,f(k)])),dot=(a,b)=>a.reduce((n,x,j)=>n+x*b[j],0);
 const countKeys=["fixed","relative","cadence","adaptive","vectorRound","vectorFloor","agreement"];
 const nameKeys=["temporal","invariant","agreement","vote14","vote15","voteBoth"];
 function windowsFor(w,e){const a=w.filter(x=>x.block===e.block&&x.start>=e.start&&x.end<=e.end);return a.length>=2&&a.length<=256&&a.every((x,i)=>x.v?.length===75&&Array.from(x.v).every(Number.isFinite)&&(!i||x.start===a[i-1].end+1))?a:[];}
 // V289/V290: participant-balanced augmentation within known training
 // intervals; separate rigid-rotation-invariant gravity/dynamic evidence.
 function invariant(w,e){
   const a=windowsFor(w,e);if(!a.length)return null;
   const x=a.flatMap(w=>Array.from({length:25},(_,i)=>Array.from(w.v.slice(3*i,3*i+3))));
   const mu=[0,1,2].map(j=>mean(x.map(r=>r[j]))),g=Math.hypot(...mu);
   if(g<1e-6)return null;
   const z=x.map(r=>r.map((v,j)=>v-mu[j])),u=mu.map(v=>v/g),vertical=z.map(r=>dot(r,u)),horizontal=z.map((r,i)=>Math.sqrt(Math.max(0,dot(r,r)-vertical[i]**2))),mag=x.map(r=>Math.hypot(...r));
   const out=[g];
   for(const a of [vertical,horizontal,mag]){
     const m=mean(a),q=a.map(x=>x-m),energy=mean(q.map(x=>x*x)),rms=Math.sqrt(energy);
     out.push(m,rms,Math.min(...a),Math.max(...a),Math.sqrt(mean(a.slice(1).map((x,i)=>(x-a[i])**2))));
     for(const lag of [2,5,10,15,20,30,40]){
       let xy=0,xx=0,yy=0;for(let i=lag;i<q.length;i++){xy+=q[i]*q[i-lag];xx+=q[i]**2;yy+=q[i-lag]**2;}
       out.push(xy/Math.sqrt(xx*yy||1));
     }
   }
   for(const lag of [2,5,10,20,40]){
     let xy=0,xx=0,yy=0;for(let i=lag;i<z.length;i++){xy+=dot(z[i],z[i-lag]);xx+=dot(z[i],z[i]);yy+=dot(z[i-lag],z[i-lag]);}out.push(xy/Math.sqrt(xx*yy||1));
   }
   return out.every(Number.isFinite)?out:null;
 }
 function trainingRows(sessions,descriptor){
   return sessions.filter(s=>TRAIN.includes(s.id)).flatMap(s=>s.truth.filter(t=>t.block===t.endBlock&&LABELS.includes(t.label)).flatMap(t=>{
     const ws=windowsFor(s.windows,t);if(!ws.length)return [];
     const variants=[t];
     if(ws.length>=4){variants.push({...t,start:ws[1].start},{...t,end:ws.at(-2).end});}
     return variants.map(e=>({id:s.id,label:t.label,v:descriptor(s.windows,e)})).filter(r=>r.v!==null);
   }));
 }
 function rankVote(w,e,p,key){
   const ws=windowsFor(w,e).filter(w=>w.work>=p.exit),n=ws.length;
   if(n<2)return null;
   const pred=w=>key==="voteBoth"?w.agree:key==="vote14"?w.pred14:w.pred15;
   const ranks=LABELS.map(label=>({label,n:ws.filter(w=>pred(w)===label).length})).sort((a,b)=>b.n-a.n||a.label-b.label);
   const a=ranks[0],b=ranks[1];
   return a.n>=2&&a.n>b.n?{label:a.label,d:1-a.n/n,margin:(a.n-b.n)/n}:null;
 }
 function proposals(w,e,p,models){
   const a=models.temporal.rank(v29.describeTemporal(w,e),"neighbors"),b=models.invariant.rank(invariant(w,e),"neighbors");
   return {temporal:a,invariant:b,agreement:a&&b&&a.label===b.label?{label:a.label,d:Math.max(a.d,b.d),margin:Math.min(a.margin,b.margin)}:null,
     ...by(["vote14","vote15","voteBoth"],k=>rankVote(w,e,p,k))};
 }
 function fitNames(rows){
   if(rows.some(r=>!CAL.includes(r.id)))throw Error("calibration provenance");
   const rules={};
   for(const l of LABELS){
     let best=null;
     for(const key of nameKeys){
       const a=rows.filter(r=>r.label===null&&r.proposals[key]?.label===l&&r.proposals[key].margin>0);
       const good=a.filter(r=>r.truth===l),bad=a.filter(r=>r.truth!==l);
       for(const d of [...new Set(good.map(r=>r.proposals[key].d))]){
         const floor=Math.max(0,...bad.filter(r=>r.proposals[key].d<=d).map(r=>r.proposals[key].margin));
         const ok=good.filter(r=>r.proposals[key].d<=d&&r.proposals[key].margin>floor),people=new Set(ok.map(r=>r.id)).size;
         if(ok.length<3||people<2)continue;
         const g={key,d,margin:Math.min(...ok.map(r=>r.proposals[key].margin)),support:ok.length,people};
         if(!best||g.support>best.support||g.support===best.support&&g.people>best.people)best=g;
       }
     }
     if(best)rules[l]=best;
   }
   for(const r of rows)if(r.label===null&&name(r,rules)!==null&&name(r,rules)!==r.truth)throw Error("wrong calibration rescue");
   return rules;
 }
 function name(r,rules){if(r.label!==null)return r.label;const a=Object.entries(rules).filter(([k,g])=>{const x=r.proposals[g.key];return x&&x.label===Number(k)&&x.d<=g.d&&x.margin>=g.margin&&x.margin>0;});return a.length===1?Number(a[0][0]):null;}
 // V293: vector lag evidence uses only measured accelerometer axes,
 // no magnitude channel counted as independent and no synthetic gyro.
 function vectorPeriod(block){
   const none={vectorRound:null,vectorFloor:null};
   if(!Array.isArray(block)||block.length<40||block.some(r=>!Array.isArray(r)||r.length<3||!r.slice(0,3).every(Number.isFinite)))return none;
   const m=[0,1,2].map(j=>mean(block.map(r=>r[j]))),z=block.map(r=>r.slice(0,3).map((v,j)=>v-m[j])),energy=mean(z.map(r=>dot(r,r)));
   if(energy<.0225)return none;
   const a=[];
   for(let k=3;k<=Math.min(81,Math.floor(z.length/3));k++){
     let xy=0,xx=0,yy=0;for(let i=k;i<z.length;i++){xy+=dot(z[i],z[i-k]);xx+=dot(z[i],z[i]);yy+=dot(z[i-k],z[i-k]);}
     a.push({k,c:xy/Math.sqrt(xx*yy||1)});
   }
   const peaks=a.filter((p,i)=>i>0&&i+1<a.length&&p.c>=.65&&p.c>=a[i-1].c&&p.c>a[i+1].c);
   if(!peaks.length)return none;
   const best=Math.max(...peaks.map(x=>x.c)),p=peaks.find(x=>x.c>=best-.08),n=z.length/p.k;
   return {vectorRound:Math.round(n)>=3?Math.round(n):null,vectorFloor:Math.floor(n)>=3?Math.floor(n):null};
 }
 function candidates(raw,e,l){
   const none=by(countKeys,()=>null);
   if(!base.LABELS.includes(l)||!e||!Number.isSafeInteger(e.start)||!Number.isSafeInteger(e.end)||e.start<0||e.end>=raw.length||e.end-e.start<399)return none;
   const lines=raw.slice(e.start,e.end+1);let prev=null;
   for(const line of lines){const t=Number(line.split(",")[1]);if(!Number.isSafeInteger(t)||prev!==null&&(t<prev||t-prev>1000))return none;prev=t;}
   const q=base.parseSegment(lines.join("\n"));if(q.blocks.length!==1)return none;
   const p=v17.P[l],positive=n=>Number.isSafeInteger(n)&&n>=3?n:null;
   const a={fixed:positive(base.count(q.blocks,p.fixed)),relative:positive(v16.relativeCycles(q.blocks,p.relative).n),cadence:positive(v19.independentCadence(q.blocks)?.count),adaptive:positive(v240.adaptive(q.blocks).count),...vectorPeriod(q.blocks[0])};
   const votes=[a.fixed,a.relative,a.cadence,a.adaptive,a.vectorRound].filter(x=>x!==null).sort((x,y)=>x-y);
   return {...a,agreement:votes.length>=3&&votes.at(-1)-votes[0]<=1?votes[votes.length>>1]:null};
 }
 // V294: select count family on original six training participants only.
 // No new policy is selected using development errors.
 function trainCount(rows){
   if(rows.some(r=>!TRAIN.includes(r.id)))throw Error("count training provenance");
   return by(base.LABELS,l=>{
     const a=rows.filter(r=>r.label===l);
     const ranked=countKeys.map(key=>{
       const ok=a.filter(r=>Number.isSafeInteger(r.candidates[key]));
       return {key,support:ok.length,people:new Set(ok.map(r=>r.id)).size,loss:a.length?mean(a.map(r=>r.candidates[key]===null?5:Math.abs(r.candidates[key]-r.reps))):null};
     }).filter(x=>x.people>=3).sort((a,b)=>a.loss-b.loss||b.support-a.support||countKeys.indexOf(a.key)-countKeys.indexOf(b.key));
     return ranked[0]??null;
   });
 }
 function qualify(rows,trained){
   if(rows.some(r=>!CAL.includes(r.id)))throw Error("count calibration provenance");
   return by(base.LABELS,l=>{
     const model=trained[l];if(!model)return {key:null,passed:false,support:0,people:0,misses:0,wrong:0};
     const eligible=rows.filter(r=>r.label===l&&r.old===null&&Number.isSafeInteger(r.candidates[model.key]));
     const known=eligible.filter(r=>r.truth===l&&r.reps!==null),wrong=eligible.filter(r=>r.truth!==l).length;
     const misses=known.filter(r=>Math.abs(r.candidates[model.key]-r.reps)>1).length,people=new Set(known.map(r=>r.id)).size;
     return {key:model.key,support:known.length,people,misses,wrong,passed:known.length>=3&&people>=3&&!misses&&!wrong};
   });
 }
 function counted(r,policy){const g=policy[r.label];return r.old??(g?.passed?r.candidates[g.key]:null);}
 function enrich(r,label){
   return {...r,label,old:r.label===label?r.old:v24.countSet(r.raw,r.event,label).count,candidates:candidates(r.raw,r.event,label)};
 }
 function oracle(sessions,raw,ann){
   return sessions.flatMap(s=>(ann.get(s.id)??[]).map(a=>{const event=s.truth[a.index],r={id:s.id,event,raw:raw.get(s.id),label:event.label,truth:event.label,reps:a.reps};
     return {...r,old:v24.countSet(r.raw,event,r.label).count,candidates:candidates(r.raw,event,r.label)};}));
 }
 function evidence(sessions,p,prepared,models,raw,ann){
   return fusion.withWork(sessions,p.mix).map(s=>{
     const lines=raw.get(s.id);if(!lines||lines.length!==s.stats.samples)throw Error("raw alignment");
     const r=v37.predictSession(s.windows,lines,p,prepared.labeler,prepared.models,true);
     const truth=s.truth.map((t,i)=>({...t,index:i,end:t.end+1})).filter(t=>t.block===t.endBlock),a=r.predictions.map(t=>({...t,end:t.end+1})),pairs=v264.match(a,truth),map=new Map(pairs.map(x=>[x.i,truth[x.j]])),links=new Map((ann.get(s.id)??[]).map(x=>[x.index,x.reps]));
     return {id:s.id,expected:truth.length,predicted:a.length,matched:pairs.length,annotated:truth.filter(t=>links.has(t.index)).length,windows:s.windows,
       rows:r.predictions.map((event,i)=>{const t=map.get(i);return {id:s.id,event,raw:lines,label:event.label,old:event.reps,truth:t?.label??null,reps:t?links.get(t.index)??null:null,proposals:proposals(s.windows,event,p,models)};})};
   });
 }
 function namedRows(sessions,rules){return sessions.flatMap(s=>s.rows.map(r=>enrich(r,name(r,rules))));}
 // V296: assemble known set counts without inventing rep timestamps or
 // assigning names to unqualified gaps. Sample order units, not physical ms.
 function assembleSession(s,rs,policy,p){
   const out=[];let previous=null;
   for(const r of rs){
     const e=r.event,session=String(s.id)+":"+String(e.block);
     if(previous&&previous.event.block===e.block){
       const start=previous.event.end+1,end=e.start;
       if(end<start)throw Error("overlap");
       if(end>start){
         const w=s.windows.filter(x=>x.start>=start&&x.end<end);
         const rest=previous.event.block===e.block&&w.length&&w[0].start===start&&w.at(-1).end===end-1&&w.every((x,i)=>x.work<p.exit&&(!i||x.start===w[i-1].end+1));
         out.push({session,start,end,kind:rest?"rest":"unknown"});
       }
     }
     out.push({session,start:e.start,end:e.end+1,kind:r.label===null?"unknown":"exercise",label:String(r.label),reps:[]});previous=r;
   }
   const w=assembly.assemble(out,{confirm:1,restLimit:2500});let sets=0,known=0,restSamples=0,activeSamples=0;
   for(const x of w){
     const rest=x.rests.reduce((n,r)=>n+r.end-r.start,0);if(rest+x.activeDuration!==x.duration)throw Error("duration partition");
     restSamples+=rest;activeSamples+=x.activeDuration;
     for(const z of x.sets){sets++;const a=rs.filter(r=>r.event.start>=z.start&&r.event.end<z.end);if(a.length&&a.every(r=>counted(r,policy)!==null))known++;}
   }
   return {workouts:w.length,sets,knownCountSets:known,activeSamples,restSamples};
 }
 function joint(sessions,rules,policy,p){
   const m={expected:0,predicted:0,matched:0,correct:0,wrong:0,named:0,annotated:0,matchedAnnotated:0,correctAnnotated:0,qualified:0,exact:0,withinOne:0,wrongOrUnmatchedCount:0},work={workouts:0,sets:0,knownCountSets:0,activeSamples:0,restSamples:0};
   for(const s of sessions){
     for(const k of ["expected","predicted","matched","annotated"])m[k]+=s[k];
     const rs=s.rows.map(r=>enrich(r,name(r,rules)));
     for(const r of rs){const ok=r.label!==null&&r.label===r.truth,n=counted(r,policy);
       if(r.label!==null){m.named++;if(ok)m.correct++;else m.wrong++;}
       if(n!==null&&!ok)m.wrongOrUnmatchedCount++;
       if(r.reps===null)continue;m.matchedAnnotated++;if(!ok)continue;m.correctAnnotated++;
       if(n!==null){m.qualified++;m.exact+=Number(n===r.reps);m.withinOne+=Number(Math.abs(n-r.reps)<=1);}
     }
     const a=assembleSession(s,rs,policy,p);for(const k of Object.keys(work))work[k]+=a[k];
   }
   return {metrics:m,workoutAssembly:work};
 }
 function countMetrics(rows,policy){
   return by(["baseline","combined"],k=>{const a=rows.map(r=>({r,n:k==="baseline"?r.old:counted(r,policy)}));return {eligible:a.length,qualified:a.filter(x=>x.n!==null).length,exact:a.filter(x=>x.n!==null&&x.n===x.r.reps).length,withinOne:a.filter(x=>x.n!==null&&Math.abs(x.n-x.r.reps)<=1).length};});
 }
 function evaluate(p,prepared,policy,raw,ann){
   const train=p.original.filter(s=>TRAIN.includes(s.id)),cal=[...p.original.filter(s=>[2,7].includes(s.id)),...p.extra],dev=p.dev;
   const check=(s,ids)=>{if(s.length!==ids.length||new Set(s.map(x=>x.id)).size!==ids.length||s.some(x=>!ids.includes(x.id)))throw Error("cohort");};check(train,TRAIN);check(cal,CAL);check(dev,DEV);
   const tr={temporal:trainingRows(train,v29.describeTemporal),invariant:trainingRows(train,invariant)},models=by(Object.keys(tr),k=>v288.fitBank(tr[k]));
   const t=oracle(train,raw,ann),trained=trainCount(t);
   const ce=evidence(fusion.scores(cal,prepared.model,prepared.threshold),policy,prepared,models,raw,ann),rules=fitNames(ce.flatMap(s=>s.rows));
   const cp=qualify(namedRows(ce,rules),trained);
   const oc=oracle(cal,raw,ann),op=qualify(oc,trained);
   // Inferred boundaries with supplied names are a separate diagnostic:
   // this cannot authorize continuous automatic count output.
   const supplied=sessions=>sessions.flatMap(s=>s.rows.filter(r=>r.reps!==null).map(r=>enrich(r,r.truth)));
   const ip=qualify(supplied(ce),trained);
   const de=evidence(fusion.scores(dev,prepared.model,prepared.threshold),policy,prepared,models,raw,ann),od=oracle(dev,raw,ann);
   return {productionEligible:false,training:{people:train.length,annotations:t.length,descriptorRows:by(Object.keys(tr),k=>tr[k].length),supportedClasses:by(Object.keys(models),k=>models[k].labels)},
     countAnnotations:{training:t.length,calibration:oc.length,development:od.length},nameRules:rules,trainedCounters:trained,inferredCountPolicy:cp,oracleCountPolicy:op,suppliedNameInferredPolicy:ip,
     calibration:{baseline:joint(ce,{}, {},policy),names:joint(ce,rules,{},policy),combined:joint(ce,rules,cp,policy),oracle:countMetrics(oc,op),suppliedNameInferred:countMetrics(supplied(ce),ip)},
     development:{baseline:joint(de,{}, {},policy),names:joint(de,rules,{},policy),combined:joint(de,rules,cp,policy),oracle:countMetrics(od,op),suppliedNameInferred:countMetrics(supplied(de),ip)}};
 }
 return {invariant,vectorPeriod,fitNames,name,trainCount,qualify,counted,assembleSession,evaluate};
}
const v40=require("./benchmark_activity_gym_variable_cycle_v40.cjs"),v288=require("./research_activity_joint_continuous_v288.cjs"),v29=require("./benchmark_activity_gym_set_names_v29.cjs"),v37=require("./activity_gym_variable_cycle_v37.cjs"),v24=require("./benchmark_activity_gym_end_to_end_v24.cjs"),fusion=require("./benchmark_activity_gym_v17.cjs"),v264=require("./research_activity_continuous_v264.cjs"),base=require("./benchmark_activity_gym_reps.cjs"),v17=require("./benchmark_activity_gym_reps_v17.cjs"),v16=require("./benchmark_activity_gym_reps_v16.cjs"),v19=require("./benchmark_activity_gym_v19.cjs"),v240=require("./research_activity_rep_consensus_v240.cjs"),assembly=require("./research_activity_workout_assembly_v210.cjs");
const api=research(v288,v29,v37,v24,fusion,v264,base,v17,v16,v19,v240,assembly);
async function run(root,previous){
 const fs=require("node:fs"),path=require("node:path"),assert=require("node:assert/strict"),{prepare,verifyBlob}=require("./prepare_activity_gym_v40_data.cjs");
 const entries=require("./benchmark_activity_gym_pilot.cjs").entries,manifest=require("./activity_gym_ulift_manifest.json"),extra=require("./benchmark_activity_gym_fresh.cjs").selectFresh(manifest,entries).filter(s=>s.id<=15);
 const origIds=[2,3,4,5,7,8,9,10],origManifest=require("./activity_gym_ulift_rep_manifest.json");
 assert.equal(origManifest.tree,manifest.tree);
 const originals=entries.map(([p,h],i)=>({...manifest.files.find(f=>f.path===p&&f.sha===h),id:i+1})).filter(f=>origIds.includes(f.id));
 const sessions=[...originals,...extra];
 assert.equal(sessions.length,13);
 const orig=origManifest.segments.filter(s=>origIds.includes(s.id)),cal=v17.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json")).filter(s=>s.id<=15);
 assert.equal(orig.length,24);assert.equal(cal.length,15);
 const plan=[...orig,...cal],files=plan.flatMap(s=>{
   const f=sessions.find(x=>x.id===s.id);
   if(!f||!base.LABELS.includes(s.label)||!s.csv.startsWith(f.path.replace(/_whole\.csv$/,"_segment"))||s.info!==s.csv.replace(/\.csv$/,".info")||![s.csvSha,s.infoSha].every(x=>/^[a-f0-9]{40}$/.test(x)))throw Error("annotation provenance");
   return [{path:s.csv,sha:s.csvSha},{path:s.info,sha:s.infoSha}];
 });
 assert.equal(new Set(files.map(x=>x.path)).size,78);assert.equal(new Set(plan.map(s=>s.id+":"+s.label)).size,39);
 const downloaded=await prepare(root,files,true,fetch,"raw");assert.equal(downloaded.verifiedInputBlobs,78);
 const p=v40.loadInputs(root),raw=new Map(p.rawById),ann=new Map(p.annotations);
 const read=f=>verifyBlob(f,fs.readFileSync(path.join(root,f.path))).toString("utf8");
 for(const f of sessions)raw.set(f.id,v24.sampleRows(read(f)));
 for(const s of plan){
   const rs=[...p.original,...p.extra].find(x=>x.id===s.id),reps=base.parseInfo(read(files.find(f=>f.path===s.info)),s.csv.split("/")[0],s.label);
   const link=v24.linkAnnotation(raw.get(s.id),rs.truth,read(files.find(f=>f.path===s.csv)),s.label,reps);
   if(link){if(!ann.has(s.id))ann.set(s.id,[]);ann.get(s.id).push(link);}
 }
 const prepared=v40.prepare(p.original,p.extra,p.dev,p.rawById,p.annotations);
 assert.equal(previous.matchedV282,true);assert.equal(previous.productionEligible,false);
 assert.deepEqual(previous.policy,{mix:.75,enter:.6,exit:.5,on:2,off:2});
 const result=api.evaluate(p,prepared,previous.policy,raw,ann);
 assert.deepEqual(result.development.baseline.metrics,previous.development.combined);
 return {scope:"uLift continuous reused development, original training annotations and expanded calibration; fixed V288 boundaries; inferred/supplied-name/oracle separated; native model absent",matchedV288:true,verifiedBlobs:p.verifiedInputBlobs+downloaded.verifiedInputBlobs,newOriginalAnnotationBlobs:48,...result};
}
module.exports={...api,run};
if(require.main===module){const [root,p]=process.argv.slice(2);if(!root||!p||process.argv.length!==4)throw Error("ULIFT_ROOT V288_JSON");run(root,JSON.parse(require("node:fs").readFileSync(p,"utf8"))).then(x=>console.log(JSON.stringify(x,null,2))).catch(e=>{console.error(e.stack);process.exitCode=1;});}
