# Jetsam batch 3: bounded legacy migrations (2026-12-15)

Based on #645 head 1157546f0939445fcfaef203588cee9ce785ea89.

## Implemented

- Legacy V18 file migration no longer loads the whole JSON file and entire decoded array. UTF-8 object-array framing reads 64 KiB chunks, decodes one record at a time, and inserts batches of at most 256 rows with a 1 MiB encoded-input target. An individual record above 8 MiB is explicitly deferred, never silently skipped. JSONEncoder-generated UTF-8 and optional UTF-8 BOM are supported; other encodings are retained and not marked imported.
- The entire file, including final array syntax, must be accepted before the original SQLite transaction commits its completion marker. A malformed later record rolls back earlier batches, and the original file plus hash-named evidence copy remain. The existing record-selection function handles duplicates in original relative order per second. The malformed source hash is streamed instead of loading the file again.
- Legacy RR conversion now uses 256-row batches within the existing all-or-nothing transaction, rather than creating a full second array of LiveRRRecord objects. Per-row encoding/decoding gets autorelease scopes. No IDs, samples, raw frames or receipt times changed.
- This reduces temporary migration memory; it does not cap total process RSS. The original preference blob and its decoded RR array are still loaded at startup. Active durable writer backpressure and automatic backup coordination remain separate work. Legacy file transaction length and SQLite WAL/disk costs may still be substantial.

## Verification

The standalone parser was compiled and run with Linux Swift using 2,000 synthetic rows at four chunk sizes (1, 7, 4096 and 65536 bytes), eight malformed outer arrays, UTF-8 BOM, empty array and record size limit; all passed. This is not an iOS build or SQLite integration run. Six new native regression tests cover parser framing/limits, cross-batch record equivalence, full rollback and source preservation, and deterministic batched RR migration. Native CI and device memory measurements are pending.

## Parallel PRs

#646 owns exporter, backup and sleep recovery vault changes. This patch does not edit those files. #643 and #493 also edit HistoryDatabase.swift; inspected their changed hunks and the migration bodies are distinct. Rebase and review their integration before merge. No BLE, sleep, recovery, strain, HRV or calorie formula changes; shared-path behavioral CI remains required.
