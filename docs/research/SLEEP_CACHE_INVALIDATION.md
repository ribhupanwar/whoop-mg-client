# Cache/version review for nocturnal fragment admission

Date: 2026-12-07 (Asia/Kolkata). **Source-only verification; no new migration test was executed in this review.** The classification checkout's version constants were not changed. Reliability rollout belongs to the separate `fix/sleep-recording-reliability` worktree, as recorded in `docs/handoff/INDEPENDENT_RELIABILITY_COORDINATION.md`.

## Minimum invalidation required

The source supports increasing **`SleepSession.algorithmVersion` from 14 to 15 while retaining `HistoryAnalysisCache.recipe = 6`** for the detector fragment-admission correction. The separate reliability worktree already contained exactly those values when inspected. This note does not claim that its upgrade test or installed-device rollout has passed.

| Path | Actual source/control flow | Consequence of the session-version bump |
|---|---|---|
| Launch reconciliation | `SleepUpgradeReconciliation.swift:8–25,58–62`: `BuildStamp.current` records `SleepSession.algorithmVersion`; changed value returns `algorithm_version_changed` | The algorithm change triggers reconciliation even when build/bundle labels otherwise match |
| Legacy session detection | `SleepUpgradeReconciliation.swift:77–80`: any saved session with a lower version requests reconciliation | A matching current build stamp does not silently make an old session current |
| Night checkpoint | `HistoryAnalysisCache.swift:49–66`: encoded `Context.algorithm` is `SleepSession.algorithmVersion` | Same samples/bounds/settings get a different fingerprint after the bump |
| Daily checkpoint | `CaptureAnalysis.swift`, `DailyAnalysis.metrics`, `DayContext`: encoded context contains the complete related `[SleepSession]` | Changed version, bounds or staging changes the related day's fingerprint; that day's checkpoint is recomputed |
| Unrelated work | The same day-context mechanism only includes related sessions | A day with no changed session or input can retain its completed checkpoint |
| Source archive and edits | `BandLink.swift:1116–1135,1445–1489`; `SleepSession.retainingUncovered`; `SleepUpgradeReconciliation.shouldReplaceCachedSessionDuringUpgrade` | Existing reconciliation clears stale derived report availability and rebuilds from durable history, retaining the existing edit/coverage protections |

Line numbers above refer to the classification baseline with session version 14; the day-context block is approximately `CaptureAnalysis.swift:406–437` before the independent timezone lookup patch, or `413–444` after it. Locate the named declarations rather than treating shifted line offsets as new behavior.

`HistoryAnalysisCache.ticket` hashes encoded context and each input record, while its key prefixes the global recipe (`HistoryAnalysisCache.swift:24–31`). The proposed session-version change already enters both affected context hashes. A global recipe 6→7 bump is therefore not needed solely for this fix and would also invalidate unrelated completed checkpoints. The existing comment about changing cached calculation meaning is satisfied by the explicit algorithm version already included in the fingerprint; no cache is reused across a changed versioned sleep input.

`SleepDetect.onsetRecipe` is used in diagnostic trace dictionaries. It is not consulted by the cache or `BuildStamp`; changing that constant alone cannot provide this invalidation.

## Regression requirements for the reliability owner

Use a **new** test file and preserve the protected cache/upgrade tests. These are proposed assertions, not results from this review:

1. A saved version-14 stamp plus the current version-15 stamp requests `algorithm_version_changed`, with build and bundle fields intentionally equal.
2. A version-14 saved session still requests `stale_session_version` when previous/current stamps otherwise match.
3. Save a real old night ticket into a temporary `HistoryDatabase`, reopen it, and verify the version-15 context does not load the old value; repeated current inputs must reuse the newly saved checkpoint.
4. Run `DailyAnalysis.metrics` against identical rows and two otherwise identical sessions differing only in version. The first current-version calculation must report a miss, and its repeat a hit. An unrelated awake day should remain reusable.
5. Apply the already reproduced 50-minute-fragment fixture through detection, session construction, cache, retention and boundary evidence. Do not limit the test to the merge helper. Verify new bounds where coverage supports them and preserve authoritative saved corrections.
6. Sparse or absent retained history must not delete a saved complete night; existing settlement/persistence acknowledgment requirements remain intact.

Existing test patterns are available in `HistoryDatabaseTests.swift:269–328,345–370` and `SleepUpgradeReconciliationTests.swift:70–155,176–277`. They are useful templates; this review did not re-execute them or alter their assertions.

## Scope and assumptions

The conclusion relies on the actual current day-context encoding of full `SleepSession` values and the existing upgrade path. If another integration changes that context to omit version/bounds/staging, the invalidation proof must be revisited. Missing raw history still limits what an upgrade can recompute; a version bump does not recreate data. The respiratory reason-only correction does not change cached rate values, and the timezone correction is a selection fix, so neither independently requires a global physiological-cache reset on the inspected paths.

No constants, migration behavior, persistence APIs, guards or protected tests were changed in the classification branch as part of this cache review.
