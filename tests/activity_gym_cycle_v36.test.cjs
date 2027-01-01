"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const v=require("../tools/activity_gym_cycle_names_v33.cjs");
const v24=require("../tools/benchmark_activity_gym_end_to_end_v24.cjs");
const runner=require("../tools/benchmark_activity_gym_cycle_v36.cjs");
const p=require("../tools/benchmark_activity_gym_pilot.cjs");
const manifest=require("../tools/activity_gym_ulift_manifest.json");
const none={rank:()=>null,gates:{}};
const gate=y=>({rank:()=>({label:y,distance:.1,margin:.9}),gates:{[y]:{distance:.2,margin:.8}}});
const policy={mix:.25,enter:.8,exit:.8,on:2,off:3};
const w=i=>({block:0,start:i*250,end:i*250+249,startT:i*2500,endT:(i*250+249)*10,work:i<8?.9:.1,
  v:Array.from({length:75},(_,j)=>{const t=(i*25+Math.floor(j/3))*2*Math.PI/20;
    return [2*Math.sin(t),.6*Math.cos(t),.2*Math.sin(2*t)+1][j%3];})});
const windows=Array.from({length:11},(_,i)=>w(i)),rows=Array.from({length:2750},(_,i)=>
  [1,i*10,2*Math.sin(i*2*Math.PI/200),.6*Math.cos(i*2*Math.PI/200),1].join(","));
test("V35 uses actual V24 boundaries, counter and censor semantics",()=>{
  const models={temporal:none,cycle:gate(10)};
  const old=v24.predictSession(windows,rows,policy,()=>-1);
  const next=v.predictSession(windows,rows,policy,()=>-1,models);
  a.equal(old.predictions.length,1);a.equal(next.predictions.length,1);
  a.equal(next.predictions[0].label,10);a.equal(next.predictions[0].nameSource,"v33-cycle");
  const {label,reps,repReason,nameSource,...event}=next.predictions[0];
  const {label:oldLabel,reps:oldReps,repReason:oldReason,...oldEvent}=old.predictions[0];
  a.deepEqual(event,oldEvent);
  a.deepEqual({count:reps,reason:repReason},v24.countSet(rows,event,10));
  a.deepEqual(next.rests,old.rests);a.deepEqual(next.censored,old.censored);a.deepEqual(next.coverage,old.coverage);
  const accepted=v.predictSession(windows,rows,policy,()=>0,models);
  const prior=v24.predictSession(windows,rows,policy,()=>0);
  a.deepEqual(accepted.predictions.map(({nameSource,...x})=>x),prior.predictions);
  const censored=v.predictSession(windows.slice(0,8),rows,policy,()=>-1,models);
  a.equal(censored.predictions.length,0);a.equal(censored.censored.length,1);
});
test("V36 refuses incomplete or contaminated cohorts",()=>{
  const s=id=>({id,windows:[{}]});
  runner.checkCohort([s(16),s(17)],[16,17]);
  a.throws(()=>runner.checkCohort([s(16),s(21)],[16,17]));
  a.throws(()=>runner.checkCohort([s(16),s(16)],[16,17]));
});
test("V36 lock rejects unqualified candidate or changed source/input/report",()=>{
  const revision="a".repeat(40),hashes=[{path:"a.csv",sha:"b".repeat(40)}];
  const report={gate:{eligible:true}};
  const lock=runner.makeLock(revision,"v22.0.0",hashes,report);
  runner.checkLock(lock,JSON.parse(JSON.stringify(lock)));
  a.throws(()=>runner.makeLock(revision,"v22.0.0",hashes,{gate:{eligible:false}}));
  a.throws(()=>runner.makeLock(revision,"v22.0.0",[...hashes,...hashes],report));
  a.throws(()=>runner.checkLock(lock,{...lock,revision:"c".repeat(40)}));
  a.throws(()=>runner.checkLock(lock,{...lock,report:{gate:{eligible:false}}}));
});
test("V36 reserves exactly one pinned recording per final participant",()=>{
  const files=runner.finalSelection(manifest,p.entries);
  a.deepEqual(files.map(x=>x.id),Array.from({length:15},(_,i)=>i+21));
  a.equal(new Set(files.map(x=>x.sha)).size,15);
});
