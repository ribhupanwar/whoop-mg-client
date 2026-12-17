# Whole-set proposal learning — original continuous RecoFit

15 December 2026. [Previous combined CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49577440752) passed four tests and real replay. Exact V342 reproduction: calibration 19/152 correct, 28 wrong/unmatched; reused development 12/130 correct, 40 wrong/unmatched. Temporal arm 13/130 correct, 38 wrong/unmatched, no calibration gain. None of the 12 bounded fragment bridges or cycle fallback policies qualified. Retain V342 research reference.

## New method

- Generate duration-adaptive proposals from a shared, label-blind bank derived exclusively from training-set duration quantiles. Every interval is measured and lies within a single contiguous sensor run. No test annotations guide proposals.
- Train on proposal geometry, not isolated truth crops: at least .60 IoU plus observed annotation coverage for positives; explicit background, unsupported exercises, and partial/mixed fragments are negative classes. Unlabelled time is excluded from training.
- Pool the existing 96-dimensional motion-window descriptors across each candidate interval (mean, standard deviation and log duration: 193 dimensions). Deterministic participant/class cap and equal total weight; fixed RF configuration.
- Classify whole intervals, suppress overlapping proposals across labels, select confidence and margin policy using natural calibration visits only. A second strict arm requires three complete correct sets from two people per class, zero wrong/unscored outputs; filter only after NMS. No post-hoc test tuning.
- Reuse legacy and V360 cycle counters on inferred intervals, preserve existing count estimates, apply calibration gates. Compare against verified V342 aggregates with unchanged denominators, veto false names and wrong counts. Report geometry-only individual matchability at .50 IoU as a diagnostic upper bound, never as actual detection accuracy.
- Reuse the V336 51-person split with all 43 older participants excluded. The 10 previous test people are now reused development. No fresh participant, native MG or individual rep timing claim. No raw files, model weights or production edits.

Data Source: Microsoft Exercise Recognition from Wearable Sensors dataset, CDLA-Permissive-2.0, Morris et al., CHI 2014, DOI 10.1145/2556288.2557116. Actual new CI pending.
