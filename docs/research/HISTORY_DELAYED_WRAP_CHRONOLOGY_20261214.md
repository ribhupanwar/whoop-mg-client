# Delayed historical sequence wrap chronology regression — 2026-12-14

Base: b3d258b208a13510a34bc504835741e407f1408d. The independent sensor integration PR #639 remains unchanged.
Pinned 50.41.1.0 firmware publication block increments the shared context
index after its revision routes, and R26 copies its selected prepared ring
record's embedded header. Reference firmware is not assumed equivalent to
installed 50.44.1.0. The retained sequence-archive audit includes 23 R18/R26
same-index/same-epoch/same-subsecond candidate pairs. The primary evidence
identity already includes source, revision, epoch, subsecond, sequence and
payload; no global-index deduplication change justified. A separate retained
17-index gap audit reports 17 unique Python-reference full-field matches;
native equivalence remains unverified. No health rows or raw captures included.

The tracker already requires nondecreasing observed Unix time for a reboot
reset, but its two wrap heuristics ignore the same chronology predicate.
For synthetic high-index observation, an older low-index observation
incorrectly resets the epoch; the next ordinary high-index observation
then creates a false large-gap budget failure. Require the existing
non-earlier timestamp predicate for both wrap hypotheses. Actual later
or same-second wrap and reboot paths, gap recovery, bounded gap tracking,
record retention and hardware acknowledgment rules remain unchanged.
This is not proof of physical counter wrap width, epoch assignment for
arbitrary delayed frames, or a clock reset accompanied by counter wrap.

Isolated Linux Swift harness compiled and executed the exact production
observeGlobalSequenceHeader method (FNV-1a 6871a696 before, 34207fd4 after),
with a minimal enclosing state struct matching the method dependencies.
13 synthetic assertions: 9 pass/4 fail before, 13 pass/0 fail after.
The four reproduced failures are delayed old low index and subsequent
ordinary continuation for each of the two heuristic wrap widths. Three
native XCTest regression methods added, full repository CI and physical
replay not yet executed. No change to physiological scoring, raw storage,
BLE commands, or firmware settings. The raw hydration conflict provenance
audit is a separate issue; no speculative changes in this patch.

## Follow-up: epoch boundary and gap ownership

Previous head 715b66b18ff77c7a95fe8cd88e9dd9705ecbe382 still permitted a delayed high-index observation after a heuristic wrap/reset to advance the new epoch's cursor. Gap recovery also happened before reset classification, allowing an old-epoch index or a new reset candidate to remove the wrong gap. Retain an in-pass epoch-start Unix timestamp after accepted rollover/reset; observations strictly before it do not modify current-epoch sequence state. Use a shared guarded gap-recovery helper in the header and V18 sample paths, and classify epoch transitions before recovering gaps. Older V18 samples continue through the unchanged timestamp-slot retention/quality decision. Earlier-epoch gaps remain unresolved, so this is not a new trim authorization. The boundary clears on an independent pass. Same-second ambiguous observations and real backward clock adjustments are not resolved by this change; the original reset heuristics remain heuristics, not verified physical epoch IDs.

Exact complete tracker declarations compiled in an isolated Linux Swift harness using minimal synthetic V18 sample/digest/quality dependencies (not the native physiological decoder). FNV-1a: baseline 78e1d2c1, candidate da8bd756. Across 40 checks, baseline 23 passed/17 failed; candidate 40 passed/0 failed. Includes both heuristic wrap widths, equal/forward timestamps, delayed old high and low indices, old/new epoch gap collision, V18 retention/replay, reset candidate with existing old gap, independent pass reset, ordinary gap recovery and bounded gap budget. Three additional native XCTest regression methods added; these require iOS CI. Physical MG replay and combined-main build remain pending. No physiology formula, raw storage, BLE command, or hardware ACK permission changed.
