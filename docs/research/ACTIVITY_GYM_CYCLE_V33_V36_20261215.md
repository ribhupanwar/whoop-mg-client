# Activity Intelligence V33–V36 — cycle alignment, gated naming, set/rep composition and final lock

Research only, on PR #640. V1–V32 artifacts, existing production callers, set and repetition thresholds, BLE, sleep, recovery, strain, HRV and calorie algorithms remain unchanged.

## Implementation

- V33: bounded, label-blind periodicity search on the already observed contiguous uLift mean-10 accelerometer positions, rising mean crossings and a contiguous qualified cycle run. At least two complete cycles, at least 50% observed coverage, phase-resampled 16 points per axis, orientation/amplitude, cadence and cross-cycle variation produce 144 features. These are naming features, not a replacement counter; they are not MG timing or validated true-rep boundaries.
- V34: reuse V29 per-label distance/margin gate and pinned train/calibration participant split, including unmatched set negatives. Never override a V24 or frozen V31 accepted name. Verify exact V31 push-press gate before fitting. Require >=3 distinct training participants per candidate label and >=3 correct calibration rescues from >=2 people with zero extra wrong calibration names.
- V35: compose V24 completed set boundaries, V31 naming, V33 fallback and existing V24/V19 counter. Unknown names, censored sets and unsupported evidence cannot generate counts. No changes to native/live inference.
- V36: separate develop/lock/final commands. Lock requires >=3 correct additional development names across >=2 people, zero new wrong names/counts, unchanged accepted prior names/counts, set/rest boundaries and no regression in observed linked rep errors. Original held-out cannot add wrong names/counts. Lock binds clean source commit, Node version, all input Git blob hashes, exact reconstructed selection and report. Final is first lexicographic pinned session per ID 21–35 and requires exclusive pre-read receipt; no final annotations currently available for rep accuracy. This is a protocol, not proof of independent validation.

Code commits: b6f6ba05c8811f235006fd372e02b528a31616c5; 6688f9ba8b4f7f96f4819d5ccbfc0709d078e789.
Tests: f819bdfbb09e8384ca6000b4323139dbd7213f36; b6df1d16910ed3acc55b810b3d4cce2e29a69eeb.

## Verified actual calibration replay

15 pinned whole-session Git blob SHA-1 values reproduced from public uLift, 1,696,435 samples, 6,778 windows. Complete PR-added source patches reconstructed with exact hunk line counts; six independent pinned source blob hashes reproduced (decoder, V14, V15, V17, V29/V31, V33). Executed the actual source logic in isolated connector JS with Node-only CLI imports stubbed. V17 policy mix .25, enter/exit .8, on 2, off 3 and repeat15 name mode reproduced; exact V31 gate also reproduced by fitModels. No final subjects accessed.

V33 cycle descriptor retained 7/18 oracle training sets (3 squat, 1 push press, 3 military press distinct participants). 44/115 calibration predictions and 10/36 original-held-out predictions supplied qualified cycle descriptors. Push press lacked the minimum three training people; no per-class new gate qualified (k=null, gates={}).

| Cohort | Truth | Predicted | Matched | V31 correct/wrong | V33 correct/wrong | Added correct/wrong |
|---|---:|---:|---:|---:|---:|---:|
| Expanded calibration | 106 | 115 | 99 | 47/3 | 47/3 | 0/0 |
| Original held-out | 35 | 36 | 29 | 13/0 | 13/0 | 0/0 |

Calibration target correct names: squat 0/7, push press 3/7, military press 1/7, unchanged. Original held-out target correct names: squat 0/2, push press 0/4, military press 1/2, unchanged. Rejected candidate, not a claim of improvement or zero error rate. Preserve V31.

## Tests and limitations

7 synthetic V33 fixture groups passed in isolated JS assertion shim (label blindness, fixed features, gap/cross-block rejection, prior preservation, fail-closed gate). 4 V35/V36 groups passed with actual V24 decoder/counter source and pinned manifest (set/count/censor composition, cohort rejection, lock equality/refusal, final participant selection). Full Node CI remains separate. Actual development IDs 16–20 replay with linked repetition annotations was not completed in this turn because the connector execution tool-call limit prevented the combined replay; no new rep accuracy claim. No model lock written and final IDs 21–35 remain untouched. No physical MG labels verified.

## Reproduction (on pinned clean checkout with local uLift inputs)
```sh
node --test tests/activity_gym_cycle_names_v33.test.cjs tests/activity_gym_cycle_v36.test.cjs
node tools/benchmark_activity_gym_cycle_v36.cjs DATA_ROOT --develop
```
Only if the predeclared development gate passes, create an external lock with --lock LOCK.json and preserve its hash before any --final LOCK.json attempt. Current calibration candidate does not qualify, so do not unlock the final cohort.

Next V37: investigate alignment rejection reasons on training/calibration only; compare fixed phase anchoring to bounded variable-tempo and multi-axis consensus; avoid choosing the strongest harmonic incorrectly. Require training support and conservative class gate before V38 development replay. No production promotion until independent and physical paired MG validation.
