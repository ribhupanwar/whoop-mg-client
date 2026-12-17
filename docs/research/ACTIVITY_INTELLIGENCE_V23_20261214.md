# Activity Intelligence V23 — resume V22, independent classifier comparison

2026-12-14. Research-only. Preserve the V22 causal MG adapter, all sensor integrity gates, existing cardio and exercise models, physiological algorithms, and workout persistence. No vendor-model recovery or physical MG claim.

## Public Apple Watch data qualification

Source: https://github.com/jtrejo13/fitness-learning/tree/a5b995944dfa6a6eee7f63bf705a442faa9874e3 (12 CSV recordings, three participants; elliptical, push-ups, rowing, treadmill). Actual connector JS run independently verified all 12 exact ASCII Git blob hashes/byte counts. Eleven synthetic groups passed after correcting a SHA1 helper variable-shadowing bug. The temporary first benchmark source was not committed because its strict data gate blocked evaluation: 16,736 rows, four qualifying disjoint 500-position windows, all from one participant. Nominal 50 Hz, reset for adjacent intervals outside 10–30 ms, duration tolerance 150 ms around 9.98s. Separate complete timestamp audit found 469 non-increasing intervals, 253 forward gaps >60 ms including 134 >100 ms, and gaps extending hundreds of seconds. Median positive intervals near 20 ms do not justify assuming uniform samples or stitching gaps. No cross-participant classification accuracy measured; do not adopt the original project's random-row split 94.12% as independent performance. Do not relax MG gates for this external source. No interpolation/resampling promotion.

## Actual new discriminative model on prior qualified DSADS descriptors

Pinned prior manifests (76+112 rows; blobs cbb64df4d5ffb0f39c9031d29e14012c3d8f831b, 310301f545105a91d1e3557bfe68b58046d5a243) and exact prior comparison source 9213f061a1aca8f2656046ae9af094983578edaa. Reproduced previous selected baseline, 13/16 correct targets, one wrong target, 23/24 non-target rejected, before testing new model.

Same fixed five-second 32-feature right-arm domain. No raw feature extraction or new dataset transfer claimed. Train subjects 1–4 (64 targets), calibrate 5–6 (32 targets and 24 non-targets), score expanded test segments subjects 7–8 (16 targets and 24 non-targets). These participants and segments were explored in earlier work; not a fresh independent deployment test. Fit class-balanced multinomial logistic regression with train-only standardization, L2 regularization candidates .01/.1/1, deterministic gradient descent. Ranking margin is a softmax-score difference, not calibrated probability. Independent calibration combines margin and nearest same-class training support distance; per-class gate needs >=3 correct calibration rankings and zero wrong accepted calibration labels. Select lambda by calibration macro correct acceptance recall, ties lower lambda; no test statistic in fit, gate or selection. No model weights exported.

Executed 10 fixture groups and full actual retained-feature replay in connector JS runtime. Perturbed all new test features by +123.45 and verified training optimization, selected lambda and calibration limits unchanged. Native Node/full CI pending. Selected lambda 0.01.

| Metric | Previous selected kNN | New logistic candidate |
| --- | ---: | ---: |
| Forced target correct | 15/16 | 15/16 |
| Correct accepted target | 13/16 | 11/16 |
| Wrong accepted target | 1 | 1 |
| Non-target rejected | 23/24 | 23/24 |
| All accepted precision | 13/15 (86.67%) | 11/13 (84.62%) |

Candidate does not clear the predefined improvement gate (more correct targets, no added wrong target/non-target accepts). Keep previous reference; retain experiment rather than tuning on test.

Complete aggregate output in tools/research/activity_cardio_v23_results.json. No feature rows, personal data or fitted weights added. This is a fixed small model experiment, not production or exact WHOOP classifier.

## Continuity / unfinished work

V19 development naming replay remains open; previously verified repetition adjudication and held-out reserve IDs 21–35 preserved. V22 causal adapter and its physical-input gate preserved. Next genuinely distinct experiments: native-rate spectral features on clean independent datasets, synchronized HR/gait/IMU fusion with missingness, same-domain model and session-level validation. For energy estimates, separately validate existing calorie algorithms and workout-specific energy models against reference expenditure; no calories inferred from this motion-only experiment. No BLE, sleep, recovery, HRV, strain, calorie or persistence changes. PR #640 remains draft.

Reproduce: node tools/research/benchmark_activity_cardio_v23.cjs --self-test
Then: node tools/research/benchmark_activity_cardio_v23.cjs
