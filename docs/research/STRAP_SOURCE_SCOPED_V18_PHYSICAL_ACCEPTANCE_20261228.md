# Source-scoped raw observation shadow census and MG acceptance plan

Inspected exact STRAP draft `8e3c5553fbd9bf5a95aad481b1b369c1e55415ed`
(tree `21d6f440f3b15e3f26afd82c7797e37cae264b63`). This is an additive,
offline research tool, not a change to the acquisition, decoder, persistence,
selection, presentation, physiological algorithms, or activity classifier.
No private archive or live band is required to run the regression tests.

## What the existing archive can and cannot prove

- `HistoryDatabase.swift:93`: `history_sample(unix INTEGER PRIMARY KEY, payload)`
  retains one globally selected decoded V18 sample per second. The tuple does
  not contain a per-row device identity. The existing
  `HistoricalRecordSelection.prefers` chooses based on usability and quality,
  not source; equal-priority conflicting samples can preserve whichever row was
  first. A later preferred band, same-day publication, or current latest
  checkpoint does not establish origin of these rows.
- `revision_evidence` separately retains source label, revision, epoch,
  subsecond, sequence, original payload and provenance. The conflict ledger
  retains competing content rather than making it the primary winner. The
  source string is a recorded association; `inferred_anchor` is not runtime
  provenance. These tables need not contain every historical V18 observation.
- `history_sequence_evidence` provides source/sequence/time/inner-byte
  evidence from the burst commit/reconciliation path. It does not retain
  authoritative physical identity per global selected row. The latest
  `history_burst_receipt` per device contains an END, capture name, link,
  epoch, and exact frame SHA-256 digests. It is not a historical receipt log,
  and a matching stored digest does not independently authenticate a band or
  prove that a hardware acknowledgement was accepted. The capture inventory
  contains recorded association, not independently verified physical origin.
- Existing v56/v58 capture attribution and cross-snapshot census and the
  v54 R21 raw replay are complementary: they compare file-level associations
  or R21 records. This new census is specifically about **per-observation
  recorded V18 source/hash conflicts, sequence and saved-receipt linkage,
  versus the globally selected row**. It does not write a competing archive
  or replace any of those tools.

## Run privately, on a closed copy

From the repository root, on a computer that already has the owner's
**verified restored/standalone private** `history.sqlite` copy:

```powershell
py tools/source_scoped_v18_evidence.py C:\STRAP-private\history.sqlite --from-unix 1700000000 --until-unix 1700086400
py -m unittest tests.test_source_scoped_v18_evidence -v
```

The interval is half-open UTC seconds, explicit and at most seven days.
Change the example timestamps to the local user's chosen retrospective window.
The CLI reads SQLite in read-only immutable mode, sets query-only and
untrusted-schema mode, and rejects sidecars, symlink files, unsupported
schemas, changed file metadata and exceeded budgets. The input must already
be a frozen standalone copy; this check is not an atomic snapshot mechanism
for a running SQLite writer or a replacement for STRAP's verified backup.
Do not copy only the live main database from a running app. Never remove
live WAL/SHM/journal files to satisfy the audit. The audit does not stage or
restore a backup. A sidecar is a blocker, not permission to remove it.

Use smaller windows if the 250,000 aggregate input row budget, SQLite
operation budget, 8,192 rows per second, 128 latest receipts or total 65,536
digest budget is reached. SQL projections bound payload bytes and guard storage types before the Python
driver reads values (ordinary SQLite INTEGER affinity is not STRICT). Exact
BINARY comparisons and constant provenance outputs do not honor malformed
case-folding or trailing-space alias collations; duplicate
global selected rows are rejected on the second occurrence before buffering a
whole second. Results are aggregate-only, emitted only after a
complete local audit; there is no partial report on errors. The audit does
not transfer data, contact the band, print raw values/identifiers/hashes, or
store a new provenance ledger in any application database.

### Evidence categories (all SHADOW ONLY)

| Observation | Output and limitation |
| --- | --- |
| Original scoped historical V18 0x2F / rev18, 112 bytes, valid row/header identity | Per-second distinct `(recorded source, header, SHA-256(raw bytes))` variants. Runtime, inferred-anchor and unknown primary labels remain different. This is structural content evidence, not signal quality or a physical-authentication assertion. |
| Multiple sources at one second | Same wire hash across sources (not independent observations) and distinct wire-hash/source variants counted separately. Conflicts are preserved as evidence, never picked as a winner by this tool. |
| Conflict ledger | The alternate hash must match actual alternate bytes; its first-hash reference must match an actual same-source primary identity. Malformed/unlinked entries are explicit and do not become runtime evidence. Flags can differ across a same-identity conflict. |
| Durable sequence rows | Only exact source/header/raw-hash correspondence corroborates a recorded primary variant. Sequence-only, inferred-primary and conflict rows never become runtime labels. |
| Saved latest receipt | Strict shape, source and END count, sorted distinct 32-byte digests, no pending/unbounded/gap-bearing receipt, and recorded explicit-runtime capture association without stored error. Same recorded-source + exact raw hash may corroborate a runtime variant; cannot certify current connection, capture-file content, physical origin or hardware ACK. Missing older receipt is unknown rather than a protocol loss. |
| Global selected row | The tool compares the full **header only**, never the entire native Codable physiological payload. A single recorded candidate is still not an owner proof; the explicit unverified-owner count covers every selected row. Even full decoded equality would not authenticate a peer if both source labels carry identical content. Malformed or missing header stays explicit. |
| Missing tables | Each table's availability is separate; absent table is not evidence of zero observations. |

This scope deliberately excludes live RR, R17/R21/R22/R26 and model output.
Receipt candidates with reconciled original gaps may have valid storage
evidence, but are conservatively excluded from **latest recorded wire-digest
corroboration** here. No old capture source is assigned from matching a current
checkpoint, preferences, filename, or approximate time.

## Synthetic ambiguity witness and acceptance tests

Use two exact V18 records A/B with identical time, record index and subsecond
but different usable HR bytes. The production V18 decoder yields equal headers
and unequal full Codable samples. The existing selector may keep the first
when the quality tie is exact; a richer valid RR candidate retains its normal
priority. A globally selected SQLite row cannot express both source-specific
observations. The shadow census must retain both raw hash/source variants,
report multi-source/same-header ambiguity, and leave the global selected row
and all original file bytes unchanged. A second fixture uses identical raw
bytes under two labels and must not claim two independent physical readings.
Other synthetic controls cover missing receipt/legacy evidence, inferred or
unknown provenance, corrupt identity/revision/receipt, dirty or conflicting
ledger, relaunch determinism, clock-window/row budgets and no side effects.
No clinical or device accuracy claim follows from these tests.

## Prospective paired MG acceptance (not executed)

Before promoting any activity-classifier, sleep-boundary, staging, stress or
oxygen research, plan a private, prospective evaluation on real, explicitly
labeled wrist-worn MG sessions after exact native sync/backup gates pass.

1. **Freeze the inputs.** Retain exact app/decoder/algorithm/candidate versions,
   band hardware/firmware, owner-selected local capture SHA-256 and archive
   content digest, session UTC bounds and recorded timezone, and a separate
   consented reference/label source. For any future genuine per-observation
   source assertion, require contemporaneous verified app link/clock identity,
   CRC-checked original inbound frame, exact raw hash bound to that link and
   durable receipt generation, and explicit capture identity. Do not infer an
   old missing association or backfill the global row's owner from this census.
   Where there is cross-source or unresolved conflict, keep source unknown and
   separately report the exclusion; never clean/rewrite personal raw rows.
2. **Define comparable cohorts before testing.** Use the actual separately
   recorded sport/session boundaries and wear placement, include short
   activities, rests, transitions, unknown/no-activity and wrong-sport
   negatives as well as target activities; include firmware/version and
   off-wrist/low-coverage cases. Preserve continuous raw gaps. For sleep,
   WHOOP timestamps and nightly aggregates are comparison references only,
   not epoch-stage ground truth; use independently synchronized PSG if
   making a stage-accuracy claim. For oxygen/respiration/stress the reference
   must actually measure the corresponding outcome; proprietary vendor
   estimates are not clinical truth or calibration.
3. **Prevent leakage.** Freeze a chronological split by *whole* participant/
   session/pair, not individual windows. Keep a final held-out future session
   block inaccessible to training, label adjustment and personalization.
   If there is only one owner, report that limit and use early sessions for
   development, later sessions for held-out validation; no claim of population
   generalization. Keep simultaneously paired devices and overlapping windows
   within the same split. Never tune thresholds on the final held-out block.
   Hash and lock the split manifest privately before any comparison.
4. **Compare the current candidate and unchanged baseline on the same admitted
   windows.** Report actual counts, independent sessions and coverage, both
   micro/macro outcomes, confusion by sport, unknown/abstention plus precision
   conditional on coverage, false positives on rest/short negative sessions,
   onset/end error, selected-window and missing-reference dispositions.
   Separate group-level variance or session bootstrap intervals from pooled
   windows. For physiological reference comparisons report errors only where
   admissible paired measurements actually exist; disclose reference
   limitations and missing/ambiguous source coverage.
5. **Do not promote merely because accuracy on a selected slice rises.**
   Require an independently reviewed held-out improvement without worsening
   protected algorithms or data-integrity gates, report both accuracy and
   coverage (including abstention), and retain Unknown where source or
   evidence is unqualified. Use existing `tools/benchmark_titan_personalization.py`,
   `tools/sleep_prospective_validation.py` and relevant existing paired
   benchmarks rather than adding another classifier. If no qualifying held-out
   data exists, report **not validated**, not zero error or a synthetic clinical
   accuracy number.

A genuine per-observation production ledger would require a separately
reviewed source-bound acquisition transaction and recovery/backup/restore
migration. The global primary key cannot be silently repurposed, and source
metadata should never be guessed for legacy rows. This offline census is a
non-destructive way to measure the evidence gap before considering that
architecture.

No production BLE, physiological, ACK/trim, backup/restore, or classifier
logic is changed by this research lane. Native physical validation, source
identity and held-out model accuracy remain unproven.
