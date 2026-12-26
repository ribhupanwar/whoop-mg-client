# Research-only: Stress V2 minute/window attribution

Pinned baseline: `d32283104a2afe3cc273e3844c0543311fa85680`.
Nothing here is imported by the app. This replay tests a time-membership decision,
not stress estimation, baseline quality, device accuracy, or WHOOP's algorithm.

## Source finding

In `ios/Strap/Analysis/StressEngineV2.swift`, buildMinuteEvidence stores the start
of the minute (lines 535–551, 613–625). Quiet-reference window exclusion and the
three daily split filters classify that single timestamp (303–305, 323–333).
isInWindows uses inclusive endpoints (1049–1051). Thus, a one-second boundary
offset can reverse the category of all 59 observed seconds. This does **not**
prove the cause of a blank or disagreeing real-device stress screen.

## Contract and replay

One JSON object per line, one aligned minute, one device and **one already-qualified
evidence stream** at a time. Do not mix devices, historic HR, live RR and historic RR.
Supply integer UTC Unix seconds, not receipt counts, elapsed seconds or reconstructed
beat times. Windows are inclusive [start,end]; an explicit empty list means known
empty, null means missing metadata. The four mutually exclusive contexts are
outside (neither window), sleep only, workout only and overlap.

Example (synthetic):

```json
{"minute_start":120,"observation_unix":[121,123,123,159],"sleep_windows":[],"workout_windows":[[121,190]]}
```

Run `python tools/stress_observation_shadow.py < snapshot.jsonl`; keep any owner
data and outputs local. Baseline assigns the *same observation count* to the
minute-start context. Candidate classifies each unique observed second. Absent,
mixed, conflicting (overlap) and unknown-window contexts provide **no single
usable category**. Even homogeneous support describes observations only and is
not permission to update the quiet reference. No unobserved seconds are filled.

Synthetic controls (exact seconds relative to aligned minute start):

| Window | Observed | Minute-start / exact membership |
|---|---|---|
| Workout starts +1 | +1…+59 | workout 0 / 59 |
| Sleep ends +0 | +1…+59 | sleep 59 / 0 |
| Sleep covers +0…+59 | +0…+59 | sleep 60 / 60 |
| Sleep ends before +0 | +0…+59 | sleep 0 / 0 |

`python -m unittest tests.test_stress_observation_shadow` checks the reproductions,
inclusive boundary sweep, retransmissions, mixed/overlapping windows, sparse
and invalid inputs. `python -m tests.test_stress_observation_shadow --swift`
requires a Swift compiler and compares both standalone implementations over
identical vectors. Neither command replays the production iPhone app.

## Limits and decision

Do **not** prorate the minute stress score or alter calibration from this replay.
scoreMinute may use five minutes of historical HRV. Its measured duration is
capped by RR record seconds **and** summed RR time; these cannot be reconstructed
from this report. A uniformly labelled set of timestamps is not uniformly
labelled physiological support, nor does 'outside' mean 'quiet'. EMA and the
physiological day assignment are unchanged and untested here. Derived overlap
is a data conflict, not permission to assign a workout or sleep score.

Before proposing a production change: on-device, compare the exact selected
source timestamps, rolling support, score method, minute duration cap, window
provenance and outputs on independent retained boundary and non-boundary
intervals. Check sparse, missing and edited sessions separately. No thresholds,
scores, device history, APIs, storage or UI changes are authorized by this audit.
