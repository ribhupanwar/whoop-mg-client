# Offline PSG evaluation (research only)

This directory evaluates **already generated predictions** against a separate PSG
truth grid. It does not train models, run the Swift classifier, reconstruct missing
RR intervals, or claim that wearable signals from different vendors are equivalent.
The associated access/compatibility report is
[`docs/research/SLEEP_PSG_VALIDATION.md`](../../../docs/research/SLEEP_PSG_VALIDATION.md).

## Reproduce the public signal audit

From the repository root, using Python 3.11 or newer (standard library only):

```sh
python tools/research/psg_validation/audit_sleep_accel.py \
  --cache /tmp/strap-sleep-accel \
  --output /tmp/sleep_accel_coverage.json
python tools/research/psg_validation/inspect_motion_prefix.py \
  --subject 1066528 --output /tmp/sleep_accel_motion_prefix.json
python -m unittest tests.test_psg_evaluation -v
```

The audit downloads only public HR and PSG labels, records SHA-256 hashes, checks
them against the dataset's published checksum list, and measures **observed** HR
seconds. It does not interpolate to pass a coverage gate. Cache raw data outside
the repository. The motion check reads just 64 KiB and cannot establish full-night
missingness or sensor calibration. Checked-in JSON results are measurements made by
these scripts, not a PSG staging benchmark.

## Prepare subject-independent folds

```sh
python tools/research/psg_validation/prepare_sleep_accel.py \
  --cache /tmp/strap-sleep-accel --output-dir /tmp/strap-psg-folds \
  --folds 5 --seed 515 \
  --model-id REPLACE_WITH_IMMUTABLE_CODE_AND_OPTIONS_HASH \
  --preprocessing-id REPLACE_WITH_IMMUTABLE_ADAPTER_HASH
```

The generator splits **participants**, assigning each participant to test exactly
once. The following fold is validation; other folds are train. All nights of a
participant stay together. Freeze these files before model selection. A manifest is
a declaration, not proof that a training process followed it. Retain training logs
and code hashes. This evaluator checks declared disjointness and exact test-cohort
membership; it cannot detect undisclosed tuning.

For each method, use the same outer folds and PSG grid. Compare the original
published baseline, frozen STRAP V1, frozen V2, and one-factor shadow ablations.
A four-stage comparison requires a four-stage baseline: the Sleep-Accel paper's
three-stage model cannot supply Light/Deep F1 without a separately trained and
identified extension. Hyperparameters and adaptation of sensor channels belong
only in train/validation participants. Never fit against test labels or WHOOP
predictions.

## Input contract

`truth.csv` contains one complete 30-second epoch per row:

```csv
subject_id,night_id,epoch_start_s,truth,quiet,lights_off_s
example01,night1,0,wake,true,0
example01,night1,30,light,true,0
```

`predictions.csv` has a separate row grid:

```csv
subject_id,night_id,epoch_start_s,prediction
example01,night1,0,wake
example01,night1,30,unclassified
```

Canonical labels are `wake`, `light`, `deep`, `rem`, `unclassified`. Explicitly map
PSG N1+N2 to Light and N3 to Deep; unsupported/unscored truth remains unclassified.
The Sleep-Accel adapter also maps the author-defined N4/code `4` to Deep
([source enum](https://github.com/ojwalch/sleep_classifiers/blob/c357a9a26bdb26c3ca0c25fe3df374fdefe92564/source/sleep_stage.py));
356 such epochs occur in three public nights despite the dataset landing page
omitting this code. Its `-1` code is retained as
unclassified. No implicit DREAMT adapter is supplied because the restricted 2.2.0
files and their missing-value representation have not been inspected here.

`quiet` is an optional independently specified motion predicate (`true`, `false`,
or blank). Missing motion stays blank. Freeze the predicate using training data;
never define it from the stager's predicted label. PSG Wake plus this predicate is
a proxy for quiet Wake, not an independent annotation of subjective wakefulness.
`lights_off_s` is optional; without a verified reference, latency error is null.
If `duration_s` is included, it must be exactly 30. Partial epochs require a
separately specified overlap protocol and are rejected rather than rounded.

A split manifest contains:

```json
{
  "train_subjects": ["training01"],
  "validation_subjects": ["validation01"],
  "test_subjects": ["example01"],
  "frozen_model_id": "immutable code+model+options hash",
  "preprocessing_id": "immutable signal adapter hash"
}
```

```sh
python tools/research/psg_validation/evaluate.py \
  --truth /tmp/strap-psg-folds/fold_0/truth.csv \
  --predictions /path/to/fold_0_v1_predictions.csv \
  --split /tmp/strap-psg-folds/fold_0/split.json \
  --bootstrap 1000 --output /tmp/fold_0_v1_evaluation.json
```

Run the same command for each independently generated method prediction file, with
that method's frozen identifier. Missing prediction rows become unclassified, and
extra prediction epochs are rejected. Duplicate epochs, overlapping grids,
nonfinite timestamps and participant leakage are errors. Missing PSG labels are
reported and excluded from scoring; missing timeline intervals never receive a
stage duration.

## Metric definitions

- Confusion rows are PSG stages; columns are Wake, Light, Deep, REM, Unclassified.
- `classified_only` excludes abstentions and must be read with coverage.
  `abstention_inclusive` keeps them as false negatives for the true class and an
  extra prediction category for kappa. Missing prediction is never Wake.
- Macro-F1 averages the fixed four stages, assigning zero contribution to an
  undefined absent class. Individual undefined precision/recall/F1 values are null.
  Report support to interpret a participant with no REM or Deep.
- Sleep sensitivity is PSG sleep correctly labelled as any sleep stage; Wake
  sensitivity is PSG Wake correctly labelled Wake. Quiet Wake FNR and quiet Sleep
  Wake-FPR use classified epochs and expose each denominator and quiet coverage.
- Duration bias is predicted minus PSG minutes on the known PSG grid, separately
  by night and stage. Unclassified predicted minutes are reported separately.
- Onset is reported using both first sleep and ten contiguous non-Wake epochs
  (five minutes). Unknown epochs and gaps interrupt runs. Starting in sleep or
  missing evidence before onset censors onset error; it is not assigned zero.
  Latency error requires a supplied lights-off origin and uses the same epoch grid.
- Confidence intervals are deterministic 95% percentile bootstrap intervals for
  **equal-participant mean** metrics, preserving all of each participant's nights.
  These differ from pooled epoch metrics. One participant has no CI. Undefined
  metrics are omitted per draw with usable participant/draw counts reported.

Software tests use explicitly synthetic labels solely to verify metric arithmetic
and missing-data accounting. They are not physiological validation. The supplied
pipeline cannot establish full V1/V2 PSG accuracy until compatible, provenance-aware
signal adapters generate actual predictions.
