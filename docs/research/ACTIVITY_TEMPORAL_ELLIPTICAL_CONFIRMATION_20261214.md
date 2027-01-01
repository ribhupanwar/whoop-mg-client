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

## Measured results

DSADS contributed 2,128 distinct windows across eight participants.
REALDISP contributed 10,451 complete windows from 15 of 17
self-placement logs. Of those windows, 8,292 were mixed or unlabelled
and flowed through inference without contributing truth labels to the
metrics. The scored 2,159 windows included 337 target windows from
13 participants. The repeated timestamps in subjects 6 and 13
prevented both logs from contributing complete windows.

| Dataset and policy | Correct elliptical | Correct targets | Wrong accepted targets | Cycling → elliptical | Non-target false accepts | Elliptical runs detected |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| DSADS refit V2 | 76/112 | 253/448 | 0 | 0 | 23/1,680 | 42/56 |
| DSADS rescue | 91/112 | 268/448 | 0 | 0 | 23/1,680 | 49/56 |
| DSADS confirmed rescue | 82/112 | 259/448 | 0 | 0 | 23/1,680 | 48/56 |
| REALDISP self refit V2 | 23/115 | 81/337 | 6 | 6 | 10/1,822 | 4/11 |
| REALDISP self rescue | 31/115 | 89/337 | 7 | 7 | 12/1,822 | 6/11 |
| REALDISP self confirmed rescue | 28/115 | 86/337 | 6 | 6 | 10/1,822 | 5/11 |

Confirmed rescue met the prespecified window criteria in both datasets.
In REALDISP it removed the one additional cycling-to-elliptical error
and two additional non-target accepts introduced by single-window
rescue, while retaining five of the eight extra correct elliptical
accepts. Six baseline cycling-to-elliptical errors remained. The two
DSADS stepper-to-elliptical errors were unchanged across all policies.
REALDISP counts apply to the new annotation-independent windows and do
not identify the exact two windows from the earlier replay.

The median first detection was five seconds from the start of the
first complete homogeneous elliptical window of a detected run for
each policy and dataset. This median conditions on detected runs and
does not count misses.
Among runs detected by both single-window and confirmed rescue, the
paired median delay was zero (48 DSADS runs and 5 REALDISP runs).
Confirmation missed one run on each dataset that single-window rescue
had detected. A new elliptical accept still needs adjacent evidence,
and a run that starts without V2 support can require ten seconds of
contiguous motion.

These public recordings qualify confirmed rescue for further research.
The REALDISP self-placement cohort was previously inspected, and
labelled WHOOP MG validation remains open. No app inference uses the
candidate.

## Reproduce

Use the original UCI archives and the SHA-256 digests listed in
[the cardio confusion benchmark](ACTIVITY_DSADS_CARDIO_CONFUSIONS_20261214.md).
The CLI emits JSON with pooled and per-subject confusion, run counts,
and paired first-detection delays.

```sh
python -m tools.activity_temporal_elliptical --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip
python -m unittest tests.test_activity_temporal_elliptical tests.test_activity_dsads_cardio_confusions
```
