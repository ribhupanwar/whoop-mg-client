"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {mkdtempSync, writeFileSync, rmSync} = require("node:fs");
const {join} = require("node:path");
const {tmpdir} = require("node:os");
const v242 = require("../tools/research_activity_recofit_joint_v242.cjs");
const v243 = require("../tools/research_activity_orientation_features_v243.cjs");
const ab = require("../tools/research_activity_paired_ablation_v246.cjs");

function fixture() {
  function row(person, label) {
    const feature = [label === "A" ? 0 : 8, person % 2];
    const vectors = {feature, invariant: [...feature, 1], sensor: [...feature, 1, 2]};
    const counts = Array(24).fill(null);
    // Only one triplet is available per exercise, across three distinct channels.
    for (const k of label === "A" ? [0,3,6] : [9,12,15]) counts[k] = 8;
    return {id: person + label, person, label, reps: 8, counts, cycles: 8,
      ...vectors, rotated: structuredClone(vectors), drift: 0};
  }
  const group = ids => ids.flatMap(id => [row(id, "A"), row(id, "B")]);
  return {train: group([1,2,3,4]), cal: group([5,6,7]), dev: group([8,9])};
}

test("pinned inputs fail closed before parsing modified recordings", t => {
  const root = mkdtempSync(join(tmpdir(), "activity-replay-"));
  t.after(() => rmSync(root, {recursive: true, force: true}));
  writeFileSync(join(root, "recordings.csv"), "unverified");
  assert.throws(() => ab.recofit(root), /blob mismatch/);
});

test("duplicate identities, participant leakage and corrupt vectors stop paired analysis", () => {
  for (const [patch, message] of [
    [{id: "1A"}, /recording/], [{person: 5}, /overlap/], [{feature: [0, NaN]}, /feature/],
    [{counts: []}, /count/], [{reps: 0}, /truth/]
  ]) {
    const groups = fixture();
    Object.assign(groups.dev[0], patch);
    assert.throws(() => ab.compare(groups), message);
  }
});

test("same records and same gates reproduce V242 without pooling exercise-specific channels", () => {
  const groups = fixture(), report = ab.compare(groups), old = v242.evaluate(groups);
  const baseline = report.arms.original_feature;
  assert.deepEqual(report.policies.specific, old.policies);
  assert.deepEqual(baseline.gates, old.gates);
  assert.deepEqual(baseline.calibrated, baseline.frozenV242);
  assert.equal(baseline.forced.names.correct, old.dev.forcedCorrect);
  assert.equal(baseline.calibrated.counts.specific.exact, old.dev.joint.exact);
  assert.equal(report.oracle.specific.exact, 4);
  assert.equal(report.oracle.pooled.emitted, 0);
  assert.equal(report.oracle.pooled.maeOnCorrectName, null);
});

test("development truth cannot change fitted gates, counter policy or output totals", () => {
  const groups = fixture(), a = ab.compare(groups);
  for (const r of groups.dev) {
    r.reps += 14;
    r.label = r.label === "A" ? "B" : "A";
  }
  const b = ab.compare(groups);
  assert.deepEqual(a.policies, b.policies);
  for (const [k, arm] of Object.entries(b.arms)) {
    assert.deepEqual(a.arms[k].gates, arm.gates);
    assert.equal(arm.calibrated.names.accepted, 4);
    assert.equal(arm.calibrated.names.correct, 0);
    assert.equal(arm.calibrated.counts.specific.emitted, 4);
    assert.equal(arm.calibrated.counts.specific.wrongNameWithCount, 4);
    assert.equal(arm.calibrated.counts.specific.exact, 0);
    assert.equal(arm.calibrated.counts.specific.maeOnCorrectName, null);
  }
});

test("calibration failure suppresses a count even with perfect agreement at evaluation", () => {
  const groups = fixture();
  groups.cal[0].reps = 12;
  const report = ab.compare(groups);
  assert.equal(report.policies.specific.A.maxSpread, null);
  assert.equal(report.policies.specific.B.maxSpread, 2);
  assert.equal(report.oracle.specific.emitted, 2);
  assert.equal(report.fixedSpreadDiagnostics[0].dev.specific.emitted, 4);
});

test("no count for rejected names, wrong names never earn joint credit", () => {
  const rows = [null, "B", "A", "A"].map((name,i) => ({label: "A", person: i, reps: 8, name, i}));
  const m = ab.countMetrics(rows, r => r.name, (r, name) => {
    assert.ok(name);
    return r.i === 3 ? null : 8;
  });
  assert.deepEqual(m, {eligible: 4, emitted: 2, peopleScored: 2, wrongNameWithCount: 1,
    correctName: 1, exact: 1, withinOne: 1, maeOnCorrectName: 0});
});

test("threshold changes cannot change forced labels and paired losses stay visible", () => {
  const p = {label: "A", d: 0.3, margin: 0.4};
  assert.equal(ab.accept(p, {}), null);
  assert.equal(ab.accept(p, {A: {d: 0.3, margin: 0.4}}), "A");
  assert.equal(ab.accept(p, {A: {d: 0.3, margin: 0.5}}), null);
  assert.equal(p.label, "A");
  const rows = ["AA","AB","BA","BB"].map(([a,b]) => ({label: "A", a, b}));
  assert.deepEqual(ab.paired(rows, r => r.a, r => r.b), {bothCorrect: 1, gained: 1, lost: 1, neitherCorrect: 1});
});

test("a non-axis-aligned rigid rotation preserves the 48 invariant features", () => {
  const rows = Array.from({length: 900}, (_, i) => {
    const t = i/17;
    return [0.2*Math.sin(t), 0.3*Math.cos(t), 1+0.1*Math.sin(2*t), 8*Math.cos(t), 20*Math.sin(t), 5];
  });
  const original = v243.describe(rows), turned = v243.describe(ab.rotate(rows));
  assert.equal(original.invariant.length, 48);
  assert.ok(original.invariant.every((v, i) => Math.abs(v - turned.invariant[i]) < 1e-7));
  assert.ok(original.sensor.some((v, i) => Math.abs(v - turned.sensor[i]) > 1e-3));
});
