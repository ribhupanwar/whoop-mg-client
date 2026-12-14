# Causal confirmation of additional elliptical detections

The preceding pairwise gate retained both added cycling-to-elliptical
errors in the REALDISP self-placement replay. This study tests whether
requiring five seconds of preceding elliptical evidence filters new
elliptical accepts while preserving the V2 decisions.

## Protocol fixed before scoring

- Use seven adjacent pairs of unused five-second DSADS segments per
  participant and activity: 05–06, 15–16, 25–26, 30–31, 35–36,
  45–46 and 55–56. All 19 activities enter evaluation. Use the
  previous rotating subject-disjoint folds and six right-arm channels.
- Fit refit V2 and the previous additive elliptical rescue gate on
  the same training and calibration participants. Reuse their
  calibration rules. Compare V2, single-window rescue, and confirmed
  rescue. Confirmed rescue emits a new elliptical label only if the
  immediately preceding contiguous five-second window also emitted
  elliptical under single-window rescue (including a V2 elliptical
  label). A change in source session or a timing gap resets evidence.
  Preserve every V2 label, emit only at the current window and
  never backfill a prior one. No parameters are fitted for confirmation.
- Transfer using DSADS 1–6 for fitting and 7–8 for calibration.
  Re-evaluate the previously inspected REALDISP self-placement
  sessions, using all 17 logs and the same six lower-arm channels.
  In this round window construction is independent of activity
  annotations. Cut the continuous sample stream into non-overlapping
  blocks of 250 rows starting at the beginning of each 50 Hz
  contiguous run. Process all complete windows, including mixed and
  unlabelled ones. Use only homogeneous, nonzero labels when scoring.
  Neither inference nor its state resets use an activity label.
  Report omitted annotation windows and sessions without timing
  coverage. This is a retrospective dataset comparison. Its window
  boundaries and denominators differ from the previous replay.
- Report per-window correct counts, cycling-to-elliptical errors,
  non-target false accepts, and held-out coverage. Also report the
  number of detected homogeneous elliptical runs and first detection
  after their first complete window. This is a window-aligned
  lab measure, separate from free-living workout onset.
- A candidate must increase correct elliptical accepts over V2
  in both datasets without increasing wrong accepted target labels,
  cycling-to-elliptical, non-target false accepts, or DSADS
  stepper-to-elliptical. This would qualify only for further research.
