"use strict";
// Research-only composition of the existing uLift V17 set decoder and V19
// naming/counting evidence. No truth labels or annotated counts enter prediction.
const {decodeSets,matchSets}=require("./activity_gym_set_decoder.cjs");
const base=require("./benchmark_activity_gym_reps.cjs");
const relative=require("./benchmark_activity_gym_reps_v16.cjs");
const prior=require("./benchmark_activity_gym_reps_v17.cjs");
const v19=require("./benchmark_activity_gym_v19.cjs");

function sampleRows(raw){
  // Keep exactly the sample indexing used by the pinned V14 parseSession.
  const rows=[];
  for(const line of raw.split(/\r?\n/)){
    if(!line.trim())continue;
    const a=line.split(",");
    if(a.length!==5||a.some(s=>!s.trim())||!a.map(Number).every(Number.isFinite))
      throw Error("invalid source row");
    const kind=Number(a[0]),t=Number(a[1]);
    if(!Number.isSafeInteger(t)||t<0||![1,-1,-2].includes(kind))throw Error("invalid sample");
    if(kind===1)rows.push([1,t,...a.slice(2).map(Number)].join(","));
  }
  return rows;
}

function setName(windows,event,labeler,exit){
  // All retained names must agree, with at least two supporting work windows.
  // Abstention is not a contradictory exercise name. Never use truth markers.
  const labels=[];
  for(const w of windows){
    if(w.block!==event.block||w.start<event.start||w.end>event.end||w.work<exit)continue;
    const y=labeler(w);
    if(!Number.isInteger(y)||y< -1||y>15)throw Error("invalid name evidence");
    if(y>=0&&y<15)labels.push(y);
  }
  return labels.length>=2&&labels.every(y=>y===labels[0])?labels[0]:null;
}

function countSet(rows,event,label){
  if(label===null||!base.LABELS.includes(label))return {count:null,reason:"unsupported-or-unknown-name"};
  if(!Number.isSafeInteger(event.start)||!Number.isSafeInteger(event.end)||
     event.start<0||event.end<event.start||event.end>=rows.length)throw Error("set sample bounds");
  const selected=rows.slice(event.start,event.end+1);
  if(selected.length<30)return {count:null,reason:"short-set"};
  let last=null;
  for(const line of selected){
    const t=Number(line.split(",")[1]);
    if(last!==null&&(t<last||t-last>1000))return {count:null,reason:"discontinuous-set"};
    last=t;
  }
  const p=prior.P[label],{blocks}=base.parseSegment(selected.join("\n"));
  if(blocks.length!==1)return {count:null,reason:"discontinuous-set"};
  const f=base.count(blocks,p.fixed),r=relative.relativeCycles(blocks,p.relative);
  const q=relative.qualify(f,r);
  const old=q.count===null?null:(prior.selection(label)==="fixed"?f:r.n);
  const next=v19.reconcile(f,r,old,v19.independentCadence(blocks));
  return {count:next.count,reason:next.reason};
}

function predictSession(windows,rows,policy,labeler){
  const {events,censored,coverage}=decodeSets(windows,policy);
  const predictions=events.map(e=>{
    const label=setName(windows,e,labeler,policy.exit);
    const reps=countSet(rows,e,label);
    return {...e,label,reps:reps.count,repReason:reps.reason};
  });
  // Only an observed, uninterrupted interval between two completed sets
  // is reportable. Censoring, gaps and EOF cannot become observed rest.
  const rests=[];
  for(let i=1;i<predictions.length;i++){
    const a=predictions[i-1],b=predictions[i];
    if(a.block===b.block&&b.startT>=a.endT&&
       coverage.some(c=>c.block===a.block&&c.start<=a.start&&c.end>=b.end)&&
       !censored.some(c=>c.start>a.end&&c.start<b.start))
      rests.push({previous:i-1,next:i,durationMs:b.startT-a.endT});
  }
  return {predictions,censored,coverage,rests};
}

function linkAnnotation(rows,truth,segment,label,reps){
  // Exact normalized sample-sequence identity only. Never infer pairing from
  // filenames, label alone, timestamp proximity or approximate similarity.
  if(!base.LABELS.includes(label)||!Number.isSafeInteger(reps)||reps<1)
    throw Error("invalid annotation");
  const samples=sampleRows(segment);
  if(!samples.length)throw Error("empty annotation");
  const matches=truth.map((t,j)=>({t,j})).filter(({t})=>
    t.label===label&&t.end-t.start+1===samples.length&&
    t.start>=0&&t.end<rows.length&&samples.every((s,i)=>s===rows[t.start+i]));
  return matches.length===1?{index:matches[0].j,reps}:null;
}

function scoreSession(result,truth,annotations=[]){
  const byIndex=new Map();
  for(const a of annotations){
    if(!Number.isInteger(a.index)||a.index<0||a.index>=truth.length||
       !Number.isSafeInteger(a.reps)||a.reps<1||byIndex.has(a.index))
      throw Error("invalid or duplicate linked annotation");
    byIndex.set(a.index,a.reps);
  }
  const eligible=truth.map((t,j)=>({...t,j})).filter(t=>t.block===t.endBlock&&
    result.coverage.some(c=>c.block===t.block&&c.start<=t.start&&c.end>=t.end));
  const pairs=matchSets(result.predictions,eligible);
  const paired=new Map(pairs.map(p=>[p.i,eligible[p.j]]));
  const out={truth:eligible.length,excludedTruth:truth.length-eligible.length,
    predicted:result.predictions.length,matched:pairs.length,censored:result.censored.length,
    named:0,correctNames:0,wrongNames:0,unknownNames:0,
    linkedAnnotations:annotations.length,eligibleAnnotated:0,matchedAnnotated:0,
    correctNamedAnnotated:0,qualifiedReps:0,exactReps:0,withinOneReps:0,absoluteRepError:0,
    countsOnUnmatchedOrWrongName:0,predictedRestIntervals:result.rests.length};
  for(const t of eligible)out.eligibleAnnotated+=Number(byIndex.has(t.j));
  for(let i=0;i<result.predictions.length;i++){
    const p=result.predictions[i],t=paired.get(i),named=p.label!==null;
    out.named+=Number(named);out.unknownNames+=Number(!named);
    const correct=!!(named&&t&&p.label===t.label);
    out.correctNames+=Number(correct);out.wrongNames+=Number(named&&!correct);
    if(p.reps!==null&&!correct)out.countsOnUnmatchedOrWrongName++;
    if(!t||!byIndex.has(t.j))continue;
    out.matchedAnnotated++;
    if(!correct)continue;
    out.correctNamedAnnotated++;
    if(p.reps===null)continue;
    const error=Math.abs(p.reps-byIndex.get(t.j));
    out.qualifiedReps++;out.absoluteRepError+=error;
    out.exactReps+=Number(error===0);out.withinOneReps+=Number(error<=1);
  }
  return out;
}

function run(root,predict=predictSession){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const {entries,parseSession,pilot}=require("./benchmark_activity_gym_pilot.cjs");
  const {fit}=require("./benchmark_activity_gym_v15.cjs");
  const fusion=require("./benchmark_activity_gym_v17.cjs");
  const {selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
  let verifiedBlobs=0;
  function load(file,sha){
    const raw=fs.readFileSync(path.join(root,file));
    if(crypto.createHash("sha1").update("blob "+raw.length+"\0").update(raw).digest("hex")!==sha)
      throw Error("source hash mismatch");
    verifiedBlobs++;
    return raw.toString("utf8");
  }
  const original=entries.map(([file,sha],i)=>parseSession(load(file,sha),i+1));
  const selected=selectFresh(require("./activity_gym_ulift_manifest.json"),entries);
  if(selected.length!==10||selected.some((s,i)=>s.id!==11+i))throw Error("development cohort mismatch");
  const rawById=new Map();
  const development=selected.map(s=>{
    const raw=load(s.path,s.sha);rawById.set(s.id,sampleRows(raw));
    const parsed=parseSession(raw,s.id);
    if(parsed.stats.samples!==rawById.get(s.id).length)throw Error("sample index mismatch");
    return parsed;
  });
  const p=pilot(original,development),m=fit(original);
  const cal=fusion.scores(original.filter(s=>[2,7].includes(s.id)),m,p.threshold);
  const sets=fusion.chooseSets(cal,{mix:1,...m.policy}).policy;
  const names=fusion.fitName(cal).policy,baseName=w=>fusion.nameLabel(w,names);
  const scored=fusion.scores(development,m,p.threshold);
  const rules=v19.fitNaming(scored.filter(s=>s.id<=15),baseName);
  const rowsById=new Map(scored.map(s=>[s.id,s]));
  // Link annotation truth after policy selection, never before prediction.
  const annotations=new Map();let unlinkedAnnotations=0;
  const manifest=prior.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json"));
  for(const a of manifest.filter(a=>a.id>=16)){
    const n=base.parseInfo(load(a.info,a.infoSha),a.csv.split("/")[0],a.label);
    const link=linkAnnotation(rawById.get(a.id),rowsById.get(a.id).truth,load(a.csv,a.csvSha),a.label,n);
    if(!link){unlinkedAnnotations++;continue;}
    if(!annotations.has(a.id))annotations.set(a.id,[]);
    annotations.get(a.id).push(link);
  }
  const evaluate=labeler=>{
    const output={};
    for(const s of fusion.withWork(scored.filter(s=>s.id>=16),sets.mix)){
      const r=predict(s.windows,rawById.get(s.id),sets,labeler);
      const metric=scoreSession(r,s.truth,annotations.get(s.id)??[]);
      for(const [k,v] of Object.entries(metric))output[k]=(output[k]??0)+v;
    }
    return {...output,setF1:output.predicted+output.truth?2*output.matched/(output.predicted+output.truth):null,
      namePrecision:output.named?output.correctNames/output.named:null,
      nameRecall:output.truth?output.correctNames/output.truth:null,
      repCoverage:output.eligibleAnnotated?output.qualifiedReps/output.eligibleAnnotated:null,
      repMAE:output.qualifiedReps?output.absoluteRepError/output.qualifiedReps:null};
  };
  return {scope:"uLift development evaluation IDs 16-20 (previously seen); final IDs 21-35 untouched. No MG or production claims.",
    verifiedBlobs,unlinkedAnnotations,sets,names,rules,prior:evaluate(baseName),
    candidate:evaluate(w=>v19.applyNaming(w,baseName(w),rules))};
}
module.exports={sampleRows,setName,countSet,predictSession,linkAnnotation,scoreSession,run};
if(require.main===module){
  if(process.argv.length!==3)throw Error("usage: node tools/benchmark_activity_gym_end_to_end_v24.cjs DATA_ROOT");
  console.log(JSON.stringify(run(process.argv[2]),null,2));
}
