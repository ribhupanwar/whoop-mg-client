# Respiratory coverage at low heart rate (research note)

Status: research and regression fixtures only. No production behavior is changed. **No hardware replay or accuracy result is reported here.** Retained-capture replay is being run independently on the private archive and is not duplicated by this branch.

## Suspected defect (static source reading)
`Respiration.beatSegments` ends the R-R segment at any one-second record with no valid R-R. Under the assumption that each R-R value is reported in the second of its closing beat, the empty-second fraction below 60 bpm is approximately `1 - HR/60` (about 33% at 40, 25% at 45, 20% at 48, 17% at 50, 8% at 55). `Respiration.estimate` then needs 150 s of unbroken beat time, so low-HR nights can return "no usable RSA peak train".

Production also treats a *missing record* more leniently than an *observed empty record*: a lost record is bridged when the wall-clock gap minus the previous beat span is within 3 s, while a present record with zero beats always ends the segment.

## Candidate (shadow only)
`ios/Strap/Analysis/RespirationEmptySecondCandidate.swift` has no call site. It keeps every production downstream gate and changes only segmentation:

| Cause | Production | Candidate |
|---|---|---|
| Observed empty second (record present, worn, valid HR/motion/padding, zero R-R) | ends segment | tolerated if `emptyRun < firstRR/1000` |
| Empty run too long for the next R-R | ends segment | ends segment |
| Missing record | bridged up to about 3 s | ends segment |
| Conflicting replay of one second | keeps preferred record | ends segment |
| Off-wrist or no HR | ends segment | ends segment |
| Missing or excessive motion | ends segment | ends segment |
| Invalid R-R value | filtered or ends segment | ends segment |
| Invalid padding | beats kept | ends segment |

Consistency rule: beats ending at `e0` (second `u0`) and `e1` (second `u1`) imply `u1 - u0 - 1 < e1 - e0`, which equals the next R-R. Cumulative R-R time is unaffected by tolerated empties because the time axis is built from R-R, not wall clock.

## Known limitations
- `V18Decoder` drops out-of-range R-R values and does not retain the declared beat count, so a record whose declared beats were all invalid is indistinguishable from a true empty second once decoded. Fixtures therefore construct those cases directly.
- Beat-to-second assignment is assumed, not verified on hardware.
- Synthetic fixtures use one deterministic sinusoidal modulation (amplitude 60 ms) with optional harmonics. They do not cover real RSA variability, ectopy or aliasing of respiration above the beat-rate Nyquist limit.
- Hypothesis, untested: the spectral SNR gate (best bin over mean power >= 2) may admit noise-only windows; consensus is the only other protection.

## Promotion gate
Production promotion stays blocked until independent retained-hardware replay shows improved coverage without unacceptable accuracy regression, under `docs/ALGORITHM_FREEZE.md`.
