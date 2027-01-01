"use strict";
// Offline diagnostics on previously used, annotated development sets.
// All variants see the same records. No final cohort, live scoring or model selection.
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const v242 = require("./research_activity_recofit_joint_v242.cjs");
const v243 = require("./research_activity_orientation_features_v243.cjs");
const v158 = require("./benchmark_activity_geometry_dtw_v158.cjs");

const mapKeys = (keys, fn) => Object.fromEntries(keys.map(key => [key, fn(key)]));
const people = rows => new Set(rows.map(r => r.person)).size;

function readPinned(root, file, sha) {
  const b = fs.readFileSync(path.join(root, file));
  const got = crypto.createHash("sha1").update("blob " + b.length + "\0").update(b).digest("hex");
  if (got !== sha) throw Error("blob mismatch " + file);
  return b.toString("utf8");
}

// Count only correct-name pairs as joint hits. An emitted count on a wrong name
// remains visible in both the output denominator and wrongNameWithCount.
function countMetrics(rows, labelOf, predict) {
  const scored = new Set();
  let emitted = 0, wrongNameWithCount = 0, exact = 0, withinOne = 0, error = 0;
  for (const r of rows) {
    const label = labelOf(r);
    if (label === null) continue;
    const value = predict(r, label);
    if (value === null) continue;
    if (!Number.isSafeInteger(value) || value < 0) throw Error("invalid count");
    emitted++;
    scored.add(r.person);
    if (label !== r.label) {
      wrongNameWithCount++;
      continue;
    }
    const delta = Math.abs(value - r.reps);
    error += delta;
    exact += Number(delta === 0);
    withinOne += Number(delta <= 1);
  }
  const correctName = emitted - wrongNameWithCount;
  return {eligible: rows.length, emitted, peopleScored: scored.size, wrongNameWithCount, correctName, exact, withinOne,
    maeOnCorrectName: correctName ? error / correctName : null};
}

function ulift(root) {
  const base = require("./benchmark_activity_gym_reps.cjs");
  const v17 = require("./benchmark_activity_gym_reps_v17.cjs");
  const v19 = require("./benchmark_activity_gym_v19.cjs");
  const v240 = require("./research_activity_rep_consensus_v240.cjs");
  const v241 = require("./research_activity_clock_phase_v241.cjs");
  const plan = v17.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json"))
    .filter(s => s.id >= 16 && s.id <= 20);
  if (plan.length !== 15 || new Set(plan.map(s => s.id)).size !== 5) throw Error("uLift cohort");
  const rows = plan.map(s => {
    const raw = readPinned(root, s.csv, s.csvSha);
    const parsed = base.parseSegment(raw);
    const reps = base.parseInfo(readPinned(root, s.info, s.infoSha), s.csv.split("/")[0], s.label);
    const old = v19.evaluateReps({...parsed, id: s.id, label: s.label, reps});
    if (old.qualified !== null && old.qualified !== old.v19) throw Error("V17 regression");
    return {person: s.id, label: s.label, reps, v17: old.qualified, v19: old.v19,
      v240: v240.adaptive(parsed.blocks).count, v241: v241.phaseCount(v241.inspect(raw).rows).count};
  });
  const summarize = sets => mapKeys(["v17", "v19", "v240", "v241"],
    key => countMetrics(sets, r => r.label, r => r[key]));
  return {scope: "uLift development 16-20, annotated exercise and boundaries", verifiedBlobs: 2 * rows.length,
    total: summarize(rows), byLabel: mapKeys(base.LABELS, l => summarize(rows.filter(r => r.label === l)))};
}

// A single proper rotation applied equally to both IMU triads. A coordinate
// change is a diagnostic, not another recording or evidence of wear-site transfer.
function rotate(rows) {
  const c = Math.cos(0.73), s = Math.sin(0.73), a = Math.cos(0.41), b = Math.sin(0.41);
  function turn(x, y, z) {
    const u = s*x + c*y;
    return [c*x - s*y, a*u - b*z, b*u + a*z];
  }
  return rows.map(([x,y,z,g,h,i]) => [...turn(x,y,z), ...turn(g,h,i)]);
}

function features(rows) {
  const original = v242.extract(rows);
  const motion = v243.describe(rows);
  if (!original || !motion) throw Error("unpaired descriptor");
  const rotated = rotate(rows);
  const rot = v243.describe(rotated);
  if (!rot) throw Error("missing rotated descriptor");
  const drift = Math.max(...motion.invariant.map((v, i) => Math.abs(v - rot.invariant[i])));
  if (!(drift < 1e-7)) throw Error("invariance failure");
  // Counts are computed once from the unrotated recording and never changed by a naming arm.
  return {...original, ...motion, cycles: v158.cycle(rows, 50).cycleCount,
    rotated: {feature: v242.extract(rotated).feature, ...rot}, drift};
}

const modes = ["feature", "invariant", "sensor"]; // 24 V242, 48 V243, 48 + 18 sensor-frame
function validate(groups) {
  const ids = new Set(), owners = new Map();
  const labels = [...new Set(groups.train.map(r => r.label))].sort();
  for (const role of ["train", "cal", "dev"]) {
    if (!groups[role].length) throw Error("empty group");
    for (const r of groups[role]) {
      if (!r.id || ids.has(r.id)) throw Error("duplicate or missing recording");
      ids.add(r.id);
      if (!Number.isSafeInteger(r.person) || r.person < 1 ||
          (owners.has(r.person) && owners.get(r.person) !== role)) throw Error("participant overlap");
      owners.set(r.person, role);
      if (!labels.includes(r.label) || !Number.isSafeInteger(r.reps) || r.reps < 1) throw Error("invalid truth");
      for (const key of modes) {
        const x = r[key];
        if (!Array.isArray(x) || !x.length || x.length !== groups.train[0][key].length ||
            !x.every(Number.isFinite)) throw Error("invalid feature");
      }
      if (!Array.isArray(r.counts) || r.counts.length !== 24 || r.counts.some(x => x !== null && (!Number.isSafeInteger(x) || x < 0)))
        throw Error("invalid count candidates");
    }
  }
  return labels;
}

function counters({train, cal}, labels) {
  // Match V242 channel selection and calibration exactly. Only pooling changes.
  const pool = rows => rows.map(({person, counts, reps}) => ({person, counts, reps, label: "all"}));
  const pooled = v242.fitCounters({train: pool(train), cal: pool(cal)}, ["all"]);
  const specific = v242.fitCounters({train, cal}, labels);
  return {
    // Diagnostic only. The joint benchmark below always uses the calibrated policies.
    fixedSpread(rows, spread) {
      const oracle = r => r.label;
      return {
        pooled: countMetrics(rows, oracle, r => pooled.count(r, "all", spread)),
        specific: countMetrics(rows, oracle, (r, l) => specific.count(r, l, spread))
      };
    },
    policies: {pooled: pooled.policies.all, specific: specific.policies},
    predict: {
      pseudoCycles158: r => r.cycles,
      pooled: r => pooled.predict(r, "all"),
      specific: (r, label) => specific.predict(r, label)
    }
  };
}

// Keep the ranker, scaling and gate fitting identical for the feature comparison.
// Also cross both feature sets with V243's participant-balanced scaling.
function ranker(groups, mode, balanced) {
  const key = balanced ? "invariant" : "feature";
  const view = r => ({[key]: r[mode]});
  const projected = mapKeys(["train", "cal", "dev"], role =>
    groups[role].map(r => ({person: r.person, label: role === "dev" ? undefined : r.label, ...view(r)})));
  const model = balanced ? v243.fit(projected, key, "neighbors") : v242.fit(projected);
  return {gates: model.gates, rank: r => model.rank(view(r))};
}

function accept(p, gates) {
  const g = gates[p.label];
  return g && p.margin > 0 && p.margin >= g.margin && p.d <= g.d ? p.label : null;
}

function names(rows, labelOf, labels) {
  const named = rows.filter(r => labelOf(r) !== null);
  const correct = named.filter(r => labelOf(r) === r.label);
  return {eligible: rows.length, accepted: named.length, correct: correct.length, wrong: named.length - correct.length,
    precision: named.length ? correct.length / named.length : null,
    byLabel: mapKeys(labels, label => ({
      n: rows.filter(r => r.label === label).length,
      correct: correct.filter(r => r.label === label).length,
      falsePositives: named.filter(r => labelOf(r) === label && r.label !== label).length
    }))};
}

function paired(rows, before, after) {
  let gained = 0, lost = 0, bothCorrect = 0, neitherCorrect = 0;
  for (const r of rows) {
    const a = before(r) === r.label, b = after(r) === r.label;
    if (a && b) bothCorrect++;
    else if (a) lost++;
    else if (b) gained++;
    else neitherCorrect++;
  }
  return {bothCorrect, gained, lost, neitherCorrect};
}

// Additional consistency check on training participants only. Re-fit scaling and
// neighbors with one person out. Gate calibration is immaterial to forced ranks.
function trainingCheck({train, cal}, labels) {
  const held = [];
  for (const person of new Set(train.map(r => r.person))) {
    const fold = {train: train.filter(r => r.person !== person), cal,
      dev: train.filter(r => r.person === person)};
    const before = ranker(fold, "feature", false);
    const after = ranker(fold, "invariant", false);
    for (const r of fold.dev)
      held.push({person, label: r.label, base: before.rank(r).label, inv: after.rank(r).label});
  }
  const summary = rs => paired(rs, r => r.base, r => r.inv);
  return {people: people(held), sets: held.length, ...summary(held),
    byLabel: mapKeys(labels, label => summary(held.filter(r => r.label === label)))};
}

function compare(groups) {
  const labels = validate(groups);
  const {policies, predict, fixedSpread} = counters(groups, labels);
  const count = (rows, labelOf) => mapKeys(Object.keys(predict),
    key => countMetrics(rows, labelOf, predict[key]));
  const ref = ranker(groups, "feature", false);
  const rows = groups.dev.map(r => ({...r, baseline: ref.rank(r)}));
  const arms = {};
  for (const balanced of [false, true]) {
    for (const mode of modes) {
      const model = ranker(groups, mode, balanced);
      const scored = rows.map(r => ({...r, p: model.rank(r), turned: model.rank(r.rotated)}));
      const forced = r => r.p.label;
      const frozen = r => accept(r.p, ref.gates);
      const calibrated = r => accept(r.p, model.gates);
      const cal = names(groups.cal, r => accept(model.rank(r), model.gates), labels);
      if (cal.wrong) throw Error("incorrect acceptance during calibration");
      const evaluate = labelOf => ({names: names(scored, labelOf, labels), counts: count(scored, labelOf)});
      arms[(balanced ? "balanced_" : "original_") + mode] = {
        gates: model.gates, cal, forced: evaluate(forced),
        pairedForcedVsV242: paired(scored, r => r.baseline.label, forced),
        frozenV242: evaluate(frozen), calibrated: evaluate(calibrated),
        gateChangeOnly: paired(scored, frozen, calibrated),
        rotation: {
          changedRanks: scored.filter(r => r.p.label !== r.turned.label).length,
          changedDecisions: scored.filter(r => calibrated(r) !== accept(r.turned, model.gates)).length
        }
      };
    }
  }
  return {policies, oracle: count(rows, r => r.label),
    fixedSpreadDiagnostics: mapKeys([0, 1, 2], spread => ({
      dev: fixedSpread(rows, spread),
      calibration: fixedSpread(groups.cal, spread),
      calibrationByLabel: mapKeys(labels, label =>
        fixedSpread(groups.cal.filter(r => r.label === label), spread).specific)
    })),
    oracleByLabel: mapKeys(labels, label => count(rows.filter(r => r.label === label), r => r.label)),
    maxInvariantDrift: Math.max(...rows.map(r => r.drift)), arms};
}

function recofit(root) {
  const p = v243.parse(readPinned(root, "recordings.csv", "bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),
    readPinned(root, "samples.csv", "68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"), features);
  const cohorts = mapKeys(["train","cal","dev"], k => ({sets: p.groups[k].length, people: people(p.groups[k])}));
  if (p.samples !== 232046 || p.sets !== 99 || p.excluded !== 5 ||
      cohorts.train.sets !== 58 || cohorts.cal.sets !== 20 || cohorts.dev.sets !== 16 ||
      cohorts.train.people !== 27 || cohorts.cal.people !== 8 || cohorts.dev.people !== 8)
    throw Error("unpaired cohort");
  return {scope: "RecoFit, annotated boundaries, reused development participants only", verifiedBlobs: 2,
    samples: p.samples, sets: p.sets, excluded: p.excluded, cohorts, ...compare(p.groups),
    leaveOneTrainingPersonOut: trainingCheck(p.groups, [...new Set(p.groups.train.map(r => r.label))])};
}

module.exports = {compare, countMetrics, paired, accept, rotate, validate, recofit, ulift};
if (require.main === module) {
  const [dataset, root] = process.argv.slice(2);
  if (!["ulift", "recofit"].includes(dataset) || !root || process.argv.length !== 4)
    throw Error("usage: node script.cjs ulift|recofit DATA_ROOT");
  console.log(JSON.stringify(dataset === "ulift" ? ulift(root) : recofit(root), null, 2));
}
