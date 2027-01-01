"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const v=require("../tools/activity_gym_cycle_names_v33.cjs");
const w=(i,period=20)=>({block:0,start:250*i,end:250*i+249,y:7,v:Array.from({length:75},(_,j)=>{
  const t=(i*25+Math.floor(j/3))*2*Math.PI/period;
  return [2*Math.sin(t),.6*Math.cos(t),.2*Math.sin(2*t)+1][j%3];
})});
const ws=Array.from({length:8},(_,i)=>w(i)),e={block:0,start:0,end:1999};
test("individual cycles have finite fixed-size phase features, label blind",()=>{
  const r=v.alignCycles(ws,e);a.ok(r);a.equal(r.features.length,144);
  a.ok(r.features.every(Number.isFinite));a.ok(r.cycles.length>=2);
  a.ok(r.cycles.every((c,i)=>c.duration>=5&&(!i||c.start===r.cycles[i-1].end)));
  a.deepEqual(v.describeCycle(ws,e),v.describeCycle(ws.map(x=>({...x,y:0})),e));
});
test("cycle shape captures distinct dip-drive and axis sequence",()=>{
  const r=v.describeCycle(ws,e);
  const other=ws.map(x=>({...x,v:x.v.map((z,j)=>j%3===1?-z:z)}));
  a.notDeepEqual(r,v.describeCycle(other,e));
});
test("no cycles from constant, invalid, missing or cross-block evidence",()=>{
  a.equal(v.alignCycles(ws.map(w=>({...w,v:Array(75).fill(1)})),e),null);
  a.equal(v.alignCycles(ws.filter((_,i)=>i!==3),e),null);
  a.equal(v.alignCycles(ws.map((w,i)=>i===3?{...w,block:1}:w),e),null);
  a.equal(v.alignCycles(ws.map((w,i)=>i===3?{...w,v:Array(75).fill(NaN)}:w),e),null);
  a.equal(v.alignCycles([ws[0]],e),null);
});
test("selected observed event excludes outside windows",()=>{
  const interval={block:0,start:250,end:1749};
  a.deepEqual(v.describeCycle(ws,interval),v.describeCycle(ws.slice(1,7),interval));
});
test("preserve V24 and V31, cycle fallback only on unknown",()=>{
  const none={rank:()=>null,gates:{}};
  const gate=y=>({rank:()=>({label:y,distance:.1,margin:.9}),gates:{[y]:{distance:.2,margin:.8}}});
  a.deepEqual(v.composeName(ws,e,3,gate(7),gate(10)),{label:3,source:"v24"});
  a.deepEqual(v.composeName(ws,e,null,gate(7),gate(10)),{label:7,source:"v31"});
  a.deepEqual(v.composeName(ws,e,null,none,gate(10)),{label:10,source:"v33-cycle"});
  a.deepEqual(v.composeName(ws,e,null,none,gate(10),false),{label:null,source:"unknown"});
  a.deepEqual(v.composeName(ws,e,null,none,none),{label:null,source:"unknown"});
});
test("final decision fails closed on errors, low support, count regression or set drift",()=>{
  const p={correctNames:2,wrongNames:0,countsOnUnmatchedOrWrongName:0,predicted:5,matched:4,censored:1,predictedRestIntervals:2,
    qualifiedReps:1,withinOneReps:1,absoluteRepError:0};
  const row=n=>({prior:p,candidate:{...p,correctNames:p.correctNames+n}});
  a.equal(v.decision([row(2),row(1)]).eligible,true);
  a.equal(v.decision([row(3),row(0)]).eligible,false);
  a.equal(v.decision([row(1),row(1)]).eligible,false);
  for(const [k,x] of [["wrongNames",1],["countsOnUnmatchedOrWrongName",1],["predicted",6],["absoluteRepError",2]]){
    const r=row(1);r.candidate[k]=x;a.equal(v.decision([row(2),r]).eligible,false);
  }
});
test("training refuses final subjects before fitting",()=>{
  a.throws(()=>v.fitModels(Array.from({length:10},(_,i)=>({id:i+1})),[2,7,11,12,13,14,21].map(id=>({id})),{},()=>-1));
});
