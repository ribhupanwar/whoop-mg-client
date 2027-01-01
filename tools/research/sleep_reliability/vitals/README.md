# Vitals availability regression evidence

This bundle reproduces three narrow availability and diagnostic defects without
changing respiratory estimation thresholds, oxygen calibration, or sleep scoring.
It includes the exact XCTest fixtures, a source-extracting native Swift runner,
review patches, raw before/after logs, source hashes, and the source review.

## Executed result — revision 2

Revision 2 adds one regression for a wall-clock-valid interval that never reaches
an eligible spectral analysis window. The current fixture suite contains **15
XCTest cases**. The original 14-case evidence remains intact; see
`REVISION_HISTORY.md` and `revisions/01_before_window_eligibility_fix/`.

| Source | Native XCTest result | Evidence |
|---|---|---|
| Unchanged main `8d226f5c7a53ac6d262edb821a5755a4a39b8e09` | 15 executed; 11 failing cases containing 22 failed assertions | `evidence/revision2_baseline_main/` |
| Previous integrated source, before the eligibility-reason correction | 15 executed; exactly 1 failed assertion in the new case | `evidence/revision2_before_reason_fix/` |
| Actual integrated source after the reason-only correction | 15 executed; 0 failures | `evidence/revision2_integrated_worktree/` |
| Historical unchanged main, original suite | 14 executed; 10 failing cases containing 21 failed assertions | `evidence/before_main/` |
| Historical isolated copy with revision-1 patches | 14 executed; 0 failures | `evidence/isolated_patches/` |
| Historical integrated source, original suite | 14 executed; 0 failures | `evidence/integrated_worktree/` |

The 22 baseline assertions are repeated checks of the targeted behaviors, **not
22 distinct bugs**. The new regression specifically fails against the previous
integrated patch; the other 14 cases still pass there. Both 15-case working-tree
runs used the actual two files in `ios/StrapTests/`. The current bundled fixtures
are byte-identical to those tests. The corrected integrated run was invoked from
`/tmp` with an explicit repository argument.

All executions used Swift 6.0.3 for Linux. The revision-2 integrated source
compiled in 14.89 seconds; its 15 XCTest cases completed in 0.208 seconds.
SwiftPM also prints an unrelated Swift Testing summary of zero tests after
XCTest. The relevant result is the XCTest `Executed 15 tests` line.

`native_before_after_summary.json` retains historical counts and adds a
`revision2` section with the new raw-log-derived outcomes. Each run's
`manifest.json` records source SHA-256 hashes, exact extraction ranges, generated
Swift hashes, compiler identity, and test hashes. The integrated manifests also
record the runner hash, repository HEAD, and explicit working-tree source mode.
A HEAD hash alone does not identify uncommitted source; the per-file hashes do.

## What is covered

1. A saved, qualified respiratory value remains visible after the user's current
   timezone maps its wake time to another date. The recorded timezone is preferred;
   a legacy current-calendar key is accepted only with identical physical session
   bounds. Invalid or absent recorded zones use the supplied calendar.
2. Aliases of the current physical session cannot enter that session's own prior
   baseline. Exact bounds and existing metric qualification remain required.
3. The actual respiratory rejection reason survives optional-field Codable
   round trips and the daily-row merge. The reason stays with its rate/windows
   group, clears on successful recomputation, and is not taken from another night.
4. The unavailable reading exposes this reason even when seven previous nights
   have established a reference range. A chart-only imported respiratory rate
   does not inherit a local estimator's failure explanation.
5. A flat 900-second signal is still withheld, but its explanation no longer
   claims that 900 seconds is shorter than 150 seconds. A genuinely short signal
   retains its duration explanation. A supported synthetic 15 rpm signal still
   returns 15 rpm with three accepted windows.
6. A 150-second recording containing one 800 ms RR per observed second passes
   the existing 80% coverage gate but reconstructs only 120 seconds, so no window
   is attempted. It now reports that no continuous segment met the analysis
   window requirements, rather than claiming modulation was examined and absent.
   The eligibility gate and withheld rate are unchanged.
7. The oxygen measurement remains unavailable even when an unvalidated candidate
   is present. No candidate is promoted to calibrated SpO2.

These are software behavior regressions using synthetic inputs. They are not
hardware, respiratory accuracy, sleep staging accuracy, or PSG evidence.

## Reproduction prerequisites

- Python 3.10 or newer, Git, and a working Swift toolchain. No Python packages or
  Swift package dependencies are downloaded.
- A repository containing the pinned git objects and the inspected source tree.
  The bundle intentionally does not duplicate the whole application repository.
- Swift 6.0.3 was used for the recorded results. Supply the full `swiftc` path if
  the toolchain is not on PATH; the adjacent `swift` executable runs XCTest.

Set these shell variables to your local paths. No command requires the original
workspace path:

```bash
STRAP_REPO=/absolute/path/to/whoop-mg-client
VITALS_BUNDLE=/absolute/path/to/vitals
VITALS_SWIFTC=/absolute/path/to/swiftc
VITALS_OUTPUT=/absolute/path/to/new-results
VITALS_BASE=8d226f5c7a53ac6d262edb821a5755a4a39b8e09
```

### Test the actual working source

```bash
python3 "$VITALS_BUNDLE/run_vitals.py" \
  --repo "$STRAP_REPO" --ref "$VITALS_BASE" --working-tree \
  --swiftc "$VITALS_SWIFTC" --tests \
  --output-dir "$VITALS_OUTPUT/integrated"
```

`--tests` uses the two fixtures shipped with the bundle. To use the repository's
actual test files, as in the recorded integrated run, replace `--tests` with:

```bash
  --test-file ios/StrapTests/HealthMonitorNightBindingRegressionTests.swift \
  --test-file ios/StrapTests/RespirationAvailabilityRegressionTests.swift
```

Relative `--test-file` paths resolve against `--repo`; absolute paths are also
accepted. `--working-tree` reads actual bytes from `--repo`, checks that they did
not change during snapshot construction, and compiles that snapshot. It does not
switch branches, edit the repository, or require a clean worktree.

### Reproduce the failing baseline

```bash
python3 "$VITALS_BUNDLE/run_vitals.py" \
  --repo "$STRAP_REPO" --ref "$VITALS_BASE" \
  --swiftc "$VITALS_SWIFTC" --tests \
  --output-dir "$VITALS_OUTPUT/before"
```

This command is expected to exit nonzero because the same 15 tests expose the
original defects. Compilation must succeed; the expected baseline is 11 failing
test cases and 22 failed assertions, not a compiler error. JSON fixtures allow
the old model to decode and ignore the then-unknown reason field, so its behavior
can be asserted without adding that field to the baseline source.

### Reproduce the isolated patches

First regenerate the review-only patch files. This script writes only its output
directory, never application source:

```bash
python3 "$VITALS_BUNDLE/prepare_patches.py" \
  --repo "$STRAP_REPO" --ref "$VITALS_BASE" \
  --output-dir "$VITALS_OUTPUT/generated-patches"
```

The recorded reproduction produced all three current patches and the patch
manifest, and their cumulative source bytes match the integrated worktree; see `evidence/revision2_patch_generation.json`. Each patch was
generated against the unchanged base. Their hunks do not conflict and may be
applied in numbered order to a separate copy. Individual before/after hashes in
`patch_manifest.json` describe each patch in isolation;
`patch_application_manifest.json` records the cumulative result.

The following creates a new temporary source copy; it does not modify your
repository:

```bash
VITALS_COPY=$(mktemp -d)
git -C "$STRAP_REPO" archive "$VITALS_BASE" | tar -x -C "$VITALS_COPY"
for VITALS_PATCH in "$VITALS_BUNDLE"/patches/*.patch; do
  git -C "$VITALS_COPY" apply --check "$VITALS_PATCH"
  git -C "$VITALS_COPY" apply "$VITALS_PATCH"
done
python3 "$VITALS_BUNDLE/run_vitals.py" \
  --repo "$STRAP_REPO" --ref "$VITALS_BASE" --source-dir "$VITALS_COPY" \
  --swiftc "$VITALS_SWIFTC" --tests \
  --output-dir "$VITALS_OUTPUT/isolated-patches"
```

`--source-dir` uses the supplied files and falls back to the pinned git ref for
paths absent from that directory. It is mutually exclusive with `--working-tree`.

### Reproduce the source observations

Omit test arguments to execute the native Swift JSON probe:

```bash
python3 "$VITALS_BUNDLE/run_vitals.py" \
  --repo "$STRAP_REPO" --ref 5ef3e32d442843d3a469af88110c03565fad90c8 \
  --swiftc "$VITALS_SWIFTC" \
  --output-dir "$VITALS_OUTPUT/source-probe"
```

This matches the historical source review. The baseline source probe includes
flat RR, a clean synthetic 15 rpm waveform, absent motion, repeated RR gaps,
duplicate order, timezone changes, candidate oxygen, and canonical/immediate-row
precedence. All synthetic inputs are literal code in `run_vitals.py`; no private
captures are required. The 15 rpm waveform is a test fixture, not a calibration
or a validated physiological model.

The JSON probe's `matched_saved_row_precedence` scenario intentionally leaves the
session-recorded timezone separate from a day key generated in the process's
current timezone. Record and compare that field with its own input date key and
environment in mind; the targeted timezone behavior is explicitly tested using
fixed India/Los Angeles calendars in XCTest.

## Native execution boundary and adapters

The runner copies complete `V18Record.swift`, `Gen5Frame.swift`,
`BandChecksums.swift`, and `HealthMonitor.swift`. It extracts unchanged
top-level declarations for `Respiration`, relevant model types, `WhoopImportedDay`,
and `WristContactState`. Exact methods for RR duplicate preference, candidate
oxygen aggregation, date keys, recorded-zone selection, daily-row lookup/merge,
and the AppStore health projection are compiled inside minimal type wrappers.
Every extraction has a source line range and hash in the manifest.

Three explicit adapters make this Foundation-only subset executable on Linux:

- `SleepSession` contains the actual stored-member declarations copied unchanged
  from source. It does not execute full session construction, sleep detection,
  mutation, reconciliation, or persistence.
- `CaptureSummary` contains only `latestSleepPublicationPending` and
  `latestSleepSession`, the inputs consumed by the copied projection method. It
  does not perform canonical-session selection.
- `NightTemperature` supplies the exact source constant used by the reading.

The runner writes a temporary SwiftPM package and removes it after execution.
No binaries are shipped in this bundle. XCTest uses SwiftPM's tools-version 5.9
language settings with the Swift 6.0.3 compiler; this is not an iOS target build
or a Swift 6 strict-concurrency verification.

`BandLink` producers, the active SwiftUI branch, snapshot write scheduling, and
Combine delivery were traced in source but are not compiled by this harness.
Both producer assignments and the active-grid condition were checked separately
in `patch_application_manifest.json`. Codable tests exercise schema compatibility,
not disk durability. Bluetooth ingestion, iOS view rendering, process termination,
timezone changes on a physical phone, and the owner's actual failing night still
require app/device validation. This bundle does not identify the cause of every
reported missing respiratory night.

## Evidence index and integrity

| Path | Contents |
|---|---|
| `SOURCE_REVIEW.md` | End-to-end source findings and qualifications |
| `run_vitals.py` | Native source extraction, probe, and XCTest runner |
| `prepare_patches.py` | Regenerates three review patches from the pinned base |
| `fixtures/` | The same 5 health-binding and 10 respiratory tests |
| `patches/` | Narrow source patches, kept separate by purpose |
| `evidence/source_probe/` | Historical native observations and source identity |
| `evidence/before_main/` | Historical 14-case compiling baseline and failures |
| `evidence/isolated_patches/` | Passing isolated source-copy run |
| `evidence/integrated_worktree/` | Historical passing 14-case integrated snapshot |
| `evidence/revision2_baseline_main/` | Current 15-case main baseline and failures |
| `evidence/revision2_before_reason_fix/` | New case fails against previous integrated reason |
| `evidence/revision2_integrated_worktree/` | Current 15-case passing integrated snapshot |
| `evidence/patch_generation.json` | Historical revision-1 patch reproduction |
| `evidence/revision2_patch_generation.json` | Current patches reconstruct integrated source bytes |
| `REVISION_HISTORY.md` | Explicit old/new boundary and historical reproduction |
| `revisions/01_before_window_eligibility_fix/` | Complete immutable revision-1 bundle |
| `native_before_after_summary.json` | Log-derived case names and counts |
| `MANIFEST_SHA256.txt` | SHA-256 for all bundled files except itself |

Historical manifests retain original absolute paths and temporary build paths as
provenance; those paths are not reproduction dependencies. Verify delivered bytes
from the bundle directory using `sha256sum -c MANIFEST_SHA256.txt`. Direct fresh
runs to a separate output directory to preserve the recorded evidence and hashes.
