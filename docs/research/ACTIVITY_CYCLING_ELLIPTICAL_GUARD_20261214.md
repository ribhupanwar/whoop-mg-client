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

## Fresh evaluation

DSADS supplied 1,824 distinct five-second windows from eight subjects.
REALDISP supplied 1,949 windows from three independent transfer subjects
across 11 scored sessions. The subject 15 mutual4 log had 93,776 rows
with identical zero timestamps and yielded no eligible windows.

| Dataset and policy | Correct elliptical | Correct targets | Wrong accepted target labels | Cycling → elliptical | Non-target false accepts | Stepper → elliptical |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| DSADS refit V2 | 67/96 | 196/384 | 1 | 0/192 | 11/1,440 | 1/96 |
| DSADS replacement | 64/96 | 193/384 | 1 | 0/192 | 9/1,440 | 0/96 |
| DSADS with cycling veto | 64/96 | 193/384 | 1 | 0/192 | 9/1,440 | 0/96 |
| REALDISP mutual refit V2 | 43/145 | 86/372 | 1 | 0/151 | 10/1,577 | — |
| REALDISP mutual replacement | 39/145 | 82/372 | 1 | 0/151 | 10/1,577 | — |
| REALDISP mutual with cycling veto | 39/145 | 82/372 | 1 | 0/151 | 10/1,577 | — |

On both datasets, the veto made zero changes to the replacement
decisions. Cycling-to-elliptical did not occur in either comparator,
so the fresh evaluation provides no evidence that the veto corrects
that error. Each dataset retained one cycling-to-rowing error under
all policies. The replacement and veto policies both fell short of
the required elliptical coverage gain.

The review was reached by one fresh DSADS window and 23 fresh REALDISP
windows. The pairwise ranker allowed all 24.

## Retrospective check on the previous self-placement errors

After the fresh evaluation, apply the fixed veto to the previously
inspected [REALDISP self-placement replay](ACTIVITY_ELLIPTICAL_GATE_20261214.md),
using that round's original DSADS segment selection and participant
splits. The previously recorded baseline and replacement confusion
tables reproduce exactly. Of 11 replacement elliptical predictions
that V2 would have rejected, the veto retained all 11, including both
extra cycling-to-elliptical errors. Cycling-to-elliptical therefore
remained 7/157 versus 5/157 for refit V2, with 35/117 correct elliptical
accepts versus 27/117. This audit confirms that the tested veto does
not address the previously observed failure. Keep the work offline.

## Reproduce

Use the official UCI archives and SHA-256 digests recorded in
[the cardio confusion benchmark](ACTIVITY_DSADS_CARDIO_CONFUSIONS_20261214.md).
The tool produces pooled and per-participant confusion as well as
per-session confusion on the induced-displacement replay.

```sh
python -m tools.activity_cycling_elliptical_guard --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip
python -m tools.activity_cycling_elliptical_guard --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip --audit-self
python -m unittest tests.test_activity_cycling_elliptical_guard
```
