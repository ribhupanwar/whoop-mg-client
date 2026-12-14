"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const v=require("../tools/benchmark_activity_gym_set_names_v29.cjs");
const w=(i,y=0)=>({block:0,start:i*250,end:i*250+249,y,v:Array.from({length:75},(_,j)=>Math.sin((i*25+Math.floor(j/3))*.17+(j%3)*.9))});
const e={block:0,start:0,end:999};
test("temporal features are finite, ordered and label-blind",()=>{
  const ws=[w(0),w(1),w(2),w(3)],f=v.describeTemporal(ws,e);
  a.equal(f.length,62);a.ok(f.every(Number.isFinite));
  a.deepEqual(f,v.describeTemporal(ws.map(x=>({...x,y:10})),e));
  const reversed=ws.map((x,i)=>({...x,v:ws[3-i].v}));
  a.notDeepEqual(f,v.describeTemporal(reversed,e));
  a.equal(v.describe(ws,e).length,110);
});
test("temporal descriptor abstains on gaps, wrong length, nonfinite and no movement",()=>{
  a.equal(v.describeTemporal([w(0),w(2)],e),null);
  a.equal(v.describeTemporal([w(0),{...w(1),v:[0]}],e),null);
  a.equal(v.describeTemporal([w(0),{...w(1),v:Array(75).fill(NaN)}],e),null);
  a.equal(v.describeTemporal([w(0),w(1)].map(x=>({...x,v:Array(75).fill(1)})),e),null);
});
test("new descriptor never crosses block boundary or consumes outside event",()=>{
  const a0=w(0),a1=w(1),a2=w(2),a3=w(3);
  const interval={block:0,start:250,end:749};
  a.deepEqual(v.describeTemporal([a0,a1,a2,a3],interval),v.describeTemporal([a1,a2],interval));
  a.equal(v.describeTemporal([a1,{...a2,block:1}],interval),null);
});
test("existing conservative gate applies to V31 vectors and protects baseline",()=>{
  const rows=[3,4,5].flatMap(id=>[0,7,10].map(truth=>({id,truth,v:Array(62).fill(truth),baseline:null})));
  const ids=[2,7,11,12,13,14,15];
  const cal=ids.flatMap(id=>[0,7,10].map(truth=>({id,truth,v:Array(62).fill(truth),baseline:null})));
  const m=v.fitFallback(rows,cal,ids);
  a.equal(v.predict({id:16,truth:7,v:Array(62).fill(7),baseline:null},m),7);
  a.equal(v.predict({id:16,truth:7,v:Array(62).fill(7),baseline:0},m),0);
  const conflicting=v.fitFallback(rows,[...cal,{id:2,truth:null,v:Array(62).fill(7),baseline:null}],ids);
  a.equal(v.predict({id:16,truth:7,v:Array(62).fill(7),baseline:null},conflicting),null);
  a.throws(()=>v.fitFallback(rows,[...cal,{id:21,truth:7,v:Array(62).fill(7),baseline:null}],ids));
});
