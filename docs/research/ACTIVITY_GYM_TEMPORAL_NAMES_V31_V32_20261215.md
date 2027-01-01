# Activity Intelligence V31–V32 — temporal set naming and frozen development replay

Research-only continuation of V29/V30. The default V29 descriptor is unchanged. V31 adds a distinct 62-feature representation across contiguous observed downsampled uLift windows: directional and magnitude means, log RMS, normalized first/second difference energy, lagged recurrence at positions 2/5/10/15/20/30/40, zero-lag axis coupling and directional lead–lag asymmetry at 5/15. These lags are positions, not assumed MG seconds. Constant/nonfinite/incomplete/discontinuous inputs abstain; maximum 256 windows. Existing V29 fit, distance/margin gate, minimum three correct rescues from two people, zero additional wrong calibration names, unmatched-set negatives, participant partitions, V17 set policy and V24 accepted-name preservation remain unchanged. No count, set boundary, workout or physiological changes.

Implementation: 39cc46e491a91b052228e1d91b2ba8bd63506ed0. Tests: c97b0583c07c8eb31130a2342ba3394dd9771d84. Four V31 fixture groups and seven V29/V30 groups passed in isolated connector JS runtime with assertion shims; full Node CI is separate.

## V31 actual calibration replay
15 whole-session input Git blob hashes independently reproduced, 1,696,435 samples, 6,778 windows. Five complete executed source blobs independently verified; V24 setName was transcribed from pinned source, with CLI-only imports stubbed. Train IDs 3,4,5,8,9,10: 18 oracle training sets, six per target. Expanded calibration IDs 2,7,11–15; original test IDs 1,6. V17 policy reproduced (mix .25, enter/exit .8, on 2, off 3), repeat15 naming.

Calibration: 106 truth sets, 115 predictions, 99 matched. V30 baseline 47 named, 44 correct, 3 wrong. V31 50 named, 47 correct, 3 wrong; +3 correct push press sets from three participants, zero additional incorrect names. No qualifying squat or military press gate. k=3; push press label 7 maximum distance 1.7067375793800776, minimum margin 0.14481623910477293. Original held-out: 35 truth, 36 predictions, 29 matched, 13 correct/0 wrong unchanged, no rescue.

## V32 frozen development replay
A separate bounded replay loaded the original ten recordings and all five development IDs 16–20. The five development recordings contain 529,269 samples and 2,114 windows; total for this replay 1,763,663 samples, 7,046 windows. Each of 15 data Git blob hashes and the five complete executed source blobs independently reproduced. The exact V31 rank/normalization formula was transcribed to reconstruct k=3 from the same 18 training sets; the above gate was frozen before any development scoring. No fitting or gate selection using development results. Original held-out numbers reproduced. V24 helper transcribed as above.

| Cohort | Truth | Predicted | Matched | Baseline correct | V31 correct | Baseline wrong | V31 wrong | Rescue correct/wrong |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Expanded calibration | 106 | 115 | 99 | 44 | 47 | 3 | 3 | 3/0 |
| Original held-out | 35 | 36 | 29 | 13 | 13 | 0 | 0 | 0/0 |
| Development 16–20 | 80 | 78 | 68 | 31 | 32 | 3 | 3 | 1/0 |

Development correct rescue occurred only in ID 16 (push press; one of five eligible truth push-press sets). No rescue on IDs 17–20. Combined distinct inputs across both runs: 20 recordings, 2,225,704 samples, 8,892 windows (original ten counted once). This is previously observed development, not new independent validation. Final IDs 21–35 untouched. Existing baseline wrong names remain and zero observed added errors is not a proof of zero error rate.

Source Git blob hashes: decoder 747cd1ec239ca28bcc0325226a9526feeba4bc55; V14 pilot 826ebd1feac6861f5997b6e4cd52777d67cab79d; V15 156a24ace4ae98ba05789f5f36777d4e7d6b7ee8; V17 643c97f051b4d9bd498f3b0281ecd1c9466d5de4; V31 3ab5ad539520b103f77658617b846412b1be39f5.

Decision: keep candidate research-only. No production promotion, no native MG accuracy claim, no changed set/repetition thresholds, no activity or physiological persistence changes. Next: use cycle-aligned temporal representations or supervised sequence model with negatives for squat and military press, without retuning V31's frozen gate on observed development. Evaluate a locked candidate on reserved IDs 21–35 only once a final decision protocol is fixed, then physical paired MG data before native activation. No automatic exercise name or count from unsupported data.

Reproduce with Node and pinned local public uLift inputs (full combined CLI run not executed here):
- node --test tests/activity_gym_set_names_v29.test.cjs tests/activity_gym_set_names_v31.test.cjs
- node tools/benchmark_activity_gym_set_names_v29.cjs DATA_ROOT --expanded-calibration --temporal
