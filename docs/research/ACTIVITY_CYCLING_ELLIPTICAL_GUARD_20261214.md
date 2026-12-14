# Cycling veto for new elliptical accepts

The previous elliptical-only gate gained coverage on DSADS and REALDISP
self-placement but added two cycling-to-elliptical errors on REALDISP.
This experiment tests an independent pairwise ranker on the additional
elliptical accepts produced by the previous replacement policy.

## Protocol fixed before scoring

- Use fresh DSADS segment IDs 03, 08, 13, 18, 23, 28, 33, 38,
  43, 48, 53 and 58 for all 19 activities and eight participants.
  Reuse the rotating five-train, two-calibration, one-test split and
  the same right-arm feature extraction. Refit V2 and the previous
  replacement policy on matched training and calibration windows.
- Fit a pairwise classifier on DSADS training subjects only, using
  the 16 native-rate features (last half of the descriptor). Fit
  pooled normalization on elliptical and cycling training windows.
  Use the mean distance to the five nearest exemplars within each
  original machine group. Use the closer of the two cycling groups
  for its score. Require elliptical distance to be strictly smaller
  than cycling distance. These choices are fixed, with no extra
  calibration or test-fit step for the pairwise classifier.
- Apply the veto only when refit V2 abstains and replacement emits
  elliptical. Keep that decision if the pairwise classifier favors
  elliptical and abstain otherwise. Preserve the previous
  replacement decision in every other case. Include the refit V2
  and unvetoed replacement comparisons on each test dataset.
- Evaluate transfer with DSADS 1–6 for training and 7–8 for
  calibration, then score all archived induced-displacement sessions
  in REALDISP (subjects 2, 5 and 15, each with mutual4/5/6/7).
  Use the same right-lower-arm window and timestamp rules. These
  sessions were excluded from the earlier REALDISP comparisons.
  The three people appeared in those comparisons and are independent
  of the DSADS fit. Retain coverage by subject and session. Keep any
  log without eligible windows visible in the report.
- Advance only if correct elliptical accepts increase over refit V2
  in both datasets without increasing wrong accepted target labels,
  cycling-to-elliptical, non-target false accepts, or DSADS
  stepper-to-elliptical. A pass would qualify for further public-data
  research. Labelled MG validation remains a separate requirement.
