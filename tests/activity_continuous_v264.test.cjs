"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const m=require("../tools/research_activity_continuous_v264.cjs");
const wave=ns=>ns.flatMap(n=>Array.from({length:n},(_,i)=>{const t=i*2*Math.PI/n;return [Math.sin(t),.2*Math.cos(t),1,35*Math.cos(t),4*Math.sin(t),0];}));
const raw=wave([100,120,85,140,100,125,90,110]);
const motion=Array.from({length:300},(_,i)=>[Math.sin(i/10),0,1,45,0,0]);
const rest=Array.from({length:300},()=>[0,0,1,0,0,0]);
test("trajectory count under variable cadence",()=>{
 const r=m.trajectory(raw);
 assert.notEqual(r.returnRound,null);assert.ok(Math.abs(r.returnRound-8)<=1);
 const rotate=require("../tools/research_activity_paired_ablation_v246.cjs").rotate;
 assert.deepEqual(m.trajectory(rotate(raw)),r);
});
test("invalid, stationary and one-sensor trajectory abstain",()=>{
 for(const w of [rest,raw.map(r=>[...r.slice(0,3),0,0,0]),[...raw.slice(0,-1),null]])
   assert.equal(m.trajectory(w).returnRound,null);
});
test("fragment suppression and precise last active boundary",()=>{
 assert.deepEqual(m.motionSegments(motion.slice(0,200)),[]);
 assert.deepEqual(m.motionSegments([...motion,...rest]),[{start:0,end:300}]);
 assert.deepEqual(m.motionSegments([...rest,...motion,...rest]),[{start:300,end:600}]);
});
test("bridge bounded valid pause, never hard gap or long rest",()=>{
 assert.deepEqual(m.motionSegments([...motion,...rest.slice(0,75),...motion]),[{start:0,end:675}]);
 assert.deepEqual(m.motionSegments([...motion,...rest,...motion]),[{start:0,end:300},{start:600,end:900}]);
 assert.deepEqual(m.motionSegments([...motion,...Array(25).fill(null),...motion]),[{start:0,end:300},{start:325,end:625}]);
});
test("one to one overlap matching",()=>{
 assert.equal(m.match([{start:0,end:100},{start:10,end:100}],[{start:0,end:100}]).length,1);
 assert.deepEqual(m.match([{start:0,end:10}],[{start:20,end:30}]),[]);
});
test("workout aggregates counts without invented repetition events",()=>{
 const rows=[...motion,...rest,...motion],sets=[{start:0,end:300,label:"a",reps:8},{start:600,end:900,label:"b",reps:9}];
 let w=m.workouts(rows,sets);
 assert.equal(w.length,1);assert.equal(w[0].reps,17);assert.equal(w[0].duration,900);assert.equal(w[0].restDuration,300);
 w=m.workouts(rows,[sets[0],{...sets[1],reps:null}]);assert.equal(w[0].reps,null);
 w=m.workouts([...motion,...Array(300).fill(null),...motion],sets);assert.equal(w.length,2);
 w=m.workouts(rows,[sets[0],{...sets[1],label:null}]);assert.equal(w[0].end,300);
});
test("negative replay grid preserves missing values",()=>{
 assert.deepEqual(m.downsample([rest[0],rest[0],null,rest[0]]),[rest[0],null]);
});
test("training and calibration support are independent requirements",()=>{
 const r=Array.from({length:4},(_,i)=>({person:i+1,reps:8,candidates:{returnRound:8}}));
 assert.equal(m.trainingChoice(r.slice(0,2),["returnRound"]),null);
 assert.equal(m.calibrated(r,r.slice(0,3).map((x,i)=>({...x,person:i+10})),["returnRound"]).passed,true);
 assert.equal(m.calibrated(r,r.slice(0,3).map((x,i)=>({...x,reps:i===0?20:8})),["returnRound"]).passed,false);
 assert.equal(m.calibrated(r,r.slice(0,3).map(x=>({...x,person:10})),["returnRound"]).passed,false);
});
