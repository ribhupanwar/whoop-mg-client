# V44 — independent whole-workout session evaluation gate

V43 documents the completed V42 static upstream and async scans. The remaining relative metadata reference 0x109c8f068 does not establish an upstream sport-ID producer; do not repeat serialization and synchronization scans as classifier progress.

The retained December 12 WHOOP export inventory was previously documented in WHOOP_REFERENCE_BENCHMARK_V6_20261212.md: 59 workouts, 11 overlapping at least two minutes of retained V18 HR. That is not verified full-session coverage or automatically detected ground truth. A new library lookup did not locate the export, and the scoped archive read had previously failed. No new personal workout rows or sensor data were accessed in this pass. The prior MG and 5.0 R21 captures were unlabeled and cannot establish classification accuracy.

## New evaluation tool
tools/research/wad_paired_episode_evaluation_v44.cjs evaluates already-completed independent causal replay output against independently annotated exercise episodes or vendor-result intervals. It does not train a model or recover WHOOP code. All input timestamps are integer milliseconds relative to a single capture clock. Input schema:
    format: STRAP_WAD_PAIRED_EVALUATION_V44
    clock: capture_relative_ms
    reference_kind: independent_annotation or vendor_result
    coverage_mode: fully_annotated or positive_only
    prediction_provenance: frozen_causal_replay
    min_iou: explicitly selected number in (0,1]
    coverage: ordered half-open {start_ms,end_ms} intervals with both annotation and usable sensor observation
    references: ordered non-overlapping {start_ms,end_ms,label}
    predictions: ordered non-overlapping {start_ms,end_ms,label,confirmed_ms,observed_ms,state}
Label is a canonical lower-case identifier; prediction null means abstain. State is completed or censored. Coverage must be declared before scoring; it must include verified negative exposure to claim false positives or precision. Vendor-result agreement is not independent exercise ground truth. No auto/manual/edited provenance inferred. Do not create coverage by taking the union of positive workout labels and treating the gaps as rest. Replay must be frozen independently of reference labels and boundaries. Input provenance declarations are not authenticated by the evaluator.

Matches optimize one-to-one detection cardinality then summed temporal IoU, independent of labels. Nonoverlapping sorted intervals allow ordered dynamic programming. Reports detection recall, precision only in fully annotated mode, conditional named accuracy, end-to-end correctly named recall, abstentions, per-reference-label counts, and distinct estimated boundary, confirmation and completion errors. Excludes references crossing coverage gaps and predictions censored, overlapping excluded references, or whose final observation exceeds qualified coverage; reports excluded counts. No unknown time converted to rest; positive-only unmatched predictions unscored. Aggregate only; does not emit timestamps, raw vectors or per-episode pairs. Run each independent device/capture separately. No automatic promotion threshold chosen.

## Validation
13 synthetic fixture groups passed in isolated JavaScript on exact proposed source. Independent exhaustive comparison against a general recursive bipartite assignment oracle on 176 nonoverlapping interval sets, three IoU thresholds: 92928 comparisons, zero discrepancies in cardinality or summed IoU (1e-10 tolerance). Actual same-user evaluation and native CI are not executed. This is evaluation infrastructure, not a trained classifier, measured accuracy, or a production change.

Run:
    node tools/research/wad_paired_episode_evaluation_v44.cjs --self-test
    node tools/research/wad_paired_episode_evaluation_v44.cjs PRIVATE_EVALUATION.json

Next gate: use locally authorized reference intervals and independent frozen predictions with real continuous observation coverage. Share only the aggregate report. No need for a fresh PC band connection to evaluate existing qualified data. If coverage/annotations are unavailable, do not fabricate them. Keep PR draft; BLE, Sleep, Recovery, Strain, HRV and current activity algorithms untouched.
