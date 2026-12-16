# Activity Intelligence V53–V60 — actual predicted-set calibration and development replay

2026-12-15 IST. Research-only PR #640. The V40/V52 implementation, existing thresholds, set boundaries, physiology, BLE and production persistence were not modified. This report records observed results, not a new classifier or a native MG validation.

## Data and execution provenance

The exact added-source patches from #640 were reconstructed only when their full added-line counts matched. The pilot parser, set decoder, V15 model, V17 fusion, V24 repetition scorer, V29/V31/V33/V37/V40/V48/V52 functions and dependencies were loaded in isolated JavaScript. Unused Node filesystem/CLI dependencies were stubbed to throw. No full Node CLI or native build is claimed. Seven previously known source Git blob SHA-1 values were independently matched before calibration; V40/V52 source hashes were also independently computed during development and checked against GitHub at head e1af1004681c801b9518633c8319b5903e50405d:
- pilot 826ebd1feac6861f5997b6e4cd52777d67cab79d
- V37 29684891f79cd2c9eca179cff70c7dc0e6546cbc
- V48 f42a82dc7eeef8e147825e987bcf03df1820bb83
- V40 778403cf52e2f160816394a3bf46d66390a36128
- V52 f582a4324159ea5942e3e0c493f81316059a1eff

All 20 distinct approved uLift whole-recording blobs and 30 development repetition CSV/info blobs were fetched and individually hash-verified across bounded batches; SHA-1 implementation checked against the standard abc vector. Only the original ten, expanded calibration IDs 11–15 and development IDs 16–20 were accessed. Final IDs 21–35 remain untouched. Annotations were linked by exact normalized sample sequences using V24 (15/15 linked), not by inferred counts. Tool-call limits prevented a single 50-input invocation, so the development evaluation was split into IDs 16–19 and 20, refitting the same frozen models from the same pinned 15 whole recordings each time. Both batches reproduced exactly the same policy and candidate gate. No raw sensor data, binaries or model weights committed.

| Input cohort | Recordings | Samples | Windows | Truth sets |
|---|---:|---:|---:|---:|
| Original + calibration | 15 | 1,696,435 | 6,778 | 234 |
| Development | 5 | 529,269 | 2,114 | 80 |
| Total | 20 | 2,225,704 | 8,892 | 314 |

## V53–V54: actual predicted-set calibration

Frozen CNN threshold 0.9; V17 work mix 0.25, enter/exit 0.8, on 2, off 3; naming mode repeat15. Expanded calibration: 106 eligible truth sets, 115 predicted, 99 matched, 16 false sets, 7 missed, F1 0.8959276018099548. Original test: 35 truth, 36 predicted, 29 matched, 7 false, 6 missed, F1 0.8169014084507042, 1 censored.

V31 reproduced the frozen push-press gate: k=3, distance 1.7067375793800776, margin 0.14481623910477293, 3 correct rescues / 3 participants. V40 hybrid training descriptor coverage 10 sets (squat 4, push press 3, military press 3 distinct training participants), but no calibrated gate. V52 vector: all 6 training participants per target; available unknown calibration sets 7 squat / 4 push press / 6 military press. Squat gate k=1, distance 1.0586305505860387, margin 0.32261008175617945, 3 correct rescues / 3 calibration participants, zero added wrong calibration names.

## V55–V56: additional 15-class predicted-set diagnostic

Using the exact V124 directional pooled descriptor and centroid predictor, train on 90 oracle sets from six original training participants; score predicted sets on expanded calibration and original test. The exploratory fallback used per-class observed distance/margin thresholds requiring >=3 correct rescues across >=2 participants and no added calibration false name. It was evaluated against V24 naming (not a replacement for V31/V40/V52). All 115 calibration predicted sets and 36 original-test predicted sets had descriptors. Forced naming correct 48/115 and 17/36 respectively, including unmatched predictions as incorrect. Existing V24 accepted correct/wrong 44/3 calibration and 13/0 original test. No additional safe class gate; do not promote the pooled diagnostic. The concurrent V125–V128 oracle DTW results are separate evidence; neither oracle-boundary performance nor calibration feature coverage establishes live recognition.

## V57–V58: actual development naming and rep evaluation

All five participants scored with actual predicted boundaries; no target annotation used in inference. Counts are aggregated from the two replay batches.

| Participant | Truth | Predicted | Matched | V40 correct/wrong names | V52 correct/wrong names | Linked rep labels | Matched rep labels | V52 qualified reps |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 16 | 15 | 13 | 12 | 6/1 | 6/1 | 3 | 3 | 0 |
| 17 | 19 | 19 | 15 | 5/0 | 5/0 | 3 | 2 | 0 |
| 18 | 15 | 15 | 13 | 6/0 | 6/0 | 3 | 3 | 0 |
| 19 | 16 | 17 | 15 | 8/2 | 8/2 | 3 | 3 | 0 |
| 20 | 15 | 14 | 13 | 7/0 | 8/1 | 3 | 3 | 0 |
| Total | 80 | 78 | 68 | 32/3 | 33/4 | 15 | 14 | 0 |

Set F1 = 136/158 = 0.8607594936708861; unchanged across all arms. 10 false detections and 12 missed sets. V40 adds no rescues over V31; V52 adds 1 correct squat and 1 wrong squat on participant 20. V40 unknown names 43, V52 unknown names 41; accepted naming precision 32/35 versus 33/37, recall against all truth sets 32/80 versus 33/80. All 15 linked annotations eligible, 14 matched by detected sets; correctly named annotated sets 1 versus 2, qualified repetition counts 0 versus 0. V52 reports one count on an unmatched or wrongly named prediction, which is unsafe. Rep MAE is undefined, not zero. Original test also adds one wrong squat on participant 1, no new correct names. Existing accepted names/counts and boundary invariants were verified by the scoring functions.

## V59–V60: qualification and next engineering priorities

Reject V40: no new calibrated class gate or linked count evidence. Reject V52: only one correct development rescue (one participant), one additional wrong development name, one additional wrong-name/unmatched count, one additional original-test wrong name, no newly qualified linked repetition count. These violate the existing V33/V52 safety gates; no model lock or final-cohort access. No claims of successful native inference, additional production exercise coverage, calibrated calories or live repetition accuracy. Native MG gyro/acceleration and HR context require separately labeled synchronized R21/R18 physical captures and native validation; still pending. Next research should target the false squat confusion and predicted-vs-annotation boundary error, and independent repetition evidence before expanding gates. Retain current production behavior; keep #640 draft.

Reproduce via the existing network-enabled workflow and pinned dataset prep:
    node tools/prepare_activity_gym_v40_data.cjs DATA_ROOT --fetch
    node tools/benchmark_activity_gym_variable_cycle_v40.cjs DATA_ROOT --develop
    node tools/benchmark_activity_gym_vector_v52.cjs DATA_ROOT --develop
No new full GitHub Actions pass or independent final-cohort evaluation is claimed.
