# V13 continuous gym set-decoder research

Existing V12 public uLift pilot reports 24/35 matched annotated sets, 38 completed predicted sets, 214 false-positive pure-rest windows, and 14 confirmations before their matched annotation. Signed delay sum is not a detection-latency estimate because early and late events cancel. The V12 baseline report remains intact.

V13 adds causal hysteresis (entry and exit thresholds), sustained positive/negative window counts, explicit discontinuity/session-end censoring, contiguous truth coverage, chronological maximum-cardinality matching with IoU tie-break, and separate early lead, nonnegative confirmation delay, end-confirmation error and adjacent matched rest-duration error. Timing is BLE receipt clock, never acquisition time. Candidate policies are selected only on calibration participants, maximizing completed-event F1 without losing baseline matched sets on calibration. Test data is scored after selection; the baseline remains eligible. No model retraining or new real-data metrics are claimed in this change.

Validation: nine synthetic regression scenarios executed in the connector JavaScript runtime, including future-prefix invariance, gaps, early latency, rest timing across discontinuities, and held-out policy invariance. Run `node --test tests/activity_gym_set_decoder.test.cjs tests/activity_gym_pilot.test.cjs` and `node tools/benchmark_activity_gym_pilot.cjs /path/uLift_sensor_dataset` on the pinned real data to obtain V13 results. Full dataset, native MG V21, native CI and physical validation remain pending. Research-only; do not promote to production. No BLE, physiology, manual activities, production workout thresholds or raw data changed.

## Verified pinned replay — 2026-12-14

Executed the exact committed V13 decoder and integrated V12 temporal CNN pilot from `c71c49036ac6f4568889e835932388acfef72c94` in the connector JavaScript runtime. Independently recomputed Git blob SHA-1 for all ten ASCII source files, including the Git blob header; all 10 matched the manifest. Parsed 1,234,394 samples, 446,756 duplicate BLE receipt timestamps, zero receipt breaks, 318 markers, 1,394 discarded tail samples, zero zero-span windows, 4,932 windows and 159 annotated sets. The original V12 report's 24/35 held-out matches, 38 predictions and 214 false-positive rest windows were reproduced exactly. Training repeated 10,240 deterministic optimization steps; no test data used for policy selection.

Calibration subjects only: 48 distinct policies evaluated. Baseline enter/exit 0.90/0.90, 2 positive and 2 negative windows; selected enter/exit 0.94/0.94, 3 positive and 2 negative windows. Scores are empirical model outputs, not calibrated probabilities. No recall loss on calibration: 22/31 -> 23/31 matched; false completed sets 23 -> 4; F1 57.89% -> 79.31%.

| Held-out metric (2 subjects, same previously evaluated cohort) | Baseline | Selected |
|---|---:|---:|
| Annotated sets | 35 | 35 |
| Completed predicted sets | 38 | 32 |
| Matched sets | 24 | 27 |
| False completed sets | 14 | 5 |
| Missed annotated sets | 11 | 8 |
| Set precision | 63.16% | 84.38% |
| Set recall | 68.57% | 77.14% |
| Set F1 | 65.75% | 80.60% |
| Pure-rest windows above entry threshold (587 total) | 214 | 131 |
| Censored events | 0 | 0 |
| Mean absolute start error, receipt seconds | 9.17 | 6.93 |
| Mean absolute end error, receipt seconds | 4.06 | 3.60 |
| Early confirmations | 14/24 | 10/27 |
| Mean lead among early confirmations, receipt seconds | 9.00 | 7.54 |
| Nonnegative confirmation delay, receipt seconds | 4.54 (10) | 7.72 (17) |
| Mean absolute matched adjacent rest error, receipt seconds | 12.76 (12 pairs) | 10.58 (19 pairs) |

Trade-offs: higher confirmation latency among non-early matched sets and different matched-pair populations. The rest-window statistic measures threshold crossing, not independent live alarms. This is not a pristine independent cohort, nor the full 158-session dataset, six-axis MG performance, exercise-class accuracy improvement, or acquisition-clock accuracy. No new physical data used; keep draft. Next: test on new participants, RecGym wrist domain, full real-data TCN, repetition annotations and physical MG continuity/shadow inference. No production code changed.
