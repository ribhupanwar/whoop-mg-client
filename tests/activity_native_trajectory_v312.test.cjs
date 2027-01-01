"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict"),m=require("../tools/research_activity_native_trajectory_v312.cjs");
function motion(periods,kind="squat"){
 return periods.flatMap(n=>Array.from({length:n},(_,i)=>{
   const t=i*2*Math.PI/n;
   return kind==="squat"?[.2*Math.cos(t),.1*Math.sin(t),1+.1*Math.sin(t),45*Math.cos(t),20*Math.sin(t),10*Math.cos(t)]:[.1*Math.sin(t),.25*Math.cos(t),1+.03*Math.cos(2*t),15*Math.sin(t),65*Math.cos(t),8*Math.sin(2*t)];
 }));
}
const raw=motion([100,100,100,100,100,100,100]),events=Array.from({length:6},(_,i)=>({start:i*100,apex:i*100+50,end:(i+1)*100}));
test("rigid rotation invariance, fixed width and missing sample rejection",()=>{
 const rot=raw.map(r=>[r[1],r[2],r[0],r[4],r[5],r[3]]),a=m.series(raw),b=m.series(rot);
 assert.ok(a.every((r,i)=>r.every((v,j)=>Math.abs(v-b[i][j])<1e-10)));
 assert.equal(m.series([...raw.slice(0,-1),null]),null);
 const x=m.describe(raw),y=m.describe(rot);assert.equal(x.invariant.length,175);assert.equal(y.invariant.length,175);assert.ok(x.invariant.every((v,i)=>Math.abs(v-y.invariant[i])<1e-6));
});
test("constrained DTW matches observed trajectory under variable speed",()=>{
 const periods=[80,120,95,130,110,90,100],r=motion(periods),e=[];let at=0;
 for(const n of periods.slice(0,-1)){e.push({start:at,apex:at+Math.floor(n/2),end:at+n});at+=n;}
 const q=m.consensus(r,e);assert.ok(q);assert.equal(q.events.length,6);assert.deepEqual(q.events.map(x=>x.end),e.map(x=>x.end));
 const a=m.shape(r,e);assert.ok(m.dtw(a[0].path,a[1].path)<.08);assert.equal(m.dtw(a[0].path,a[1].path,10),null);
});
test("insufficient, invalid, or uncorroborated cycles abstain",()=>{
 assert.equal(m.consensus(raw,events.slice(0,2)),null);assert.equal(m.shape(raw,[{start:0,end:raw.length}]),null);
 const still=Array.from({length:400},()=>[0,0,1,0,0,0]);assert.equal(m.eventEvidence(still).strict,null);
 const x=m.eventEvidence(raw);assert.ok(x.strict||x.relaxed);
 for(const k of ["strict","relaxed"])if(x[k])assert.ok(x[k].events.every((e,i)=>e.start<e.end&&e.end<raw.length&&(!i||x[k].events[i-1].end<=e.start)));
});
test("measured quiet gap may split; missing samples never bridge",()=>{
 const a=motion([100,100,100,100]),rest=Array.from({length:100},()=>[0,0,1,0,0,0]),policy={width:25,maxIdle:125,minLength:250,occupancy:.35};
 const s=m.motionSegments([...a,...rest,...a],policy);assert.equal(s.length,2);assert.ok(s[0].end<=400&&s[1].start>=500);
 const t=m.motionSegments([...a,...Array(100).fill(null),...a],policy);assert.equal(t.length,2);assert.ok(t[0].end<=400&&t[1].start>=500);
});
test("paired synthetic participant cohort executes both complete pipelines without promotion",()=>{
 const sessions=[],targets=["squat","chest_press"];
 for(let p=0;p<8;p++){
   const split=p<3?"training":p<6?"calibration":"test",annotations=[],rows=[];
   const add=(label,r,reps)=>{const a={label,start_ms:rows.length*20,end_ms:(rows.length+r.length)*20};if(reps){a.reps=reps;a.rep_events_ms=Array.from({length:reps},(_,j)=>a.start_ms+Math.floor((j+1)*(a.end_ms-a.start_ms)/(reps+1)));}annotations.push(a);rows.push(...r);};
   const still=Array.from({length:750},()=>[0,0,1,0,0,0]);
   add("squat",motion([100,105,95,100,110,90]),6);add("rest",still);add("chest_press",motion([75,70,80,75,72,78,75,75],"chest_press"),8);
   add("walking",Array.from({length:750},(_,i)=>[.03*Math.sin(i/5),.02,1,8*Math.sin(i/5),3,0]));add("other",Array.from({length:750},(_,i)=>[.05*Math.sin(i/11),.01,1,7*Math.sin(i/11),1,0]));
   sessions.push({person:"synthetic-"+p,split,annotations,totalRows:rows.length,runs:[{start_ms:0,end_ms:rows.length*20,rows}]});
 }
 assert.equal(m.compare(sessions.slice(0,1),targets).modelFitted,false);
 const r=m.compare(sessions,targets);assert.equal(r.modelFitted,true);assert.equal(r.productionEligible,false);
 assert.equal(r.baseline.test.expected,4);assert.equal(r.trajectory.test.expected,4);assert.equal(r.baseline.test.annotatedRepEvents,28);assert.equal(r.trajectory.test.annotatedRepEvents,28);
 assert.ok(r.trajectory.test.matchedRepEvents<=28);
 console.log("SYNTHETIC_PAIRED_METRICS "+JSON.stringify({baseline:r.baseline.test,trajectory:r.trajectory.test}));
});
