# PSG validation: verified access, signal compatibility, offline evaluation

Scope: classification audit at reference `c9ebda6626ad8a70894ae9a84acac088692b3539`.
Public-source inspection: 2026-12-07. This report contains **no STRAP PSG accuracy
result**. It distinguishes dataset documentation, actual downloaded signal
measurements, and an implemented evaluation pipeline.

## 1. Dataset facts and sources

### Sleep-Accel 1.0.0

[PhysioNet dataset, DOI 10.13026/hmhs-py35](https://physionet.org/content/sleep-accel/1.0.0/)
is open under Open Data Commons Attribution 1.0. There are 31 participants with
random numeric identifiers. Separate text files contain acceleration in g,
PPG-derived HR in BPM, steps, and PSG stage labels. Times are seconds relative to
PSG start. The release has no raw PPG, ECG, RR/IBI, or respiratory waveform channel.
Labels use 0=Wake, 1=N1, 2=N2, 3=N3, 5=REM. Subject exclusions and battery-limited
cropping are documented. The original work evaluated Sleep/Wake and Wake/NREM/REM;
its published baseline is not a four-stage Light/Deep comparator.

[Walch et al., 2019, DOI 10.1093/sleep/zsz180](https://pmc.ncbi.nlm.nih.gov/articles/PMC6930135/)
describes roughly 50 Hz acceleration, two early participants at 20 Hz, short
motion gaps, and HR every several seconds. Their HR preprocessing interpolates to
1 Hz; that interpolation does not create additional independent cardiac
observations. Their authors' implementation is
[ojwalch/sleep_classifiers](https://github.com/ojwalch/sleep_classifiers). A new
comparison must freeze an actual baseline revision and reproduce its subject
splits or retrain using the same new outer folds as STRAP. Published scores from
a different protocol must not be inserted into the new comparison table.

### DREAMT 2.2.0

[PhysioNet release, DOI 10.13026/3f7y-2d80](https://physionet.org/content/dreamt/2.2.0/)
requires a registered account and signed project DUA. This session has no authorized
file download; the page does not list a required training/credential course.
The release describes 100 participants. `data_64Hz` contains wearable channels;
`data_100Hz` additionally contains PSG, including ECG and respiratory signals.
Native E4 rates are BVP 64 Hz, ACC 32 Hz (1/64 g), HR 1 Hz, EDA/TEMP 4 Hz; derived
IBI is also available. Resampled rows must not be treated as independent beats.
Labels are W, N1, N2, N3, R, P and Missing, at 30 seconds. In the 100 Hz version,
P is relabelled W. The page reports two participants with 15-minute label gaps
and four with a single missing epoch. Version 2.2.0 corrects ACC/PSG misalignment.

The author publication
[Wang et al., PMLR 248 (2024)](https://proceedings.mlr.press/v248/wang24a.html)
links [DREAMT_FE](https://github.com/WillKeWang/DREAMT_FE), describing its CSV,
feature-extraction, data-splitting and model pipeline. This documents a reference
method, but does **not** establish exact restricted-release headers, subject IDs,
IBI event fidelity, imputation masks, or successful execution on 2.2.0. These remain
to be inspected after authorized access. No third-party mirror was used to bypass
the DUA.

## 2. Actual public-file inspection

The reproducible commands and input/output contracts are in
[`tools/research/psg_validation/README.md`](../../tools/research/psg_validation/README.md).
The audit downloads the public HR and label files; it keeps raw data outside git,
verifies published SHA-256 checksums, and stores only derived coverage statistics.
The 31 nights contain 27,211 label epochs and 180,960 HR samples inside the label
spans. All those HR samples are within 35–220 BPM; no affected below-floor night
was observed **in this Apple Watch dataset**. Observed-second HR coverage ranges
from 2.90% to 20.00% (median 19.22%). Zero of the 27,211 epochs contains at least
15 observed valid HR seconds. Native within-night median HR cadence is approximately
5 seconds in every participant. The complete HR files include 254,425 samples,
including pre-PSG observations; those extra samples are not counted as night coverage.

File names in the downloaded index identify all participants. HR files have two
comma-separated columns; label files have two whitespace-separated columns.
Actual labels also include **356 code-4 epochs across three participants** and
438 code-(-1) epochs. The landing-page legend omits both. The author
[source enum at c357a9a](https://github.com/ojwalch/sleep_classifiers/blob/c357a9a26bdb26c3ca0c25fe3df374fdefe92564/source/sleep_stage.py)
identifies 4 as N4 and -1 as unscored. The adapter therefore explicitly maps N3+N4
to Deep, retains unscored as unknown, and rejects unsupported/fractional codes.
This discrepancy was discovered by actually executing preparation against all
31 downloaded label files; no guessed label remapping was used.

The checked-in `sleep_accel_coverage.json` reports, by participant:

- Raw HR samples and HR-valid samples within the PSG label span.
- Unique observed seconds, observed-second coverage, and 30-second epochs with
  at least 15 observed valid seconds.
- HR below 35 or above 220 BPM; duplicate/nonincreasing timestamp differences;
  measured cadence and maximum interval; label counts and grid gaps.
- SHA-256 for every inspected HR and PSG label file.

The motion-prefix report inspects just the first 65,536 bytes for subject 1066528:
1,426 complete rows, four columns, median interval 0.01999999 seconds (approximately
50 Hz). The prefix begins before PSG start and includes a long gap. This is a
file-format/cadence check, not full-night motion coverage or WHOOP gravity data.

### Compatibility conclusion

The current Swift stager expects actual observed HR seconds and requires at least
50% coverage within an epoch. Sparse Apple Watch HR cannot be transformed into
fully observed 1 Hz STRAP HR by interpolation. The script measures this incompatibility
without running the classifier and without presenting a rejected epoch as a
misclassified PSG stage.

Raw acceleration is not the same quantity as STRAP's device-provided gravity or
dynamic-acceleration channel. A low-pass gravity approximation would be a separately
versioned experimental adapter with its own assumptions. Do not assign synthetic
zero dynamic motion, wrist state, wear state, RR or respiratory regularity to
missing channels. Sleep-Accel can support limited HR/motion research, but it cannot
validate RR artifact handling, RMSSD, RSA, packet timestamp anchors or full-feature
V2 through its absent channels.

DREAMT is potentially richer, but its ECG-derived intervals and E4 IBI are distinct
measurement paths. Resampling an IBI value at 64/100 Hz does not produce 64/100
cardiac events. Recover actual beat event times and quality masks from verified
release semantics before evaluating STRAP cardiac features. Keep PSG ECG and
respiratory channels as reference/validation channels unless the intended wearable
input model explicitly requires them; feeding PSG-only signals into a purported
wearable comparison changes the task. Exclude preparation intervals using a
verified mask, particularly where P has been collapsed into W.

## 3. Frozen evaluation protocol

1. Hash the dataset, native source revision, options, adapter and baseline model.
   Export participant IDs before looking at test labels. Use deterministic outer
   participant folds; all nights of one person remain in one fold. The supplied
   generator assigns each participant to test once and creates disjoint train,
   validation and test sets. Keep preprocessing and weight selection in train/
   validation participants. Chronological personalization must exclude the target
   night and future nights.
2. Align on full PSG 30-second epochs. N1+N2 maps to Light; N3 maps to Deep
   (plus author-defined N4 in Sleep-Accel).
   Unscored intervals remain unknown. Inspect timestamp origins and version-specific
   alignment errors. Do not round partial epochs into whole labelled epochs.
3. Freeze a channel-compatibility mask. Run unchanged V1, V2, the dataset baseline,
   and each single-feature shadow variant on the same cohort and grid. Preserve
   the original labels/predictions as separate files. Keep all missing predictions
   visible as unclassified, and compare matched coverage in addition to overall
   coverage.
4. Report per-stage precision/recall/F1, fixed-four-stage macro F1, kappa and
   confusion matrix, both classified-only and with abstentions penalized. Include
   class supports. Report Sleep and Wake sensitivities, separately defined quiet
   Wake FNR and quiet Sleep Wake-FPR, with denominators and missing-motion coverage.
5. Report stage duration biases per night; first-sleep and five-minute sustained
   onset differences; latency only with a verified lights-off time. Unknown epochs
   and gaps interrupt sustained runs. Censored onset is missing, not zero error.
6. Resample complete participants for confidence intervals, retaining every night
   for that participant. The pipeline reports equal-participant mean CIs separately
   from pooled epoch summaries. Aggregate outer-fold predictions once per held-out
   participant before the final bootstrap. Do not average repeated appearances of
   the same participant as independent observations.
7. Prespecify subgroup and failure analyses (OSA, missingness, HR range, motion
   quality) before inspecting outcomes. Interpret device/domain shift separately
   from algorithm effects. Consumer wearable agreement is not PSG accuracy.

## 4. Implemented pipeline and exact limits

Implemented: source audit, raw-label adapter, deterministic participant folds,
separate ground-truth/prediction alignment, declared leakage checks, metrics,
missing-data/duration/onset accounting, provenance hashes and participant CIs.
Synthetic software tests verify those mechanics. No tuning or model fitting occurs
inside the evaluator. It cannot certify that external training obeyed a manifest;
training logs remain required. The independent quiet-motion predicate is optional,
and unavailable quiet-specific metrics remain null.

**Not completed:** a validated vendor-signal adapter, native V1/V2 inference on
these PSG participants, four-stage baseline retraining, or physiological feature
ablations against PSG. These are blocked by Sleep-Accel signal compatibility and
DREAMT authorized data access/inspection, not by a claim that accelerometer-only
PSG staging is sufficient. No hardware or PSG accuracy improvement is claimed.

## Evidence classification

| Statement | Evidence level | Established here? |
|---|---|---|
| Public Sleep-Accel formats and measured HR cadence/coverage | Direct public-file observation | Yes, recorded outputs |
| DREAMT documented access/channels | Source fact from dataset owner | Yes, documentation only |
| DREAMT actual 2.2.0 contents/missing masks | Unverified until authorized file inspection | No |
| Evaluation arithmetic and leakage/missing-grid safeguards | Reproducible synthetic software tests | Yes |
| STRAP stage accuracy or candidate improvement | Subject-independent PSG validation | No |
| WHOOP raw sensor behavior | Hardware-dependent | No |
