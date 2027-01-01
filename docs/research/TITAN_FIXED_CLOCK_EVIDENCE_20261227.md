# TITAN: fixed-clock evidence and shadow repetition admission (2026-12-27)

**Offline research only.** Existing model training, calibration thresholds,
production classifier, Swift scoring/decoders, workout persistence, BLE,
ACK/trim and physiological algorithms are unchanged. Reference #753
`81864d63dbadcdb77fd950be92043cb3830303b4`, tree
`b321dba2777a0eba8ba16bee23d62dc4af1469bc`; activity research and production
model preimages were individually compared against main
`7eb38f63bd7f74850eb636302181df3a8baf7b01` and were identical.

## Concrete defects and correction

- Label-aligned windows omit unannotated rows, label transitions and partial
  intervals. Running the prior EMA over that compressed list, or scoring
  nearest transitions over a concatenation of subjects, cannot establish
  causal timing. Keep historical classification comparison but evaluate
  contiguous nominal-clock windows independently for each subject. Use only
  sensor availability/continuity to reset EMA; annotations never affect
  inference. Missing sensors count as abstentions on annotated windows and
  censor episode boundaries. Mixed/unlabelled windows are unscored (not rest),
  but contribute valid inference context.
- Old summary silently zipped unequal label arrays, ignored unsupported truth
  labels and excluded unknown false accepts from accepted accuracy. A
  synthetic one-known correct + 100 unknown false-accept case previously
  reported `accepted_accuracy=1.0`. Corrected output retains this explicitly
  named legacy known-only metric for historical reproducibility, reports actual
  accepted precision `1/101=0.0099` and complete confusion/counts, and rejects
  mismatched or unsupported labels.
- Shadow Stage E false-set filter admitted inconsistent acceleration lengths,
  nonfinite samples, missing/nonfinite ACF/CV or non-boolean periodicity.
  Reject invalid input/evidence rather than bypassing existing thresholds.
  Actual unchanged Stage E produces five periodic candidates on a synthetic
  600-sample 50 Hz fixture; its complete evidence still passes the same gate.
  This is a gate-contract test, not repetition accuracy on real exercises.

## Public data and exact evaluation

Banos, O., Garcia, R., & Saez, A. (2014).
[MHEALTH Dataset](https://archive.ics.uci.edu/dataset/319/mhealth%2Bdataset),
UCI Machine Learning Repository, [DOI: 10.24432/C5TW22](https://doi.org/10.24432/C5TW22),
CC BY 4.0. Official distribution
[archive](https://archive.ics.uci.edu/static/public/319/mhealth+dataset.zip),
SHA-256 `16ad0ce709f3f00df18f348610d15bce0884b79e2143f57f446493673f02b8e0`,
ZIP CRC check passed. Used only acceleration/gyro columns 15–20 from the
right wrist and independent annotated family column 24. No ECG, ankle, chest,
owner capture, or person-identification model used. No raw rows distributed.

Frozen historical subject groups: TRAIN 2–5, CAL 6–7, TEST 8–10 (disjoint).
No fitting or threshold selection on TEST. Existing 261 known training,
124 known calibration, 194 label-aligned test windows reproduced exactly.
TITAN label-aligned closed-set accuracy 92.55%, known accepted 108/111,
unknown rejection 6/6; the prior activity-family baseline likewise reproduced
93/105 accepted correctness and 6/6 unknown rejection.

Actual paired fixed-clock run using Python 3.12, NumPy 2.3.5 and official
PyTorch 2.6.0+cpu, seed 20261223, 45 epochs, 1 thread. This is a separate
framework execution, not a claim of bit-identical historical CNN weights.
Existing CNN calibration yielded 0.6934 probability threshold; no test tuning.
Total 724 full nonoverlapping 10 s windows (nominal 50 Hz), 168 fully annotated
(165 known and 3 explicit unknown), 556 mixed/unlabelled, no invalid sensor
windows, 496 partial-tail samples not scored as complete windows.

| Model | Known coverage | Known correct / known accepted | True accepted precision (including unknown false accepts) | Unknown rejected | Truth family-runs detected |
| --- | ---: | ---: | ---: | ---: | ---: |
| Activity family | 104/165 (63.03%) | 89/104 | 89/104 (85.58%) | 3/3 | 24/34 |
| TITAN hierarchy | 101/165 (61.21%) | 98/101 | 98/101 (97.03%) | 3/3 | 27/34 |
| Existing CNN raw | 134/165 (81.21%) | 133/134 | 133/137 (97.08%) | **0/3** | 28/34 |
| Existing CNN EMA | 130/165 (78.79%) | 129/130 | 129/132 (97.73%) | **1/3** | 27/34 |

Cycling: activity-family 9/17, TITAN 11/17, CNN raw 11/17, EMA 11/17
fully annotated cycling windows accepted correctly; other cycling windows
abstained. The CNN's known coverage is promising, but explicit unknown
rejection remains unsafe. **No promotion.** No accuracy claim for MG,
native iPhone, HYROX, elliptical or rowing from this dataset.

TITAN produced 117 predicted family-runs (78 entirely unscored); CNN raw
152 (117 entirely unscored), CNN EMA 78 (46 entirely unscored). These are not
necessarily false workout counts. All four arms had **zero** uncensored,
uniquely matched onset and offset observations after respecting missing
annotations and boundaries. Thus there is no valid physical transition
timing estimate in this data. Real causal transitions need independent
continuous annotations with observed edges.

Reproduction:
```sh
python -m tools.benchmark_titan_hybrid_cnn_shadow /path/to/MHEALTHDATASET --baseline-only
python -m tools.benchmark_titan_hybrid_cnn_shadow /path/to/MHEALTHDATASET --seed 20261223 --epochs 45
python -m unittest tests.test_titan_temporal_evidence tests.test_titan_neural_shadow tests.test_activity_episode_metrics tests.test_activity_mhealth_stream tests.test_lab_v2
```

## Roadmap: evidence gaps, not a replacement model

Existing TITAN orientation-aware prototypes, calibrated open-set gates,
continuous episode state machine and Stage E rep counting should not be
rebuilt. Earlier MM-Fit stream validation matched 17 of 47 true sets; GeoTec
produced 37 false sets over 223 wrist files. Prior isolated repetition
benchmarks do not establish end-to-end precision on continuous wrist usage.

- Prospective MG: independently annotate exercise identity, start/end,
  repetitions, transitions, rests and non-exercise movements. Keep same
  wearer/session disjoint, preserve gaps and orientation; use immutable
  paired inputs for current and shadow predictors. Report per-class
  precision/recall, coverage, explicit unknown false accepts, false sets per
  observed negative hour, correct exercise + rep MAE, and split/merge errors.
  No labels derived from STRAP or WHOOP predictions as ground truth.
- New hard-negative external candidate (not executed here): Gary Weiss
  (2019), [WISDM Smartphone and Smartwatch Activity and Biometrics Dataset](https://archive.ics.uci.edu/dataset/507/wisdm%2Bsmartphone%2Band%2Bsmartwatch%2Bactivity%2Band%2Bbiometrics%2Bdataset),
  [DOI: 10.24432/C5HK59](https://doi.org/10.24432/C5HK59), CC BY 4.0. It provides
  51 subjects' 20 Hz watch acceleration/gyro across daily activities.
  Eating, toothbrushing and folding are useful wrist-motion negatives, not
  MG sport labels; require timestamp/provenance validation and independent
  held-out subjects. Never infer a user's identity from those data.
- [OpenStrap Analytics](https://github.com/OpenStrap/analytics) describes
  deterministic pedometer/workout suggestions and is AGPL-3.0; no verified
  multi-sport neural benchmark or general repetition classifier was found in
  the inspected project description. [NOOP architecture](https://github.com/lionel-faber/noop/blob/main/docs/ARCHITECTURE.md)
  independently illustrates the typed sensor/local storage pipeline; that
  document is not evidence for superior sport-classification accuracy. Use
  their public ideas only, no source/model copying. Existing clean-room TITAN
  patent crosswalk (including US10912495B2) already covers staged triggers,
  orientation context and top-k; do not repeat or copy proprietary weights.

Native CI, physical MG and retained-history validation remain required before
any production-path change. Research-only outputs are not medical or WHOOP
ground truth.
