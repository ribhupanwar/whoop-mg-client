# STRAP data sync and reliability, V3 (partial pass)

Date: 2026-12-12 (IST). Baseline: main `7930984a63e6b8b085746122afb73124a2fec089`.

This pass covers part of the V3 brief: one fix and a list of further findings. It is not a complete audit.

## Fixed: corruption recovery discarded the write-ahead log

Root cause, from source: `HistoryDatabase.recoverSafelyIfCorrupted` copies only the main database file to `quarantine/`, then removes `-wal` and `-shm`. The writer runs in WAL mode, so committed rows, including rows whose band history was already acknowledged, can exist only in `-wal`. When a WAL is still on disk at recovery time, those rows are deleted without a retained copy. Capture replay may rebuild some of them, but not necessarily all.

Fix: `HistoricalArchiveWriter.open()` now calls `HistoryCorruptionEvidence.preserveIfCorrupt` before recovery. When corruption is confirmed and the WAL is non-empty, it copies the database and WAL as an openable pair under `quarantine/wal-pair-*`. It only copies. A copy failure (for example, disk full) throws, so recovery does not start. Retries reuse the same pair.

Limits:

- The preserved rows are not merged back automatically.
- SQLite may checkpoint or discard a WAL itself when the failed connection closes; this change cannot recover that case.
- Recovery needs extra free space for the second copy.
- The call in `HistoricalArchiveWriter` has no end-to-end test. The new tests exercise the helper.

## Evidence

A Python `sqlite3` model on Linux (not the app's code): with 12 committed rows still in the WAL, a main-file-only copy had no `history_sample` table; a main plus `-wal` copy returned all 12 rows.

Native tests added in `ios/StrapTests/HistoryCorruptionEvidenceTests.swift`. They were not run locally; see the pull request checks.

## Found by reading source, not fixed or reproduced

1. `recoverSafelyIfCorrupted` counts restored rows by decoding every row (`samples(from: 0, through: Int.max).count`). On a large archive this costs memory during recovery. A `COUNT(*)` query would avoid it.
2. `HistoryDatabase.insert`: if the stored payload for a second cannot be decoded, a new valid sample for that second is skipped while the commit still succeeds, which can allow an ACK. `readSamples` also throws on such a row, which fails the whole window.
3. `HistoricalCaptureRecovery`, JSONL files: the resume offset can advance to the end of the file while a fragmented frame or last line is incomplete. If the file then grows, replay resumes mid-frame. The `frame` mirror lines probably cover most of this.
4. Corruption first reported during a commit reopens the connection, but recovery runs only if opening fails. History then stays unacknowledged (safe) and may not progress.

## Related open work, not duplicated

#582 (empty offload evidence), #593 (background budget, reconnect throttle, restored notification re-arm), #600 (reliability and incremental benchmark), #533 (chaos tests), #493 (bounded 72 h hydration). Their claims were not independently verified here. #582 and #493 were not checked against current main for conflicts.

## Not done

- No before/after performance measurements and no data completeness comparison.
- Python suite, archive replay, sync benchmarks and visual regression were not run.
- The BLE lifecycle, including the FD4B0005 silent-notification recovery, metric publication and external research were not audited.
- No physical band or diagnostics capture was available.

## Physical validation still needed

Install over an existing database and confirm history, manual sleep corrections and device identity are unchanged, and that a normal sync creates no `wal-pair-*` file.

## Follow-up: recovery integration and remaining validation gates

The uploaded follow-up patch is wired to the production writer: pending recovery before normal opens, resumable recovery, replacement of undecodable stored V18 rows by valid incoming rows, and SQL row counting. Native regression cases are added but not yet executed. The promotion path now rechecks staged integrity/count before removing source sidecars, refuses a missing stage unless the destination verifies against the marker, and preserves invalid recovery markers instead of guessing ownership. Recovery audits remain incomplete until all retained evidence can be accounted for. In particular, the conflict ledger and non-derived metadata are not yet fully restored, and successful WAL quarantine/salvage alone is not proof of complete history. Do not promote to main before native CI and recovery safety review. Physical BLE, retained-archive performance, and incomplete capture replay remain open.
