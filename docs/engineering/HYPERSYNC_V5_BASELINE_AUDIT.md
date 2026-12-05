# HyperSync V5 P0 baseline audit

Base: `main` @ `1c8de5078150cb9f73a82f0d6c3b4abbd7975cec`. Line numbers refer to that commit.

Evidence labels: **VERIFIED** = read in source at the commit above. **INFERRED** = follows from verified code but not measured. **NOT MEASURED** = needs profiling on a device. Nothing here is an on-device measurement.

## What PR #491 implements

PR #491 (`hypersync-v4-swift-pure`, head `4d7d017`) adds four files: `BoundedHistoryWindow.swift`, `HistoryOverwriteAssessment.swift` and their tests. Its own doc comment on `BoundedHistoryWindow` says "Not wired into BandLink in this change." (VERIFIED)

- It changes no production code path. It cannot, by itself, change memory or CPU use during sync. (VERIFIED)
- `BoundedHistoryWindow` is an in-memory dictionary keyed by second. It would hold a window of already-decoded rows. It does not remove the SQLite JSON decode (see below). (VERIFIED)
- `HistoryOverwriteAssessor` is a read-only diagnostic. It issues no commands and changes no ACKs. (VERIFIED)

## What main already does (merged in #487 and earlier)

- Chunk commits are durable before the ACK: `persistHistoryChunk` flushes raw capture, then `persistChunkReportingProgress` (SQLite), then enqueues `historicalDataResult`. (VERIFIED, `BandLink.swift` 3809-3870)
- Pending flushes are bounded by `historyPendingFlushLimit`; overflow stops the drain without ACKing. (VERIFIED, 3812-3815)
- Writer identity and generation checks stop an old connection's callback from ACKing a new one. (VERIFIED, 3824, 3833, 3850)
- The durable prefix of the drain buffer is evicted only when no flush is pending. (VERIFIED, 3857-3859)
- `finishDrain` releases the drain buffer, diagnostics and coverage accumulator. (VERIFIED, 3651-3656)
- SQLite writes are `BEGIN IMMEDIATE` transactions; the chunk token commits with its rows. (VERIFIED, `HistoryDatabase.swift`)

## Finding: drain checkpoints hydrate the 72-hour window in the foreground

1. `tickDrain` runs every second. When `pendingHistoryFlushes == 0`, an unsealed tail exists, and at least 60 s have passed, it calls `mergeHistoricalArchive(incoming, ...)`. It has no check for foreground state. (VERIFIED, `BandLink.swift` 3608-3616, call at 3615)
2. In the foreground, `mergeHistoricalArchive` takes the `archiveWriter.mergeReportingProgress` path. (VERIFIED, 898)
3. That path commits, then calls `HistoryDatabase.recentSamples()`. (VERIFIED, `HistoricalArchiveWriter.swift` `mergeReportingProgress`)
4. `recentSamples()` selects every row within 72 h of the newest second and JSON-decodes each payload. At 1 Hz that is up to 259,200 rows per call. (VERIFIED, `HistoryDatabase.swift` `recentSamples`, `readSamples`)
5. The result replaces `retainedHistoricalSamples`. (VERIFIED, 905)
6. During a drain, `recalculateRetainedMetrics` defers analysis (`"analysis deferred: active historical drain in progress"`, 1228) and defers hydration (`historyNeedsHydration, drainStartedAt == nil`, 1221). So the repeated hydration in step 5 is not consumed before the drain ends. (VERIFIED)

Inference: for a foreground drain lasting N minutes, this performs roughly N full-window decodes, each allocating a window-sized array while the previous one is still referenced. This plausibly contributes to the reported 129 MB to 891 MB growth and CPU spikes. (INFERRED. Peak memory and CPU are NOT MEASURED.) Other contributors have not been ruled out.

## Change in this PR

- `HistoryArchiveMergePolicy` (new, pure) decides persist-only versus persist-and-hydrate.
- `HistoricalArchiveWriter.hydrationCount` counts window decodes. It is a counter with no health data.
- XCTests: policy matrix, persist-only commits without hydrating, hydrating merge counts once per call, a modeled 30-checkpoint foreground drain hydrates only after the drain ends and loses no rows, and replayed checkpoints are idempotent.

## Not yet wired: BandLink hunk

`BandLink.swift` is 259 KB. The tooling used to prepare this PR can write whole files only, so the hunk is delivered as `docs/engineering/patches/hypersync-v5-bandlink-checkpoint-route.patch`. It was verified with `patch --dry-run` against `main` @ `1c8de50`. It has not been compiled. Apply with:

```
git apply docs/engineering/patches/hypersync-v5-bandlink-checkpoint-route.patch
```

The hunk does three things:

1. Routes through `HistoryArchiveMergePolicy`, so a drain checkpoint takes the existing persist-only branch.
2. Clears `historyNeedsHydration` just before a hydrating merge, so the drain-end merge does not trigger a second hydration through `recalculateRetainedMetrics`. The flag is restored on failure.
3. Leaves the final `finishDrain` merge unchanged, because `drainStartedAt` is already `nil` there.

Trade-off: during a foreground drain, `retainedHistoricalSamples`, `lastHistoryRecordCount` and `refreshNativeSensorSnapshot` are no longer refreshed per checkpoint. `persistHistoryChunk` already does not refresh them, and morning metrics are scheduled from `durable_chunk`. (VERIFIED in source; behavior on device NOT MEASURED.)

## Remaining P0 items, not addressed here

- `recentSamples()` still JSON-decodes up to 259,200 rows per hydration. A cheaper encoding or an incremental window (the role #491's `BoundedHistoryWindow` could play) is a larger change. NOT STARTED.
- `retainedHistoricalSamples + rows` copies in `exportSleepDiagnostics` (678) and `mergeSleepReplayRows` (1681). NOT AUDITED for impact.
- No profiler data exists for the 129 MB to 891 MB report. A device Instruments trace (Allocations plus Time Profiler) of one foreground drain, before and after, is needed. `hydrationCount` gives a cheap proxy.

## Validation status

| Item | Status |
|---|---|
| Policy and writer tests compile and pass in CI | See PR checks |
| BandLink hunk compiles | NOT VERIFIED until applied and CI runs |
| Peak memory / CPU before and after | NOT MEASURED |
| ACK and durability invariants | Unchanged code; existing tests apply |
