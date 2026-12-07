# Native detector fragment-entry reproducer

This standalone XCTest fixture compiles the complete, unchanged production `SleepDetect.swift` and `Hrv.swift`, the protocol dependencies, and the same unchanged Foundation type slices used by `tools/replay_staging_v2.sh`. It also extracts the unchanged `HistoricalCaptureRecovery.merged()` source prefix and closes its enclosing enum. That is the only archive helper used by `SleepDetect`; unrelated archive I/O is excluded because it requires `HistoryDatabase` and Darwin `autoreleasepool`. It does not transcribe the detection algorithm or modify application files.

It is intentionally outside `ios/StrapTests`. The first test expresses the proposed contract that a qualifying motion-delimited 50-minute first nocturnal fragment should reach the existing merge rules. On audited commit `5ef3e32d442843d3a469af88110c03565fad90c8`, the initial one-hour full-run gate rejects it before merging. The second test is a negative control: an isolated 50-minute nocturnal fragment must remain rejected.

## Run

From the repository root with a Swift toolchain and XCTest:

```bash
SWIFTC=/absolute/path/to/swiftc bash tools/research/sleep_lifecycle_audit/run.sh
```

Run the exact existing detector tests alongside the new fixture, using a fixed
timezone for reproducibility:

```bash
TZ=UTC SWIFTC=/absolute/path/to/swiftc bash tools/research/sleep_lifecycle_audit/run.sh reference existing
TZ=UTC SWIFTC=/absolute/path/to/swiftc bash tools/research/sleep_lifecycle_audit/run.sh candidate existing
```

`candidate` applies the supplied patch **only to a temporary copy** of
`SleepDetect.swift`. Repository production source is never changed. The patch
allows the existing 45-minute nocturnal qualification and merge rules to inspect
short full runs, while retaining all downstream qualification and the final
one-hour minimum. It is a review candidate, not a deployed or recommended
physiological improvement.

`existing` includes all 14 `SleepBathroomBreakMergingTests` tests, all 5
`SleepDetectInvalidMotionTests` tests, and the first 8
`SleepEarlyEveningAndWakeGapRegressionTests` tests. Bodies and fixture expressions
are unchanged. Their `@testable import Strap` is removed for direct-source linking
and Foundation is imported explicitly. The last early-evening integration test,
which requires `CaptureSummary` and `DailyAnalysis`, is not included. This runner
does not claim a complete native iOS suite, app build, or publication-path test.

One existing bathroom test also calls V1 staging. In `existing` mode the complete
`SleepStager.swift`, `SleepStagerPersonalization.swift`, and `SleepStagerReplay.swift` dependencies are read
unchanged from audited commit `5ef3e32d442843d3a469af88110c03565fad90c8` into the
temporary build. Set `DEPENDENCY_REF` explicitly to investigate another revision;
do not silently attribute such a run to the original reference. The detector
under test is still the working checkout's complete source, or its temporary
patched copy in `candidate` mode.

The script returns the real XCTest exit code. A failing fragment-entry assertion is expected on the unmodified reference. Do not treat this reproducer as a green CI gate, add it to the app test target without resolving the contract, or edit production thresholds to manufacture a passing run.

The fixture prints `FRAGMENT_ENTRY_RESULT` with expected onset, observed onset, early-rejection trace, and returned period count. All inputs are synthetic one-Hz records at explicit `Asia/Kolkata` times. No hardware or PSG capture is used. This establishes implementation behavior, not physiological truth or the cause of the owner's reported delayed night.

## Observed results

Both complete runs used Swift 6.0.3 on Linux. The exact existing tests passed in
both runs. The new full-detector fragment test failed on the unchanged source
and passed with the patch applied in a temporary copy; the isolated-fragment
negative control passed in both.

| Run | Tests | Passed | Failed | First synthetic onset |
|---|---:|---:|---:|---|
| Unchanged source | 29 | 28 | 1 | Dec 6 00:00 IST |
| Temporary candidate | 29 | 29 | 0 | Dec 5 23:00 IST |

Read `reference_existing_run.txt` and `candidate_existing_run.txt` for the full
native XCTest output. The initial fixture-only baseline output is in
`reference_run.txt`. Harness construction initially exposed missing compile
dependencies; these logs are retained with `compile_failure` in their names.
Those attempts did not execute tests and are not counted as regression results.

To regenerate the compact machine-readable summary from the supplied logs:

```bash
python3 tools/research/sleep_lifecycle_audit/summarize_results.py
```

The summary script refuses to label a changed working detector as the original
reference. To reproduce the logs themselves, rerun the two native commands
above and redirect stdout/stderr to their corresponding `*_existing_run.txt`
files. The baseline should exit 1 and the candidate should exit 0. Preserve the
actual process exit codes when automating the experiment.
