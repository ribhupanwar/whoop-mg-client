"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const v=require("../tools/benchmark_activity_gym_end_to_end_v24.cjs");
const policy={enter:.8,exit:.8,on:2,off:2};
const window=(i,work=.9,label=0,block=0)=>({block,start:i*250,end:i*250+249,startT:i*2500,endT:i*2500+2490,work,label});
const raw=Array.from({length:3000},(_,i)=>[1,i*10,Math.sin(i/30),Math.cos(i/30),9].join(",")).join("\n");
const rows=v.sampleRows(raw);
test("marker rows never enter sample indices",()=>{
  a.deepEqual(v.sampleRows("1,0,1,2,3\n-1,1,-1,-1,0\n1,2,4,5,6\n-2,3,-1,-1,0"),["1,0,1,2,3","1,2,4,5,6"]);
});
test("name requires two agreeing work windows",()=>{
  const e={block:0,start:0,end:749};
  a.equal(v.setName([window(0),window(1),window(2,.1,7)],e,w=>w.label,.8),0);
  a.equal(v.setName([window(0),window(1,.9,7)],e,w=>w.label,.8),null);
  a.equal(v.setName([window(0)],e,w=>w.label,.8),null);
});
test("actual prior counters are reused without an annotated rep count",()=>{
  const r=v.countSet(rows,{start:0,end:999},0);
  a.ok(r.count===null||Number.isSafeInteger(r.count));
  a.equal(v.countSet(rows,{start:0,end:999},1).count,null);
  a.equal(v.countSet(rows,{start:0,end:999},null).count,null);
  const gap=rows.slice();gap[50]="1,99999,1,2,3";
  a.equal(v.countSet(gap,{start:0,end:999},0).reason,"discontinuous-set");
});
test("completed sets and observed inter-set rest, no EOF completion",()=>{
  const w=[window(0),window(1),window(2,.1),window(3,.1),window(4),window(5),window(6,.1),window(7,.1),window(8),window(9)];
  const result=v.predictSession(w,rows,policy,x=>x.label);
  a.equal(result.predictions.length,2);a.equal(result.censored.length,1);
  a.equal(result.rests.length,1);a.equal(result.rests[0].durationMs,5000);
  a.equal(result.predictions[0].label,0);
});
test("gaps censor and cannot create rest or reps",()=>{
  const w=[window(0),window(1),window(3,.9,0,1),window(4,.9,0,1),window(5,.1,0,1),window(6,.1,0,1)];
  const result=v.predictSession(w,rows,policy,x=>x.label);
  a.equal(result.predictions.length,1);a.equal(result.censored.length,1);a.equal(result.rests.length,0);
});
test("exact sample identity is required to link a rep annotation",()=>{
  const t=[{start:0,end:2,label:0},{start:3,end:5,label:0}];
  const segment=rows.slice(3,6).join("\n");
  a.deepEqual(v.linkAnnotation(rows,t,segment,0,10),{index:1,reps:10});
  a.equal(v.linkAnnotation(rows,t,segment,7,10),null);
  a.equal(v.linkAnnotation(rows,t,rows.slice(2,5).join("\n"),0,10),null);
  a.equal(v.linkAnnotation(rows,[t[1],t[1]],segment,0,10),null);
});
test("end-to-end metrics count misses, wrong names and abstentions",()=>{
  const truth=[{block:0,endBlock:0,start:0,end:99,label:0},{block:0,endBlock:0,start:200,end:299,label:7},{block:0,endBlock:0,start:400,end:499,label:10}];
  const result={predictions:[{block:0,start:0,end:99,label:0,reps:9},{block:0,start:200,end:299,label:0,reps:10},{block:0,start:600,end:699,label:null,reps:null}],coverage:[{block:0,start:0,end:800}],censored:[],rests:[]};
  const m=v.scoreSession(result,truth,truth.map((_,index)=>({index,reps:10})));
  a.equal(m.truth,3);a.equal(m.matched,2);a.equal(m.correctNames,1);a.equal(m.wrongNames,1);
  a.equal(m.eligibleAnnotated,3);a.equal(m.qualifiedReps,1);a.equal(m.exactReps,0);a.equal(m.withinOneReps,1);
  a.equal(m.countsOnUnmatchedOrWrongName,1);
  a.throws(()=>v.scoreSession(result,truth,[{index:0,reps:10},{index:0,reps:10}]));
});
