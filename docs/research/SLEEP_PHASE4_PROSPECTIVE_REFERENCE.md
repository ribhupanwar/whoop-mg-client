# Sleep Phase 4: parity diagnostics and prospective reference

This is research tooling only. The native onset, sleep algorithms, BLE,
archive, freeze policy and historical eligibility gates are unchanged.
No staging ablation or wake-extension experiment was repeated.

## What was reproduced

The production Python detector can split a continuous motion run at its
HR transition gate even when the stored motion records have no material
gap. Current Swift also calls a guarded nocturnal merge after splitting.
The private replay was insufficient to settle whether the splits
represent distinct sleep bouts or what Swift publishes on identical
inputs. When the native reference or independent evidence is unavailable,
keep fragmented matches excluded; do not force agreement.

The synthetic iPhone XCTest now checks the ordered mapped and canonical
row receipts and tests four paired, two-record duplicate-selection probes
in both orders, plus an onset discriminator with a quiet-awake lead.
It reports input/selector/detector divergences separately from publication.
Synthetic receipts must not be described as a replay of a personal night.
The focal disagreement still requires the same private snapshot
on a native Mac and separate prior-state/cache evidence if the divergence
only appears at publication. On the owner's private Mac, use
`bash tools/sleep_focal_native_local.sh "$SNAPSHOT" "$DEVICE_TYPE_ID" "$RUNTIME_ID"`
with Xcode 26.2 and XcodeGen (the simulator identifiers come from
`xcrun simctl list`). This refuses CI and never creates a workflow input.
The XCTest writes a local attachment; the fresh publication is cacheless
and intentionally is not a replay of a previously published app session.

## HealthKit reference

The input is a local STRAP diagnostic `persisted-records.plist` with the
`strap.appleHealth.import.samples.v1` entry, not an arbitrary Apple export
XML file and not the WHOOP CSV. Only the exact WHOOP source bundle and
SleepAnalysis type qualify. UTC epoch microseconds preserve offsets and
subseconds. IST dates use the last instant in the half-open reference
window, including exactly-midnight ends. Explicit Awake and Asleep
Unspecified are the only binary labels. In Bed supplies a reference
window, not a label. The adapter removes exact duplicates, unions
same-label overlaps without double-counting and marks opposing overlaps
as contradictory, not as sleep or wake. Uncovered time is unknown.
Light, Deep and REM reference labels are not inferred.

## Prospective procedure (local only)

Use distinct full, clean preselected Git commit IDs. Run the following
from the tooling checkout, with all contract, receipt and report paths
outside **all** Git worktrees. Keep the displayed freeze digest in a
separate local record before collecting or looking at new nights:

```powershell
python -B tools/sleep_prospective_validation.py freeze --baseline BASE_SHA --candidate CANDIDATE_SHA --after "2026-12-22T00:00:00+05:30" --output PRIVATE/frozen.json
python -B tools/sleep_prospective_python_replay.py --worktree BASE_TREE --arm baseline --contract PRIVATE/frozen.json --contract-sha256 FREEZE_SHA --archive PRIVATE/history.sqlite --healthkit PRIVATE/persisted-records.plist --output PRIVATE/baseline.json
python -B tools/sleep_prospective_python_replay.py --worktree CANDIDATE_TREE --arm candidate --contract PRIVATE/frozen.json --contract-sha256 FREEZE_SHA --archive PRIVATE/history.sqlite --healthkit PRIVATE/persisted-records.plist --output PRIVATE/candidate.json
python -B tools/sleep_prospective_validation.py score --contract PRIVATE/frozen.json --contract-sha256 FREEZE_SHA --archive PRIVATE/history.sqlite --healthkit PRIVATE/persisted-records.plist --baseline PRIVATE/baseline.json --candidate PRIVATE/candidate.json --output PRIVATE/per-night.json
```

The actual cutoff is the later of freeze time and the supplied
timestamp. This excludes the seven previously viewed holdouts by design.
Use a sealed read-only SQLite snapshot (no active WAL). Both replay
receipts bind the frozen revision, freeze digest and content of the same
SQLite and HealthKit inputs. The Python producer runs the frozen
checkout's real Python detector/stager and maps its produced labels to
binary states; it does not run Swift or substitute missing sensor values.
Other trusted runners can emit the same receipt schema:
`schema`, `revision`, `contract_sha256`, `archive_sha256`,
`healthkit_sha256`, and `sessions` (half-open `start`/`end` and
`binary_intervals` of `start`, `end`, `label`). Receipt binding detects
mixups, not fabricated or independently unverified evaluator outputs.

A reference must have a single unambiguous In Bed window per IST date,
1Ã¢â‚¬â€œ16 hours wide, at least 80% distinct archive-second coverage, and at
least 80% explicit binary-label coverage without conflicts. Each arm
must independently have a unique session with at least one hour of
overlap. A candidate cannot be shared across windows. An arm that omits
predictions on explicitly labeled time is visible but cannot rank as a
paired result. Reports distinguish In Bed timing deltas from binary
sleep/wake duration deltas on commonly labeled time. No clinical or
four-class accuracy is claimed. No new prospective nights have yet
qualified or been evaluated.
