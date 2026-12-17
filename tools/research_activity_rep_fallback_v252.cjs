"use strict";
// Research on annotated sets only. A fallback may fill an abstention, never
// overwrite a V246 count, generate a name or infer a missing physical sample.
const v242 = require("./research_activity_recofit_joint_v242.cjs");
const v243 = require("./research_activity_orientation_features_v243.cjs");
const v246 = require("./research_activity_paired_ablation_v246.cjs");

const byKey = (keys, f) => Object.fromEntries(keys.map(k => [k, f(k)]));
const people = rows => new Set(rows.map(r => r.person)).size;
const sensors = [[0, 1, 2, 6], [3, 4, 5, 7]]; // x, y, z, magnitude for each sensor
function median(values) {
  if (!values.length) return null;
  const a = [...values].sort((x, y) => x - y);
  return (a[(a.length - 1) >> 1] + a[a.length >> 1]) / 2;
}

// One period vote per descriptor, with separate corroboration by crossings.
// A vector magnitude is correlated with its axes. Require both physical sensors.
function channelVote(counts) {
  if (!Array.isArray(counts) || counts.length !== 24 ||
      counts.some(n => n !== null && (!Number.isSafeInteger(n) || n < 0))) return null;
  const channels = sensors.map(ids => ids.map(i => counts.slice(3*i, 3*i + 3))
    .filter(x => x.every(Number.isInteger) && x[0] >= 3));
  const all = channels.flat();
  if (all.length < 3 || channels.some(xs => !xs.length)) return null;
  const center = median(all.map(x => x[0]));
  const agree = channels.map(xs => xs.filter(x => Math.abs(x[0] - center) <= 1));
  const n = agree.flat().length;
  if (n < 3 || n * 2 <= all.length) return null;
  const periods = agree.map(xs => median(xs.map(x => x[0])));
  if (periods.includes(null) || Math.abs(periods[0] - periods[1]) > 1) return null;
  const phase = agree.map(xs => median(xs
    .filter(([p, a, b]) => Math.abs(a - b) <= 2 && Math.abs(Math.max(a,b) - p) <= 2)
    .map(([,a,b]) => Math.max(a,b))));
  if (phase.includes(null) || Math.abs(phase[0] - phase[1]) > 2) return null;
  const estimates = [...periods, ...phase];
  if (Math.max(...estimates) - Math.min(...estimates) > 2) return null;
  const reps = median(estimates);
  return reps >= 3 ? reps : null;
}

const dot = (a, b) => a[0]*b[0] + a[1]*b[1] + a[2]*b[2];

// Estimate the dominant direction separately for acceleration and angular
// velocity. Both the seed and the lag calculation use vector dot products.
function dominant(blocks) {
  const mean = [0,1,2].map(j => blocks.reduce((sum, r) => sum + r[j], 0) / blocks.length);
  const z = blocks.map(v => v.map((x,j) => x - mean[j]));
  const energy = z.reduce((s,v) => s + dot(v,v), 0);
  if (!(energy > 1e-10)) return null;
  const scores = [];
  for (let lag = 8; lag <= Math.min(70, Math.floor(z.length / 3)); lag++) {
    let xy = 0, xx = 0, yy = 0;
    for (let i = lag; i < z.length; i++) {
      const a = z[i], b = z[i-lag];
      xy += dot(a,b);
      xx += dot(a,a);
      yy += dot(b,b);
    }
    scores.push({lag, score: xy / (Math.sqrt(xx * yy) || 1)});
  }
  const peaks = scores.filter(({score}, i) => score >= 0.35 && i > 0 && i+1 < scores.length &&
    score >= scores[i-1].score && score > scores[i+1].score);
  if (!peaks.length) return null;
  const best = Math.max(...peaks.map(p => p.score));
  const {lag} = peaks.find(p => p.score >= 0.9 * best);
  // Smooth over half a period before finding the principal axis. This rejects
  // a second harmonic that can produce two gyro excursions per press.
  // Local centering reduces slow posture changes in the acceleration vector.
  const centered = z.map((v,i) => {
    const start = Math.min(z.length - lag, Math.max(0, i - Math.floor(lag/2)));
    const d = [...v];
    for (let k = start; k < start + lag; k++)
      for (let j = 0; j < 3; j++) d[j] -= z[k][j]/lag;
    return d;
  });
  const width = Math.round(lag / 2);
  const filtered = [];
  for (let i = 0; i + width <= z.length; i++) {
    const v = [0,0,0];
    for (let k = i; k < i + width; k++)
      for (let j = 0; j < 3; j++) v[j] += centered[k][j] / width;
    filtered.push(v);
  }
  const filteredEnergy = filtered.reduce((s,v) => s + dot(v,v), 0);
  if (filteredEnergy < 0.05 * energy) return null;
  let axis = filtered.reduce((a,b) => dot(a,a) > dot(b,b) ? a : b);
  for (let k = 0; k < 16; k++) {
    const w = [0,0,0];
    for (const v of filtered) {
      const projection = dot(v, axis);
      for (let j = 0; j < 3; j++) w[j] += v[j] * projection;
    }
    const norm = Math.hypot(...w);
    if (!(norm > 0 && Number.isFinite(norm))) return null;
    axis = w.map(x => x/norm);
  }
  const signal = filtered.map(v => dot(v, axis));
  if (signal.reduce((s,x) => s + x*x, 0) < 0.5 * filteredEnergy) return null;
  const sorted = [...signal].sort((a,b) => a-b);
  const lo = 0.5 * sorted[Math.floor(0.2 * (signal.length - 1))];
  const hi = 0.5 * sorted[Math.floor(0.8 * (signal.length - 1))];
  if (!(hi - lo > 1e-6)) return null;
  // Count alternating extrema once per crossing. Reject fragmented or
  // implausibly rapid movement instead of stitching across a pause.
  let side = 0, last = null, changes = 0;
  for (const [i,x] of signal.entries()) {
    const next = x <= lo ? -1 : x >= hi ? 1 : 0;
    if (!next || next === side) continue;
    if (last !== null) {
      if (i - last < 0.15*lag || i - last > 1.25*lag) return null;
      changes++;
    }
    side = next;
    last = i;
  }
  const period = Math.round(z.length / lag);
  const crossings = Math.round(changes / 2);
  return crossings >= 3 && Math.abs(period - crossings) <= 2 ? {period, crossings} : null;
}

function projectedCount(rows) {
  if (!Array.isArray(rows) || rows.length < 250 ||
      rows.some(v => !Array.isArray(v) || v.length !== 6 || !v.every(Number.isFinite))) return null;
  const binned = [];
  for (let i = 0; i + 5 <= rows.length; i += 5) {
    const b = [0,0,0,0,0,0];
    for (let k = 0; k < 5; k++)
      for (let j = 0; j < 6; j++) b[j] += rows[i+k][j]/5;
    binned.push(b);
  }
  const a = dominant(binned.map(v => v.slice(0,3)));
  const g = dominant(binned.map(v => v.slice(3)));
  if (!a || !g || Math.abs(a.period - g.period) > 1 || Math.abs(a.crossings - g.crossings) > 1) return null;
  return median([a.period, g.period, a.crossings, g.crossings]);
}

const methods = ["vote", "projection", "period"];
const routes = ["baseline", ...methods, "combined", "supported", "maskChecked"];

// A majority can hide a doubled or halved period. Check *all* remaining
// period votes, including channels not selected by the baseline counter.
function periodAgreement(counts) {
  if (!Array.isArray(counts) || counts.length !== 24) return false;
  const groups = sensors.map(indices => indices.map(i => counts[3*i]).filter(x => x !== null));
  const values = groups.flat();
  return groups.every(g => g.length > 0) && values.length >= 3 &&
    values.every(n => Number.isSafeInteger(n) && n >= 3) &&
    Math.max(...values) - Math.min(...values) <= 2;
}

// Separate sparse-signal diagnostic. Give the two physical sensors equal
// weight even if one has more unambiguous axes. The spread veto still applies.
function periodEstimate(counts) {
  if (!Array.isArray(counts) || counts.length !== 24) return null;
  const available = sensors.map(ids => ids.map(i => counts[3*i]).filter(x => x !== null));
  if (available.flat().length < 3 || available.some(g => !g.length) ||
      available.flat().some(n => !Number.isSafeInteger(n) || n < 3)) return null;
  const estimates = available.map(median);
  return median(estimates);
}

function evidence(rows) {
  const original = v242.extract(rows), orientation = v243.describe(rows);
  if (!original || !orientation) throw Error("unpaired descriptor");
  return {...original, ...orientation, vote: channelVote(original.counts), period: periodEstimate(original.counts),
    projection: projectedCount(rows)};
}

// Determine how to resolve fractional cycle estimates using training people
// only. Equal weight per person avoids extra sets dominating the decision.
function rounding(rows, key) {
  const subjects = new Map();
  for (const r of rows) {
    if (r[key] === null) continue;
    if (!subjects.has(r.person)) subjects.set(r.person, []);
    subjects.get(r.person).push(r);
  }
  if (subjects.size < 3) return null;
  function loss(fn) {
    let total = 0;
    for (const sets of subjects.values())
      total += sets.reduce((s, r) => s + Math.abs(fn(r[key]) - r.reps), 0) / sets.length;
    return total / subjects.size;
  }
  return loss(Math.floor) < loss(Math.round) ? "floor" : "round";
}

function candidate(input, key, rule) {
  const x = input[key];
  if (!rule || !Number.isFinite(x) || x < 3) return null;
  return rule === "floor" ? Math.floor(x) : Math.round(x);
}

function fitFallback({train, cal}, labels, guarded = true) {
  const seen = new Set(train.map(r => r.person));
  if (cal.some(r => seen.has(r.person))) throw Error("participant overlap");
  const ordinary = v242.fitCounters({train, cal}, labels);
  const policy = byKey(labels, label => {
    const training = train.filter(r => r.label === label);
    // The original counter's successes cannot help a fallback pass calibration.
    const withheld = cal.filter(r => r.label === label && ordinary.predict(r, label) === null);
    return byKey(methods, key => {
      const rule = rounding(training, key);
      const rows = withheld.filter(r => (!guarded || periodAgreement(r.counts)) &&
        candidate(r, key, rule) !== null);
      const misses = rows.filter(r => Math.abs(candidate(r, key, rule) - r.reps) > 1).length;
      return {rule, withheld: withheld.length, returned: rows.length, people: people(rows), misses,
        passed: rows.length >= 3 && people(rows) >= 2 && misses === 0};
    });
  });
  function attempt(input, label, route) {
    if (guarded && !periodAgreement(input.counts)) return null;
    const use = key => {
      const gate = policy[label][key];
      const value = gate.passed ? candidate(input, key, gate.rule) : null;
      return value === null ? null : {key, value};
    };
    if (methods.includes(route)) return use(route);
    const a = use("vote"), b = use("projection");
    if (a && b && Math.abs(a.value - b.value) > 1) return null;
    return b ?? a ?? use("period");
  }

  // Global calibration can be misleading when the actual fallback path
  // or the missing-channel condition never occurred during calibration.
  const availability = (input, label) => ordinary.policies[label].selected
    .some(k => input.counts[k] === null) ? "missing" : "complete";
  const support = byKey(labels, label => {
    const withheld = cal.filter(r => r.label === label && ordinary.predict(r, label) === null);
    const attempts = withheld.map(r => ({r, result: attempt(signals(r), label, "combined")}));
    return byKey(["missing", "complete"], state => byKey(methods, key => {
      const rows = attempts.filter(x => x.result?.key === key && availability(x.r, label) === state);
      const n = people(rows.map(x => x.r));
      const misses = rows.filter(x => Math.abs(x.result.value - x.r.reps) > 1).length;
      return {returned: rows.length, people: n, misses, passed: rows.length >= 3 && n >= 2 && !misses};
    }));
  });
  // A missing estimator can hide conflicting evidence. Apply the same
  // removals to the frozen calibration inputs. Never add back missing votes
  // or multiply support by treating several masks of one set as new sets.
  const checks = new Map();
  function survivesMask(input, label, key) {
    const missing = [];
    for (let i = 0; i < 8; i++) if (input.counts[3*i] === null) missing.push(i);
    if (!missing.length) return true;
    const cacheKey = JSON.stringify([label, key, missing]);
    if (!checks.has(cacheKey)) {
      const eligible = [];
      let misses = 0;
      for (const row of cal) {
        if (row.label !== label || ordinary.predict(row, label) !== null) continue;
        let masked = signals(row);
        for (const i of missing) masked = maskDescriptor(masked, i);
        const choice = attempt(masked, label, "combined");
        if (!choice || choice.key !== key) continue;
        eligible.push(row);
        if (Math.abs(choice.value - row.reps) > 1) misses++;
      }
      checks.set(cacheKey, eligible.length >= 3 && people(eligible) >= 2 && misses === 0);
    }
    return checks.get(cacheKey);
  }
  // Input consists of signal estimates only. Exercise comes from the fixed
  // naming model, except in the explicitly labelled oracle diagnostic.
  function predict(input, label, route) {
    if (!routes.includes(route)) throw Error("unknown counter route");
    if (!labels.includes(label)) return null;
    const previous = ordinary.predict(input, label);
    if (previous !== null || route === "baseline") return previous;
    const choice = attempt(input, label, route);
    if (!choice) return null;
    if (route === "supported" || route === "maskChecked") {
      if (!support[label][availability(input,label)][choice.key].passed) return null;
      if (route === "maskChecked" && !survivesMask(input, label, choice.key)) return null;
    }
    return choice.value;
  }
  return {ordinary: ordinary.policies, policy, support, predict};
}

function signals(r) {
  return {counts: r.counts, vote: r.vote, projection: r.projection, period: r.period};
}

// Only switch the counter. V246 naming inputs, scaling and gates stay fixed.
function fitNames(groups) {
  const projected = byKey(["train","cal","dev"], role => groups[role].map(r => ({
    person: r.person, label: role === "dev" ? undefined : r.label, feature: r.invariant
  })));
  const original = v242.fit(projected);
  const balanced = v243.fit({...groups, dev: groups.dev.map(({person, invariant}) =>
    ({person, invariant}))}, "invariant", "neighbors");
  return {
    original: r => original.name({feature: r.invariant}),
    balanced: r => balanced.accept({invariant: r.invariant})
  };
}

function score(records) {
  const predictions = byKey(routes, route => v246.countMetrics(records, r => r.name, r => r[route]));
  const preserved = records.filter(r => r.baseline !== null);
  if (preserved.some(r => routes.some(k => r[k] !== r.baseline))) throw Error("baseline overwritten");
  const additions = records.filter(r => r.baseline === null && r.combined !== null);
  return {eligible: records.length, named: records.filter(r => r.name !== null).length,
    correctNames: records.filter(r => r.name === r.label).length,
    preserved: preserved.length, ...predictions,
    added: v246.countMetrics(additions, r => r.name, r => r.combined)};
}

function predictRecord(r, name, model, input = signals(r)) {
  const results = byKey(routes, route => model.predict(input, name, route));
  return {person: r.person, label: r.label, reps: r.reps, name, ...results};
}

function replay(groups, model) {
  const names = fitNames(groups);
  const views = {oracle: r => r.label, ...names};
  const outputs = byKey(Object.keys(views), k =>
    groups.dev.map(r => predictRecord(r, views[k](r), model)));
  // Secondary safeguard for *new* counts. Hold the original name fixed and
  // require corroboration by the second ranker without deleting old results.
  outputs.agreement = outputs.original.map((r, i) => {
    if (r.baseline !== null || r.name === outputs.balanced[i].name) return r;
    return {...r, ...byKey(routes, () => null)};
  });
  return outputs;
}

function summarize(views, labels) {
  return byKey(Object.keys(views), k => ({
    ...score(views[k]),
    byLabel: byKey(labels, l => score(views[k].filter(r => r.label === l)))
  }));
}

function trainingCheck({train, cal}, labels) {
  // Refit per training person. The same calibration participants stay separate
  // in every fold. No development records enter this diagnostic.
  const accumulated = {oracle: [], original: [], balanced: [], agreement: []};
  const masked = Array.from({length: 8}, () => []);
  for (const person of new Set(train.map(r => r.person))) {
    const fold = {train: train.filter(r => r.person !== person), cal,
      dev: train.filter(r => r.person === person)};
    const model = fitFallback(fold, labels);
    const views = replay(fold, model);
    for (const [i, results] of masked.entries()) {
      for (const [j, row] of fold.dev.entries())
        results.push(predictRecord(row, views.original[j].name, model, maskDescriptor(row, i)));
    }
    for (const key of Object.keys(views)) accumulated[key].push(...views[key]);
  }
  return {...summarize(accumulated, labels), maskedOriginal: masked.map(rows => {
    const result = score(rows);
    return {baseline: result.baseline, combined: result.combined, maskChecked: result.maskChecked};
  })};
}

function missingChannels(groups, labels, model) {
  const {original} = fitNames(groups);
  return byKey(["train", "cal", "dev"], split => byKey(labels, label => {
    const rows = groups[split].filter(r => r.label === label);
    const keys = model.ordinary[label].selected;
    const incomplete = rows.filter(r => keys.some(k => r.counts[k] === null));
    const counts = labelOf => byKey(["combined","supported","maskChecked"], route =>
      v246.countMetrics(incomplete, labelOf, (r, name) => model.predict(signals(r), name, route)));
    return {sets: rows.length, missingSelected: incomplete.length,
      missingByIndex: byKey(keys, k => rows.filter(r => r.counts[k] === null).length),
      oracle: counts(r => r.label), ...(split === "dev" && {original: counts(original)})};
  }));
}

// Remove all three outputs of one V242 descriptor at a time. Raw rows and
// names stay intact. These repeated scenarios are not independent sets.
function maskDescriptor(r, index) {
  if (!Number.isInteger(index) || index < 0 || index > 7) throw Error("invalid descriptor");
  const counts = r.counts.slice();
  counts.fill(null, 3*index, 3*index + 3);
  return {counts, vote: channelVote(counts), projection: r.projection, period: periodEstimate(counts)};
}

function dropout(groups, model, labels) {
  const {original} = fitNames(groups);
  function scenarios(rows, nameOf) {
    const inputs = rows.map(r => ({r, name: nameOf(r)}));
    return byKey([0,1,2,3,4,5,6,7], i => {
      const masked = inputs.map(({r, name}) => predictRecord(r, name, model, maskDescriptor(r, i)));
      const result = score(masked);
      const changed = inputs.filter(({r}) => r.counts[3*i] !== null).length;
      return {changed, baseline: result.baseline, combined: result.combined,
        supported: result.supported, maskChecked: result.maskChecked};
    });
  }
  return {
    development: scenarios(groups.dev, original),
    // These are in-sample sensitivity checks for maskChecked. Masked rows
    // cannot increase the original calibration support or change thresholds.
    calibrationOracle: byKey(labels, label =>
      scenarios(groups.cal.filter(r => r.label === label), r => r.label))
  };
}

function evaluate(groups) {
  const labels = v246.validate(groups);
  for (const r of [...groups.train, ...groups.cal, ...groups.dev]) {
    if (methods.some(k => r[k] !== null && (!Number.isFinite(r[k]) || r[k] < 3)))
      throw Error("invalid fallback estimate");
  }
  const raw = fitFallback(groups, labels, false);
  const guarded = fitFallback(groups, labels);
  return {
    originalPolicies: guarded.ordinary,
    calibration: {withoutPeriodCheck: raw.policy, withPeriodCheck: guarded.policy, byRouteAndAvailability: guarded.support},
    availability: missingChannels(groups, labels, guarded),
    development: summarize(replay(groups, guarded), labels),
    maskedDescriptor: dropout(groups, guarded, labels),
    leaveOneTrainingPersonOut: trainingCheck(groups, labels)
  };
}

function recofit(root) {
  const fs = require("node:fs"), path = require("node:path"), crypto = require("node:crypto");
  function pinned(file, expected) {
    const b = fs.readFileSync(path.join(root, file));
    const hash = crypto.createHash("sha1").update("blob " + b.length + "\0").update(b).digest("hex");
    if (hash !== expected) throw Error("blob mismatch " + file);
    return b.toString("utf8");
  }
  const parsed = v243.parse(pinned("recordings.csv", "bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),
    pinned("samples.csv", "68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"), evidence);
  const {groups, samples, sets, excluded} = parsed;
  const cohorts = byKey(["train", "cal", "dev"], k => ({sets: groups[k].length, people: people(groups[k])}));
  if (samples !== 232046 || sets !== 99 || excluded !== 5 ||
      cohorts.train.sets !== 58 || cohorts.cal.sets !== 20 || cohorts.dev.sets !== 16 ||
      cohorts.train.people !== 27 || cohorts.cal.people !== 8 || cohorts.dev.people !== 8)
    throw Error("V246 cohort mismatch");
  return {scope: "Annotated RecoFit sets, reused development data, research only",
    productionEligible: false,
    verifiedBlobs: 2, samples, sets, excluded, cohorts, ...evaluate(groups)};
}

function verifyBaseline(report, reference) {
  const assert = require("node:assert/strict");
  assert.deepEqual(report.cohorts, reference.cohorts);
  assert.deepEqual(report.originalPolicies, reference.policies.specific);
  assert.deepEqual(report.development.oracle.baseline, reference.oracle.specific);
  for (const view of ["original", "balanced"]) {
    const before = reference.arms[view + "_invariant"].calibrated;
    const current = report.development[view];
    assert.equal(current.named, before.names.accepted);
    assert.equal(current.correctNames, before.names.correct);
    assert.deepEqual(current.baseline, before.counts.specific);
  }
}

module.exports = {recofit, verifyBaseline, channelVote, projectedCount, periodEstimate, periodAgreement, fitFallback, evidence,
  predictRecord, maskDescriptor, score, evaluate};

if (require.main === module) {
  const [root, previousReport] = process.argv.slice(2);
  if (!root || !previousReport || process.argv.length !== 4)
    throw Error("usage: node script.cjs RECOFIT_ROOT PAIRED_V246_JSON");
  const report = recofit(root);
  verifyBaseline(report, JSON.parse(require("node:fs").readFileSync(previousReport, "utf8")));
  console.log(JSON.stringify({...report, matchedV246: true}, null, 2));
}
