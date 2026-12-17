# Jetsam batch 5 — durable live RR retry spill (2026-12-15)

Baseline #645 01518b8472e9516227b85caf5b35a69981a043f3. Separate exporter PR #646 already changes backup, inventory and restore; this patch intentionally does not edit those files.

## Implementation

- Failed live RR SQLite commits now try spilling the retry dictionary into immutable SHA-256-addressed JSON files (up to 256 records and 8 MiB encoded bytes per file) under Documents/captures/live-rr-retry. Each successfully written and synchronized segment releases its corresponding RAM records. A disk or file protection error leaves all unspilled records in RAM.
- Retry files are read in 64 KiB chunks, hash-verified and replayed individually. Original source, UUID, RR values and receipt time remain intact. A replay receipt and the corresponding insert-or-ignore records commit in the same SQLite transaction. The initial RR migration and future retry calls reconcile retained segments; a damaged segment is retained and reported while healthy segments can still settle.
- The existing captures namespace is recursively backed up and restored. Settled segments are deliberately not deleted: deleting between the backup's SQLite snapshot and its file enumeration could lose records from that backup. Content-addressed filenames and original identities support replay after restore without duplicates. No new backup format or raw database table.
- BandLink now retries failed startup migration or failed writes even with an empty UI tail, no new BLE packet, or an already-completed migration.

## Limits

This fallback handles writes that reach the serial writer and fail. It is not a write-ahead log for every incoming notification; records killed before spill or during a simultaneous disk failure are not protected by this change. Encoded byte limit is checked after a bounded row batch is encoded. It does not bound all RAM, the serial dispatch queue, or total retry disk use. Settled-file retention requires a separately designed backup-coordinated compaction policy; the existing archive entry/size limits still apply. A corrupt segment may require explicit repair. Synchronized files are intended to survive process termination; power-loss guarantees require device validation. Historical raw/ACK behavior and physiological calculations are unchanged.

## Validation

Five new native regression cases cover multi-segment restart replay, failed spill retention, checksum corruption with healthy-segment recovery, actual writer failure followed by a fresh writer, and backup/restore replay. These tests are added but not yet executed on iOS. Exact-head CI, failure-injection and device memory measurements are pending. Shared review paths require behavioral regression checks. No confirmed Jetsam resolution.
