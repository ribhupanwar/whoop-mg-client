"use strict";
// V48-V52: compare a third unknown-only naming arm against V40 and V31.
// uLift acceleration only; native gyro/HR models remain separate domains.
const v40=require("./benchmark_activity_gym_variable_cycle_v40.cjs");
const v37=require("./activity_gym_variable_cycle_v37.cjs");
const v33=require("./activity_gym_cycle_names_v33.cjs");
const v29=require("./benchmark_activity_gym_set_names_v29.cjs");
const v24=require("./benchmark_activity_gym_end_to_end_v24.cjs");
const fusion=require("./benchmark_activity_gym_v17.cjs");
const vector=require("./activity_gym_vector_v48.cjs");
const {matchSets}=require("./activity_gym_set_decoder.cjs");
const CAL=[2,7,11,12,13,14,15],TRAIN=[3,4,5,8,9,10],LABELS=[0,7,10];
const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
const empty=()=>({k:null,labels:[],gates:{},rank:()=>null,calibrationRescued:0});
function fitCandidate(original,cal,policy,labeler,models){
  v40.checkCohort(original,[1,2,3,4,5,6,7,8,9,10]);
  v40.checkCohort(cal,CAL);
  const old=v29.predictedRows(cal,policy,labeler,v24.setName,v29.describeTemporal);
  const hybrid=v29.predictedRows(cal,policy,labeler,v24.setName,(w,e)=>v37.combineDescriptors(v33.describeCycle(w,e),v37.describeCycle(w,e)));
  const next=v29.predictedRows(cal,policy,labeler,v24.setName,vector.describe);
  const training=v29.trainingRows(original,vector.describe),rows=[];
  for(let i=0;i<next.length;i++){
    if(old[i].id!==next[i].id||hybrid[i].id!==next[i].id||old[i].rows.length!==next[i].rows.length||hybrid[i].rows.length!==next[i].rows.length)throw Error("calibration alignment");
    for(let j=0;j<next[i].rows.length;j++){
      const a=old[i].rows[j],b=hybrid[i].rows[j],c=next[i].rows[j];
      if(a.id!==c.id||b.id!==c.id||a.truth!==c.truth||b.truth!==c.truth||a.baseline!==c.baseline||b.baseline!==c.baseline)throw Error("calibration row mismatch");
      const temporal=v29.predict(a,models.temporal);
      const prior=v29.predict({...b,baseline:temporal},models.cycle);
      rows.push({...c,baseline:prior});
    }
  }
  const model=training.length&&rows.length&&new Set(rows.map(r=>r.id)).size===CAL.length?v29.fitFallback(training,rows,CAL):empty();
  const diagnostics=Object.fromEntries(LABELS.map(y=>{
    const t=training.filter(r=>r.truth===y),c=rows.filter(r=>r.truth===y&&r.baseline===null&&r.v!==null);
    return [y,{trainingSets:t.length,trainingParticipants:new Set(t.map(r=>r.id)).size,unknownCalibrationSets:c.length,unknownCalibrationParticipants:new Set(c.map(r=>r.id)).size}];
  }));
  return {model,diagnostics};
}
function score(sessions,policy,labeler,models,candidate,rawById,annotations){
  return fusion.withWork(sessions,policy.mix).map(s=>{
    const rows=rawById.get(s.id);
    if(!rows||rows.length!==s.stats.samples)throw Error("raw alignment");
    const prior=v37.predictSession(s.windows,rows,policy,labeler,models,true);
    const next=vector.appendUnknown(prior,s.windows,rows,candidate,v29.predict,v24.countSet);
    if(!same(prior.coverage,next.coverage)||!same(prior.censored,next.censored)||!same(prior.rests,next.rests)||prior.predictions.length!==next.predictions.length)throw Error("set/rest drift");
    const truth=s.truth.filter(t=>t.block===t.endBlock&&next.coverage.some(c=>c.block===t.block&&c.start<=t.start&&c.end>=t.end));
    const paired=new Map(matchSets(next.predictions,truth).map(p=>[p.i,truth[p.j].label]));
    const rescues=Object.fromEntries(LABELS.map(y=>[y,{correct:0,wrong:0}]));
    for(let i=0;i<prior.predictions.length;i++){
      const a=prior.predictions[i],b=next.predictions[i];
      if(a.label!==null&&!same(a,b))throw Error("accepted name/count drift");
      const {label:al,reps:ar,repReason:ap,nameSource:as,...ab}=a;
      const {label:bl,reps:br,repReason:bp,nameSource:bs,...bb}=b;
      if(!same(ab,bb))throw Error("boundary drift");
      if(a.label===null&&b.label!==null)rescues[b.label][paired.get(i)===b.label?"correct":"wrong"]++;
    }
    const linked=annotations.get(s.id)??[];
    return {id:s.id,prior:v24.scoreSession(prior,s.truth,linked),candidate:v24.scoreSession(next,s.truth,linked),rescues};
  });
}
function compareCombined(rows,baseline){
  return rows.map(r=>{
    const old=baseline.find(x=>x.id===r.id);
    if(!old||!same(old.candidate,r.prior))throw Error("V40 metric mismatch");
    return {id:r.id,prior:old.prior,candidate:r.candidate};
  });
}
function run(input){
  const {original,extra,dev,rawById,annotations,revision,verifiedInputBlobs}=input;
  if(verifiedInputBlobs!==50||!/^[a-f0-9]{40}$/.test(revision))throw Error("expected pinned development input");
  const prior=v40.prepare(original,extra,dev,rawById,annotations);
  const {model,models,threshold,labeler,policy}=prior;
  const cal=fusion.scores(original.filter(s=>[2,7].includes(s.id)),model,threshold).concat(fusion.scores(extra,model,threshold));
  const {model:candidate,diagnostics}=fitCandidate(original,cal,policy,labeler,models);
  const originalTest=score(fusion.scores(original.filter(s=>[1,6].includes(s.id)),model,threshold),policy,labeler,models,candidate,rawById,annotations);
  const development=score(fusion.scores(dev,model,threshold),policy,labeler,models,candidate,rawById,annotations);
  const combined=compareCombined(development,prior.report.development.perSubject);
  const combinedOriginal=compareCombined(originalTest,prior.report.original.perSubject);
  const incremental=v33.decision(development),combinedGate=v33.decision(combined);
  const originalSafe=combinedOriginal.every(r=>r.candidate.wrongNames===r.prior.wrongNames&&r.candidate.countsOnUnmatchedOrWrongName===r.prior.countsOnUnmatchedOrWrongName)&&originalTest.every(r=>r.candidate.wrongNames===r.prior.wrongNames&&r.candidate.countsOnUnmatchedOrWrongName===r.prior.countsOnUnmatchedOrWrongName);
  const linked=development.reduce((s,r)=>s+r.candidate.linkedAnnotations,0);
  const newRepEvidence=development.some(r=>r.candidate.qualifiedReps>r.prior.qualifiedReps);
  const reviewReady=incremental.eligible&&combinedGate.eligible&&originalSafe&&linked===15&&newRepEvidence&&Object.keys(candidate.gates).length>0;
  return {scope:"V52 observed development only; no native or held-out evaluation",revision,verifiedInputBlobs,finalCohortAccess:false,
    descriptorWidth:48,selection:{k:candidate.k,labels:candidate.labels,gates:candidate.gates,calibrationRescued:candidate.calibrationRescued,diagnostics},
    original:{prior:v40.aggregate(originalTest,"prior"),candidate:v40.aggregate(originalTest,"candidate"),perSubject:originalTest},
    development:{prior:v40.aggregate(development,"prior"),candidate:v40.aggregate(development,"candidate"),perSubject:development},
    gate:{incremental,combined:combinedGate,originalSafe,linked,newRepEvidence,reviewReady},modelLocked:false,productionEligible:false,
    native:{domain:"separate R21/R18 exact-clock model required",inference:"not run"}};
}
module.exports={fitCandidate,score,compareCombined,run};
if(require.main===module){const [root,mode]=process.argv.slice(2);if(!root||mode!=="--develop"||process.argv.length!==4)throw Error("usage: node tools/benchmark_activity_gym_vector_v52.cjs DATA_ROOT --develop");console.log(JSON.stringify(run(v40.loadInputs(root)),null,2));}
