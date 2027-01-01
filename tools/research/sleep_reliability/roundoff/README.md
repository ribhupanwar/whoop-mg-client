# Near-complete duration: native roundoff regression bundle

## Result and scope

The integrated checkout passes all **seven unchanged XCTest methods**. The same tests against immutable main commit `8d226f5c7a53ac6d262edb821a5755a4a39b8e09` reproduce two failing methods: an exact 60-second unknown interval in a 100-minute window and an exact 120-second unknown interval in a 200-minute window. Both are intended boundary cases for the existing policy. The other five methods pass before and after.

| Source | Algorithm version | Executed methods | Failed methods | XCTest assertion failures | Process exit |
|---|---:|---:|---:|---:|---:|
| Immutable `8d226f5c7a53ac6d262edb821a5755a4a39b8e09` | 14 | 7 | 2 | 6 | 1 |
| Integrated `WORKTREE` snapshot over that commit | 15 | 7 | 0 | 0 | 0 |

Six assertions fail across the two baseline methods because each method checks both the optional estimate and its display value; `XCTUnwrap` also propagates an error to `XCTAssertEqual`. This is two failing scenarios, not six independent defects. Raw XCTest output is retained unchanged in `evidence/*.test.log`.

**Evidence classification:** confirmed source behavior and reproducible synthetic numerical failure, followed by native source-level regression verification. These fixtures are aggregate `SleepStaging` inputs. They do not establish the frequency of this defect in real nights or explain every missing sleep score.

## Reproduction from any working directory

Requirements: Python 3 with its standard library, Git, and a Swift compiler providing Foundation and XCTest. Recorded runs used Swift 6.0.3 on Linux x86_64. Both recorded commands were launched from `/tmp`, with repository and compiler paths supplied explicitly.

Set these two paths to the local repository and compiler; no `cd` is required:

```bash
STRAP_ROUNDOFF_REPO=/absolute/path/to/whoop-mg-client
STRAP_ROUNDOFF_SWIFTC=/absolute/path/to/swiftc
python3 "$STRAP_ROUNDOFF_REPO/tools/research/sleep_reliability/roundoff/run.py" \
  --repo "$STRAP_ROUNDOFF_REPO" \
  --ref WORKTREE \
  --swiftc "$STRAP_ROUNDOFF_SWIFTC" \
  --output /tmp/strap-roundoff-integrated.json
```

Expected on the integrated patch: exit 0, seven executed methods, zero failures. The default test path is `ios/StrapTests/SleepNearCompleteBoundaryTests.swift`, resolved relative to `--repo`. An alternative test location may be supplied with `--xctest-file`; relative paths remain relative to `--repo`.

Run the same tests against the immutable baseline without switching branches or altering the worktree:

```bash
python3 "$STRAP_ROUNDOFF_REPO/tools/research/sleep_reliability/roundoff/run.py" \
  --repo "$STRAP_ROUNDOFF_REPO" \
  --ref 8d226f5c7a53ac6d262edb821a5755a4a39b8e09 \
  --swiftc "$STRAP_ROUNDOFF_SWIFTC" \
  --output /tmp/strap-roundoff-baseline.json
```

**Expected baseline exit is 1.** Compilation succeeds, then the two boundary methods fail. The supplied test file comes from the local repository in both runs; production source comes from the selected Git ref or the worktree. Their independent hashes are recorded.

The runner emits result JSON, `.test.log`, `.build.log`, and `.manifest.json` beside the requested output. The manifest records the resolved Git commit, selected ref, algorithm version, complete input-file hashes, exact extracted-source hashes, unchanged original test hash, compiler version and command, and output hash. `WORKTREE` is explicitly a byte snapshot of local files; its HEAD commit alone does not identify those changes. Temporary Swift sources, executable, and compiler cache are deleted after execution. Paths and timestamps vary between runs; test outcomes and source hashes are the reproducibility targets.

To verify the supplied bundle hashes from any directory:

```bash
python3 - "$STRAP_ROUNDOFF_REPO/tools/research/sleep_reliability/roundoff" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
for row in (root / 'MANIFEST_SHA256.txt').read_text().splitlines():
    digest, name = row.split('  ', 1)
    assert hashlib.sha256((root / name).read_bytes()).hexdigest() == digest, name
print('All bundle hashes verified')
PY
```

## What is compiled

The test executes the actual Swift helper implementation, with its surrounding computed properties, rather than a Python transcription. Only these exact source slices are compiled:

1. `AnalysisTypes.swift`: everything before `struct StressSplit:`.
2. `SleepSession.swift`: everything before `/// Match only overlapping refinements`, including `nearCompleteAsleepHours`, canonical duration, display formatting, and completeness properties; one closing brace is appended.
3. `SleepCoach.swift`: the exact `CoachFormat` enum, with `import Foundation` prepended.
4. The existing seven-method `SleepNearCompleteBoundaryTests.swift`: only `@testable import Strap` is removed because the tests and source slices are compiled into one executable. Test bodies and assertions are unchanged. A generated `XCTMain` entry point enumerates the methods.

The native harness does **not** build the Strap iOS target or execute the lower `SleepSession` detection/staging constructors, full detector, Viterbi stager, database, persisted upgrades, Combine publication, SwiftUI, hardware, or PSG. It cannot prove Python/Swift feature parity or an end-to-end score/UI repair. Those remain separate acceptance checks.

## Regression coverage

The tests verify the two exact boundaries now produce labelled display estimates while canonical `asleepHours` and efficiency remain unavailable for incomplete sessions. They also verify that one real second over either policy limit is rejected; 95% HR coverage still permits an interior estimate, while 80%, 94.9%, and NaN coverage do not; negative and nonfinite stage durations remain rejected; overcount and an empty window remain rejected; and a complete eight-hour session retains its canonical duration without an estimate. The tests do not make a blanket claim about every malformed HR coverage value.

The numerical patch retains both the 120-second and 1% limits. It uses a small ULP-scaled arithmetic allowance:

```swift
let limit = min(120.0 / 3600, total * 0.01)
let roundoff = 4 * (total.ulp + asleep.ulp + awake.ulp + limit.ulp)
guard roundoff < 1.0 / 3600, unknown <= limit + roundoff else { return nil }
```

No physiological threshold, staging weight, or Recovery input is tuned by this change.

## Version 15 interaction

The helper has no conditional branch on `version`; all integrated fixtures are constructed with `SleepSession.algorithmVersion == 15` and pass. The separate detector correction is the reason given by the integrated version comment (`SleepSession.swift`, lines 20–22). The duration estimate remains display-only in this helper; accepting it does not make the session complete.

The existing cache and upgrade source connects the version change as follows. These are source-review observations, **not executed database/upgrade tests**:

- `HistoryAnalysisCache.swift`, lines 24–31 and 47–69: the night context contains `SleepSession.algorithmVersion`; the context is hashed into the cache fingerprint. Changing the version changes the requested fingerprint for otherwise identical inputs.
- `SleepUpgradeReconciliation.swift`, lines 20–24, 58–60, and 77–79: current build stamps carry the version; a changed algorithm version or older saved session requests reconciliation.
- `SleepUpgradeReconciliation.swift`, lines 166–180: the existing stale-session policy can return an incomplete fresh replacement for an older unedited session when the specified overlap and sample-count checks pass. Version 14 sessions become eligible for that existing policy after the bump. Retained-history and device upgrade acceptance therefore still matter; seven duration-helper tests do not verify this flow.

Reviewed source hashes at the integrated run:

| File | SHA-256 |
|---|---|
| `ios/Strap/Analysis/SleepSession.swift` | `6a1d923557756a53f0cbf599a30ae495270f344123922518756b022fa99921a0` |
| `ios/Strap/Analysis/HistoryAnalysisCache.swift` | `6ac0f80a5a244fc9630bbefbabca4ba9038dcbd0d5bb3452ad9977a98168e53d` |
| `ios/Strap/Analysis/SleepUpgradeReconciliation.swift` | `9f23fe805a854ed4b7d579bb0abfcbe05733c2c575d9839d42ef021a1358524a` |
| `ios/StrapTests/SleepNearCompleteBoundaryTests.swift` | `32d68de2e609ebb6764bd8e274478cf74093ed12e27aecad2f0a43d0c0f83459` |

No production or test file was edited while producing this verification bundle. It contains scripts, documentation, and raw evidence only; no compiled binaries or private captures.
