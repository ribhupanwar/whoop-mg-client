"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict"),fs=require("node:fs"),os=require("node:os"),path=require("node:path");
const m=require("../tools/research_activity_native_capture_v318.cjs"),native=require("../tools/research_activity_native_domain_v300.cjs");
function packet(i,start=1000){
 const b=Buffer.alloc(1232);b[0]=43;b[1]=21;b.writeUInt32LE(i,3);b.writeUInt32LE(start+i,7);b.writeUInt16LE(42,11);b[13]=4;b.writeUInt16LE(100,14);b.writeUInt16LE(100,16);b.writeUInt16LE(3,18);b.writeUInt16LE(100,620);b.writeUInt16LE(100,622);b[624]=5;b[625]=2;
 for(let j=0;j<100;j++){const z=Math.sin((i+j/100)*Math.PI);b.writeInt16LE(Math.round(600*z),20+2*j);b.writeInt16LE(4096,420+2*j);b.writeInt16LE(Math.round(1400*z),632+2*j);}
 const h=Buffer.from([170,1,0,0,1,0,0,0]);h.writeUInt16LE(b.length+4,2);h.writeUInt16LE(native.crc16(h.subarray(0,6)),6);
 const c=Buffer.alloc(4);c.writeUInt32LE(native.crc32(b));const a=Buffer.concat([h,b,c]),char="fd4b0005_data";
 return [{type:"chunk",char,len:a.length,chunk:a.toString("hex")},{type:"frame",frame:{char,inner:b.toString("hex")}}];
}
function fixture(dir){
 const capture="a.jsonl",file=path.join(dir,capture);fs.writeFileSync(file,Array.from({length:10},(_,i)=>packet(i)).flat().map(JSON.stringify).join("\n"));
 const q=m.inventory(file),entry={participant:"p",split:"training",session_order:1,capture,sha256:q.sha256,annotations:[{start_ms:0,end_ms:10000,label:"squat",reps:4,rep_events_ms:[2000,4000,6000,8000]}]};
 const manifest={format:"strap-mg-labelled-strength-v1",clock:"first_live_r21_header_relative_ms",annotation_source:"independent",rep_event_kind:"completion",consent_confirmed:true,study_mode:"personal",targets:["squat","chest_press"],captures:[entry]};
 return {q,manifest,file};
}
test("private inventory and reviewed manifest are hash-pinned and non-overwriting",()=>{
 const d=fs.mkdtempSync(path.join(os.tmpdir(),"strap-v318-"));try{
   const {q,manifest,file}=fixture(d),review=path.join(d,"review.json"),out=path.join(d,"manifest.json");
   assert.equal(q.qualifiedRows,500);assert.equal(q.captureEndMs,10000);assert.deepEqual(q.annotations,[]);assert.equal(q.first,undefined);
   fs.writeFileSync(review,JSON.stringify(manifest));const result=m.prepare(review,out);
   assert.equal(result.coverage.fullyQualifiedSets,1);assert.equal(result.coverage.events,4);assert.equal(result.ready.ready,false);
   assert.throws(()=>m.prepare(review,out),/EEXIST/);assert.equal(m.run(out).modelFitted,false);
   fs.appendFileSync(file,"\n");assert.throws(()=>m.run(out),/hash mismatch/);
 }finally{fs.rmSync(d,{recursive:true,force:true});}
});
test("personal mode rejects mixed people, split order and absolute capture overlap",()=>{
 const d=fs.mkdtempSync(path.join(os.tmpdir(),"strap-v318-"));try{
   const {manifest}=fixture(d),a=manifest.captures[0],file=path.join(d,"b.jsonl");
   fs.writeFileSync(file,Array.from({length:10},(_,i)=>packet(i,1005)).flat().map(JSON.stringify).join("\n"));
   const b={...a,capture:"b.jsonl",sha256:m.inventory(file).sha256,split:"calibration",session_order:2};
   assert.throws(()=>m.manifest({...manifest,captures:[a,{...b,participant:"q"}]}));
   assert.throws(()=>m.manifest({...manifest,captures:[b,a]}));
   assert.throws(()=>m.manifest({...manifest,captures:[a,{...b,session_order:1}]}));
   const review=path.join(d,"review.json");fs.writeFileSync(review,JSON.stringify({...manifest,captures:[a,b]}));
   assert.throws(()=>m.run(review),/chronology|duplicate live/);
 }finally{fs.rmSync(d,{recursive:true,force:true});}
});
test("missing sensor intervals are not counted as rest or qualifying sets",()=>{
 const rows=Array.from({length:250},()=>[0,0,1,0,0,0]),s={originPresent:true,captureEndMs:11000,runs:[{start_ms:0,end_ms:5000,rows},{start_ms:6000,end_ms:11000,rows}],annotations:[{label:"squat",start_ms:0,end_ms:8000,reps:4,rep_events_ms:[1000,3000,5000,7000]},{label:"rest",start_ms:8000,end_ms:11000}]};
 const q=m.annotationCoverage(s);assert.equal(q.fullyQualifiedSets,0);assert.equal(q.negativeSeconds.rest,3);
 assert.equal(m.annotationCoverage({...s,annotations:[{label:"rest",start_ms:0,end_ms:11000}]}).negativeSeconds.rest,10);
 assert.equal(m.annotationCoverage({...s,annotations:[{label:"rest",start_ms:0,end_ms:12000}]}).outsideCapture,1);
});
test("separate one-person chronological recordings run both candidate arms without participant inflation",()=>{
 const ss=[],targets=["squat","chest_press"];
 const motion=(periods,kind)=>periods.flatMap(n=>Array.from({length:n},(_,i)=>{const t=i*2*Math.PI/n;return kind==="squat"?[.2*Math.cos(t),.1*Math.sin(t),1+.1*Math.sin(t),45*Math.cos(t),20*Math.sin(t),10*Math.cos(t)]:[.1*Math.sin(t),.25*Math.cos(t),1+.03*Math.cos(2*t),15*Math.sin(t),65*Math.cos(t),8*Math.sin(2*t)];}));
 for(let i=0;i<8;i++){
   const rows=[],annotations=[],split=i<3?"training":i<6?"calibration":"test";
   const add=(label,r,reps)=>{const a={label,start_ms:rows.length*20,end_ms:(rows.length+r.length)*20};if(reps){a.reps=reps;a.rep_events_ms=Array.from({length:reps},(_,j)=>a.start_ms+Math.floor((j+1)*(a.end_ms-a.start_ms)/(reps+1)));}annotations.push(a);rows.push(...r);};
   add("squat",motion([100,105,95,100,110,90],"squat"),6);add("rest",Array.from({length:750},()=>[0,0,1,0,0,0]));add("chest_press",motion([75,70,80,75,72,78,75,75],"chest_press"),8);
   add("walking",Array.from({length:750},(_,k)=>[.03*Math.sin(k/5),.02,1,8*Math.sin(k/5),3,0]));add("other",Array.from({length:750},(_,k)=>[.05*Math.sin(k/11),.01,1,7*Math.sin(k/11),1,0]));
   ss.push({session:i+1,person:"single-synthetic-person",split,originPresent:true,captureEndMs:rows.length*20,totalRows:rows.length,annotations,runs:[{start_ms:0,end_ms:rows.length*20,rows}]});
 }
 const r=m.personal(ss,targets);assert.equal(r.participants,1);assert.equal(r.productionEligible,false);assert.equal(r.modelFitted,true);
 assert.equal(r.results.baseline.test.sets,4);assert.equal(r.results.trajectory.test.sets,4);
 assert.equal(r.readiness.metrics.test.participants,1);assert.equal(r.readiness.metrics.test.recordings,2);
 assert.equal(m.personal(ss.slice(0,1),targets).modelFitted,false);
 assert.throws(()=>m.personal([ss[0],{...ss[1],person:"other"}],targets));
 console.log("SYNTHETIC_PERSONAL_PILOT "+JSON.stringify({baseline:r.results.baseline.test,trajectory:r.results.trajectory.test}));
});
