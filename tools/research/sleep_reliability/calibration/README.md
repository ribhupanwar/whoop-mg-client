# Recovery night binding: native before / integrated-source reproduction

This bundle never edits the supplied checkout. It reads the immutable before commit `5da692107f6b3ddb1dff8a67560916fab212b9cc` through `git show`, snapshots the integrated candidate source, and compiles the app's XCTest assertions with Swift. No binaries are retained.

```sh
python /absolute/path/to/calibration/run.py \
  --root /absolute/path/to/strap-reliability \
  --swiftc /absolute/path/to/swiftc \
  --before-ref 5da692107f6b3ddb1dff8a67560916fab212b9cc \
  --candidate-ref WORKTREE \
  --out /absolute/path/to/new-output
```

`--candidate-ref` also accepts an exact committed revision. The default test input is `ios/StrapTests/RecoveryNightBindingRegressionTests.swift` relative to `--root`; `--xctest-file` can select the included exact fixture snapshot or another absolute path. Invocation cwd is immaterial. Use a new output directory to preserve prior evidence.

The final integrated run executes **17 applicable tests before** and **21 candidate tests**: before has **22 assertion failures across eight methods**; candidate has **zero failures**. Four candidate-only controls cover the newly added nil-session readiness API, which does not exist at the before commit. The runner lists them explicitly instead of inventing an old implementation. `output/manifest.json` records compiler version, runner hash, test hash/methods, both source revisions and per-file hashes, generated-source hashes, executed counts, assertion failures and failed methods. The script expects the known before defects to fail and the integrated candidate to pass. It rejects missing candidate helper/delegation and detects source changes during a WORKTREE run.

## What is executed?

- Exact source-extracted `BandLink.recoveryAssessment` method for both revisions, inside an input container holding `days`, `immediateRecoveryDay` and `needHours`.
- Actual integrated `DailyAnalysis.recoveryAssessment`, exact `recoveryDay`, `baseline`, and `DatedRecovery` including its direct-call filtering. The candidate does not compile the initial proposal file.
- Unchanged `Recovery.score`, constants and logistic function; exact statistics and daily data types. The runner checks that `Recovery.swift` and `AnalysisTypes.swift` hashes match before/candidate.
- Exact `SleepSession` prefix through `lifecycleID`, including its real stored fields, memberwise constructor and used computed properties. Only the closing brace is appended. Required `SleepStage`, `SleepStaging`, `SleepPeriod`, `NightSpan`, `SleepHRPoint` and `CoachFormat` source types are included.
- Exact date-key and recorded-timezone functions.
- App assertions and full session fixtures unchanged. The private fixture gateway and four nil-session API invocations are redirected to the source-extracted BandLink container, so composed-path assertions exercise the actual production delegation. Explicit as-of dates pass through its real date parameter; no clock is fabricated. Direct-call DatedRecovery assertions remain direct. `@testable import Strap` is removed because all slices share this executable module.

Eight additional read-only source checks verify canonical baseline/count/result getter wiring, preservation of the pending-publication guard, band-derived AppStore counts, qualified Dashboard count/text and the legacy Health chip. These are source checks, not eight extra executed UI tests. AppStore/DashboardView/HealthView source hashes are identified as review-only inputs in the manifest.

The tests exercise Codable round-trip and calculation behavior. They do not execute actual UserDefaults files, UIKit, Combine publishing, Bluetooth, hardware captures, detector/stager physiology or PSG. A native Linux pass is not an iOS application build.

## Revision boundaries

1. `revisions/01_external_proposal_12_cases/` preserves the initial frozen-source versus external-helper comparison: 12 cases, before 13 assertion failures across five methods, external proposal zero failures. Its runner and proposal remain independent historical evidence.
2. `revisions/02_integrated_17_cases/` preserves the actual-source 17-case run after calendar binding and direct caller alias filtering: before 22 assertion failures/eight methods; candidate zero failures. Its exact runner, fixture, logs and generated source remain independently hashed.
3. Current `run.py` adds the optional-session/date-aware assessment and four deterministic readiness controls. It consumes actual final production helpers and all 21 app tests. The immutable-before comparison retains all 17 applicable assertions. Authoritative counts are in `output/manifest.json` and raw test logs.

The first revision also preserves a harness setup compilation error, fixed in the extractor without app edits. The second revision preserves the missing `SleepPeriod` extraction setup error. Neither is an app compilation failure.

## Separate numerical observation

The initial repeated `log(45)` fixture exposed a tiny nonzero sample SD in existing arithmetic. Its raw outputs and generated exact Swift are retained under `revisions/01_external_proposal_12_cases/output/initial_constant_log45_fixture/`; see `NUMERIC_EDGE_OBSERVATION.md`. This is not folded into the date-binding defect count or patch. No physiological impact was reviewed and no protected numerical formula changed.

Final date-binding fixtures use exactly representable log-HRV 4 (`log(exp(4))`) to isolate selection behavior. Expected 62 follows the existing neutral HRV/RHR and 90-point sleep component: `50*0.5 + 50*0.2 + 90*0.3`. No failed case was removed.
