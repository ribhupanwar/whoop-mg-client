"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict"),m=require("../tools/research_activity_recofit_continuous_v330.cjs");
test("unknown time and partial truth never become observed rest or qualifying counts",()=>{
 assert.equal(m.covered({start:0,end:2},[{start:0,end:1},{start:1,end:2}]),true);
 assert.equal(m.covered({start:0,end:2},[{start:0,end:.9},{start:1,end:2}]),false);
 assert.equal(m.fullTruth({start:0,end:3},{times:[1,2]}),false);
 const t={start:0,end:3,label:"Chest Press (rack)",reps:5};
 const r={truth:[t],pairs:[{}],rows:[{truth:t,scored:true,run:{times:[1,2]},pred:{baseline:{label:t.label,count:5}}}]};
 assert.equal(m.score(r,"baseline").qualifiedCounts,0);assert.equal(m.score(r,"baseline").wrongOrIncompleteCounts,1);
});
