"use strict";
const assert = require("node:assert/strict");
const test = require("node:test");
const fs = require("node:fs");
const path = require("node:path");
const {runExpandedCardio} = require("../tools/activity_dsads_cardio_expanded.cjs");
const read = name => JSON.parse(fs.readFileSync(path.join(__dirname, "../tools", name), "utf8"));
const old = read("activity_dsads_cardio_pilot_manifest.json");
const fresh = read("activity_dsads_cardio_expanded_manifest.json");

test("frozen real-data expanded pilot", () => {
  const r = runExpandedCardio(old, fresh);
  assert.equal(r.source_rows, 188);
  assert.deepEqual(r.split, {original_training:32,original_calibration:16,expanded_training:64,expanded_calibration_target:32,expanded_calibration_other:24,fresh_test_target:16,fresh_test_other:24});
  assert.equal(r.selected.k, 1);
  assert.deepEqual([r.v1.test.correct,r.expanded_fixed.test.correct,r.selected.test.correct], [10,12,13]);
  assert.equal(r.selected.test.accepted,14);
  assert.equal(r.selected.test.wrong_accepted,1);
  assert.equal(r.selected.test.unknown_rejected,23);
  assert.deepEqual(r.selected.test.confusion.cycling, {cycling:7,rowing:1});
  assert.deepEqual(r.selected.test.confusion.elliptical, {unknown:2,elliptical:2});
  assert.deepEqual(r.selected.test.confusion.rowing, {rowing:4});
  assert.deepEqual(r.selected.test.confusion.unknown_stepper, {unknown:3,elliptical:1});
});
test("all selected calibration gates reject known errors and non-targets", () => {
  const r=runExpandedCardio(old,fresh);
  for(const c of r.selection) {
    assert.equal(c.calibration_wrong,0);
    assert.equal(c.calibration_non_target_rejected,24);
  }
  assert.equal(r.selected.calibration.correct,32);
});
test("test feature perturbation cannot select k or thresholds", () => {
  const a=runExpandedCardio(old,fresh);
  const altered=structuredClone(fresh);
  for(const row of altered.rows)if(/\/p[78]\//.test(row.path))row.features=row.features.map(x=>x+123.45);
  const b=runExpandedCardio(old,altered);
  assert.deepEqual(a.selection,b.selection);
  assert.equal(a.selected.k,b.selected.k);
  assert.deepEqual(a.selected.limits,b.selected.limits);
});
test("reject incomplete, duplicate, wrong-domain and cross-manifest source identities", () => {
  for(const bad of [{...fresh,rows:fresh.rows.slice(1)},
    {...fresh,rows:[...fresh.rows,fresh.rows[0]]},
    {...fresh,domain:"wrong"},
    {...fresh,rows:[{...fresh.rows[0],git_blob_sha1:old.rows[0].git_blob_sha1},...fresh.rows.slice(1)]}])
    assert.throws(()=>runExpandedCardio(old,bad));
});
