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
