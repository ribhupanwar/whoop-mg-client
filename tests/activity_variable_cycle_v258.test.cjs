"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const m=require("../tools/research_activity_variable_cycle_v258.cjs");
const wave=durations=>durations.flatMap(n=>Array.from({length:n},(_,i)=>{
  const t=i*2*Math.PI/n;return [Math.sin(t),.2*Math.cos(t),1,35*Math.cos(t),4*Math.sin(t),0];
}));
const raw=wave([100,120,85,140,100,125,90,110]);
const still=Array.from({length:300},()=>[0,0,1,0,0,0]);
const motion=Array.from({length:300},(_,i)=>[Math.sin(i/10),0,1,45,0,0]);
test("variable duration cycles without a single global period",()=>{
 const r=m.candidates(raw);assert.notEqual(r.narrowRound,null);assert.ok(Math.abs(r.narrowRound-8)<=1);
 assert.ok(Number.isFinite(r.variation));
});
test("stationary and single-sensor movement cannot yield a count",()=>{
 assert.equal(m.candidates(still).narrowRound,null);
 assert.equal(m.candidates(raw.map(r=>[...r.slice(0,3),0,0,0])).narrowRound,null);
});
test("axis mask does not impute or read the absent axis",()=>{
 assert.deepEqual(m.candidates(raw,[1]),m.candidates(raw.map(r=>[r[0],NaN,...r.slice(2)]),[1]));
 assert.equal(m.candidates(raw.map(r=>[r[0],NaN,...r.slice(2)])).narrowRound,null);
 assert.equal(m.candidates(raw,[0,1]).narrowRound,null);
 assert.throws(()=>m.candidates(raw,[1,1]),/axis mask/);
});
test("rotation preserves both-sensor full-axis candidate",()=>{
 const rotate=require("../tools/research_activity_paired_ablation_v246.cjs").rotate;
 const r=m.candidates(raw),s=m.candidates(rotate(raw));
 for(const k of ["narrowRound","narrowFull","wideRound","wideFull"])assert.equal(r[k],s[k]);
});
test("motion windows separate two bouts and exclude long rest",()=>{
 assert.deepEqual(m.segments([...motion,...still,...motion]),[{start:0,end:300},{start:600,end:900}]);
 assert.deepEqual(m.segments(still),[]);
 assert.deepEqual(m.segments(motion.slice(0,50)),[]);
});
test("invalid sample interval is a hard barrier",()=>{
 assert.deepEqual(m.segments([...motion,...Array(50).fill(null),...motion]),[{start:0,end:300},{start:350,end:650}]);
});
test("calibration needs independent people and zero large errors",()=>{
 const rows=Array.from({length:4},(_,i)=>({person:i+1,reps:8,adaptive:m.candidates(raw)}));
 assert.equal(m.choice(rows.slice(0,2)),null);
 assert.equal(m.gate(rows,rows.slice(0,3).map((r,i)=>({...r,person:i+10}))).passed,true);
 assert.equal(m.gate(rows,rows.slice(0,3).map((r,i)=>({...r,person:10+i,reps:i===0?20:8}))).passed,false);
 assert.equal(m.gate(rows,rows.slice(0,3).map(r=>({...r,person:10}))).passed,false);
});
test("old qualified counts cannot be overwritten and unknown names abstain",()=>{
 const rows=ids=>ids.flatMap(person=>["A","B"].map(label=>({person,id:person+label,label,reps:10,
   counts:Array(24).fill(10),vote:10,period:10,projection:10,adaptive:{narrowRound:30,wideRound:30,narrowFull:30,wideFull:30}})));
 const g={train:rows([1,2,3,4]),cal:rows([5,6,7]),dev:rows([8,9])};
 const f=m.fit(g,["A","B"]);
 assert.equal(f.baseline(g.dev[0],"A"),10);
 assert.equal(f.predict(g.dev[0],"A"),10);
 assert.equal(f.predict(g.dev[0],null),null);
});
