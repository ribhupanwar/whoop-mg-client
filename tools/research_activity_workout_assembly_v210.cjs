"use strict";
// Research-only evidence assembler; no classifier or repetition inference. Time unit must be consistent.
function assemble(windows, policy) {
 const {confirm,restLimit}=policy;
 if(!Number.isInteger(confirm)||confirm<1||!Number.isFinite(restLimit)||restLimit<0)throw Error("policy");
 let previous=null,work=null,set=null,pending=[],rest=null,out=[];
 function finishSet(){if(set){work.sets.push(set);set=null;}}
 function finish(reason){finishSet();if(work){work.reason=reason;work.duration=work.end-work.start;work.activeDuration=work.sets.reduce((s,x)=>s+x.end-x.start,0);out.push(work);}work=null;pending=[];rest=null;}
 for(const w of windows){
 if(!w||!Number.isFinite(w.start)||!Number.isFinite(w.end)||w.end<=w.start||typeof w.session!=="string"||!w.session||!["exercise","rest","negative","unknown","invalid"].includes(w.kind))throw Error("window");
 if(previous&&previous.session===w.session&&w.start<previous.end)throw Error("overlap");
 if(previous&&(previous.session!==w.session||previous.end!==w.start))finish("discontinuity");
 previous=w;
 if(w.kind==="exercise"){
 if(typeof w.label!=="string"||!w.label||!Array.isArray(w.reps)||w.reps.some((t,i)=>!Number.isFinite(t)||t<w.start||t>=w.end||(i&&t<=w.reps[i-1])))throw Error("exercise evidence");
 if(set&&set.label===w.label){set.end=w.end;set.reps.push(...w.reps);work.end=w.end;continue;}
 finishSet();
 if(pending.length&&pending[0].label!==w.label){finish("unconfirmed-transition");}
 if(work&&!pending.length&&w.start!==(rest?rest.end:work.end))finish("unqualified-gap");
 pending.push(w);
 if(pending.length>=confirm){
 const start=pending[0].start;
 if(!work)work={session:w.session,start,end:w.end,confirmedAt:w.end,sets:[],rests:[]};
 else if(rest&&rest.end===start)work.rests.push(rest);
 rest=null;set={label:w.label,start,end:w.end,confirmedAt:w.end,reps:pending.flatMap(x=>x.reps)};work.end=w.end;pending=[];
 }
 }else if(w.kind==="rest"){
 finishSet();if(pending.length)finish("unconfirmed-transition");pending=[];
 if(work){if(!rest)rest={start:w.start,end:w.end};else if(rest.end===w.start)rest.end=w.end;else {finish("unqualified-gap");continue;}if(rest.end-rest.start>restLimit)finish("rest-limit");}
 }else finish(w.kind);
 }
 finish("stream-end");return out;
}
function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("check "+n);n++};
 const w=(i,kind,label="press",reps=[])=>({session:"s",start:i*2,end:i*2+2,kind,label,reps});
 const p={confirm:2,restLimit:4};
 let a=assemble([w(0,"exercise","press",[1]),w(1,"exercise","press",[3]),w(2,"rest"),w(3,"exercise","squat",[7]),w(4,"exercise","squat",[9])],p);
 ck(a.length===1);ck(a[0].sets.length===2);ck(a[0].sets[0].reps.length===2);ck(a[0].rests.length===1);ck(a[0].duration===10);ck(a[0].activeDuration===8);
 ck(assemble([w(0,"exercise"),w(1,"negative"),w(2,"exercise")],p).length===0);
 ck(assemble([w(0,"exercise"),w(2,"exercise")],p).length===0);
 a=assemble([w(0,"exercise"),w(1,"exercise"),w(2,"rest"),w(3,"rest"),w(4,"rest")],p);ck(a[0].end===4&&a[0].reason==="rest-limit");
 let bad=false;try{assemble([w(0,"exercise","press",[2])],p)}catch{bad=true}ck(bad);
 a=assemble([w(0,"exercise"),w(1,"exercise"),w(2,"exercise","other"),w(3,"exercise"),w(4,"exercise")],p);ck(a.length===2&&a[0].end===4&&a[1].start===6);
 a=assemble([w(0,"exercise"),w(1,"exercise"),w(2,"rest"),w(3,"exercise","other"),w(4,"rest"),w(5,"exercise"),w(6,"exercise")],p);ck(a.length===2&&a[0].end===4&&a[1].start===10);
 a=assemble([w(0,"exercise"),w(1,"exercise"),w(2,"exercise","squat"),w(3,"exercise","squat")],p);ck(a.length===1&&a[0].sets.length===2&&a[0].activeDuration===a[0].duration);
 return n;
}
module.exports={assemble,selftest};
if(require.main===module)console.log(JSON.stringify({syntheticChecks:selftest()}));
