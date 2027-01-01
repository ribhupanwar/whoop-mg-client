"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict");
const m=require("../tools/research_activity_events_v276.cjs");
const wave=ns=>ns.flatMap(n=>Array.from({length:n},(_,i)=>{const t=i*2*Math.PI/n;return [Math.sin(t),.2*Math.cos(t),1,35*Math.cos(t),4*Math.sin(t),0];}));
const raw=wave([100,120,85,140,100,125,90,110]),still=Array.from({length:800},()=>[0,0,1,0,0,0]);
test("observed complete cycle intervals and bounded indices",()=>{
 const e=m.eventEvidence(raw).strict;assert.ok(e);assert.ok(Math.abs(e.events.length-8)<=1);
 for(const [i,r] of e.events.entries()){
   assert.ok(r.start<r.apex&&r.apex<r.end&&r.end<raw.length);if(i)assert.ok(e.events[i-1].end<=r.start);
 }
 const rotate=require("../tools/research_activity_paired_ablation_v246.cjs").rotate;
 assert.equal(m.eventEvidence(rotate(raw)).strict.events.length,e.events.length);
});
test("still, missing samples and one sensor abstain",()=>{
 for(const r of [still,[...raw.slice(0,-1),null],raw.map(r=>[...r.slice(0,3),0,0,0])])assert.equal(m.eventEvidence(r).strict,null);
});
test("ordered pairing never duplicates or invents events",()=>{
 const a={events:[{start:0,apex:25,end:50},{start:50,apex:75,end:100},{start:100,apex:125,end:150}],jitter:0};
 assert.equal(m.pairCycles([a],[a]).events.length,3);
 assert.equal(m.pairCycles([a],[{...a,events:a.events.slice(0,1)}]),null);
});
test("local windows preserve missing data and are not duplicate support",()=>{
 const r=m.localEvidence(wave(Array(12).fill(100)));assert.equal(r.windows,3);assert.ok(r.qualified>=2);
 assert.equal(m.localEvidence([...raw.slice(0,-1),null]).qualified,0);
});
test("selection excludes false-workout regressions and unknown names",()=>{
 const arms=["original","recurrence","eventStrict","eventRelaxed","local","eventLocal"];
 const cal=Object.fromEntries(arms.map(k=>[k,{correct:k==="eventStrict"?9:7,wrong:0,withinOne:5}]));
 const known=[{result:Object.fromEntries(arms.map(k=>[k,{workouts:k==="original"||k==="eventRelaxed"?1:0}]))}];
 assert.equal(m.select(cal,known).selected,"eventStrict");assert.ok(!m.select(cal,known).eligible.includes("eventRelaxed"));
 assert.equal(m.accept(null,null,null,"eventStrict"),false);
});
