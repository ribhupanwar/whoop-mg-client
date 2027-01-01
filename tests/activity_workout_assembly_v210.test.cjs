"use strict";
const test=require("node:test");
const assert=require("node:assert/strict");
const assembly=require("../tools/research_activity_workout_assembly_v210.cjs");
const rejection=require("../tools/research_activity_rejection_v198.cjs");
const press=require("../tools/research_activity_press_pair_v197.cjs");
test("V197 press research selftest",()=>assert.equal(press.selftest(),7));
test("V198 rejection research selftest",()=>assert.equal(rejection.selftest(),8));
test("V210 assembly selftest",()=>assert.equal(assembly.selftest(),13));
test("V210 exhaustive duration partition and event uniqueness",()=>{
 const kinds=["exercise:a","exercise:b","rest","negative","unknown","invalid"];
 for(let code=0;code<6**6;code++){
 let v=code;
 const windows=Array.from({length:6},(_,i)=>{const [kind,label]=kinds[v%6].split(":");v=Math.floor(v/6);return {session:"s",start:i*2,end:i*2+2,kind,label,reps:kind==="exercise"?[i*2+1]:[]};});
 for(const w of assembly.assemble(windows,{confirm:2,restLimit:4})){
 assert.equal(w.duration,w.activeDuration+w.rests.reduce((s,r)=>s+r.end-r.start,0));
 assert.ok(w.sets.length>0);
 const reps=w.sets.flatMap(s=>s.reps);
 assert.equal(new Set(reps).size,reps.length);
 for(const s of w.sets)for(const t of s.reps)assert.ok(t>=s.start&&t<s.end);
 }
 }
});
