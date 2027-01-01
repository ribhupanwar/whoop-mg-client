# Activity Intelligence V10 — bounded adaptive repetition experiment

Research only. Adds a Python counter, benchmark and synthetic regression tests. No production, BLE, physiology, native, or workout thresholds changed.

Independent JavaScript replay of the public RecoFit subset from erenalpckroglu/imu-repcognition: recordings blob bc7179fcec292eb46aadf4d3988e07eaaa6667f8; samples blob 68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7. 232046 samples, five metadata exclusions and zero integrity exclusions, 58/20/16 sets from 27/8/8 disjoint subjects. Training-only frozen axis, polarity and threshold policy from V9. Compare prior-only rolling 10th/90th percentiles with 20, 40 and 80 10-Hz sample lookbacks; minimum 20-sample warmup, span limited to 0.5–2x training range, center shift limited to +/- one training range. Latch thresholds when arming and keep them through the peak; no future samples. Gaps/invalid samples reset partial cycles and history. Whole-set exercise classification remains retrospective, not a live classifier.

| Lookback | Calibration absolute error / 20 sets |
|---|---:|
| Fixed | 22 |
| 20 samples | 29 |
| 40 samples | 30 |
| 80 samples | 32 |

Calibration selects fixed baseline. Best adaptive-only candidate is 20 samples; held-out results for both preselected policies:

| Metric | Fixed | Adaptive 20 |
|---|---:|---:|
| Absolute rep error / 16 sets | 36 | 24 |
| Forced MAE | 2.25 | 1.50 |
| Accepted MAE (13 sets) | 20/13 | 21/13 |
| Exact sets | 8 | 6 |
| Within one rep | 11 | 11 |
| Oracle label absolute error | 54 | 28 |

Adaptive errors by class: chest press 1/2 sets, lateral raise 9/8, shoulder press 14/6 (numerators absolute rep error). Forced classification 12/16, accepted 13/16, correct accepted 10/16 unchanged. The lower held-out forced MAE does not justify promotion because calibration selected fixed and accepted error increased. Test split was previously evaluated in V8/V9; a fresh independent cohort is required before promotion. Python implementation is intended to reproduce the JS comparison; full Python CSV replay and CI remain pending.

Next data domains: RecGym (UCI DOI 10.24432/C5PW4K, CC BY 4.0) provides 20 Hz normalized six-axis IMU and capacitance at three body positions, 10 volunteers, five sessions each; use wrist only, no capacitance, retain null/transition windows, participant-disjoint splitting. It has workout labels, not verified rep-level counts. Do not treat normalized values as physical g/dps or fabricate timestamps. uLift (github.com/JeiKeiLim/uLift-dataset; DOI 10.1109/ACCESS.2024.3363437) provides 158 sessions, 15 classes, 2355 workouts and 2552 rest segments with counts; accelerometer-only and BLE arrival timestamps, not synchronized six-axis acquisition. Use separate accel-only model and explicit receipt-clock timing; never fill missing gyro with zeros. Do not commit personal metadata or raw data. Neither dataset has been ingested in this experiment.

TCN training on real datasets, continuous set/rest timing metrics, native adaptive parity and physical MG R21 validation remain pending. Keep draft.
