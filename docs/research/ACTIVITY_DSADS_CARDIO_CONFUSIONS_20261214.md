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
