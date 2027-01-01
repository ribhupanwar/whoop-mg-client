# Independent DSADS cardio pilot — 2026-12-14

## Scope and provenance

This is a new exploratory subject-held-out public-data benchmark, not a
recovered WHOOP model, not actual MG classification and not production
auto-workout detection. REALDISP (UCI 305) and DSADS archive downloads
failed DNS in the local runtime. A public DSADS raw-text mirror was
accessible through GitHub instead:
https://github.com/quenchhe/daily-and-sports/tree/main/data

Original dataset: Daily and Sports Activities, Barshan and Altun (2010),
UCI Machine Learning Repository, DOI 10.24432/C5C59F, CC BY 4.0.
https://archive.ics.uci.edu/dataset/256/daily+and+sports+activities
The UCI specification establishes eight subjects, 19 activities,
25 Hz acquisition and 125-by-45 raw five-second segments.
A14 is cross trainer, A15 horizontal exercise bike, A16 vertical
exercise bike and A17 rowing. Select only right-arm acceleration
and angular velocity, zero-based columns 9 through 14 inclusive.
Retain source units, do not combine body locations or assume
compatibility with the MG decoder.

## Frozen pilot design

The source implementing the fixed split, extractor, and classifier
was committed before retrieving the pilot recordings:
75bbb8c91d93c7cddf24f262d96121842c198129.
Training subjects 1–4, calibration 5–6, test 7–8. Use s11 and s41
for each of A14–A17, yielding 32 training, 16 calibration and 16
target test segments. Map both bike postures to cycling, while
reporting each original activity separately. Additionally take s11
for A01 sitting, A09 walking, A12 running, A13 stepper, A18 jumping
and A19 basketball on each held-out subject: 12 non-target segments.
These six activity types are deliberately out of scope for this
three-target pilot, not established rest or no-workout labels.
No overlapping windows, stitched segments, subject crossover,
test-driven tuning or missing sample fabrication.

All 76 original mirror text files were fetched in bounded batches,
each checked for 125 rows, 45 columns and six finite selected values.
All 76 returned Git blob identities are distinct. Extracted public
features and the corresponding source path/blob identities are
retained in tools/activity_dsads_cardio_pilot_manifest.json,
blob cbb64df4d5ffb0f39c9031d29e14012c3d8f831b.
The manifest contains no raw sample rows, personal STRAP captures or
vendor weights. Original archive equivalence is not independently
verified beyond the mirror format and public dataset documentation.

Descriptor: a separate five-second research domain
dsads-right-arm-25hz-five-second-hybrid-v1. Concatenate 16 magnitude
features from overlap-weighted 25-to-10-Hz bin means and 16
native-rate directional features, with the fixed lag definitions in
the source. This is NOT the existing ten-second MG model contract.
Fit center and population SD (floor 1e-6) on training only. Fixed
equal-weight standardized squared-distance nearest exemplar across
the 32 features. Each class requires at least three correctly ranked
calibration windows; use nearest-rank 90th distance and 10th margin
percentiles, rejecting ties. The score is not a calibrated probability.
No hyperparameter selection on the held-out cohort.

## Actual replay

Independently executed JavaScript feature extraction on all 76 raw
source texts and the fixed nearest-exemplar evaluation on the
committed manifest. All three target classes qualified for calibration:
cycling 8/8, elliptical 4/4, rowing 4/4 correctly ranked.
The thresholds were not adjusted after evaluating the test subjects.

| Metric | Result |
| --- | ---: |
| Forced top-1 correct on target test windows | 15/16 (93.75%) |
| Target windows accepted | 10/16 (62.5%) |
| Correct accepted target windows | 9/16 (56.25%) |
| Accuracy conditional on acceptance | 9/10 (90%) |
| Non-target windows rejected | 12/12 |
| Incorrect accepted target labels | 1 |

| True target | N | Forced correct | Accepted | Correct accepted | Rejected |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cycling | 8 | 7 | 8 | 7 | 0 |
| Elliptical | 4 | 4 | 0 | 0 | 4 |
| Rowing | 4 | 4 | 2 | 2 | 2 |

Original A15 horizontal cycling: 4/4 correct accepted. A16 vertical
cycling: 3/4 correct accepted; one incorrectly predicted elliptical.
A14: all four rejected despite all four correct forced top labels.
A17: two correct accepted, two rejected. All two examples for each
of the six withheld activity types rejected.

Confusion (columns cycling / elliptical / rowing / unknown):
- Cycling: 7 / 1 / 0 / 0
- Elliptical: 0 / 0 / 0 / 4
- Rowing: 0 / 0 / 2 / 2
- Twelve non-target windows: 0 / 0 / 0 / 12

These are a small number of preselected labelled exercise segments,
only two held-out participants; they are not free-living false
workouts per day, classification accuracy on WHOOP MG, proof of
a generalized unknown rejection rate or live start/end timing.
The confidence gate is too restrictive for elliptical on this
cohort. Do not remove or retune it using these test results. Forced
accuracy must never be presented as deployed accuracy.

## Reproduce and validate

From the PR checkout:
    python -m tools.activity_dsads_cardio_pilot --manifest tools/activity_dsads_cardio_pilot_manifest.json

To independently re-extract original text files from a local
dataset root containing data/aXX/pX/sXX.txt:
    python -m tools.activity_dsads_cardio_pilot --root PATH

Four standalone synthetic Python tests passed locally (split, input
shape and selected-channel independence, invalid/incomplete
manifest, failed-calibration abstention). Exact tested initial
source/test Git blobs f11ca1453269ff9cdc0fde750c3623b83322ad45
and 506b61b7198edbfccaf922f9c29d3d8df7d30df7 match the pushed
files at those commits. A fifth test loads the complete frozen
manifest and requires reproduction of the real-data confusion
counts. Its full Python execution and repository CI are pending;
the actual real-data replay reported above was JavaScript, not
execution of the Python CLI or native iOS classifier.
No additional physical band capture was needed.

Next: acquire the full REALDISP or DSADS corpus, use development-only
calibration on more sessions and an independent held-out dataset
or new participants for a new performance gate. Evaluate separate
machine exercise and locomotion classes, placement effects, coverage,
false accepts, onset/end timing and actual labelled MG-domain data.
No production model or vendor weights installed. No BLE,
Sleep, Recovery, Strain, HRV, raw data or activity persistence
changes in this pilot.
