# STRAP signal availability: SpO₂, respiration and saved-night lookup

Evidence scope: source audit against `c9ebda6626ad8a70894ae9a84acac088692b3539`,
plus tested, isolated reliability candidates. This is a
software availability audit, not a physiological accuracy or calibration study.
The user expanded the assignment to include missing vitals and reliability after
the initial classification-only task.

Implementation ownership is now the separate `fix/sleep-recording-reliability`
worktree. The classification branch retains these candidates as reproducible
research evidence in `tools/research/reliability_handoff/candidate.patch` and its
`tests/` directory; they are not applied
production changes in classification PR #516. See
`docs/handoff/INDEPENDENT_RELIABILITY_REVIEW.md` for the comparison and remaining
integration decisions. No cache version is changed by this audit.

## Outcome

A confirmed saved-night lookup defect could hide available HRV, RHR, respiration
and oxygen **candidate** information after the viewer's timezone changed. The
tested lookup candidate prefers the recorded sleep date, retains the existing caller-calendar
fallback only for the same exact sleep bounds, and prevents the same current
night under a second date key from entering its own personal baseline. Native
execution of the exact source subset reproduces seven failed expectations before
the fix and passes all thirteen afterward. This subset uses explicit fixture-only
dependency types; full iOS/XCTest validation is a separate required check.

SpO₂'s main measured-value field is deliberately unavailable. No calibrated
SpO₂ percentage is implemented by the inspected path. A fix that simply exposes
the candidate byte as measured oxygen would misrepresent the signal.

## 1. Confirmed lookup defect and tested bounded fix

### Source cause and actual production consumers

- `ios/Strap/Band/BandLink.swift:2350–2375` creates bounded morning metrics using
  `SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)`. It persists
  the night under the session's recorded timezone.
- `ios/Strap/Analysis/SleepReliabilityV5.swift:190–197` resolves
  `session.timezoneIdentifier` before caller fallback. This is the existing policy,
  not a new calendar convention.
- Before the fix, `HealthMonitor.make` computed its key solely with the caller
  calendar; `DailyAnalysis.recoveryDay` did the same in
  `ios/Strap/Analysis/CaptureAnalysis.swift:323–330` at the reference commit.
- Full-history `DailyAnalysis.metrics` also contains caller-calendar grouping.
  A strict recorded-date-only lookup would therefore create a new compatibility
  problem for existing full-history/legacy rows. This audit does not rewrite
  daily grouping, awake-load accounting or physiological calculations.

### Reproducer

A session ends at `2026-12-06T20:30:00Z`, with recorded zone `Asia/Kolkata`.
Its saved wake date is `2026-12-07`. The viewer uses UTC, whose date is
`2026-12-06`. A `DayMetrics` row has the exact same start and inclusive end,
respiration 16 rpm and three accepted windows. Previously the UTC lookup returned
nil despite that exact saved row; the recorded-zone lookup returned 16. This is a
synthetic metadata fixture exercising real Swift selection logic, not a real
user's measured respiration.

### Implementation

In the candidate, `DailyAnalysis.recoveryDay` filters to `state == "sleep"` and exact session
start/end first, then prefers recorded date and falls back to the caller date.
`HealthMonitor.make` uses that shared lookup, takes the matched row's day key for
baseline chronology, and excludes the same exact current interval from prior
nights even if an alternate date key also exists. All existing per-vital quality
requirements, ranges and source checks remain in place.

Production methods changed by the isolated candidate patch:

- `ios/Strap/Analysis/CaptureAnalysis.swift:323–337` — lookup only.
- `ios/Strap/Analysis/HealthMonitor.swift:100–119` — same lookup and prior-night
  exclusion. No sensor derivation, stage label, Recovery weight or calibration
  coefficient changed.

Regression coverage is retained in
`tools/research/reliability_handoff/tests/HealthMonitorSessionTimezoneTests.swift`,
outside app test discovery until the reliability owner integrates it:

1. Recorded wake date differs from viewer date; saved values remain available.
2. Recorded date wins over the same interval under caller date in either order;
   the duplicate current night is excluded from baseline.
3. An existing exact-window full-history caller-date row remains available.
4. Nil and invalid recorded zones retain explicit caller fallback.
5. Both calendar keys reject different sleep bounds.
6. Seven prior nights remain seven after travel; current/future nights do not
   alter the reference range.

### Executed verification

```sh
python tools/research/signal_availability/native_timezone_repro.py \
  --source-ref c9ebda6626ad8a70894ae9a84acac088692b3539 \
  --output /tmp/timezone_before.json
# Expected exit 1: 6/13 required behaviors; seven reproduce the old defect.
SWIFTC=/absolute/path/to/swiftc \
  python tools/research/reliability_handoff/run_candidate.py \
  --output /tmp/strap-reliability-candidate-results
# Archives the declared base, validates hashes, applies candidate in isolation,
# runs the candidate regressions, and leaves the repository checkout unchanged.
# Candidate timezone result: 13/13 required behaviors.
```

See `tools/research/reliability_handoff/README.md` for the isolated runner.
For an already isolated candidate checkout, the timezone driver also accepts
`--source-dir /path/to/checkout --output /tmp/timezone_after.json`.
The historical checked-in `timezone_after.json` was executed against the
then-patched working tree; its source hashes identify that exact candidate.
Supply `--swiftc /absolute/path/to/swiftc` when Swift is not on PATH. The script
extracts the actual methods and compiles all of `HealthMonitor.swift`, hashes each
source file, and records compiler version. It explicitly supplies fixture-only
`SleepSession`, `DayMetrics`, date formatting, mean and temperature-source types.
It does not claim full app compilation, full type parity, XCTest execution or
Apple-framework integration. Actual outputs are checked in under
`tools/research/signal_availability/results/`.

Also executed: Swift frontend parse of the new test/source, `git diff --check`, and
26 existing Python tests in `tests.test_health_spo2_display_contract`,
`tests.test_respiration`, `tests.test_spo2_windows`. All passed. The newly added
six XCTest methods still require the native iOS CI target when integrated into
the reliability branch. Their source-subset execution is not an iOS CI result.

## 2. Oxygen path: why a dash can be correct

| Layer | Exact source and control flow | Meaning |
|---|---|---|
| Decode | `ios/Strap/Protocol/V18Record.swift:266–281,330–333`: `inner[74]`; 70–100 maps to `.pct`, zero/absent to `.absent`, bit 7 to `.saturated`, other bytes to `.diagnostic` | A source-defined candidate classification, not hardware-calibrated saturation |
| Candidate aggregation | `ios/Strap/Analysis/Recovery.swift:181–223`: de-duplicate seconds, require worn/in-band candidate, average eligible values or return nil with a reason | Can preserve a candidate while keeping diagnostics for rejected/absent readings |
| Night attribution | `ios/Strap/Analysis/CaptureAnalysis.swift`, `DailyAnalysis.metrics`: `oxygenCandidatePct: Recovery.spo2Summary(primaryRows).pct` | Candidate is stored against primary-night bounds |
| Persistence/merge | `DayMetrics.oxygenCandidatePct` in `AnalysisTypes.swift:410`; `DailyAnalysis.mergeDay` uses same-session/replacement rules | Missing candidate is not synthesized; unrelated window cannot fill it |
| Health reading | `HealthMonitor.swift:139–143`: oxygen `value: nil`, candidate stored in `nightlyOxygenCandidate` | Candidate is explicitly excluded from measured-vital/range counts |
| Main tile | `ios/Strap/HealthView.swift:54–58`: `value: "—"`, `unit: ""` | An intentional presentation contract, even when candidate data exists |
| Diagnostics | `HealthView.swift:830–833`: raw candidate count, no calibrated percentage | Distinguishes absent candidate from absent validated measurement |

Existing `HealthMonitorTests` verifies candidate persistence, refresh, invalid
candidate rejection, changed bounds and exclusion from measured counts.
`tests/test_health_spo2_display_contract.py` protects the no-percentage main tile.
Those tests must not be weakened to make the screen look populated.

The separate raw optical/V26 research paths do not establish red/IR wavelength
mapping, optical calibration, clinical accuracy or an oxygen percentage. Existing
research documentation (`SPO2_OPENWHOOP_GAP_AUDIT.md`,
`PHASE5_RESPIRATORY_VALIDATION_20261204.md`) explicitly retains these questions.
Their accounts of prior private captures are not independently replayed evidence
from this session.

## 3. Respiratory-rate availability chain

The production rate is derived from RR modulation; it is separate from the
SleepStager respiratory-regularity feature. Changing a staging option does not
by itself make a nightly respiratory rate available.

- `V18Record.swift:293–316` reads only declared valid RR slots; byte 35 is part of
  acceleration and is deliberately not emitted as native respiration
  (`330–336`). The actual V18 decoder's range/packet semantics apply.
- `Respiration.beatSegments` (`Respiration.swift:207–257` at reference) requires
  worn records and observed finite dynamic acceleration in `0...0.10`. Missing
  motion, movement, off-wrist or empty usable RR interrupts the train. Replay
  selection prioritizes usable intervals. An HR sample is not proof that all
  intervening beats were observed.
- `estimate` (`22–125` at reference) requires at least 30 beats; beat duration must
  cover 80%–105% of elapsed segment time. Analysis needs at least 150 seconds;
  flat signals have no accepted spectral evidence. At least half of all eligible
  windows must agree within 2 rpm, with additional corroboration for fewer than
  three accepted spectral windows. The published range remains 8–25 rpm.
- `BandLink.swift:1616–1625,2372–2375` calculates and persists the rate and accepted
  window count for the exact night. `DayMetrics` stores both rate and windows.
- `HealthMonitor.swift:170–184` requires positive accepted-window count, finite
  positive rate and range compliance. `HealthView.swift:52–53` renders the
  resulting value or a dash. Pending publication can withhold the whole session
  in `AppStoreHealthMonitorPipeline.swift:12–15`.

These gates can legitimately produce nil. No current raw STRAP night was supplied
here to quantify which gate explains the user's missing reading. Open
Sleep-Accel files are Apple Watch data and cannot answer that hardware question.
One message defect was identified: the old no-peak fallback claimed even a long
flat segment was "short of 150 s". The independent native-regression worker owns
its reproducer and reason-only correction, retained in the same research handoff
bundle; this audit does not relax the gates.

A useful capture-bound diagnostic should retain counts at each step: raw RR
records, usable and duplicate records, worn/observed-motion seconds, segment
lengths, beat-time coverage rejects, attempted windows, spectral acceptances and
consensus count. The existing `RespRate.reason` is available in capture diagnostics;
a daily `respiratoryRate=nil` by itself does not retain the full rejection reason.
This is an observability limitation, not proof that the estimator lost valid data.

## 4. Remaining evidence required

For the reported night, retain original private raw packets and the exact saved
sleep bounds/timezone; compare decoded availability counts, estimator reason,
dated metrics and the displayed session. Establish capture completeness before
changing continuity thresholds. For oxygen, a verified raw optical channel map
and independent reference calibration are needed before adding a measured
percentage. For respiration, compare against an independently synchronized
respiratory reference/PSG; vendor agreement alone cannot validate it. No private
raw capture was added to GitHub.

| Conclusion | Evidence classification | Status |
|---|---|---|
| Saved measured values hidden by calendar-key mismatch | Confirmed source fact + reproducible synthetic software failure | Tested candidate passes native source subset; application and iOS CI belong to reliability branch |
| Main SpO₂ value deliberately absent | Confirmed source fact | Expected current contract; no fake value added |
| RR/motion/consensus can withhold respiratory rate | Confirmed source fact | Gates preserved |
| Which gate affected the user's actual night | Hardware-dependent hypothesis | Needs that night's private capture |
| SpO₂ accuracy or respiratory accuracy | PSG/hardware validation | Not established here |
