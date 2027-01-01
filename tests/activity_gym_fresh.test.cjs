// node --test tests/activity_gym_fresh.test.cjs
const test=require("node:test"),assert=require("node:assert/strict");
const {entries,validateFreshCohort}=require("../tools/benchmark_activity_gym_pilot.cjs");
const {selectFresh}=require("../tools/benchmark_activity_gym_fresh.cjs");
const manifest=require("../tools/activity_gym_ulift_manifest.json");
test("fixed external cohort is disjoint and deterministic",()=>{
  const a=selectFresh(manifest,entries),b=selectFresh(manifest,entries);
  assert.deepEqual(a,b);assert.equal(a.length,10);assert.equal(new Set(a.map(f=>f.id)).size,10);
  const known=new Set(entries.map(e=>e[0].split("/")[0]));
  assert.ok(a.every(f=>!known.has(f.path.split("/")[0])));
});
test("full external manifest covers all sessions of all 25 unseen participants",()=>{
  const a=selectFresh(manifest,entries,true),known=new Set(entries.map(e=>e[0].split("/")[0]));
  assert.equal(new Set(a.map(f=>f.id)).size,25);
  assert.equal(a.length,manifest.files.filter(f=>!known.has(f.path.split("/")[0])).length);
  assert.equal(new Set(a.map(f=>f.path)).size,a.length);
});
test("source or cohort substitution fails closed",()=>{
  const a=structuredClone(manifest);a.files.find(f=>f.path===entries[0][0]).sha="0".repeat(40);
  assert.throws(()=>selectFresh(a,entries));
  const s=Array.from({length:10},(_,i)=>({id:i+1}));
  assert.throws(()=>validateFreshCohort(s,[{id:1,windows:[{}]}]));
  assert.throws(()=>validateFreshCohort(s.slice(1),[{id:11,windows:[{}]}]));
  assert.throws(()=>validateFreshCohort(s,[{id:11,windows:[]}]));
  assert.doesNotThrow(()=>validateFreshCohort(s,[{id:11,windows:[{}]},{id:11,windows:[{}]}]));
});
