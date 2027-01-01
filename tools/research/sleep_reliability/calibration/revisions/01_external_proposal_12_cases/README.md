# Recovery night binding: isolated native source reproduction

Reference checkout: `5da692107f6b3ddb1dff8a67560916fab212b9cc`.

This bundle never edits the supplied checkout. It compiles exact source-extracted methods with Swift XCTest and compares the current composed `BandLink` path with an external proposed helper. `output/manifest.json` pins each source file, compiler version, generated source and run status. No binaries are retained.

```sh
python run.py \
  --root /absolute/path/to/strap-reliability \
  --swiftc /absolute/path/to/swiftc \
  --out /absolute/path/to/new-output
```

At the reference checkout, the baseline should execute 12 tests with 13 assertion failures across five cases; the proposal should execute 12 with no failures. The script expects the baseline defects to reproduce, so it must be updated deliberately after production integration. Use a separate output directory to preserve this evidence.

## Exact source versus adapters

- Extracted unchanged: `Stats`, `Baseline`, `RecoveryLevel`, `RecoveryResult`, `DayMetrics`, `NightSpan`, `DatedRecovery`, `Recovery.score`, its constants and logistic function, `DailyAnalysis.recoveryDay`, `DailyAnalysis.baseline`, `SleepReliabilityV5.wakeDayCalendar`, and `JournalStore.dayKey`.
- Baseline composes the verbatim current `BandLink.recoveryAssessment` method inside `BandLinkAdapter`. The adapter supplies `days`, `immediateRecoveryDay`, and `needHours`; it bypasses CoreBluetooth/Combine initialization only.
- `SleepSession` is an input-only adapter containing `startUnix`, `endUnix`, and `timezoneIdentifier`, the only fields this reproduction consumes. It does not execute stage extraction or lifecycle logic.
- Proposed implementation lives only in `ProposedRecoveryAssessment.swift`; no production scoring arithmetic or input gate changes.
- The round-trip case exercises actual `DayMetrics.Codable`. It does not test actual `UserDefaults` files, UI publishing, Bluetooth, hardware captures or PSG.

## Integration into XCTest

The twelve test methods in `RecoveryNightBindingRegressionTests.swift` call the proposed app helper. For the application target, add `@testable import Strap` and replace the input-only `session` initializer with the existing full fixture from `ios/StrapTests/HealthMonitorNightBindingRegressionTests.swift:17–26`: one Light segment, 480 minutes, 960 epochs, HR coverage 1, algorithm version, recorded zone. The different-bounds case can use that constructor with its start reduced by 60 seconds. Avoid changing protected test files.

The exact-current-night exclusion belongs before the existing dated calculation. Other date-slot consumers already use stored-key dates; changing their calendars indiscriminately would be incorrect. Duplicate aliases of other historical nights are not solved by this narrowly scoped proposal.

## Evidence revisions

`output/harness_setup_compile_error.log` preserves an initial extraction-scaffold error: missing separators and selecting a comment before the constants. The app source was not at fault.

`output/initial_constant_log45_fixture/` preserves the initial fixture run. Repeated `log(45)` produced a tiny nonzero sample SD in the existing arithmetic and a non-neutral HRV z-score. This unrelated numerical effect is not addressed by the proposal. The final fixtures use log-HRV exactly equal to 4 (`log(exp(4))`) so score-preservation assertions isolate date binding. Expected 62 derives from neutral HRV/RHR components and the existing 90-point sleep component: `50*0.5 + 50*0.2 + 90*0.3`.

Both final source-extracted runs and the earlier fixture output remain available; no failed test was removed to obtain the passing proposal.
