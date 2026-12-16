"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict"),m=require("../tools/research_activity_real_trajectory_v324.cjs");
test("calibration selection requires a real positive gain, no wrong-count or negative regression",()=>{
 const b={correct:7,wrong:0,unmatchedNamed:1,withinOne:6,wrongOrUnmatchedCounts:0},n=[{result:{baseline:{workouts:0,named:0},rescue:{workouts:0,named:0}}}];
 assert.equal(m.choose({baseline:b,rescue:{...b,correct:8}},n).selected,"rescue");
 assert.equal(m.choose({baseline:b,rescue:b},n).selected,"baseline");
 assert.equal(m.choose({baseline:b,rescue:{...b,correct:8,wrong:1}},n).selected,"baseline");
 assert.equal(m.choose({baseline:b,rescue:{...b,correct:8,withinOne:5}},n).selected,"baseline");
 assert.equal(m.choose({baseline:b,rescue:{...b,correct:8}},[{result:{baseline:{workouts:0,named:0},rescue:{workouts:1,named:1}}}]).selected,"baseline");
});
test("trajectory filter never adds more observed cycles than source event route",()=>{
 const raw=Array.from({length:700},(_,i)=>{const t=i*2*Math.PI/100;return [.2*Math.cos(t),.1*Math.sin(t),1+.1*Math.sin(t),45*Math.cos(t),20*Math.sin(t),10*Math.cos(t)];});
 const r=m.describe(raw);assert.ok(r);assert.ok(r.shape);
 for(const [a,b] of [["trajectoryStrict","eventStrict"],["trajectoryRelaxed","eventRelaxed"]])if(r.candidates[a]!==null)assert.ok(r.candidates[a]<=r.candidates[b]);
});
