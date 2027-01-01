"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const v=require("../tools/benchmark_activity_gym_set_names_v29.cjs");
const w=i=>({block:0,start:i*250,end:i*250+249,v:Array.from({length:75},(_,j)=>Math.sin(i+j)),y:0});
test("set features use only complete contiguous observed windows, not truth labels",()=>{
  const e={block:0,start:0,end:749};
  const f=v.describe([w(0),w(1),w(2)],e);
  a.equal(f.length,110);a.deepEqual(f,v.describe([w(0),{...w(1),y:7},w(2)],e));
  a.equal(v.describe([w(0),w(2)],e),null);
  a.equal(v.describe([w(0)],e),null);
});
const row=(id,truth,x,baseline=null)=>({id,truth,v:[x,x+1],baseline});
const tr=[3,4,5].flatMap(id=>[row(id,0,0),row(id,7,10),row(id,10,20)]);
const cal=[2,7].flatMap(id=>[row(id,0,0),row(id,0,.01),row(id,7,10),row(id,7,10.01),
  row(id,10,20),row(id,10,20.01),row(id,null,50)]);
test("fallback uses held-participant gates and preserves accepted names",()=>{
  const m=v.fitFallback(tr,cal);
  a.equal(v.predict(row(16,0,0),m),0);a.equal(v.predict(row(16,10,0,7),m),7);
  a.equal(v.predict(row(16,null,50),m),null);
  a.equal(v.predict(row(16,10,0),m),v.predict(row(16,null,0),m));
  a.ok(Object.values(m.gates).every(g=>g.support>=3&&g.subjects>=2));
});
test("a conflicting negative suppresses a class, no test data enters fitting",()=>{
  const m=v.fitFallback(tr,[...cal,row(2,null,0)]);
  a.equal(v.predict(row(16,0,0),m),null);
  a.throws(()=>v.fitFallback(tr,[...cal,row(16,0,0)]));
});
test("missing person support abstains",()=>{
  const c=cal.filter(r=>!(r.id===7&&r.truth===0));
  const m=v.fitFallback(tr,c);a.equal(v.predict(row(16,0,0),m),null);
});
test("report counts missed target sets and wrong false-set names",()=>{
  const m=v.fitFallback(tr,cal);
  const out=v.report([{id:16,truth:[0,7,10],matched:2,rows:[row(16,0,0),row(16,7,10,7),row(16,null,0)]}],m);
  a.equal(out.targets[10].truth,1);a.equal(out.targets[10].correct,0);
  a.equal(out.rescuedCorrect,1);a.equal(out.rescuedWrong,1);a.equal(out.baselineCorrect,1);
});

test("expanded calibration is an explicit fixed participant cohort",()=>{
  const ids=[2,7,11,12,13,14,15];
  const extra=ids.slice(2).flatMap(id=>[row(id,0,0),row(id,7,10),row(id,10,20),row(id,null,50)]);
  const m=v.fitFallback(tr,[...cal,...extra],ids);
  a.equal(v.predict(row(16,0,0),m),0);
  a.throws(()=>v.fitFallback(tr,[...cal,...extra],[2,7,11,12,13,14,16]));
  a.throws(()=>v.fitFallback(tr,[...cal,...extra,row(16,0,0)],ids));
  a.throws(()=>v.fitFallback(tr,[...cal,...extra],ids.slice(0,-1)));
});
test("no supported gate is an explicit no-model result",()=>{
  const m=v.fitFallback(tr,[row(2,0,0),row(7,7,10)]);
  a.equal(m.k,null);a.equal(m.calibrationRescued,0);a.deepEqual(m.gates,{});
});
