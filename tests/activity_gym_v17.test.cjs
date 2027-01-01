"use strict";
const test=require("node:test"),assert=require("node:assert/strict");
const fusion=require("../tools/benchmark_activity_gym_v17.cjs");
const v16=require("../tools/benchmark_activity_gym_reps_v16.cjs");
const reps=require("../tools/benchmark_activity_gym_reps_v17.cjs");
const manifest=require("../tools/activity_gym_ulift_rep_dev_manifest.json");
test("V17 causal fusion, cohort isolation and discontinuity guards",()=>{
  assert.equal(fusion.selfTest(),18);
});
test("V16 relative repetition and qualification regressions",()=>{
  assert.equal(v16.selfTest(),13);
});
test("V17 frozen repetition policy and development isolation",()=>{
  assert.equal(reps.selfTest(),11);
  const rows=reps.validateManifest(manifest);
  assert.equal(rows.length,30);
  assert.equal(new Set(rows.map(x=>x.id)).size,10);
  assert.ok(rows.every(x=>x.id>=11&&x.id<=20));
});
