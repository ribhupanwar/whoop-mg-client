# Expanded DSADS cardio pilot: frozen protocol — 2026-12-14

Research only. Keep the five-second, 32-feature, right-arm DSADS domain and original subject assignments from ACTIVITY_DSADS_CARDIO_PILOT_20261214.md. V1 source blob f11ca1453269ff9cdc0fde750c3623b83322ad45 and manifest cbb64df4d5ffb0f39c9031d29e14012c3d8f831b. The previously observed test result motivated better rejection calibration; subjects 7–8 are reused, so this is a new-segment exploratory check, not a fresh participant or independent deployment validation.

## Fixed before retrieving new segments

- Original training subjects 1–4, calibration 5–6, test 7–8.
- For each of A14, A15, A16 and A17 on all eight subjects, collect segments s21 and s51 (64 new target segments); no s11 or s41 test segments reused for scoring.
- On calibration and test subjects only, collect s21 and s51 from A01, A09, A12, A13, A18, A19 (48 new non-target segments). These are not necessarily non-workouts. Same known-class mapping as V1.
- Reuse original training/calibration target segments, never original test features to fit or select a model. Expanded train 64, calibration 32 target + 24 non-target, fresh test 16 target + 24 non-target. All 112 additional source paths required; do not silently skip missing samples. Every original file must have 125 rows and 45 columns; use only finite right-arm acceleration/gyro values in columns 9:15. Preserve distinct Git blob provenance.
- V1 comparator: original 32 training and 16 calibration targets, fixed nearest exemplar (k=1), original correct-only nearest-rank .90 distance / .10 margin gate, minimum 3 correct calibration windows, evaluated on the fresh test set.
- Expanded fixed comparator: 64 training, 32 calibration targets, same original gate and k=1.
- Candidate improvement: training-only pooled normalization (SD floor 1e-6), per-class mean of nearest k squared standardized distances for k=1,3,5, rank ascending with deterministic label tie ordering; reject equal top scores. Per-class calibration gates require >=3 correctly ranked target calibration windows. Enumerate distance and margin cutoffs from correctly ranked calibration pairs only, including all calibration targets and non-targets when evaluating gates. Accept only configurations with zero incorrect accepted calibration labels (including non-target false accepts); maximize correctly accepted calibration windows for that class. Tie-break by lower distance cutoff then higher margin cutoff. If no qualifying gate, abstain for that class. Choose k by mean classwise correct acceptance recall on target calibration only under those gates; ties choose smaller k. Do not adjust after fresh test scoring.
- Report forced labels, accepted coverage, correct accepted/total, conditional accepted accuracy, non-target false accepts and per-class confusion on the same new test windows for all three comparisons. No production model, native MG accuracy, real workout onset/offset or daily false-workout estimate. No vendor model or training data.

Actual replay and implementation results pending.
