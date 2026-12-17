"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const {GymStreamReference,predictSession}=require("../tools/activity_gym_stream_v26.cjs");
const {DOMAIN}=require("../tools/activity_gym_live_reps_v25.cjs");
const v24=require("../tools/benchmark_activity_gym_end_to_end_v24.cjs");
const p={enter:.8,exit:.8,on:2,off:2};
const rows=Array.from({length:4000},(_,i)=>[1,i*10,4*Math.sin(i/25),3*Math.cos(i/25),8+Math.sin(i/25)].join(","));
const w=(i,work=.9,label=0,block=0)=>({block,start:i*250,end:i*250+249,startT:i*2500,endT:i*2500+2490,work,label,y:14});
const input=(s,x)=>s.ingest(x,rows.slice(x.start,x.end+1),x.label);
const compare=windows=>a.deepEqual(predictSession(windows,rows,p,x=>x.label),v24.predictSession(windows,rows,p,x=>x.label));
test("closed predicted sets and rest match V24 with V25 actual counters",()=>{
  for(const label of [0,7,10,3]){
    compare([w(0,.9,label),w(1,.9,label),w(2,.1),w(3,.1),w(4,.9,label),w(5,.9,label),w(6,.1),w(7,.1)]);
  }
});
test("provisional live count begins only after confirmation, observed end closes",()=>{
  const s=new GymStreamReference(p,DOMAIN);
  a.equal(input(s,w(0)).provisional,null);
  a.equal(input(s,w(1)).provisional.provisional,true);
  const r=input(s,w(2,.1));a.equal(r.completed.length,0);
  a.equal(r.provisional.provisional,true);
  const e=input(s,w(3,.1));a.equal(e.completed.length,1);a.equal(e.provisional,null);
  a.equal(s.finish().predictions.length,1);
});
test("temporary rest is withheld until resumed, final parity",()=>{
  compare([w(0),w(1),w(2,.1),w(3),w(4),w(5,.1),w(6,.1)]);
});
test("late name agreement and subsequent conflict revoke count",()=>{
  const s=new GymStreamReference(p,DOMAIN);
  input(s,w(0,.9,-1));a.equal(input(s,w(1)).provisional.label,null);
  a.equal(input(s,w(2)).provisional.label,0);
  const r=input(s,w(3,.9,7));a.equal(r.provisional.label,null);a.equal(r.provisional.count,null);
  input(s,w(4,.1));const e=input(s,w(5,.1));
  a.equal(e.completed[0].label,null);a.equal(e.completed[0].reps,null);
});
test("gap and EOF censor without finalized count or false rest",()=>{
  compare([w(0),w(1),w(4,.9,0,1),w(5,.9,0,1),w(6,.1,0,1),w(7,.1,0,1),w(8,.9,0,1),w(9,.9,0,1)]);
});
test("ground truth field is ignored and no future rows consumed",()=>{
  const a1=new GymStreamReference(p,DOMAIN),a2=new GymStreamReference(p,DOMAIN);
  for(const x of [w(0),w(1),w(2,.1),w(3,.1)])
    a.deepEqual(input(a1,x),input(a2,{...x,y:0}));
  a.deepEqual(a1.finish(),a2.finish());
});
test("bad domain, invalid row clock and after-close inputs fail closed",()=>{
  a.throws(()=>new GymStreamReference(p,"strap-r21"));
  const s=new GymStreamReference(p,DOMAIN);input(s,w(0));input(s,w(1));
  a.throws(()=>s.ingest(w(2),rows.slice(750,1000),0));a.throws(()=>input(s,w(3)));
});
