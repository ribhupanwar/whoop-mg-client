# Transition and ordinary-motion rejection on MHEALTH wrist streams — 2026-12-18

Research only. No production caller, no model weights shipped, no change to any
algorithm. The candidate gate in `tools/research_activity_mhealth_transition_rejection.py`
is inert (`CANDIDATE_ENABLED = False`) and nothing here is wired into STRAP.

This batch continues the existing causal stream benchmark
(`tools/benchmark_activity_mhealth_stream.py`) rather than adding a competing
one. The measured problem it targets is the one already on record: fixed 500-sample
windows over normal daily movement produce far more episodes than there are
labelled workouts.

## Protocol fixed before scoring

- Reuse the existing nine-subject MHEALTH wrist logs, 50 Hz, 500-sample (10 s)
  windows, fixed-clock windowing that never resets on label or null rows, and
  the existing k=1 neighbour family model with its training/calibration split
  (train 2,3,4,5; calibration 6,7; test 8,9,10).
- Four arms on the same windows and the same per-window decisions:
  - `b0` baseline: `episodes(minimum=1, bridge=0)` — the existing baseline arm.
  - `t1` temporal: `episodes(minimum=2, bridge=1)` — the existing temporal arm.
  - `c1` periodicity veto applied to `t1`: an accepted target window abstains
    when the normalised autocorrelation peak of the acceleration norm inside
    0.71–3.3 Hz falls below a training-only floor.
  - `c2` `c1` plus a motion floor that also abstains on near-still target windows.
- Every threshold is computed from **training subjects only** before any test
  subject is read. Periodicity floor = 0.10 quantile of training target windows
  (0.1728). Motion floor = 0.05 quantile (0.1017). No test label selects or tunes
  a threshold.
- Object-level scoring reuses the existing one-to-one IoU ≥ 0.5 matcher and
  exposure accounting, so unannotated predicted time stays unlabelled rather than
  being counted as a false workout.

## Actual pooled results (three held-out subjects, 16 labelled target episodes)

| Arm | Predicted episodes | Matched | Correct-labelled exposure (s) | Wrong-target exposure (s) | Unlabelled exposure (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| b0 baseline | 120 | 12 | 766.4 | 1.9 | 1,691.7 |
| t1 temporal | 40 | 12 | 796.8 | 0.0 | 1,263.2 |
| c1 periodicity veto | 34 | 10 | 676.4 | 0.0 | 1,073.6 |
| c2 veto + motion floor | 35 | 11 | 676.4 | 0.0 | 1,053.6 |

Reading: the temporal rule reduced emitted episodes from 120 to 40 while
retaining 12 of 16 same-family matches and reducing measured wrong-target
exposure from 1.9 s to 0.0 s. The periodicity veto removes a
further six episodes but **loses two matches**, so it is a recall regression and
does not qualify. The motion floor recovers one of those matches while cutting a
little more unlabelled exposure. None of the candidate arms improves on `t1`.

Unmatched emissions fell from 108 to 28. They are not verified false workouts:
the null label is not an annotated rest class, and the recordings come from a
controlled activity protocol rather than free-living conditions.

## What this does and does not establish

- Establishes: the existing causal temporal rule (`t1`) reduces emitted episodes
  without reducing matched target episodes on this cohort. The new periodicity
  veto reduced target recall.
- Does not establish: any free-living false-workout rate, any elliptical/rowing
  behaviour (MHEALTH has neither), any native MG accuracy, or any deployment
  readiness. This replay uses right-lower-arm (wrist) accelerometer and gyroscope
  columns 15–20 from [UCI MHEALTH](https://archive.ics.uci.edu/dataset/319/mhealth%2Bdataset),
  not a native WHOOP MG capture.

## Next targets (not started)

- A periodicity measure that separates ordinary walking from workout cadence
  without dropping genuine cycling/running windows.
- Evaluate the same arms on the recovered RecoFit and mmFit wrist streams once a
  pure-Python loader exists for them (currently no loader on main).
- Participant-independent elliptical/cycling/rowing discrimination remains
  bounded by the absent raw DSADS archive; only frozen feature manifests exist
  locally.

## Reproduce

```sh
python -m tools.research_activity_mhealth_transition_rejection /path/to/MHEALTHDATASET
python -m unittest tests.test_activity_mhealth_transition_rejection
```
