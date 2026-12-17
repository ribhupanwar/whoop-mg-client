# DSADS cardio confusion benchmark

This offline study tests whether explicit stepper examples and separate
horizontal and vertical bike exemplars improve the V2 operating point.
The source is the official [UCI DSADS archive](https://archive.ics.uci.edu/dataset/256/daily+and+sports+activities)
(Barshan and Altun, DOI 10.24432/C5C59F, CC BY 4.0).

## Protocol fixed before scoring

- Use segments 02, 07, 12, 17, 22, 27, 32, 37, 42, 47, 52 and 57 from
  all 19 activities and 8 participants. These segment IDs are disjoint
  from both earlier pilots. Reuse the original 32 features from only
  the right-arm accelerometer and gyroscope. Each window is five seconds.
- Test each participant once, calibrate on the next two participant
  IDs (wrapping at 8), and train on the remaining five. Each fold uses
  240 target training windows, 96 target and 360 non-target calibration
  windows, and 48 target and 180 non-target test windows.
- Refit the V2 algorithm on these same folds as the comparison. Test a
  stepper negative class, separate bike exemplar pools, and both
  changes together. Fit normalization on target training rows only for
  all variants. The bike variant uses the minimum of two subtype
  scores as the single cycling score. In stepper variants, stepper
  can win or reduce the top target's margin, and can never be emitted.
- For each variant, use the V2 selection rule. Try k=1, 3 and 5
  nearest exemplars per pool. Fit maximum-distance and minimum-margin
  limits per class on the two calibration participants. Maximize
  correct acceptance subject to zero wrong target labels and zero
  non-target accepts in calibration. Require three correctly ranked
  calibration windows per class. Break gate ties by smaller distance
  and larger margin. Select k by macro correct acceptance recall on
  calibration, breaking ties toward smaller k.
- Report all variants, eight held-out participants, pooled confusion,
  target coverage, and non-target rejection. An advancement candidate
  must have higher correct target acceptance, no more wrong accepted
  target labels or non-target accepts, and no increase in either
  stepper-to-elliptical or cycling-to-rowing versus refit V2.

All eight people appeared in the original DSADS corpus. The split
measures generalization across participants within this dataset.
Independent participants, MG placement and free-living performance
require additional validation.

## Independent REALDISP transfer protocol

The official [REALDISP dataset](https://archive.ics.uci.edu/dataset/305/realdisp+activity+recognition+dataset)
(Banos et al., DOI 10.24432/C5GP6D) supplies independent participants
and all three target activities. Use all 17 ideal-placement logs.
The dataset manual specifies 120 tabular columns, 50 Hz, seconds plus
microseconds, right lower arm first, and accelerometer then gyroscope.
Use those six channels in source units. For each uninterrupted run
of one activity, use consecutive non-overlapping 250-sample windows
with a 20,000 µs sample interval. Drop incomplete windows and
reset on label transitions or timestamp discontinuities. Average
adjacent pairs onto 25 Hz before the shared descriptor. Label 0 has
no annotation and is excluded. Map labels 31, 32, 33 to rowing,
elliptical and cycling, respectively. Labels 1–30 are non-targets.
REALDISP has no stepper class and does not split the cycling posture.

For each of the four predefined variants, train on DSADS participants
1–6 and calibrate on DSADS participants 7–8, using the same fresh
segments and calibration rules. Evaluate the frozen fit on every
eligible REALDISP window, with no REALDISP adaptation or selection.
Report pooled and per-participant results. This is a transfer test
between lab datasets and sensor setups, with MG validation separate.

## Measured results

### DSADS subject-held-out replay

The official archive yielded all 1,824 distinct windows (384 targets
and 1,440 negatives). Each window was scored once in a held-out fold.
Cycling includes 96 windows per bike posture. Elliptical, rowing and
stepper each contribute 96 windows. Both earlier pilots were also
reproduced from the official archive. All 188 raw Git blob hashes and
32-feature vectors matched the mirror manifests within floating-point
tolerance, and the V1 and V2 held-out confusion counts reproduced.

| Variant | Correct targets / 384 | Cycling / 192 | Elliptical / 96 | Rowing / 96 | Non-target false accepts / 1,440 | Stepper → elliptical / 96 | Cycling → rowing / 192 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| V2 refit | 245 (63.80%) | 120 | 65 | 60 | 21 | 1 | 0 |
| Stepper | 251 (65.36%) | 115 | 72 | 64 | 31 | 0 | 0 |
| Bike subtypes | 245 (63.80%) | 113 | 71 | 61 | 24 | 1 | 0 |
| Stepper and bike subtypes | 247 (64.32%) | 115 | 72 | 60 | 31 | 0 | 0 |

All four variants had zero wrong accepted target labels. The V2
cycling-to-rowing error from the earlier small split did not recur here
even in the refit baseline, so this replay cannot attribute a cycling
fix to either intervention. No variant met the prespecified DSADS
advancement rule.

### REALDISP transfer to independent participants

All 17 ideal-placement logs contributed windows. Sixteen participants
contributed at least one eligible target window. The pool contains
2,570 windows, including 427 targets and 2,143 labelled non-targets.
The three target denominators reflect available complete windows
under the fixed timestamp and label rules.

| Variant | Correct targets / 427 | Cycling / 163 | Elliptical / 156 | Rowing / 108 | Non-target false accepts / 2,143 | Wrong accepted targets | Cycling → rowing |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| V2 refit | 142 (33.26%) | 39 | 65 | 38 | 7 | 1 | 1 |
| Stepper | 161 (37.70%) | 35 | 93 | 33 | 5 | 0 | 0 |
| Bike subtypes | 142 (33.26%) | 39 | 65 | 38 | 7 | 1 | 1 |
| Stepper and bike subtypes | 169 (39.58%) | 31 | 104 | 34 | 4 | 0 | 0 |

The combined variant gained 39 accepted elliptical windows and lost
eight cycling and four rowing windows compared with refit V2. Across
all accepted predictions, including non-target false accepts, it
scored 169/173 (97.69%) versus 142/150 (94.67%). Its target top-1
count fell from 411/427 to 362/427 before the gate, while correct
acceptance increased after gating. These are window counts from
correlated lab recordings. Overall target acceptance remains low and
the DSADS negative regression prevents advancing a classifier from this
round. Neither dataset provides labelled WHOOP MG validation.

## Reproduction

Run from the repository root with Python 3.11 or later. Both tools
consume the original ZIPs directly and emit JSON with pooled and
subject-level confusion. No dataset is downloaded by the tests.

```sh
python -m tools.activity_dsads_cardio_confusions --archive /path/to/dsads.zip
python -m tools.activity_realdisp_cardio_transfer --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip
python -m unittest tests.test_activity_dsads_cardio_confusions tests.test_activity_dsads_cardio_pilot
node --test tests/activity_*.test.cjs
```

Archive SHA-256 digests

- DSADS: `f42ad7744ecf14151c9fa3a86dfb5b24de9d7cb7ffe956ef5de242983459c77e`
- REALDISP: `41a8f5ee472058f8a469de53e8307e21ae92eda7604a1b04b3fc085a59ba5530`
