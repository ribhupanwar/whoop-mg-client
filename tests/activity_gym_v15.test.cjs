// node --test tests/activity_gym_v15.test.cjs
"use strict";
const test=require("node:test"),assert=require("node:assert/strict");
const {features,fit,selectCohort}=require("../tools/benchmark_activity_gym_v15.cjs");
const {entries}=require("../tools/benchmark_activity_gym_pilot.cjs");
const manifest=require("../tools/activity_gym_ulift_manifest.json");
function vector(y,n=0){return Array.from({length:75},(_,i)=>{
  const t=Math.floor(i/3),j=i%3;
  if(y===15)return .1+j*.03;
  return (y+1)*.35+(j+1)*Math.sin(t*(.2+y*.03)+n*.02);
});}
function session(id){return {id,truth:[{block:0,endBlock:0,start:0,end:749,startT:0,endT:750}],windows:
  Array.from({length:48},(_,i)=>({id,y:Math.floor(i/3),v:vector(Math.floor(i/3),i%3),
    block:0,start:i*250,end:(i+1)*250-1,startT:i*250,endT:(i+1)*250-1}))};}
const original=Array.from({length:10},(_,i)=>session(i+1));
test("temporal features finite and order-sensitive",()=>{
  const v=vector(4);assert.equal(features(v).length,55);assert.ok(features(v).every(Number.isFinite));
  const rev=Array.from({length:25},(_,i)=>v.slice((24-i)*3,(25-i)*3)).flat();
  assert.notDeepEqual(features(v),features(rev));assert.throws(()=>features([NaN]));
});
test("separate work/rest and exercise models fit reproducibly; inference ignores truth",()=>{
  const a=fit(original),b=fit(original);const v=vector(15);
  assert.deepEqual(a.infer(v),b.infer(v));assert.deepEqual(a.gates,b.gates);
  assert.ok(a.infer(v).work<a.infer(vector(10)).work);assert.equal(a.steps.work,2880);
  assert.equal(a.steps.exercise,21600);
  const changed=structuredClone(original);for(const s of changed.filter(s=>[1,6].includes(s.id)))for(const w of s.windows)w.y=15-w.y;
  const c=fit(changed);assert.deepEqual(a.infer(vector(5)),c.infer(vector(5)));
  assert.deepEqual(a.gates,c.gates);assert.deepEqual(a.policy,c.policy);
});
test("evaluation rejects participant leakage and reports explicit unknowns",()=>{
  const m=fit(original);assert.throws(()=>m.evaluate([session(2)]));assert.throws(()=>m.evaluate([session(3)]));
  assert.throws(()=>fit([...original.slice(0,9),session(11)]));
  const r=m.evaluate([session(21)]);assert.equal(r.subjects,1);
  assert.equal(r.classes.reduce((n,x)=>n+x.n,0),48);
  assert.equal(r.confusion.flat().reduce((a,b)=>a+b,0),48);
});
test("final fifteen subjects are disjoint from prior development and original cohorts",()=>{
  const d=selectCohort(manifest,entries,"development"),f=selectCohort(manifest,entries,"final");
  const ids=new Set(d.map(x=>x.id));assert.equal(ids.size,10);assert.equal(new Set(f.map(x=>x.id)).size,15);
  assert.ok(f.every(x=>x.id>=21&&!ids.has(x.id)));
  assert.equal(f.length,new Set(f.map(x=>x.path)).size);
});
