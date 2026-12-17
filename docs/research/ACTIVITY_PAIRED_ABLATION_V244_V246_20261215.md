# Activity intelligence V244–V246 • Paired development replay

15 December 2026. Research only on PR #640. The V242 reference is [run 49521670312](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49521670312) at 0daca998. The V243 descriptor and record-aware parser are from 8026674e. Replaying the pinned inputs locally with Node 24.24.0 reproduced the V240, V241 and V242 JSON reports byte for byte, including after exposing the V242 fit functions. This comparison has no production caller.

**Finding.** Replacing the 24 V242 inputs with the 48 V243 rotation-invariant descriptors improved first-choice naming from 12 to 14 correct on the same 16 sets before any confidence filtering. The two gains were one shoulder press and one lateral raise. No formerly correct name was lost. With separately calibrated gates, both variants returned five correct exercise/count pairs within one repetition, including three exact. Better ranking alone did not improve that joint result.

## V244 • Frozen counters on uLift

The same 15 annotated sets from development IDs 16–20 supplied both exercise names and boundaries. All 30 annotation/sensor blobs were verified against the existing manifest. The recordings contain 33,710 samples. Fourteen annotations specify 10 reps and one specifies 1. The limited count variation makes raw exactness a poor model selection criterion.

| Counter | Returned / 15 | Exact | Within one | Mean absolute error on returned counts |
| --- | ---: | ---: | ---: | ---: |
| V17 qualified | 7 | 4 | 7 | 0.429 |
| V19 cadence corroboration | 8 | 5 | 8 | 0.375 |
| V240 adaptive | 4 | 0 | 4 | 1.000 |
| V241 complete phase | 0 | 0 | 0 | Undefined |

V19 preserved all seven V17 results and added one exact squat count. V241 remains a diagnostic. uLift exercise IDs, accelerometer scale and sample blocking stay confined to uLift.

## V245 • Exercise-specific counting on RecoFit

Both [converted RecoFit files](https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data) passed their Git blob checks. The parser read 232,046 samples and 99 records. Five sets were excluded. The same 94 complete sets with annotated boundaries were split by participant as in V242. Training used 58 sets from 27 people, calibration used 20 sets from 8 people and development scoring used 16 sets from 8 other people. All arms are derived in one pass per record. Missing features, duplicated records and overlapping participants fail the comparison.

The V158 period-based cycle estimate is a separate reference. Both V242 counting variants use the same 24 candidate outputs. One fits a single triplet of channels on the training pool, the other fits one triplet per exercise. Each calibrates its allowed spread using only the calibration people. Here the true exercise is supplied to isolate the counting problem.

| Counter with known exercise | Returned / 16 | Exact | Within one | Mean absolute error on returned counts |
| --- | ---: | ---: | ---: | ---: |
| V158 estimated cycles | 15 | 4 | 13 | 1.267 |
| Pooled V242 | 2 | 2 | 2 | 0.000 |
| Exercise-specific V242 | 7 | 4 | 7 | 0.429 |

The calibrated gap includes a threshold effect. With identical allowed spreads of 0, 1 and 2 reps, pooled versus specific counts within one were respectively 2 vs 5, 8 vs 7 and 10 vs 9. Only spread 0 passed pooled calibration. Spreads 1 and 2 each missed tolerance on one of 12 calibration outputs. The fixed-spread diagnostics never override the calibrated policies.

Shoulder press accounts for six development sets. With true names, all six counts were withheld. In the six shoulder calibration sets, spread 0 returned nothing, spread 1 returned two counts and spread 2 returned four across three people. One of those four missed by more than one rep. V242 requires at least three counts across two people, all within one. The next engineering target is shoulder-press channel agreement, with those criteria preserved.

## V246 • Naming, rotation and confidence

The original rows use the V242 three-person neighbor rule and scaling. The balanced rows use the V243 participant-balanced neighbor implementation, which also changes the scale floor and calibration tie handling. Compare descriptors within each implementation. The 66-input variant appends 18 sensor-axis measurements to the invariant features. Forced predictions have no abstentions. Frozen columns reuse the original V242 distance and margin limits as a diagnostic across different feature spaces. Calibrated columns fit limits separately on calibration data. Joint scores require the predicted exercise to be correct and its exercise-specific count to qualify. Abstentions remain in the denominator of 16.

| Scaling and features | Forced correct / 16 | Frozen correct / accepted | Calibrated correct / accepted | Joint exact / 16 | Joint within one / 16 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original, 24 baseline | 12 | 8/10 | 8/10 | 3 | 5 |
| Original, 48 invariant | 14 | 7/7 | 10/10 | 3 | 5 |
| Original, 66 combined | 14 | 8/8 | 10/10 | 3 | 5 |
| Balanced, 24 baseline | 12 | 9/11 | 8/10 | 3 | 5 |
| Balanced, 48 invariant | 14 | 8/8 | 11/12 | 3 | 6 |
| Balanced, 66 combined | 13 | 8/8 | 6/6 | 3 | 5 |

Under original scaling, the calibrated invariant arm accepted 1/2 chest presses, 3/6 shoulder presses and 6/8 lateral raises correctly. Six sets were unnamed. The balanced invariant arm produced one wrong name. No wrong-name count earned joint credit. A separate rotation of both IMU triads changed five baseline first choices and zero invariant first choices under original scaling. This tests a rigid coordinate change only.

As a consistency check, leaving each of the 27 training participants out in turn gave 46/58 forced names correct with baseline features and 54/58 with invariant features. Ten improved and two regressed. The two regressions were chest presses. These are reused development data. They do not establish accuracy on continuous workouts, new populations, unseen exercises or a physical MG band. No final cohort was opened and no thresholds or models were promoted.

## Reproduction

Use the data roots prepared by the existing activity-development-replay workflow. The following commands emit aggregate results.

```sh
node --test tests/activity_paired_ablation_v246.test.cjs
node tools/research_activity_recofit_joint_v242.cjs "$RECOFIT_ROOT"
node tools/research_activity_orientation_features_v243.cjs "$RECOFIT_ROOT"
node tools/research_activity_paired_ablation_v246.cjs ulift "$ULIFT_ROOT"
node tools/research_activity_paired_ablation_v246.cjs recofit "$RECOFIT_ROOT"
```
