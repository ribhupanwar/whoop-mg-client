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

The actual replay is documented below.


## Actual frozen-cohort replay

All 112 additional original source text segments were fetched from
the public DSADS mirror, checked for exact 125-by-45 shape and finite
six selected right-arm channels, and converted to the existing
five-second 32-feature descriptor. The frozen new manifest is blob
310301f545105a91d1e3557bfe68b58046d5a243. Both manifests contain 188
distinct source Git blob identities and all required paths, with
no old test segment used in the new scoring or fitting.

The exact JavaScript runExpandedCardio function was executed in the
analysis runtime on the two complete manifests and committed verbatim
inside tools/activity_dsads_cardio_expanded.cjs (source blob 9213f061a1aca8f2656046ae9af094983578edaa).
The Node CLI is a small separate wrapper. Four new Node test methods
are committed (blob a6e644107f900d20daa0ab5cbafdfa154bc4be6b); their full Node test-runner execution
is pending. During the actual run, perturbing every new test feature
by +123.45 preserved calibration scores, selected k and thresholds.
All four malformed manifest cases (missing row, duplicate row,
wrong domain and a repeated source blob across manifests) threw an
error. No test-window statistics were used in model selection.

| Calibration-selected k | Macro correct acceptance recall | Correct target accepted | Incorrect target accepted | Non-target rejected |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 100% | 32/32 | 0 | 24/24 |
| 3 | 91.67% | 30/32 | 0 | 24/24 |
| 5 | 83.33% | 28/32 | 0 | 24/24 |

k=1 selected from calibration only. Perfect calibration does not imply
perfect held-out or free-living rejection. All comparisons below use
the same 40 newly fetched test segments (16 target, 24 non-target).

| Held-out segment metric | Original V1 | Expanded fixed gate | Expanded non-target-aware gate |
| --- | ---: | ---: | ---: |
| Forced correct target | 15/16 | 15/16 | 15/16 |
| Accepted target | 10/16 | 13/16 | 14/16 |
| Correct accepted target | 10/16 | 12/16 | 13/16 |
| Incorrect accepted target | 0 | 1 | 1 |
| Conditional target accuracy | 100% | 92.31% | 92.86% |
| Non-target rejection | 23/24 | 23/24 | 23/24 |
| Correct accepted cycling | 7/8 | 6/8 | 7/8 |
| Correct accepted elliptical | 1/4 | 2/4 | 2/4 |
| Correct accepted rowing | 2/4 | 4/4 | 4/4 |

Selected confusion:
cycling -> cycling 7, rowing 1; elliptical -> elliptical 2,
unknown 2; rowing -> rowing 4. One of four stepper windows is
accepted as elliptical, and the remaining 23 non-target windows
are rejected. Across all accepted predictions including the non-target
false accept, 13/15 are correct (86.67%); 13/14 is conditional only
on target windows. The improved target recall is 81.25% vs 62.5%
on the same new test windows, with one additional target mislabel.
Do not claim a reduced non-target false-positive rate or 100%
elliptical performance. These are new segments from the same two
previously explored subjects, not independently recruited test
participants. There is no MG-labelled dataset in this evaluation.

Reproduce with Node from the PR checkout:
    node tools/activity_dsads_cardio_expanded.cjs
    node --test tests/activity_dsads_cardio_expanded.test.cjs

No live app caller or physiological algorithm changed. No band-to-PC
connection, device configuration, vendor model import, or native
deployment. Keep the research model disabled pending independent
participant/placement data and actual labelled MG validation.
