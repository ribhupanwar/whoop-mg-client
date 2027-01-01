"use strict";
// V36: predeclared development gate, exact-source replay and guarded final
// cohort access. Final naming evidence is not MG validation or rep accuracy.
const v=require("./activity_gym_cycle_names_v33.cjs");
const v24=require("./benchmark_activity_gym_end_to_end_v24.cjs");
const pilotModule=require("./benchmark_activity_gym_pilot.cjs");
const {fit}=require("./benchmark_activity_gym_v15.cjs");
const fusion=require("./benchmark_activity_gym_v17.cjs");
const {matchSets}=require("./activity_gym_set_decoder.cjs");
const {selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
const base=require("./benchmark_activity_gym_reps.cjs");
const prior=require("./benchmark_activity_gym_reps_v17.cjs");
const ORIGINAL=Array.from({length:10},(_,i)=>i+1),CAL=[11,12,13,14,15],
  DEV=[16,17,18,19,20],FINAL=Array.from({length:15},(_,i)=>i+21);
const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
function checkCohort(s,ids){
  if(!Array.isArray(s)||!same(s.map(x=>x.id).sort((a,b)=>a-b),ids)||s.some(x=>!x.windows?.length))
    throw Error("incomplete or wrong participant cohort");
}
function selection(models){
  const describe=m=>({k:m.k,labels:m.labels,gates:m.gates,calibrationRescued:m.calibrationRescued});
  return {temporal:describe(models.temporal),cycle:describe(models.cycle),
    cycleTraining:models.cycleTraining,cycleTrainingByLabel:models.cycleTrainingByLabel};
}
function score(sessions,policy,labeler,models,rawById,annotations=new Map()){
  return fusion.withWork(sessions,policy.mix).map(s=>{
    const rows=rawById.get(s.id);
    if(!rows||rows.length!==s.stats.samples)throw Error("raw/sample alignment mismatch");
    const a=v.predictSession(s.windows,rows,policy,labeler,models,false);
    const b=v.predictSession(s.windows,rows,policy,labeler,models,true);
    if(!same(a.coverage,b.coverage)||!same(a.censored,b.censored)||!same(a.rests,b.rests)||
       a.predictions.length!==b.predictions.length)throw Error("set/rest drift");
    const truth=s.truth.filter(t=>t.block===t.endBlock&&
      b.coverage.some(c=>c.block===t.block&&c.start<=t.start&&c.end>=t.end));
    const pairs=new Map(matchSets(b.predictions,truth).map(p=>[p.i,truth[p.j].label]));
    const rescues={0:{correct:0,wrong:0},7:{correct:0,wrong:0},10:{correct:0,wrong:0}};
    for(let i=0;i<a.predictions.length;i++){
      const {label,reps,repReason,nameSource,...bounds}=a.predictions[i];
      const {label:next,reps:nextRep,repReason:nextReason,nameSource:src,...nextBounds}=b.predictions[i];
      if(!same(bounds,nextBounds)||(label!==null&&(next!==label||nextRep!==reps||nextReason!==repReason||src!==nameSource)))
        throw Error("prior accepted name/count or set boundary drift");
      if(src==="v33-cycle")rescues[next][pairs.get(i)===next?"correct":"wrong"]++;
    }
    const linked=annotations.get(s.id)??[];
    return {id:s.id,prior:v24.scoreSession(a,s.truth,linked),candidate:v24.scoreSession(b,s.truth,linked),rescues};
  });
}
function aggregate(rows,key){
  const m={};
  for(const r of rows)for(const [k,x] of Object.entries(r[key]))m[k]=(m[k]??0)+x;
  return {...m,setF1:m.truth+m.predicted?2*m.matched/(m.truth+m.predicted):null,
    namePrecision:m.named?m.correctNames/m.named:null,nameRecall:m.truth?m.correctNames/m.truth:null,
    repCoverage:m.eligibleAnnotated?m.qualifiedReps/m.eligibleAnnotated:null,
    repMAE:m.qualifiedReps?m.absoluteRepError/m.qualifiedReps:null};
}
function prepare(original,calibration,development,rawById,annotations=new Map()){
  checkCohort(original,ORIGINAL);checkCohort(calibration,CAL);checkCohort(development,DEV);
  // Pilot's external inputs are inference-only. No final input is accepted.
  const p=pilotModule.pilot(original,[...calibration,...development]),m=fit(original);
  const cal=fusion.scores(original.filter(s=>[2,7].includes(s.id)),m,p.threshold);
  const policy=fusion.chooseSets(cal,{mix:1,...m.policy}).policy;
  const naming=fusion.fitName(cal).policy,labeler=w=>fusion.nameLabel(w,naming);
  if(p.threshold!==.9||policy.mix!==.25||policy.enter!==.8||policy.exit!==.8||
     policy.on!==2||policy.off!==3||naming.mode!=="repeat15")throw Error("V17 frozen policy mismatch");
  const expanded=cal.concat(fusion.scores(calibration,m,p.threshold));
  const models=v.fitModels(original,expanded,policy,labeler);
  const originalTest=score(fusion.scores(original.filter(s=>[1,6].includes(s.id)),m,p.threshold),policy,labeler,models,rawById);
  const dev=score(fusion.scores(development,m,p.threshold),policy,labeler,models,rawById,annotations);
  const gate=v.decision(dev);
  const originalSafe=originalTest.every(r=>r.candidate.wrongNames===r.prior.wrongNames&&
    r.candidate.countsOnUnmatchedOrWrongName===r.prior.countsOnUnmatchedOrWrongName);
  const report={scope:"observed development only; no final or MG claim",policy,naming,selection:selection(models),
    original:{prior:aggregate(originalTest,"prior"),candidate:aggregate(originalTest,"candidate"),perSubject:originalTest},
    development:{prior:aggregate(dev,"prior"),candidate:aggregate(dev,"candidate"),perSubject:dev},
    gate:{...gate,originalSafe,eligible:gate.eligible&&originalSafe&&Object.keys(models.cycle.gates).length>0}};
  return {report,model:m,models,threshold:p.threshold,labeler,policy};
}
function makeLock(revision,nodeVersion,inputHashes,report){
  if(!/^[a-f0-9]{40}$/.test(revision)||!Array.isArray(inputHashes)||!inputHashes.length||
     inputHashes.some(x=>typeof x.path!=="string"||!/^[a-f0-9]{40}$/.test(x.sha))||
     new Set(inputHashes.map(x=>x.path)).size!==inputHashes.length||report.gate?.eligible!==true)
    throw Error("cannot lock unqualified or unverified candidate");
  return {schema:"activity-cycle-v36-lock-1",revision,nodeVersion,inputHashes,report,
    finalPolicy:{ids:FINAL,selection:"first lexicographic pinned whole session for each participant",
      gate:"at least 3 correct rescues from >=2 people, zero added wrong names/counts, unchanged sets/rests, no tuning",
      repAccuracy:"unavailable unless independently linked final annotations exist"}};
}
function checkLock(expected,recomputed){
  if(!same(expected,recomputed))throw Error("locked model/source/input/decision mismatch");
}
function finalSelection(manifest,entries){
  const all=selectFresh(manifest,entries,true),seen=new Set();
  const selected=all.filter(x=>FINAL.includes(x.id)&&!seen.has(x.id)&&seen.add(x.id));
  if(!same(selected.map(x=>x.id),FINAL))throw Error("incomplete final cohort manifest");
  return selected;
}
function main(){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const {execFileSync}=require("node:child_process");
  const [root,mode,lockPath]=process.argv.slice(2);
  if(!root||!["--develop","--lock","--final"].includes(mode)||
     (mode==="--develop"?process.argv.length!==4:process.argv.length!==5||!lockPath))
    throw Error("usage: node tools/benchmark_activity_gym_cycle_v36.cjs DATA_ROOT --develop | --lock LOCK.json | --final LOCK.json");
  const repo=path.resolve(__dirname,"..");
  const git=(...args)=>execFileSync("git",args,{cwd:repo,encoding:"utf8"}).trim();
  const revision=git("rev-parse","HEAD");
  if(git("status","--porcelain","--untracked-files=no"))throw Error("tracked source tree must be clean");
  const recorded=[],rawById=new Map(),annotations=new Map(),manifest=require("./activity_gym_ulift_manifest.json");
  function load(file,sha,record=true){
    const b=fs.readFileSync(path.join(root,file));
    if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)
      throw Error("input blob mismatch: "+file);
    if(record)recorded.push({path:file,sha});
    return b.toString("utf8");
  }
  function session(file,sha,id,keep,record=true){
    const raw=load(file,sha,record),s=pilotModule.parseSession(raw,id);
    if(keep)rawById.set(id,v24.sampleRows(raw));
    return s;
  }
  const original=pilotModule.entries.map(([p,h],i)=>session(p,h,i+1,[1,6].includes(i+1)));
  const selected=selectFresh(manifest,pilotModule.entries);
  const extra=selected.filter(s=>CAL.includes(s.id)).map(s=>session(s.path,s.sha,s.id,false));
  const dev=selected.filter(s=>DEV.includes(s.id)).map(s=>session(s.path,s.sha,s.id,true));
  for(const a of prior.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json")).filter(a=>DEV.includes(a.id))){
    const reps=base.parseInfo(load(a.info,a.infoSha),a.csv.split("/")[0],a.label);
    const link=v24.linkAnnotation(rawById.get(a.id),dev.find(s=>s.id===a.id).truth,load(a.csv,a.csvSha),a.label,reps);
    if(link){if(!annotations.has(a.id))annotations.set(a.id,[]);annotations.get(a.id).push(link);}
  }
  const result=prepare(original,extra,dev,rawById,annotations);
  const report={...result.report,verifiedInputBlobs:recorded.length};
  if(mode==="--develop"){console.log(JSON.stringify(report,null,2));return;}
  const lock=makeLock(revision,process.version,recorded,report);
  if(mode==="--lock"){
    fs.writeFileSync(lockPath,JSON.stringify(lock,null,2)+"\n",{flag:"wx"});
    console.log(JSON.stringify({status:"locked",report},null,2));return;
  }
  checkLock(JSON.parse(fs.readFileSync(lockPath,"utf8")),lock);
  // The exclusive receipt precedes *any* final sample read. A failed attempt
  // is still an attempt; do not remove the receipt or tune on final results.
  const receipt=lockPath+".final-attempt.json";
  fs.writeFileSync(receipt,JSON.stringify({revision,lockSha256:crypto.createHash("sha256").update(JSON.stringify(lock)).digest("hex")})+"\n",{flag:"wx"});
  const fresh=finalSelection(manifest,pilotModule.entries).map(s=>session(s.path,s.sha,s.id,true,false));
  checkCohort(fresh,FINAL);
  // The V14 pilot has no exported weights; reproduce its deterministic fit on
  // original data only, then use its inference-only fresh path. The V15,
  // V31 and V33 candidates remain the locked objects from prepare().
  const p=pilotModule.pilot(original,fresh);
  if(p.threshold!==result.threshold)throw Error("frozen V14 threshold mismatch");
  const rows=score(fusion.scores(fresh,result.model,result.threshold),result.policy,result.labeler,result.models,rawById);
  console.log(JSON.stringify({scope:"independent final naming/sets only; no final rep accuracy or MG claim",revision,
    verifiedFinalBlobs:fresh.length,prior:aggregate(rows,"prior"),candidate:aggregate(rows,"candidate"),
    perSubject:rows,decision:v.decision(rows)},null,2));
}
module.exports={checkCohort,selection,score,aggregate,prepare,makeLock,checkLock,finalSelection};
if(require.main===module)main();
