"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const m=require("../tools/research_activity_open_set_v270.cjs");
const raw=Array.from({length:800},(_,i)=>{const t=i*2*Math.PI/100;return [Math.sin(t),.2*Math.cos(t),1,35*Math.cos(t),4*Math.sin(t),0];});
const still=Array.from({length:600},()=>[0,0,1,0,0,0]);
test("matched dual-sensor lag and phase templates",()=>{
 const p=m.periodic(raw);assert.equal(p.lagRound,8);assert.ok(Math.abs(p.phaseRound-8)<=1);
 const rotate=require("../tools/research_activity_paired_ablation_v246.cjs").rotate;
 const r=m.periodic(rotate(raw));for(const k of ["lagRound","lagFloor","phaseRound","phaseFloor"])assert.equal(r[k],p[k]);
});
test("stationary, single-sensor and missing inputs abstain",()=>{
 for(const r of [still,raw.map(v=>[...v.slice(0,3),0,0,0]),[...raw.slice(0,-1),null]])assert.equal(m.periodic(r).lagRound,null);
});
test("walking-like acceleration cadence distinct from stationary",()=>{
 const walking=still.map((r,i)=>[0,0,1+.18*Math.sin(i*2*Math.PI/25),0,0,0]);
 assert.equal(m.gaitEvidence(walking).ratio,1);assert.equal(m.gaitEvidence(still).ratio,0);
 assert.equal(m.gaitEvidence([...walking.slice(0,-1),null]),null);
});
test("selection rejects a policy that removes too many correct names",()=>{
 const arms=["original","gait","recurrence","recurrenceGait","countConfirmed"];
 const cal=Object.fromEntries(arms.map(k=>[k,{correctNames:k==="countConfirmed"?4:10,wrongNames:0,withinOne:4}]));
 const negatives=[{result:Object.fromEntries(arms.map((k,i)=>[k,{workouts:5-i}]))}];
 const r=m.selectName(cal,negatives);assert.equal(r.selected,"recurrenceGait");assert.ok(!r.eligible.includes("countConfirmed"));
 cal.recurrenceGait.withinOne=3;assert.equal(m.selectName(cal,negatives).selected,"recurrence");
});
test("unknown names do not become workouts and raw recurrence does not fabricate a count",()=>{
 assert.equal(m.accepts(null,null,null,"original"),false);
 const r={periodic:{corroboration:{score:.9},lagRound:8},gait:{windows:[{},{}],ratio:0},adaptive:{narrowRound:8,wideRound:null},candidates:{returnRound:8}};
 const model={predict:()=>null};
 assert.equal(m.accepts(r,"press",model,"recurrence"),true);
 assert.equal(m.accepts(r,"press",model,"countConfirmed"),false);
 r.gait.ratio=1;assert.equal(m.accepts(r,"press",model,"recurrenceGait"),false);
});
