# Independently executable sleep reliability candidate

**Integration ownership:** `fix/sleep-recording-reliability`. Classification PR
**#516 does not apply this patch to production**. This directory preserves the
independently tested candidate, exact regression inputs and a reproducible
handoff for the reliability worker. Existing overlapping work must be reviewed
before integration; do not apply a duplicate fix blindly.

## Contents and bounded changes

`candidate.patch` changes exactly four files against checkpoint
`87dae547c78f28668c7702e56892540724a6d6bd`:

| File | Candidate behavior |
|---|---|
| `ios/Strap/Analysis/SleepDetect.swift` | Lets nocturnal runs meeting the existing 45-minute fragment threshold reach the existing downstream gates; preserves final `minSleepS`, wear, activity and coverage requirements |
| `ios/Strap/Analysis/Respiration.swift` | Reports the actual unavailable-reason category when enough continuous duration exists but no respiratory peak is accepted; no rate or acceptance arithmetic changes |
| `ios/Strap/Analysis/CaptureAnalysis.swift` | Prefers the recorded wake timezone for exact-window measurement lookup, with an exact-bounds caller-calendar fallback |
| `ios/Strap/Analysis/HealthMonitor.swift` | Uses that lookup and excludes duplicate representations of the current night from historical baselines |

`CANDIDATE_MANIFEST.json` pins baseline and candidate source SHA-256 hashes, the
patch SHA-256, and all three regression-file hashes. The files in `tests/` are
byte-for-byte copies of the authored XCTest files. They sit outside app test
discovery intentionally; production integration must place them in its own
`ios/StrapTests` tree and run the full target.

The candidate does not change session/cache versions. The integration worker
must review its actual fingerprint and migration policy, replay earlier correct
nights, and preserve edited sessions. See
`docs/research/SLEEP_CACHE_INVALIDATION.md` and
`docs/handoff/INDEPENDENT_RELIABILITY_REVIEW.md` for integration observations.

## Reproduce without changing the working checkout

Requirements: Python 3.12 or newer, Git with the pinned checkpoint available,
and a Swift toolchain providing both `swiftc` and its sibling `swift`. No Python
third-party packages, physical capture or credentials are needed.

From the repository root:

```bash
SWIFTC=/absolute/path/to/swiftc \
python tools/research/reliability_handoff/run_candidate.py \
  --output /tmp/strap-reliability-candidate-results
```

Alternatively supply `--swiftc /absolute/path/to/swiftc`. The runner archives
the pinned commit into a temporary directory, checks baseline hashes, runs
`git apply --check` there, applies the patch there, verifies candidate hashes,
and copies the exact bundled tests. It never checks out, resets, stages or edits
the current branch. No source is fetched during execution. If the baseline is
not locally available, fetch the classification branch through the authorized
repository workflow before rerunning.

The runner invokes the existing native harnesses with `--source-dir` pointing
at that temporary candidate. It records compiler/source/test hashes and exit
codes in the output directory. Absolute temporary paths in manifests identify
the executed run; their directories are intentionally deleted on completion.
`driver_checkout_commit` identifies the checkout supplying the harness; the
pinned baseline plus patch and source hashes identify the tested candidate.

## What executes

| Check | Count | Scope |
|---|---:|---|
| New nocturnal-fragment XCTest | 9 | Full actual detector entry point; positive sequence plus isolated, short, daytime, missing, off-wrist and active-gap negatives |
| New respiration-reason XCTest | 5 | Actual estimator; constant/short/missing/insufficient beat-time and known-modulation controls |
| Existing bathroom-merge XCTest | 14 | Unchanged tests from the pinned archive |
| Existing invalid-motion XCTest | 5 | Unchanged tests from the pinned archive |
| Timezone native checks | 13 | Exact `HealthMonitor`/lookup methods with explicitly declared fixture-only dependency types |
| Bundled HealthMonitor integration XCTest | 6 | Supplied for external iOS integration; **not executed by this Linux subset runner** |

The first four rows execute **33 native XCTest cases** against actual
Foundation-compatible source and exact extracted dependencies. The helper uses
the actual `HistoricalCaptureRecovery.merged` method, not a substituted merge
implementation. The timezone checks are native source-subset comparisons, not
execution of the six full iOS XCTest cases. Neither harness builds the iOS app
or exercises the database, BLE, background execution or UI.

`TZ=UTC` is set for the combined existing suite because an unchanged historical
bathroom test uses UTC fixture timestamps with `Calendar.current`. The new
fragment tests themselves pass explicit Kolkata calendars. The original
ambient-Kolkata failure and the corrected UTC run are preserved under
`tools/research/sleep_classification_native/results/fragment_*`; no assertion or
production timezone guard was weakened to pass that fixture.

The executable probe separately records the five-hour candidate detector
window (23:00–04:00), including its observed ten-minute interruption. A detector
window is not a sleep-duration or PSG accuracy claim. Respiration values and
unavailable reasons are recorded alongside the detector trace.

**Recorded isolated execution:** `results/summary.json` reports all **33 native
XCTest cases passing**, **13/13 timezone subset checks passing**, and
`completed: true` with Swift 6.2.1 on Linux. The native detector probe returns
Unix `1796491800` through `1796509800` exclusive (18,000 seconds). All four
compiled candidate source hashes were checked against `CANDIDATE_MANIFEST.json`.
These counts describe this exact reconstructed patch, not the external
worker's potentially different implementation.

## Before/after evidence and integration limits

Historical baseline/candidate native evidence is described in:

- `docs/research/SLEEP_FRAGMENT_ADMISSION.md`
- `docs/research/STRAP_SLEEP_RELIABILITY_AUDIT.md`
- `docs/research/STRAP_SIGNAL_AVAILABILITY_AUDIT.md`

Existing original-run logs retain their executed commit and source hashes.
The reproducible handoff uses reachable checkpoint `87dae...`, whose four
baseline source files match the recorded baseline source hashes. Rerunning the
bundle writes `summary.json`, `native_regression_manifest.json`, native probe
JSON, timezone subset JSON, and command logs. A successful summary must contain
`native_xctest_passed: 33`, `timezone_subset_checks_passed: 13`, and
`completed: true`; inspect the source hashes as well as the counts.

The independent worker should compare its existing implementation and guards
with this patch, port only missing behavior, integrate the exact applicable
tests, handle cache/session versioning, and run native iOS/IPA and regression CI
against its actual head. Any divergence should be documented rather than
silently treating this isolated result as validation of another implementation.

These are **confirmed source facts and reproducible synthetic failures/fixes**.
No retained private capture, WHOOP hardware, real respiratory measurement or
PSG staging validation is supplied. The candidate does not establish that the
owner's particular missing score, late start, or unavailable metric is repaired.
