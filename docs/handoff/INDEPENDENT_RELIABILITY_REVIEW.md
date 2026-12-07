# Classification-to-reliability evidence handoff

Review date: 2026-12-07. Classification snapshot: `87dae547c78f28668c7702e56892540724a6d6bd`
plus the candidate changes identified by the source hashes in the test manifests.
All relative evidence paths below refer to the classification checkout at
`/workspace/scratch/cbff655a086e/strap`.
Independent reliability worktree: `/workspace/scratch/cbff655a086e/strap-reliability`,
branch `fix/sleep-recording-reliability`, based on
`8d226f5c7a53ac6d262edb821a5755a4a39b8e09` when inspected.

## Ownership and integration

The independent reliability worker owns applying detector/session/UI/vital
availability fixes. Classification PR #516 retains only a research handoff for
these broader changes. The shared candidate patch, three XCTest files, isolated
reproduction runner and manifest live in `tools/research/reliability_handoff/`.
The patch is `candidate.patch`; the runner is `run_candidate.py`; test copies
are in `tests/`. Reproduce with `SWIFTC=/absolute/path/swiftc python
tools/research/reliability_handoff/run_candidate.py --output /tmp/strap-reliability-candidate-results`.
They must not be mistaken for deployed production changes. No cache-version
change is proposed or applied by this classification-side handoff.

The existing `INDEPENDENT_RELIABILITY_COORDINATION.md` was read and preserved.
No external production file, test or safeguard was edited by this review.

## Evidence and implementation mapping

| Concern | Isolated classification candidate | Regression/evidence | External tree comparison |
|---|---|---|---|
| First 45–59 minute nocturnal fragment discarded before downstream merge | `SleepDetect.detect`, pre-split admission: use existing 45-minute allowance only when the full run starts at or after 20:00 or before 08:00 and caller minimum is at least one hour | `SleepNocturnalFragmentAdmissionTests.swift`, 9 native Linux XCTest tests pass. Includes isolated/under-45/daytime, missing/off-wrist/active/partial interruption controls. Existing detector suites also rerun; see manifests/logs below | External also admits 45-minute candidates, without the initial time-of-day restriction. Downstream eligibility and final minimum still apply. Do not apply both patches or assume the two admission paths are identical without their boundary tests |
| Exact-night measurements hidden after timezone change | `DailyAnalysis.recoveryDay` filters exact physical bounds, prefers recorded date, falls back to caller date. `HealthMonitor.make` shares lookup, uses selected row's date for baseline, excludes aliases of current interval | `HealthMonitorSessionTimezoneTests.swift`, 6 integration test methods; source-exact native subset 6/13 before versus 13/13 candidate. Fixture-only dependencies; not full app/XCTest | External has equivalent recorded/fallback exact-bounds logic and current-alias exclusion. It independently implements lookup in HealthMonitor. Its baseline cutoff remains recorded key even if caller-key row is selected, and chooses `first` while DailyAnalysis chooses `last` for duplicate exact rows. These are unresolved semantic differences, not demonstrated deployed failures |
| Long flat RR wrongly described as a short recording | `Respiration.estimate`, reason-only branch distinguishes attempted eligible windows, actually short wall-clock span, and adequate wall-clock span with insufficient cumulative beat duration | `RespirationUnavailableReasonTests.swift`, 5 native Linux XCTest tests pass. Supported modulated 15 rpm signal retains its original rate and window count | External fixes the long-flat text and persists/displays the reason. Its first inspected reason branch used wall-clock span alone; the 150×800 ms regression below exposes that missing eligibility distinction |

Source locations before application are `SleepDetect.swift:104–114`,
`CaptureAnalysis.swift:323–330`, `HealthMonitor.swift:100–117`, and
`Respiration.swift:90–105` in the audited source. Candidate offsets and exact
expressions are recoverable from the patch and source SHA-256 manifests.

### Confirmed remaining reason distinction in the inspected external snapshot

Input is 150 consecutive observed seconds, each with one valid 800 ms RR, worn,
observed low motion. Wall-clock span is 150 seconds; summed beat duration is
120 seconds. The existing 80% coverage gate passes exactly, but the 150-second
cumulative beat-duration requirement prevents any spectral analysis window.

The external snapshot compiled and executed the focused native XCTest, then
failed its expected reason: it reported `no qualifying respiratory modulation in
the eligible R-R windows` even though no eligible window existed. The isolated
candidate reports `no continuous R-R segment met the 150 s analysis window
requirements`. Both correctly withhold the rate. This finding is a diagnostic
classification issue, not evidence for relaxing coverage or inventing a rate.

Observed external source SHA-256 for `Respiration.swift`:
`10784ce5789eab64fceca94a10c117547fc0bc67016599176885f7d5c3057f07`.
The external source is changing; later edits may supersede this observation.
The exact manifest and executed log are preserved in
`tools/research/signal_availability/results/external_respiration_eligibility_manifest.json`
and `external_respiration_eligibility.log` beside it.

Reproduce against an external checkout using the archived handoff test:

```sh
SWIFTC=/path/to/swiftc python tools/research/sleep_reliability_probe.py \
  --source-dir /path/to/reliability-checkout \
  --test-file tools/research/reliability_handoff/tests/RespirationUnavailableReasonTests.swift \
  --filter testWallClockSpanWithoutEnoughBeatDurationIsNotCalledTooShort \
  --output /tmp/respiration_eligibility_manifest.json
```

This packages actual source in a disposable Linux Swift target. It does not run
Apple frameworks, the UI, persisted database migration, device capture or iOS CI.

## Review of safeguards and compilation risks

- Candidate detector admission preserves the final `durationS >= minSleepS`
  filter, observed coverage, worn proportion, HR evidence, motion, onset and merge
  gates. Passing a candidate to those gates is not automatically a sleep label.
- Candidate timezone lookup still requires `state == "sleep"` and exact start
  and inclusive end. Missing/invalid recorded zones fall back to the supplied
  calendar. No date-only stale substitution is allowed.
- Candidate respiratory change only selects the unavailable-reason string.
  Constants, rates, accepted-window counts and quality gates are unchanged.
- No candidate promotes oxygen bytes to calibrated SpO₂ or changes vital
  qualification. External reason persistence/UI changes have their own scope
  and integration tests; they were read, not applied here.
- New XCTest initializers, optional fields, `SleepPeriod.durationS`,
  `RespRate` properties, HealthMonitor subscript and recorded-calendar helper
  match the repository types. Native detector/respiration tests compile.
  Timezone source and tests pass frontend parse and native source-subset checks;
  its full iOS target remains a distinct integration gate.
- XcodeGen includes the `StrapTests` directory automatically. Keeping the
  handoff test copies outside that directory avoids duplicate discovery until
  the reliability owner chooses the final test set.

No source/API compilation blocker was identified in the inspected candidates.
That is not a claim that a full Xcode build or runtime integration passed.

## Executed artifacts already available

- `tools/research/sleep_classification_native/results/fragment_before_tests.log`
  and `fragment_after_tests.log`, plus matching source manifests.
- `fragment_existing_utc_tests.log`, `fragment_existing_ist_tests.log` and
  `fragment_existing_baseline_utc_tests.log` in the same results directory.
- `tools/research/respiration_reason_before.txt`, `respiration_reason_after.txt`
  and their manifests: five regression methods, known positive unchanged.
- `tools/research/signal_availability/results/timezone_before.json` and
  `timezone_after.json`: source-exact subset with explicitly declared fixtures.
- `docs/research/STRAP_SIGNAL_AVAILABILITY_AUDIT.md`: decoder-to-display
  provenance, intentional unavailable SpO₂, respiration qualification and
  remaining real-capture requirements.

## Exact next integration decisions

1. Reliability owner chooses one detector admission implementation and retains
   both teams' negative controls; the isolated short fragment must stay rejected.
2. Retain the attempted-window distinction for the zero-window respiratory
   boundary while carrying reason persistence/display forward separately.
3. Decide whether HealthMonitor should call the shared exact-window lookup and
   whether baseline chronology should use the selected stored row or recorded
   session date when legacy fallback is used. Add a discriminating fixture for
   that decision; do not call the current difference a proven hardware failure.
4. Run complete iOS CI on the final reliability branch, preserve freeze guards,
   and report its own cache-version and migration decision. No merge is authorized.

Actual nightly SpO₂/respiration availability and the user's delayed onset still
need an affected private capture and installed-build identity. These synthetic
software regressions cannot identify that user's device failure or PSG accuracy.
