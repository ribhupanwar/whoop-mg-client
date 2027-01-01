"use strict";
// V41-V44: research-only post-replay audit; never reads final data or enables production.
const DEV=[16,17,18,19,20], LABELS=[0,7,10], EXPECTED_BLOBS=50;
const fields=["truth","predicted","matched","censored","predictedRestIntervals","named","correctNames","wrongNames","linkedAnnotations","eligibleAnnotated","matchedAnnotated","correctNamedAnnotated","qualifiedReps","exactReps","withinOneReps","absoluteRepError","countsOnUnmatchedOrWrongName","unknownNames","excludedTruth"];
const fixed=["truth","predicted","matched","censored","predictedRestIntervals","linkedAnnotations","eligibleAnnotated","matchedAnnotated","excludedTruth"];
const count=x=>Number.isSafeInteger(x)&&x>=0;
function metrics(m){
  if(!m||fields.some(k=>!count(m[k]))||m.matched>Math.min(m.truth,m.predicted)||m.named!==m.correctNames+m.wrongNames||m.named+m.unknownNames!==m.predicted||m.correctNames>m.matched||m.linkedAnnotations>3||m.eligibleAnnotated>m.linkedAnnotations||m.matchedAnnotated>Math.min(m.eligibleAnnotated,m.matched)||m.correctNamedAnnotated>Math.min(m.matchedAnnotated,m.correctNames)||m.qualifiedReps>m.correctNamedAnnotated||m.exactReps>m.withinOneReps||m.withinOneReps>m.qualifiedReps||m.absoluteRepError<m.qualifiedReps-m.exactReps||m.countsOnUnmatchedOrWrongName>m.predicted-m.correctNames)throw Error("invalid per-participant metrics");
}
function audit(report,revision){
  if(!/^[a-f0-9]{40}$/.test(revision)||report?.revision!==revision||report.verifiedInputBlobs!==EXPECTED_BLOBS||report.finalCohortAccess!==false)throw Error("invalid V40 provenance");
  const rows=report.development?.perSubject;
  if(!Array.isArray(rows)||rows.length!==DEV.length||JSON.stringify(rows.map(r=>r.id).sort((a,b)=>a-b))!==JSON.stringify(DEV))throw Error("invalid development cohort");
  if(typeof report.gate?.eligible!=="boolean")throw Error("missing V40 gate");
  const byExercise=Object.fromEntries(LABELS.map(y=>[y,{correct:0,wrong:0,participants:0}]));
  const perSubject=[];let linked=0,eligible=0,newCounts=0,countParticipants=0,correct=0,wrong=0,participants=0;const blockers=[];
  for(const r of rows){
    const a=r.prior,b=r.candidate;metrics(a);metrics(b);
    if(fixed.some(k=>a[k]!==b[k]))throw Error("set, rest or annotation denominator drift");
    let c=0,w=0;
    for(const y of LABELS){const x=r.rescues?.[y];if(!x||!count(x.correct)||!count(x.wrong))throw Error("invalid rescue evidence");
      c+=x.correct;w+=x.wrong;byExercise[y].correct+=x.correct;byExercise[y].wrong+=x.wrong;byExercise[y].participants+=Number(x.correct>0);}
    if(b.correctNames-a.correctNames!==c||b.wrongNames-a.wrongNames!==w||a.unknownNames-b.unknownNames!==c+w)throw Error("rescue totals mismatch");
    const q=b.qualifiedReps-a.qualifiedReps,e=b.absoluteRepError-a.absoluteRepError,n=b.withinOneReps-a.withinOneReps,exact=b.exactReps-a.exactReps;
    if(q<0||q>b.correctNamedAnnotated-a.correctNamedAnnotated||b.correctNamedAnnotated<a.correctNamedAnnotated||exact<0||exact>q||n<0||n>q||e<q-exact||b.countsOnUnmatchedOrWrongName<a.countsOnUnmatchedOrWrongName)throw Error("invalid incremental count evidence");
    if(w>0||b.countsOnUnmatchedOrWrongName!==a.countsOnUnmatchedOrWrongName)blockers.push("unsafe-rescue:"+r.id);
    if(e>q||n!==q)blockers.push("repetition-error:"+r.id);
    linked+=b.linkedAnnotations;eligible+=b.eligibleAnnotated;newCounts+=q;countParticipants+=Number(q>0);correct+=c;wrong+=w;participants+=Number(c>0);
    perSubject.push({id:r.id,correct:c,wrong:w,newCounts:q,incrementalRepMAE:q?e/q:null,unlinkedAnnotations:3-b.linkedAnnotations,ineligibleAnnotations:b.linkedAnnotations-b.eligibleAnnotated});
  }
  for(const key of ["prior","candidate"]){
    const total=report.development[key];
    if(!total||fields.some(k=>total[k]!==rows.reduce((s,r)=>s+r[key][k],0)))throw Error("aggregate metrics mismatch");
  }
  if(!report.gate.eligible)blockers.push("v40-rejected");
  if(correct<3||participants<2)blockers.push("insufficient-naming-rescues");
  if(newCounts<1)blockers.push("no-new-linked-repetition-count");
  // Additional conservative review criterion, not a change to the V40 gate.
  if(linked!==15)blockers.push("unlinked-development-annotations");
  if(eligible===0)blockers.push("no-eligible-annotations");
  const exerciseDiagnostics=Object.fromEntries(LABELS.map(y=>[y,{...byExercise[y],trainingParticipants:report.selection?.cycleTrainingByLabel?.[y]??null,alignmentRejections:report.selection?.diagnostics?.[y]??null,calibrationGate:report.selection?.cycle?.gates?.[y]??null}]));
  return {scope:"V41-V44 development report consistency only; not a model lock or independent evaluation",revision,verifiedInputBlobs:EXPECTED_BLOBS,finalCohortAccess:false,byExercise:exerciseDiagnostics,perSubject,linkedAnnotations:linked,unlinkedAnnotations:15-linked,eligibleAnnotations:eligible,correctRescues:correct,wrongRescues:wrong,rescueParticipants:participants,newQualifiedReps:newCounts,countParticipants,blockers,reviewReady:blockers.length===0,modelLocked:false,productionEligible:false};
}
module.exports={audit,fields};
if(require.main===module){const [file,revision]=process.argv.slice(2);if(!file||!revision||process.argv.length!==4)throw Error("usage: node tools/audit_activity_gym_v44.cjs V40_REPORT.json EXPECTED_REVISION");const report=JSON.parse(require("node:fs").readFileSync(file,"utf8"));const result=audit(report,revision);console.log(JSON.stringify(result,null,2));if(!result.reviewReady)process.exitCode=2;}
