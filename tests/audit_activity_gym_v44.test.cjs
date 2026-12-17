"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const {audit,fields}=require("../tools/audit_activity_gym_v44.cjs");
const DEV=[16,17,18,19,20];
function fixture(){
  const revision="a".repeat(40);
  const rows=DEV.map((id,i)=>{
    const a={truth:3,predicted:3,matched:3,censored:0,predictedRestIntervals:2,named:0,correctNames:0,wrongNames:0,linkedAnnotations:3,eligibleAnnotated:3,matchedAnnotated:3,correctNamedAnnotated:0,qualifiedReps:0,exactReps:0,withinOneReps:0,absoluteRepError:0,countsOnUnmatchedOrWrongName:0,unknownNames:3,excludedTruth:0};
    const c=i<3?1:0;
    return {id,prior:a,candidate:{...a,named:c,correctNames:c,unknownNames:3-c,correctNamedAnnotated:c,qualifiedReps:c,exactReps:c,withinOneReps:c},rescues:{0:{correct:c,wrong:0},7:{correct:0,wrong:0},10:{correct:0,wrong:0}}};
  });
  const r={revision,verifiedInputBlobs:50,finalCohortAccess:false,gate:{eligible:true},development:{perSubject:rows}};
  rebuild(r);return r;
}
function rebuild(r){for(const key of ["prior","candidate"])r.development[key]=Object.fromEntries(fields.map(k=>[k,r.development.perSubject.reduce((s,x)=>s+x[key][k],0)]));return r;}
test("consistent report permits review only",()=>{const r=fixture(),a=audit(r,r.revision);if(!a.reviewReady||a.modelLocked||a.productionEligible||a.newQualifiedReps!==3||a.byExercise[0].correct!==3)throw Error("unexpected review");});
test("reject provenance mismatch",()=>assert.throws(()=>{const r=fixture();r.verifiedInputBlobs=49;audit(r,r.revision);}));
test("reject held-out participant",()=>assert.throws(()=>{const r=fixture();r.development.perSubject[4].id=21;audit(r,r.revision);}));
test("reject changed aggregate",()=>assert.throws(()=>{const r=fixture();r.development.candidate.correctNames++;audit(r,r.revision);}));
test("reject changed set boundaries denominator",()=>assert.throws(()=>{const r=fixture();r.development.perSubject[0].candidate.predictedRestIntervals++;rebuild(r);audit(r,r.revision);}));
test("reject inconsistent rescue totals",()=>assert.throws(()=>{const r=fixture();r.development.perSubject[0].rescues[0].correct=0;audit(r,r.revision);}));
test("missing annotation blocks review",()=>{const r=fixture(),p=r.development.perSubject[4];for(const k of ["prior","candidate"]){p[k].linkedAnnotations=2;p[k].eligibleAnnotated=2;p[k].matchedAnnotated=2;}rebuild(r);const a=audit(r,r.revision);if(a.reviewReady||!a.blockers.includes("unlinked-development-annotations"))throw Error("missing blocker");});
test("wrong rescue blocks review",()=>{const r=fixture(),p=r.development.perSubject[3];p.candidate.named=1;p.candidate.wrongNames=1;p.candidate.unknownNames=2;p.rescues[7].wrong=1;rebuild(r);const a=audit(r,r.revision);if(a.reviewReady||a.wrongRescues!==1)throw Error("missing wrong rescue");});
test("repetition error blocks review",()=>{const r=fixture(),p=r.development.perSubject[0];p.candidate.exactReps=0;p.candidate.withinOneReps=0;p.candidate.absoluteRepError=2;rebuild(r);const a=audit(r,r.revision);if(a.reviewReady||!a.blockers.includes("repetition-error:16"))throw Error("missing repetition blocker");});
test("V40 rejected blocks review",()=>{const r=fixture();r.gate.eligible=false;const a=audit(r,r.revision);if(a.reviewReady||!a.blockers.includes("v40-rejected"))throw Error("missing gate blocker");});
test("no newly qualified repetition blocks review",()=>{const r=fixture();for(const p of r.development.perSubject)for(const k of ["qualifiedReps","exactReps","withinOneReps"])p.candidate[k]=0;rebuild(r);const a=audit(r,r.revision);if(a.reviewReady||!a.blockers.includes("no-new-linked-repetition-count"))throw Error("missing count blocker");});
