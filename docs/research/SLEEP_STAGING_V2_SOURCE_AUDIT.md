# Sleep Staging V2 — source audit of SleepStager.swift (Phase A)

Audited: `ios/Strap/Analysis/SleepStager.swift` at main `9e73b9d47397b28fde603f4706e5756db01e6c5b` (2026-12-07).
Evidence labels: VERIFIED IN SOURCE (read from code), ARITHMETIC (derived from constants in code, no run), RESEARCH HYPOTHESIS (not shown to cause the Dec 7 gap).
Nothing here was executed or compiled. No real-night data was available to this session. The Dec 7 figures are agreement with a consumer wearable, not PSG accuracy.

## Structure (VERIFIED IN SOURCE)
- Epoch = 30 s on an absolute grid (`epochS = 30`), boundary epochs clipped.
- Per-epoch features: mean HR, 5-min HR SD (`hrVar`, +-150 s), 11-min HR SD (`hrFlat11`, -330/+360 s), movement fraction from gravity-vector jerk, dynamic-accel fraction, `respReg` (RSA peakedness 0.15-0.40 Hz of a 4 Hz resampled tachogram), clock fraction.
- Emission scores are per-night z-scores; Viterbi over 4 states with a hand-set transition matrix.
- Existing opt-in `shadowV16` path already exists (docs/research/SLEEP_AI_MAX_PHASE1.md, Dec 4): shorter state-3 run, attenuated quiet-wake, Hann RSA. V2 must not duplicate or silently supersede it; compare against it.
- Existing `decisionSink` / `StageDecisionEvidence` exists but is thin: window times, local winner before/after guard, sequence winner, final stage, deep/REM emission, two latency penalties, resp-present flag. It lacks HR/HRV/flatness/motion features, Light/Wake scores, prior terms, missing-feature flags, confidence.

## Findings 1-8 from the earlier audit

1. Deep has no HR-level term: CONFIRMED. Deep = -1.1*zVar - 0.5*zMove - gate + log(0.15) (+ cycle prior, + 0.6*zResp). `localHRZ` appears only in REM (+0.4) and Wake (+0.4 via awakeCardiac). Whether adding it helps is a RESEARCH HYPOTHESIS.
2. Flatness gate: CONFIRMED. `gate = 5.0 * max(0, percentileRank(hrFlat11) - 0.25)`: 0 at <=25th pct, 1.25 at 50th, 2.5 at 75th, 3.75 at 100th. It is rank-based within the night, so a night that is uniformly flat still penalizes its upper three quarters. ARITHMETIC.
3. Deep prior handicap: CONFIRMED. log(0.15) - log(0.50) = -1.204 versus Light, and Light has no evidence terms (residual class). Cycle bonus `1.2*max(0, 1 - clock/0.55)` is 0 after 55% of the window (clock is the fraction of the staged window). Additionally `deepGuard` subtracts up to 3.0 decaying linearly over 20 min after the session onset. Net Deep-minus-Light prior: about -0.66 at clock 0.30, -1.20 after clock 0.55.
4. Transitions: CONFIRMED (Deep->Deep 0.86, Light->Deep 0.06, Light->Light 0.85, Deep->Light 0.126). Implied mean Deep dwell = 1/(1-0.86) = 7.1 epochs = 3.6 min. ARITHMETIC: a Light->Deep->Light excursion costs about ln(0.06/0.85) + ln(0.126/0.85) = -2.65 - 1.91 = -4.56 nats before emissions, so a Deep run needs cumulative emission margin above that. At +0.7 nat/epoch break-even is about 7 epochs (3.3 min); at +0.3 about 15 epochs (7.6 min). Short genuine Deep bouts are therefore at a structural disadvantage; whether raising Deep transitions helps is untested.
5. Late-night REM prior: CONFIRMED but modest. REM prior = 0.60*clock - remGuard (guard up to 3.0 over 60 min after onset). Max clock contribution is 0.6 nat, comparable to a 1 SD change in zVar (0.6). Not shown to dominate.
6. State-3 / forced wake: CONFIRMED WITH CORRECTION. A state-3 epoch needs >=80% of seconds with sleepState 3; a run of >=10 epochs (5 min; 4 epochs in shadowV16) is required; the override then labels Wake only epochs inside the run that are individually active (dynamic motion >=0.25, or moveFrac >=0.20, or jerkMax > 55x scale). Quiet epochs in the run are left to the model. Separately, ALL epochs before the session's sustained onset are forced Wake (`onsetMinutes`), counting toward Awake.
7. Missing-feature handling: CONFIRMED WITH CORRECTION. `percentileRank` returns 0.5 for a missing `hrFlat11`, which is not neutral: it yields a Deep penalty of 1.25. Missing `hrVar`/`moveFrac` z-score to 0 (neutral). Missing `respReg` adds no term. Epochs with HR coverage <50% get no label and are not reported anywhere: `SleepStaging` has no unclassified field.
8. RR features: CONFIRMED. RMSSD, SDNN, NN count and RR artifact fraction are not used. The only RR-derived feature is RSA peakedness `respReg`, with sign +0.6 for Deep and -0.6 for REM, z-scored over the night.

## Additional observations (VERIFIED IN SOURCE)
- z-scores for `hrVar`, `moveFrac`, `respReg` use the night's own mean/SD including wake epochs, so the Deep-vs-Light margin depends on how much wake or restless sleep is in the night.
- `hrVar`/`hrFlat11` use integer-bpm 1 Hz samples; low-variance nights quantize to few distinct values.
- Duration conservation cannot be asserted from the output: deep+light+rem+wake equals labelled-epoch minutes only; unlabelled time is not exposed. Display rounding is separate (not audited yet).
- Dec 7 Awake of 34 min includes pre-onset forced-Wake epochs plus Wake labels; the split is unknown without the decision trace.

## What this does NOT establish
None of the above has been shown to cause the 50-minute Deep gap on Dec 7. Candidate causes need the epoch trace for that night, which this session did not have. The Deep deficit and the Light/REM surpluses are consistent with the Deep handicap, but also with sleep-onset timing, feature quantization, or real differences between the two products.

## Not yet done (see handoff)
External literature/repo review, V2 code, replay harness, tests, CI. No external source has been consulted in this session, so no citations are made here.
