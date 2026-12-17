# V15 real-data validation and annotated repetition benchmark

Classifier implementation: 1e376a6f5380a9ef57c9b4ac06529be58d992f15. Exact checked-in V15, frozen V14 pilot and set decoder sources executed in the connector JavaScript runtime. Original 10 sessions: 1,234,394 samples, 4,932 windows. Each source Git blob SHA-1 recomputed. Original training IDs 3,4,5,8,9,10; calibration 2,7; original holdout 1,6. Training steps 2,880 binary + 21,600 exercise; work threshold 0.5; set policy enter/exit 0.5, on/off 2/2. Two disjoint development batches IDs 11–15 and 16–20: 991,310 samples, 3,960 windows, 155 annotated sets. Original training was repeated unchanged; 20 distinct input hashes verified (40 total including reloaded original inputs). No final fifteen participant data used for fitting, calibration or evaluation.

| Metric | Original V14 | Original V15 | Development V14 | Development V15 |
|---|---:|---:|---:|---:|
| Annotated sets | 35 | 35 | 155 | 155 |
| Predicted completed sets | 32 | 41 | 153 | 178 |
| Matches | 27 | 30 | 122 | 141 |
| False sets | 5 | 11 | 31 | 37 |
| Misses | 8 | 5 | 33 | 14 |
| F1 | .80597 | .78947 | .79221 | .84685 |
| Precision | .84375 | .73171 | .79739 | .79213 |
| Recall | .77143 | .85714 | .78710 | .90968 |
| Rest windows above each set entry threshold | 131 | 68 | 651 | 322 |
| Start absolute error, receipt ms mean | 6927.33 | 3126.50 | 6402.74 | 2629.99 |

Original binary balanced accuracy .78367 -> .87756 (each binary threshold); V15 external binary .88292. Development pure exercise forced correct 656 -> 662 of 1053. Correct accepted 487 -> 361 of 1053; V15 accepted 525, of which 361 correct. V15 accepted count includes predicted rest in the per-class census, so it is not exercise-name precision alone. Labels squat 1 -> 0, push press 14 -> 0, military press 0 -> 2, arm curl 42 -> 62, bent-over row 30 -> 44. Set recall and start timing improve but false sets increase, original holdout set F1 regresses, and correct accepted naming falls. Do not replace V14 exercise naming or ship V15 production thresholds. Receipt clock timing is not acquisition latency. Final fifteen subjects remain reserved.

## Repetition annotations

Pinned public Git tree fd2ba9eedadae5566a1c657309fe4216dc022ee2 contains paired exercise segment CSV and .info annotations. Verified examples identify set repetition counts (squat, push-up, push press); annotation metadata is not retained. New manifest pins the lexicographically first matching squat (0), push press (7), and military press (10) segment in each original pinned session: 30 paired records, 60 source hashes. Counter is causal on ordered 10-sample means, uses train-only per-exercise axis/polarity/quantile/min/max selection, resets on receipt discontinuity, never bridges partial cycles, and reports separate calibration and holdout count MAE/exact/within-one. This is oracle-boundary, oracle-exercise repetition counting, NOT automatic continuous recognition. No ground-truth rep timestamps are inferred. Sample-order units are not validated physical MG acquisition time. Four synthetic test scenarios passed in connector JS runtime; real annotation corpus replay and native MG validation are pending at this commit.

Run:
- node --test tests/activity_gym_reps.test.cjs
- node tools/benchmark_activity_gym_reps.cjs DATA_ROOT 0
- repeat for 7 and 10.

No production BLE, Sleep, Recovery, Strain, HRV, native detector, or existing production thresholds changed. Keep draft.

## Executed annotated repetition pilot

Exact checked-in counter at 738a5a1cc81db5e0a591316a4c31292d69cd8c3e executed in the connector JS runtime for each target label using the six original training subjects and two original held-out subjects (IDs 1 and 6). Each CSV and annotation blob hash independently recomputed: 48 verified blobs, 24 segments, 56,027 sensor samples, zero receipt clock breaks. No calibration or final cohort data used. The deterministic search considered 288 train-only policies per exercise. Report the two held-out sets per exercise without tuning on their counts.

| Exercise | Training absolute error (6 sets) | True counts (2 sets) | Predicted counts | Mean absolute error per set | Exact |
|---|---:|---|---|---:|---:|
| Squat | 4 | 10, 10 | 16, 0 | 8.0 | 0/2 |
| Push press | 5 | 1, 1 | 2, 2 | 1.0 | 0/2 |
| Military press | 1 | 10, 10 | 10, 10 | 0.0 | 2/2 |

Combined held-out MAE 3.0, 2/6 exact and 4/6 within one. These six sets are a small oracle-label/oracle-boundary pilot, not continuous automatic rep-count accuracy. Squat count failure and push-press overcount are hard blockers; military press exact counts on two sets do not establish generalization. No set count is inferred from class marker frequency. The two calibration subjects for each exercise (12 blobs), additional segments, independent final fifteen participants, end-to-end causal activity labeling, and native MG validation remain outstanding. Keep production gates closed. Next: exercise-specific recurrence and cadence consistency with an explicit ambiguity/abstention output, evaluate on separate development participants before freezing the final cohort. No raw sensor or demographic data committed.
