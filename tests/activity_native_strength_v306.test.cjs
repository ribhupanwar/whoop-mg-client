"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const m=require("../tools/research_activity_native_strength_v306.cjs"),native=require("../tools/research_activity_native_domain_v300.cjs");
function block(i,person=0,kind="squat",partial=false){
 const b=Buffer.alloc(1232);b[0]=43;b[1]=21;b.writeUInt32LE(i>>>0,3);b.writeUInt32LE(1000+person*1000+i,7);b.writeUInt16LE(42,11);b[13]=4;b.writeUInt16LE(100,14);b.writeUInt16LE(100,16);b.writeUInt16LE(3,18);b.writeUInt16LE(100,620);b.writeUInt16LE(partial?99:100,622);b[624]=5;b[625]=2;
 for(let j=0;j<100;j++){
   const t=i+j/100,period=kind==="squat"?2:1.4,z=kind==="rest"?0:Math.sin(t*2*Math.PI/period);
   b.writeInt16LE(Math.round(z*700),20+j*2);b.writeInt16LE(4096+Math.round(z*200),420+j*2);
   b.writeInt16LE(Math.round(z*(kind==="walking"?900:1800)),632+j*2);
 }
 return b;
}
function records(b){
 const h=Buffer.from([170,1,0,0,1,0,0,0]);h.writeUInt16LE(b.length+4,2);h.writeUInt16LE(native.crc16(h.subarray(0,6)),6);
 const c=Buffer.alloc(4);c.writeUInt32LE(native.crc32(b));const a=Buffer.concat([h,b,c]),char="fd4b0005_data";
 return [{type:"chunk",char,len:500,chunk:a.subarray(0,500).toString("hex")},{type:"chunk",char,len:a.length-500,chunk:a.subarray(500).toString("hex")},{type:"frame",frame:{char,inner:b.toString("hex")}}];
}
const fixture={format:"strap-mg-labelled-strength-v1",clock:"first_live_r21_header_relative_ms",annotation_source:"independent",rep_event_kind:"completion",consent_confirmed:true,targets:["squat","chest_press"],captures:[{participant:"p1",split:"training",capture:"a.jsonl",sha256:"a".repeat(64),annotations:[{label:"squat",start_ms:0,end_ms:6000,reps:3,rep_events_ms:[1000,3000,5000]}]}]};
test("manifest consent, participant separation, path and annotation order",()=>{
 assert.equal(m.validateManifest(fixture),fixture);
 assert.throws(()=>m.validateManifest({...fixture,consent_confirmed:false}));
 assert.throws(()=>m.validateManifest({...fixture,captures:[...fixture.captures,{...fixture.captures[0],split:"test",capture:"b.jsonl",sha256:"b".repeat(64)}]}));
 assert.throws(()=>m.validateManifest({...fixture,captures:[{...fixture.captures[0],capture:"../a.jsonl"}]}));
 assert.throws(()=>m.validateManifest({...fixture,captures:[{...fixture.captures[0],annotations:[{...fixture.captures[0].annotations[0],rep_events_ms:[1000,1000,5000]}]}]}));
});
test("CRC verified capture preserves relative clock, gaps and duplicate detection",()=>{
 const seen=new Set(),q=m.capture([block(0,1),block(1,1),block(2,1,"squat",true),block(3,1),block(5,1)].flatMap(records),seen);
 assert.equal(q.totalRows,200);assert.deepEqual(q.runs.map(r=>[r.start_ms,r.end_ms]),[[0,2000],[3000,4000],[5000,6000]]);
 assert.equal(q.counts.partial,1);assert.throws(()=>m.capture(records(block(0,1)),seen));
 const corrupt=records(block(0,2));corrupt[0].chunk=corrupt[0].chunk.slice(0,-2)+"ff";assert.throws(()=>m.capture(corrupt));
 assert.equal(m.annotationRows({...q,annotations:[]},{start_ms:0,end_ms:6000}),null);
});
test("incomplete annotations and one-to-one rep completion scoring",()=>{
 assert.equal(m.fullyAnnotated({start_ms:0,end_ms:20},[{start_ms:0,end_ms:10},{start_ms:10,end_ms:20}]),true);
 assert.equal(m.fullyAnnotated({start_ms:0,end_ms:20},[{start_ms:0,end_ms:9},{start_ms:10,end_ms:20}]),false);
 assert.deepEqual(m.matchEvents([100,300,800],[200,900],150),{matched:2,predicted:3,truth:2,absoluteErrorMs:200});
 assert.equal(m.matchEvents([100,300],[200],150).matched,1);assert.throws(()=>m.matchEvents([100,100],[200]));
});
test("unlabelled and single-person evidence never fits a model",()=>{
 const q=m.capture(Array.from({length:10},(_,i)=>block(i,3)).flatMap(records));
 const r=m.evaluate([{...q,person:"p1",split:"training",annotations:fixture.captures[0].annotations}],fixture.targets);
 assert.equal(r.modelFitted,false);assert.equal(r.productionEligible,false);assert.ok(r.readiness.missing.length>0);
});
test("synthetic fully labelled native cohort exercises training, frozen calibration and held-out scoring",()=>{
 const seen=new Set(),ss=[];
 for(let p=0;p<8;p++){
   const split=p<3?"training":p<6?"calibration":"test";
   const plan=[["squat",10],["rest",15],["chest_press",10],["walking",15],["other",15]],annotations=[],frames=[];
   let i=0;
   for(const [label,n] of plan){
     const start=i*1000;for(let k=0;k<n;k++,i++)frames.push(block(i,p+10,label));
     const a={label,start_ms:start,end_ms:i*1000};
     if(label==="squat"||label==="chest_press"){a.reps=label==="squat"?5:7;a.rep_events_ms=Array.from({length:a.reps},(_,j)=>start+Math.floor((j+1)*n*1000/(a.reps+1)));}
     annotations.push(a);
   }
   ss.push({...m.capture(frames.flatMap(records),seen),person:"synthetic-"+p,split,annotations});
 }
 const r=m.evaluate(ss,fixture.targets);
 assert.equal(r.readiness.ready,true);assert.equal(r.modelFitted,true);assert.equal(r.productionEligible,false);
 assert.equal(r.training.people,3);assert.equal(r.test.expected,4);assert.equal(r.test.annotatedRepEvents,24);
 assert.ok(r.test.matchedRepEvents<=r.test.annotatedRepEvents);
 assert.ok(r.test.qualifiedCounts<=r.test.correctNames);
});

test("an invalid header never permits the clock to regress across a run barrier",()=>{
 const bad=block(3,80);bad.writeUInt16LE(32768,11);
 assert.throws(()=>m.capture([block(0,80),block(2,80),bad,block(1,80)].flatMap(records)),/nonmonotonic/);
});
test("a partially matched set cannot qualify a repetition count; negative-only scoring is distinct",()=>{
 const rows=Array.from({length:250},()=>[0,0,1,0,0,0]),runs=[{start_ms:0,end_ms:5000,rows},{start_ms:6000,end_ms:11000,rows}];
 const annotations=[{start_ms:0,end_ms:9000,label:"squat",reps:5},{start_ms:9000,end_ms:11000,label:"rest"}];
 const a=m.paired({runs,annotations},[{runIndex:0,start_ms:0,end_ms:5000},{runIndex:1,start_ms:6000,end_ms:11000}],fixture.targets);
 assert.equal(a.matches.length,1);assert.equal(a.rows[0].completeTruth,false);assert.equal(a.rows[1].negativeOnly,false);
 const b=m.paired({runs,annotations:[{start_ms:0,end_ms:5000,label:"rest"}]},[{runIndex:0,start_ms:0,end_ms:5000}],fixture.targets);
 assert.equal(b.rows[0].negativeOnly,true);
});
