# Native sleep-detector reliability evidence

This package reproduces one narrow source-level inconsistency: the original full-run entry gate rejects a qualifying motion-delimited 50-minute nocturnal fragment before the existing 45-minute fragment qualification and merging rules can inspect it. The supplied patch lets those rules examine the fragment and retains the final caller-selected minimum duration. The negative control verifies that a standalone 50-minute fragment is still rejected.

The native tests execute complete production `SleepDetect.swift` and `Hrv.swift` source. They do not reimplement the detector, assign physiological ground truth to synthetic records, or compare STRAP's display with a consumer app. The product acceptance target is reliable automatic analysis of direct band evidence.

## Evidence and revision boundaries

| Execution | Detector source | Staging dependency | Tests | Outcome |
|---|---|---|---:|---|
| Historical baseline | Exact `5ef3e32d442843d3a469af88110c03565fad90c8` | Exact same reference | 29 | 28 pass; fragment entry assertion fails |
| Historical candidate | Reference plus supplied patch, temporary copy | Exact same reference | 29 | 29 pass |
| Integrated portability run | Current main-based working source; detector equals reference plus patch | Current main-based working source | 29 | 29 pass |

The integrated checkout is based on main `8d226f5c7a53ac6d262edb821a5755a4a39b8e09`. Its original `SleepDetect.swift` and `Hrv.swift` are byte-identical to the historical detector experiment's reference. The staging implementation at main is a different revision; this distinction is recorded, not silently treated as one test build. The integrated run manifest records every actual compiler input, original file hash, and selected source range.

`evidence/historical_5ef` preserves earlier raw output unchanged, including the initial fixture-only run and failed harness construction attempts. Files containing `compile_failure` did not execute tests and do not count toward pass totals. Their absolute temporary paths are historical log text, not dependencies of the portable runner. `HISTORICAL_REVIEW.md` preserves the earlier review's scope; its statements about a patch not yet being applied refer to that earlier stage of work.

## Reproduce

Requirements: Python 3, Swift with native XCTest, and `patch`. Actual runs used Swift 6.0.3 on Linux. Put `swiftc` on `PATH`, or set `SWIFTC` to your toolchain. No original sandbox path, private capture, network access, Git history, or binary artifact is required for the reference and temporary-candidate modes.

From the checkout root:

```bash
# Expected exit code: 1, because the new fragment-entry assertion fails.
bash tools/research/sleep_reliability/detector/run.sh reference existing

# Expected exit code: 0. Patch is applied only inside a temporary directory.
bash tools/research/sleep_reliability/detector/run.sh candidate existing

# Compiles the actual current production sources in the containing checkout.
bash tools/research/sleep_reliability/detector/run.sh integrated existing
```

The package may also be copied elsewhere. Its reference and candidate modes remain self-contained:

```bash
bash /path/to/copied/detector/run.sh reference existing
bash /path/to/copied/detector/run.sh candidate existing
bash /path/to/copied/detector/run.sh integrated existing --repo /path/to/checkout
```

Use the optional `--evidence-dir /path/to/new-output` to save the actual compile log, test log, compiler version, source hashes, timestamps and process exit codes. The runner refuses to overwrite an existing evidence run. `fixture` instead of `existing` runs only the two new contract tests. The test process always uses `TZ=UTC`; synthetic fixture dates explicitly use `Asia/Kolkata`.

`reference` intentionally returns the failing XCTest exit code. Do not relabel that expected diagnostic failure as a passing baseline. If using a shell with `set -e`, explicitly capture the baseline's status before running the candidate.

## Exactly what is compiled

`reference_sources` contains a minimal source snapshot, not a second maintained implementation. Its `snapshot_manifest.json` gives each original path and hash, selected line range, and compiled hash. Full files are included for the detector, HRV helper, protocol dependencies and staging dependencies. For Linux portability only these unchanged source selections are made:

- The Foundation prefix of `AnalysisTypes.swift` before `StressSplit`.
- Complete `Sex`, `LiveSample`, and `WristContactState` declarations.
- The unchanged prefix of `HistoricalCaptureRecovery.swift` containing the actual `merged()` helper; the enclosing enum's closing brace is appended. Unrelated archive I/O depends on SQLite/app infrastructure and is excluded.

No algorithm expression is replaced by a test stand-in. The integrated mode selects the same source areas from the current checkout, rather than substituting bundled baseline implementations for production.

The existing suite includes all 14 `SleepBathroomBreakMergingTests`, all 5 `SleepDetectInvalidMotionTests`, and the first 8 `SleepEarlyEveningAndWakeGapRegressionTests`. The original test files are bundled at the reference revision. `prepare_existing_tests.py` removes only the app-module import, adds Foundation for direct-source linking, and excludes the final early-evening test at its named function boundary. That excluded test needs the wider `CaptureSummary`/`DailyAnalysis` app environment. All 27 included bodies and fixture expressions remain unchanged.

The two added tests live in `SleepDetectFragmentEntryReproducer.swift`. This research runner does not register or modify application tests.

## Fixture and interpretation

All values below are invented *test inputs*, openly labelled synthetic, at one record per second. They are not fabricated device measurements.

| Interval in Asia/Kolkata | HR | Dynamic acceleration | Band sleep-state test input |
|---|---:|---:|---:|
| December 5, 2026, 22:30–23:00 | 90 BPM | 0.20 g | 0 |
| 23:00–23:50 | 55 BPM | 0.007 g | 2 |
| 23:50–December 6, 00:00 | 80 BPM | 0.10 g | 3 |
| 00:00–04:00 | 55 BPM | 0.007 g | 2 |
| 04:00–04:30 | 90 BPM | 0.20 g | 0 |

The motion interruption exceeds the detector's existing five-minute closing allowance and remains below its workout-motion veto. The actual merge helper accepts the two supplied candidate periods under its existing rules. The full detector on the original source nonetheless starts the returned period at midnight, because the 50-minute candidate was discarded before merging. The patch returns the existing-rule-consistent 23:00 start. The one-hour output difference includes both the first 50 minutes and the 10-minute interruption.

The expected start is a software contract assertion. It is not a PSG label, a claim that every still interval is sleep, or proof of the owner's reported late start. Short candidate admission can also affect low-motion early-evening periods that satisfy the detector's existing segment rules. These remain reasons to replay retained direct-band records and test the preserved-history upgrade path on device.

## Summary and integrity

```bash
python3 tools/research/sleep_reliability/detector/summarize_results.py
python3 tools/research/sleep_reliability/detector/manifest.py --check
```

The summary parses real native output and verifies that the integrated detector hash is exactly the bundled original plus supplied patch. The SHA-256 inventory includes all package files except the manifest itself and disposable Python bytecode. Generate a new inventory only when intentionally creating a new artifact revision.

This package does **not** establish full iOS build/test/IPA success, BLE/background behavior, SQLite persistence, UI publication, sleep-stage accuracy, respiratory accuracy, SpO₂ accuracy, or PSG agreement. Those gates remain separate. No production file is changed by this runner, and no commit, push or publication is performed.
