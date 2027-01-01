"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const m=require("../tools/research_activity_consolidation_v282.cjs");
const u=require("../tools/research_activity_ulift_consolidation_v282.cjs");
test("edge estimate never creates a timestamp and requires complementary boundary evidence",()=>{
 const e=[{start:50,end:150},{start:150,end:250},{start:250,end:350}],before=JSON.stringify(e);
 assert.equal(m.edgeEstimate(e,401),4);assert.equal(JSON.stringify(e),before);assert.equal(m.edgeEstimate(e,351),null);assert.equal(m.edgeEstimate(e,601),null);
 assert.equal(m.edgeEstimate([{start:0,end:100},{start:180,end:280},{start:280,end:380}],430),null);
 assert.equal(m.edgeEstimate([{start:0,end:100},{start:50,end:150},{start:150,end:250}],300),null);
});
test("name selection vetoes new false workouts",()=>{
 const arms=["original","recurrence","event","agreement","agreementEvent"];
 const cal=Object.fromEntries(arms.map(k=>[k,{correct:k==="agreement"?10:8,wrong:0,withinOne:5}]));
 const neg=[{result:Object.fromEntries(arms.map(k=>[k,{workouts:k==="agreement"?1:0}]))}];
 assert.equal(m.chooseNames(cal,neg).selected,"recurrence");
});
test("all continuous truth retained, strict overlap, inclusive end conversion",()=>{
 const w=(i,work,y)=>({block:0,start:i*250,end:i*250+249,startT:i*250,endT:i*250+249,work14:work,work15:work,y});
 const s={id:11,windows:[w(0,.99,0),w(1,.99,0),w(2,.01,15),w(3,.01,15)],truth:[{block:0,endBlock:0,start:0,end:499},{block:0,endBlock:0,start:1100,end:1300}]};
 const p={mix:.25,enter:.8,exit:.8,on:2,off:2},r=u.geometry([s],p);
 assert.equal(r.truth,2);assert.equal(r.matched,1);assert.equal(r.missed,1);assert.equal(r.meanEndSampleError,0);
 assert.ok(u.choose([s],p).selected.metrics.matched>=r.matched);
});
