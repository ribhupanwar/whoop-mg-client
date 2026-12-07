# Sleep recording and nightly metric reliability

Date: 2026-12-07 (Asia/Kolkata). Base: `8d226f5c7a53ac6d262edb821a5755a4a39b8e09` on `main`. Branch: `fix/sleep-recording-reliability`.

## Owner objective

Build STRAP as a reliable, independent client that connects directly to the band, retains its records, computes supported metrics locally, and presents consistent results. The owner explicitly clarified that they do not want a copied application or dependence on the official app; they do want similarly reliable measurements and nearby comparable results. Compare like-for-like outputs on retained observations and report actual disagreement. Consumer agreement is a separate objective from independently established physiological accuracy; do not force it by inventing offsets or tuning against test nights. An official WHOOP account or cloud score is not a runtime dependency for this work.

The reported problems are missing or delayed sleep recording, inconsistent start times, UI issues, missing Sleep Performance, and unavailable respiration/SpO2. The fixes below address reproduced software behavior. They do not establish that every reported device incident has been diagnosed.

This branch is independent of draft PR #515's staging research and draft PR #516's classification safeguards. It changes no `SleepStager.swift` weights, transitions, RR qualification, or V2 options. Do not overwrite either active branch or merge this draft without the outstanding checks below.

## Changes and evidence

### R1 — a qualifying first sleep fragment was rejected before merging

**Evidence: confirmed source fact and reproducible native synthetic failure.**

`ios/Strap/Analysis/SleepDetect.swift` rejected every initial quiet run shorter than the caller's minimum, normally 60 minutes, before its existing nocturnal rules could inspect eligible 45-minute fragments. A test of `mergeNocturnalPeriods` alone did not exercise this entry gate.

The reproducible input contains active context, a 23:00–23:50 quiet period, a ten-minute interruption, and resumed sleep-like evidence from 00:00–04:00. The unmodified detector returns 00:00; its own merge helper accepts the two periods from 23:00 when given the identical rows. The patch lets the first run reach the existing qualification and merge logic, returning 23:00. It retains the final caller-supplied minimum, daytime rules, coverage gates and isolated-short-fragment rejection.

`SleepSession.algorithmVersion` advances from 14 to 15. The existing night fingerprint includes this version; the day fingerprint includes related sessions. Existing upgrade reconciliation can replace a covered, complete, unedited old result while retaining authoritative manual corrections and uncovered history. A global cache recipe change is not required for this detector change.

Regression: `ios/StrapTests/SleepDetectFragmentEntryRegressionTests.swift`. The focused native suite contains 27 existing detector tests and two new tests. Baseline: 28 pass, one targeted failure. Patched: 29 pass. The complete app publication path and retained user-night upgrade remain separate acceptance checks.

### R2 — floating-point roundoff rejected allowed near-complete estimates

**Evidence: confirmed mathematical defect and reproducible native synthetic failure.**

`SleepSession.nearCompleteAsleepHours` allows a display estimate only when unknown time is at most 120 seconds and at most 1% of the window, with HR coverage at least 95%. Subtraction in hours placed exact boundary cases just above the limits:

| Window | Actual unknown time | Computed unknown time before the fix |
| --- | ---: | ---: |
| 100 minutes | 60 seconds | 60.00000000000058 seconds |
| 200 minutes | 120 seconds | 120.00000000000117 seconds |

Both previously returned `nil`, which can suppress the otherwise permitted estimated display duration and score. The fix compares against the same stricter combined limit with a small allowance proportional to the operands' floating-point spacing. It refuses pathological magnitudes whose allowance reaches a whole second. One real second beyond either policy limit still fails.

This does not convert an incomplete session into complete sleep: canonical `asleepHours` and `efficiencyPct` remain unavailable. It does not loosen the HR coverage requirement or change scoring weights.

Regression: `SleepNearCompleteBoundaryTests.swift`. Seven methods execute against both source states; the two boundary methods fail before the patch and all seven pass afterward.

### R3 — a calendar change could hide metrics for the same physical night

**Evidence: confirmed source fact and reproducible native synthetic failure.**

`HealthMonitor.make` and `DailyAnalysis.recoveryDay` previously looked up the current calendar's date key. A night recorded in India can have a different wake-date key when viewed with a Los Angeles calendar. The reproduced saved respiratory value is 15 rpm; the original lookup returns nil after the calendar change.

The lookup now prefers the session's recorded timezone. A legacy row keyed in the supplied calendar is accepted only if both absolute start and end match the session exactly. A same-date row for a different sleep window remains ineligible. Aliases of the same physical night are excluded from its own prior-night baseline. No heart-rate, HRV or respiration qualification gate is changed.

Regression: `HealthMonitorNightBindingRegressionTests.swift` covers travel, legacy keys, conflicting aliases, invalid or missing recorded timezone, unrelated bounds, and unchanged metric qualification.

### R3 follow-through — Recovery must use the selected night's date and prior history

The calibration review found a second step after `recoveryDay`: `BandLink.recoveryAssessment` supplied the current calendar to `DatedRecovery.evaluate`, which could discard the correctly selected recorded-timezone row. With seven valid synthetic prior days, the same night's score changed from 62 to nil after an India-to-Los-Angeles calendar change. An earlier-date alias of that physical night could also enter its own baseline: six true prior days became seven, or a conflicting alias changed a ready fixture's score from 62 to 59.4.

The composed `DailyAnalysis.recoveryAssessment` now resolves the exact saved/immediate row, keeps saved-row precedence, chooses the calendar matching that accepted recorded or legacy key, and excludes current-window aliases. The underlying `DatedRecovery.evaluate` also excludes exact known current-window aliases so direct historical-chart callers receive the same protection. Unknown/partial legacy bounds remain eligible. Recovery arithmetic, weights, qualification thresholds, and the separate awake/sleep-stress baseline paths are unchanged.

The reachable Dashboard's former “scored days” count included every display-history row, including imported/missing-value rows. Its readiness reference also used the last 28 rows before filtering instead of the score's last 28 eligible pairs. BandLink display baseline, qualified day count and Recovery now share the same assessment; AppStore and Dashboard use that count. One eligible day displays as one even before two observations support a variance estimate. A missing session with seven valid prior days produces a missing-current-input explanation, not a false calibration-wait explanation. Pending-publication withholding remains first.

`RecoveryNightBindingRegressionTests.swift` contains 21 methods. The immutable published predecessor `5da692107f6b3ddb1dff8a67560916fab212b9cc` fails 22 assertions across eight of the 17 applicable tests. The final integrated source passes all 21, including four new optional-session readiness cases absent from the predecessor API. The harness executes the actual BandLink delegation, actual helper, real session constructor and scoring sources; its app container bypasses Bluetooth/Combine initialization. Eight source-wiring assertions verify the readiness/UI path. Raw outputs, historical revisions and limitations are in `tools/research/sleep_reliability/calibration/`.

These are synthetic software failures, not evidence of the owner's actual retained-day count. Valid older paired days survive a JSON round trip and 30 more recent missing-value rows. There is no universal seven-day timer for Sleep Performance or for the measured nightly HRV/RHR/respiratory values. A calibrated oxygen result still requires evidence independent of elapsed wear time.

### R4 — respiratory unavailability lost its explanation

**Evidence: confirmed source fact and reproducible native synthetic failure.**

The nightly full-history and bounded-morning producers saved the estimator's rate and window count but discarded its rejection reason. The active Health screen could therefore display an unavailable value without the exact night's explanation. An older unused view helper was insufficient evidence that the active grid handled this correctly.

An optional `DayMetrics.respiratoryReason` now follows the same night through both producers, Codable persistence, atomic day merging, manual-copy paths, and the active Health reading. Legacy records decode without it. A successful replacement clears an earlier failure reason; a different window cannot supply it. A chart-only imported rate does not inherit a failed local estimate's reason. Old records without saved reasons retain generic availability text until genuine recomputation.

Separately, a 900-second flat synthetic RR sequence previously produced text claiming its 900-second unbroken stretch was shorter than 150 seconds. The estimator properly withheld a rate; the message was wrong. Only that explanation is corrected. A genuinely short 100-second sequence keeps the duration explanation. The same synthetic modulated sequence continues to produce 15 rpm in three accepted windows.

Independent review identified one additional boundary: 150 observed seconds containing 150 intervals of 800 ms provide only 120 seconds of reconstructed beat time. Coverage can pass while no analysis window is eligible. The final reason selection distinguishes that zero-attempt case from eligible windows that lack qualifying modulation. The previous local patch fails the added regression; the corrected reason passes it without changing any rate or gate.

Regression: `RespirationAvailabilityRegressionTests.swift`. Combined with the timezone suite, the final 15 methods produce 11 failing cases on unchanged main and zero afterward. The 22 baseline assertion failures are not 22 distinct defects. Earlier 14-method evidence and its first patch revision remain archived with their own hashes.

## What is not established or fixed by these changes

### SpO2 is an implementation/validation gap

The current native decoder exposes an unvalidated oxygen candidate. `HealthMonitor` deliberately leaves measured oxygen nil, and the active Health card displays a dash. A diagnostic toggle or retry does not turn the candidate into calibrated oxygen saturation. This branch does not manufacture a percentage or label an unvalidated byte as a measurement.

We need actual raw optical records, their verified channel/timing interpretation, and appropriate independent reference measurements before proposing a validated oxygen estimator. No such physical-device evidence was supplied to this verification run.

### A general missing-score or UI-publication cause is not yet proven

Home and Sleep Analysis read the canonical BandLink session and report. Both suppress premature scores while boundary confirmation or upgrade reconciliation is pending. Existing full and bounded publication paths include session/revision/generation checks. The seven-night gate applies to personal baselines and the sleep-stress component; it is not universally required for Sleep Performance or a qualified respiratory value.

These are source observations, not proof that UI scheduling and device synchronization are flawless. The confirmed numerical boundary defect is narrower than the owner's intermittent report.

### The existing bridge is not evidence of available overnight data

`docs/research/STRAP_LAN_RESEARCH_BRIDGE.md` records an earlier user-reported LAN health-check smoke test. The current iPhone Research Bridge screen sends a synthetic connection probe; it does not stream live HR/RR/IMU. The separate Windows BLE bridge can save raw JSONL captures. A successful health endpoint or synthetic probe is not a captured night.

No PC endpoint was contacted and no user raw hardware capture was analyzed in this run. The owner has clarified that their earlier route was direct PC Bluetooth plus a Python script and that the iPhone Bridge option was not used. They will supply existing whole data after this active run, because the running UI does not allow attachment. Continue code/build work now; do not repeat access or capture requests.

## Validation and provenance

- Full local Python protocol suite on the final main-based worktree: 848 tests in 62.437 seconds, suite successful, two skipped, seven expected failures. The earlier 840-test result predates eight new context-export tests. This is one local environment, not the six-job CI matrix.
- Native Swift 6.0.3 on Linux executes actual source functions in three documented harnesses. Detector dependencies and input-only app adapters are explicit; no Python transcription is used as proof of Swift behavior.
- Detector: 29 tests. Estimate boundary: seven tests. Nightly lookup/respiratory availability: 15 tests. The three focused native harnesses therefore execute 51 methods; this is not the full iOS test target. Read each bundle's final manifest for exact compiled source hashes and commands.
- All 16 protected regression files, five policy/guard files and production `SleepStager.swift` were checked byte-identical to the main base before publication.
- No retained real night, live BLE session, complete iOS execution, or PSG-labelled accuracy result is claimed by these local tests.

Reproduction and raw logs are under `tools/research/sleep_reliability/`. GitHub Actions status must be checked against the actual published head; do not substitute an older passing main or #515 run.

### Offline capture tooling

Two tool defects would have obstructed actual-night investigation. `tools/analyze_sleep_export.py` now accepts the app's unstaged prefix/tail records through explicit `--allow-context`, preserves strict default validation, and keeps canonical metrics clipped to the saved window. It reports observed context counts separately, preserving gaps and rejecting staged context or duplicates. Eight new tests plus the seven existing export tests pass.

`tools/replay_sleep_export.sh` previously failed native compilation because it included unrelated archive/SQLite code. It now compiles the exact unchanged `HistoricalCaptureRecovery.merged` source prefix needed by the detector. Optional staging replay/personalization dependencies are included when present. The same eight-record sparse synthetic fixture compiles and executes successfully against both this main-based source and the pinned shadow-capable `5ef3e32d` layout, reporting eight records and zero sleep windows. This is a build/entry smoke test, not an accuracy result. Actual app Swift and replay algorithm bodies are unaffected by these tooling fixes.

## Required acceptance before release

1. Exact-head six-job protocol matrix, algorithm guard, native iPhone build/tests/IPA, and watch build/tests.
2. Replay an owner-provided failing night with at least an hour of context around the disputed sleep bounds. Preserve absolute timestamps, missing records, contact/motion evidence and build metadata.
3. Install the candidate as an upgrade retaining the database. Verify automatic reconciliation and preserved manual edits; no manual End Sleep or Save should be required to conceal a publication defect.
4. Compare Home, Sleep Analysis, history, Sleep Performance and nightly vitals against the same canonical physical session. Where a result is unavailable, inspect the actual coverage/rejection state rather than inserting an estimated measurement.
5. Confirm a previously satisfactory night remains satisfactory. A timestamped diary can validate reported bed/wake events, but is not PSG ground truth for REM/Light/Deep.

Success means reliable direct-band data handling and an honest, consistent app. Improved synthetic output alone is not evidence of improved physiological accuracy.
