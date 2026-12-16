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

## Follow-up: publish sequence accounting on every verdict and revision

The production BandLink duplicate path returned before copying recovered gap state into its public counters; the richer-retransmission path likewise omitted the update. Deep-revision observations updated only the sequence metric, not the combined packet gap count or incomplete-history reason. The final completion path also reads the published sequence count, so stale accounting could keep an otherwise recovered transfer marked incomplete. A shared projection now runs immediately after the existing tracker observation/evaluation, before any verdict-specific return. It keeps all gap counts and recovered counts consistent, and clears only a resolved sequence-gap reason (never an unrelated persistence or corruption reason). It does not clear the persistent incomplete flag early, change raw retention, alter the tracker, or change hardware ACK eligibility conditions.

Isolated Linux Swift replay compiled the exact prior #642 tracker (FNV-1a da8bd756), synthetic sample/quality/digest dependencies, original projection statements with minimal surrounding adapters, and the exact new production projection method (FNV-1a b458a681). Baseline 40/64 checks passed; updated 64/64 passed, 24 reproduced failures eliminated. Covers duplicate and richer same-slot gap recovery, mixed revisions, missing-count preservation, independent incomplete reasons, and ordinary recovery. Two native BandLink XCTest methods added using synthetic inner frames; full native CI and physical verification remain pending. No physiological scoring or BLE command changes. This follow-up updates the existing draft PR rather than opening another backlog item.

## Follow-up: preserve independent failure reasons and refresh partial recovery

V3's shared counter projection still replaced an independent existing failure reason when a new sequence gap opened, and left the original index list displayed during partial recovery. Update the sequence-owned reason whenever the outstanding count changes, without replacing another reason. Keep the existing conservative clear condition (no missing or corrupt frames) and persistent incomplete flag. The ACK gate, tracker, storage and physiology remain unchanged.

Expanded the isolated Linux Swift replay to compile exact V18Decoder (FNV-1a b4ba3dc5), BandRecordHeader (613783d5), Spo2CandidateKind (125956a6), production wearing getter (0c447fab), CanonicalRecordDigest (51057ddd), SlotQualitySignature (d68716f2), HistoryRecordDedupTracker (da8bd756), and the old/new BandLink projection methods (b458a681 / 02e0a97d). The model adapter uses all production decoded field types/order and auxiliary-byte construction; unrelated model accessors and Codable are not tested. OpenSSL provides the same SHA-256 primitive on Linux, verified against the abc known vector. Synthetic 112-byte R18 fixtures are decoded by the actual decoder; R26 header observations use the exact shared header reader, not full R26 signal decoding. Both same-slot duplicate and richer verdicts are verified with actual production digest/quality logic. 105 assertions executed: baseline 96 pass / 9 fail, candidate 105 pass / 0 fail. The 9 failures cover stale partial gap lists and replacement of an independent reason on gap increase and subsequent recovery. Two existing native BandLink fixture methods extended and one additional native transfer-reason regression added; full iOS CI and physical MG replay are still pending. No new PR, no production physiological, storage, BLE, or hardware trim permission changes.
