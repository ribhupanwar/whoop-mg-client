"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {mkdtempSync, writeFileSync, rmSync} = require("node:fs");
const {join} = require("node:path");
const {tmpdir} = require("node:os");
const {rotate} = require("../tools/research_activity_paired_ablation_v246.cjs");
const m = require("../tools/research_activity_rep_fallback_v252.cjs");

const complete = n => Array(24).fill(n);
function wave(cycles) {
  return Array.from({length: cycles*100}, (_,i) => {
    const t = i*Math.PI/50;
    return [Math.sin(t), 0.1*Math.cos(2*t), 1, 30*Math.cos(t), 7*Math.sin(2*t), 0];
  });
}

function fixture() {
  const rows = ids => ids.flatMap(person => ["A","B"].map(label => {
    const x = label === "A" ? 0 : 10;
    const counts = complete(10);
    // All training candidates tie. V242 selects indices 0, 3, 6.
    // During calibration A loses index 0. B remains qualified.
    if (person > 4 && label === "A") counts.fill(null, 0, 3);
    return {person, id: person + label, label, reps: 10, feature: [x],
      invariant: [x], sensor: [x], counts, vote: 10, projection: null, period: 10};
  }));
  return {train: rows([1,2,3,4]), cal: rows([5,6,7]), dev: rows([8,9])};
}

test("projection counts repeated motion under rigid rotation", () => {
  for (const n of [5,8,11,15,20]) {
    const rows = wave(n);
    assert.equal(m.projectedCount(rows), n);
    assert.equal(m.projectedCount(rotate(rows)), n);
  }
});

test("short, invalid, still and single-sensor motion withhold the projection", () => {
  const rows = wave(8);
  assert.equal(m.projectedCount(rows.slice(0,249)), null);
  assert.equal(m.projectedCount(rows.map(() => [0,0,1,0,0,0])), null);
  assert.equal(m.projectedCount(rows.map(v => [...v.slice(0,3),0,0,0])), null);
  rows[300][4] = NaN;
  assert.equal(m.projectedCount(rows), null);
});

test("a doubled period outside the three primary channels vetoes new counts", () => {
  const {train, cal} = fixture();
  const model = m.fitFallback({train,cal}, ["A","B"]);
  const input = structuredClone(cal[0]);
  assert.equal(model.predict(input, "A", "supported"), 10);
  input.counts[21] = 20;
  assert.equal(m.periodAgreement(input.counts), false);
  assert.equal(model.predict(input, "A", "combined"), null);
  assert.equal(model.predict(input, "A", "supported"), null);
});

test("three estimates from one physical sensor are insufficient", () => {
  const counts = complete(10);
  counts.fill(null, 9, 18);
  counts.fill(null, 21);
  assert.equal(m.channelVote(counts), null);
  assert.equal(m.periodAgreement(counts), false);
  assert.equal(m.periodEstimate(counts), null);
  assert.equal(m.periodAgreement(Array(24).fill(null)), false);
  assert.equal(m.periodAgreement(complete(0)), false);
});

test("several missing estimates are allowed only with remaining two-sensor evidence", () => {
  const counts = Array(24).fill(null);
  for (const i of [0,3,5]) counts.fill(12, 3*i, 3*i+3);
  assert.equal(m.periodAgreement(counts), true);
  assert.equal(m.channelVote(counts), 12);
  assert.equal(m.periodEstimate(counts), 12);
  counts.fill(null, 15, 18);
  assert.equal(m.periodAgreement(counts), false);
});

test("one descriptor mask removes exactly three related estimates and recomputes the vote", () => {
  const row = {counts: complete(9), projection: 9, vote: 99, period: 99};
  const altered = m.maskDescriptor(row, 2);
  assert.deepEqual(altered.counts, complete(9).fill(null, 6, 9));
  assert.deepEqual(row.counts, complete(9));
  assert.equal(altered.vote, 9);
  assert.equal(altered.period, 9);
  assert.throws(() => m.maskDescriptor(row, 8), /invalid descriptor/);
});

test("qualified V246 counts are immutable even when the new estimators disagree", () => {
  const g = fixture(), model = m.fitFallback(g, ["A","B"]);
  const record = {...g.dev[1], vote: 25, period: 17, projection: 30};
  record.counts[21] = 20;
  const scored = m.predictRecord(record, "B", model);
  for (const k of ["baseline","vote","period","projection","combined","supported","maskChecked"]) assert.equal(scored[k], 10);
  assert.equal(model.policy.B.vote.withheld, 0);
  assert.equal(model.predict(record, null, "combined"), null);
  assert.throws(() => m.score([{...scored, supported: 17}]), /overwritten/);
});

test("no borrowing support across paths or between complete and missing inputs", () => {
  const g = fixture(), model = m.fitFallback(g, ["A","B"]);
  assert.equal(model.policy.A.period.passed, true);
  assert.equal(model.support.A.missing.vote.passed, true);
  assert.equal(model.support.A.complete.vote.passed, false);
  assert.equal(model.support.A.missing.period.passed, false);
  const unseen = {...g.dev[0], vote: null};
  assert.equal(model.predict(unseen, "A", "combined"), 10);
  assert.equal(model.predict(unseen, "A", "supported"), null);
  assert.equal(model.predict({...g.dev[0], counts: complete(10)}, "A", "supported"), null);
});

test("one miss outside tolerance, insufficient sets or one participant blocks calibration", () => {
  for (const alter of [
    rows => { rows[0].reps = 12; },
    rows => { rows.splice(0,1); },
    rows => { for (const r of rows) r.person = 5; }
  ]) {
    const g = fixture();
    alter(g.cal);
    const f = m.fitFallback(g, ["A","B"]);
    assert.equal(f.policy.A.vote.passed, false);
    assert.equal(f.predict(g.dev[0], "A", "combined"), null);
  }
});

test("a prediction with the wrong exercise cannot earn a joint hit", () => {
  const g = fixture(), model = m.fitFallback(g, ["A","B"]);
  const r = {...g.dev[0], label: "B"};
  const score = m.score([m.predictRecord(r, "A", model)]);
  assert.equal(score.added.emitted, 1);
  assert.equal(score.added.wrongNameWithCount, 1);
  assert.equal(score.added.exact, 0);
  assert.equal(score.added.withinOne, 0);
  assert.equal(score.added.maeOnCorrectName, null);
});

test("development targets cannot change fits, fallback coverage or training folds", () => {
  const g = fixture(), report = m.evaluate(g);
  for (const r of g.dev) {
    r.label = r.label === "A" ? "B" : "A";
    r.reps += 9;
  }
  const after = m.evaluate(g);
  assert.deepEqual(after.calibration, report.calibration);
  assert.deepEqual(after.originalPolicies, report.originalPolicies);
  assert.deepEqual(after.leaveOneTrainingPersonOut, report.leaveOneTrainingPersonOut);
  for (const k of ["original","balanced","agreement"]) {
    assert.equal(after.development[k].combined.emitted, 4);
    assert.equal(after.development[k].combined.wrongNameWithCount, 4);
    assert.equal(after.development[k].combined.withinOne, 0);
  }
});

test("participant leakage, record reuse and invalid evidence abort the replay", () => {
  for (const [change, reason] of [[{person: 1}, /overlap/], [{id: "1A"}, /recording/],
                                 [{projection: Infinity}, /invalid fallback/]]) {
    const g = fixture();
    Object.assign(g.dev[0], change);
    assert.throws(() => m.evaluate(g), reason);
  }
});

test("pinned replay rejects changed bytes and a mismatched previous report", t => {
  const root = mkdtempSync(join(tmpdir(), "strap-v252-"));
  t.after(() => rmSync(root, {recursive: true, force: true}));
  writeFileSync(join(root, "recordings.csv"), "wrong");
  assert.throws(() => m.recofit(root), /blob mismatch/);
  assert.throws(() => m.verifyBaseline({cohorts: {dev: 1}}, {cohorts: {dev: 2}}), /deep-equal/);
});

test("removing harmonic evidence cannot turn a known calibration error into a supported count", () => {
  const g = fixture();
  const bad = structuredClone(g.cal[0]);
  Object.assign(bad, {id: "10A", person: 10, reps: 14});
  bad.counts[12] = 20;
  g.cal.push(bad);
  const f = m.fitFallback(g, ["A","B"]);
  const input = g.dev[0];
  assert.equal(f.predict(input, "A", "maskChecked"), 10);
  const hidden = m.maskDescriptor(input, 4);
  assert.equal(f.predict(hidden, "A", "supported"), 10);
  assert.equal(f.predict(hidden, "A", "maskChecked"), null);
  assert.equal(f.predict(input, "A", "maskChecked"), 10);
});
