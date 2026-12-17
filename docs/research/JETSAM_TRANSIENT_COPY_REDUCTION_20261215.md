# Jetsam batch 4 — transient copies and retained retry pressure

Baseline #645: 16aa8a15efb58fc2d274b6f794d9101b10227cea. The existing history drain already enforces decoded record, capture writer and pending flush limits. Reaching those limits halts the history transfer without acknowledging an overflowed chunk. Those safety gates are unchanged. The live revision path can reject a saturated buffer; this batch does not claim lossless coverage for that path.

## Implemented

- History analysis checkpoints now encode once, using the same sorted-key representation already used by SQLite. SQLite hits decode the persisted payload once and reuse those bytes for the L1 cache. Fingerprints, schema, recipe and inputs are unchanged.
- SQLite RR commit accepts collections directly. The writer and corruption-recovery closure use dictionary value views instead of creating full retry arrays. Existing transaction, identity, conflict and retry semantics are unchanged.
- Pending history values are sorted directly by their unique unix keys, avoiding an unsorted materialized array plus indexed sorting intermediates. Stable sorting for other caller arrays preserves equal-time order (Swift 5.8+). Large retry dictionary storage is released after successful persistence, not after failure.
- Durable prefix eviction mutates the existing history drain buffer rather than creating a suffix array; complete eviction releases storage. Live RR diagnostic tail preserves the existing 3,600-entry limit, avoids unconditional suffix assignment.
- Sparse retained retry backlog logs for history, revision and live RR. Thresholds are diagnostic milestones (8,192 / 4,096 / 1,024 rows), not limits; doubling suppresses repetitive logs. Pending durable payloads remain retained when persistence fails.

## Validation and limits

Four additional native regression tests cover checkpoint encoding count and disk/L1 reuse, direct collection RR commit and idempotence, backlog milestones, and durable buffer offset/retention behavior. Native build/test and device profiling remain required. These changes reduce redundant materialization, not guaranteed process RSS. An indefinitely failing disk may still accumulate uncommitted live records; a crash-safe disk spool and coordinated source admission require a separate design. Startup preference decoding remains unresolved. Shared paths overlap #643 and #493; review and reconcile before merge. No changes to physiological formulae, BLE protocol, hardware ACK conditions, or database schema. No verified Jetsam resolution.
