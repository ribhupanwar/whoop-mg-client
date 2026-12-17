# History work admission and cancellable sensor hydration (2026-12-16)

## Observed source paths
- BandLink had separate morning metrics and canonical-analysis queues; raw revision hydration reads on the archive queue and deep reports share the canonical queue. A revision snapshot can contain up to 36,000 frames per revision plus 259,200 IMU summaries, while the previous feature index is retained.
- Both sorted SQLite revision frame reads allocated an identity dictionary and ordered key array per revision despite adjacent identities in the SQL order.

## Changes
- A central admission policy gives durable acquisition/merge/recovery and current-day morning/full scoring priority over optional revision reads, deep reports and old backlog. Only one new optional snapshot/report/backfill is admitted at a time. Deferred hydration has priority over dependent reports.
- Morning/End Sleep remains on its independent lane; an active canonical pass is cooperatively cancelled and re-requested after morning work, and new canonical passes defer during memory-pressure relief. Existing formulae, bounds, source filters and stale-result guards are unchanged. Cancellation is cooperative: brief overlap until an existing checkpoint is possible.
- Memory warnings evict reconstructible raw revision arrays, IMU summary arrays and the published feature index, retaining existing scored values and scheduling source-scoped rehydration. Optional feature-index consumers can temporarily report unavailable while the index is rebuilt. Acquisition buffers, pending transactions, captures and checkpoints are untouched.
- Revision reads return CancellationError (not incomplete snapshots) at bounded row checkpoints, including before any work, between frame and IMU queries, and after sorting. IMU backfill retains its existing bounded transaction and cancellation is checked before/after it. Both frame queries now deduplicate contiguous keys directly in the result, preserving original limits, chronological order and historical-transport preference.
- Per-row autorelease pools constrain temporary decoder objects. No frame count or time horizon was reduced.

## Validation
- Added five native regression tests covering admission blockers, optional lane exclusivity, canonical defer policy, exact sorted replay with limit-boundary cross-transport duplicates and mid-read cancellation, plus writer cancellation.
- Previous commit's algorithm guard passed; protocol/iOS/visual were queued at inspection. Native build and device peak RSS remain pending; no measured memory reduction is claimed.
- Local Python reference model: 500 randomized SQLite ordering, duplicate transport, multi-revision and limit cases matched the old dictionary and new adjacent-key result exactly. This is a query-model check, not a native Swift test.
