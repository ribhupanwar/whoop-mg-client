# Independent sleep detection and publication review

Date: 2026-12-07. Inspected checkout: `5ef3e32d442843d3a469af88110c03565fad90c8`, based on the requested `c9ebda6626ad8a70894ae9a84acac088692b3539` reference. This is a read-only source review. No detector, lifecycle, session, publication, cache, or protected metric code was changed.

## Result and limits

One concrete control-flow mismatch merits a native regression: the detector's early one-hour run filter prevents separately delimited 45–59-minute nocturnal fragments from reaching the later 45-minute fragment and merge rules. Existing tests cover a short fragment passed directly to the merge helper, which does not test that earlier filter.

This does **not** establish the cause of the owner's reported night. No private capture or exact installed-build reproduction was available to this reviewer. The fixture below was executed against unchanged production detector source using Swift 6.0.3 on Linux. The first fragment was dropped and the returned onset was one hour later. Classify the early filter as a **confirmed source fact** and this contract failure as a **reproducible synthetic failure**, not a PSG finding or validated physiological improvement. A proposed correction is supplied only as a patch file for a temporary source copy.

The report also distinguishes three intentional policies that can delay or defer publication from actual staging errors. These policies should not be weakened merely to make results appear sooner.

## 1. Separate short nocturnal fragments are rejected before the merge allowance

**Evidence classification:** Confirmed source fact; independently, reproducible synthetic failure of the documented fragment-entry contract in native Swift. Confidence: high for the executed implementation behavior; no claim of owner-night causation or PSG misclassification.

Sources:

- [`SleepDetect.swift:95–121`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Analysis/SleepDetect.swift#L95-L121): build a quiet `fullRun`, then `guard fullDuration >= minSleepS else { ... continue }`. The default `minSleepS` is 3,600 seconds at line 9.
- [`SleepDetect.swift:127–138`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Analysis/SleepDetect.swift#L127-L138): only after that early filter, nocturnal segments can use `segmentMinSleepS = 45 * 60`.
- [`SleepDetect.swift:446–450`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Analysis/SleepDetect.swift#L446-L450): the comment says split/gap-delimited nocturnal fragments may enter merging; the initial full-run filter limits that statement.
- [`SleepDetect.swift:686–688`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Analysis/SleepDetect.swift#L686-L688): the final one-hour minimum is applied again after merging.

### Executed native regression input

Generate unique, worn, one-second V18 samples in an explicit `Asia/Kolkata` calendar. Use the existing `row` helper pattern in `SleepEarlyEveningAndWakeGapRegressionTests.swift`. All intervals below are end-exclusive; gravity can be constant finite `(0, 0, 1)`.

| Interval | HR | Dynamic acceleration | Coarse state | Purpose |
|---|---:|---:|---:|---|
| Dec 5 22:30–23:00 | 90 | 0.20 | 0 | Measured active reference |
| Dec 5 23:00–23:50 | 55 | 0.007 | 2 | Fifty-minute first nocturnal fragment |
| Dec 5 23:50–Dec 6 00:00 | 80 | 0.10 | 3 | Ten-minute observed interruption |
| Dec 6 00:00–04:00 | 55 | 0.007 | 2 | Four-hour second fragment |
| Dec 6 04:00–04:30 | 90 | 0.20 | 0 | Observed morning activity |

The interruption exceeds the 300-second gap-closing tolerance and exceeds the 0.08 quiet threshold. Its acceleration is below the 0.15 active-workout veto used by merging. The first quiet full run is exactly 3,000 seconds; it cannot reach the later fragment qualification because `3000 >= 3600` is false. Native execution returned exactly one period beginning `1796495400` (Dec 6 00:00 IST), instead of the proposed contract's `1796491800` (Dec 5 23:00 IST). The trace confirmed `preSplitMinSleep / dropped` for the first fragment. Its fifty minutes plus the ten-minute interruption explain the one-hour onset difference. The same samples supplied to the existing merge helper with both independently constructed periods returned one merged period starting at 23:00. The isolated fifty-minute negative control remained rejected.

The complete detector and Hrv sources were compiled without modification. `HistoricalCaptureRecovery.merged()` was extracted unchanged from its source prefix; unrelated archive I/O was excluded. The remaining Foundation type slices follow the existing replay script. This tests native detector control flow; it does not test BLE capture, SQLite, iOS scheduling, or UI publication.

Reproducer: `tools/research/sleep_lifecycle_audit/run.sh`; fixtures: `SleepDetectFragmentEntryReproducer.swift`; raw baseline result: `reference_run.txt`. The initial baseline ran two tests with one expected contract failure and one passing negative control. The script retains XCTest's nonzero exit code; failure is not hidden.

The subsequent before/after run also compiled 27 existing detector test bodies
unchanged. The complete results were:

| Source under test | Tests | Passed | Failed | Synthetic first onset |
|---|---:|---:|---:|---|
| Audited source | 29 | 28 | 1 | 00:00 IST |
| Candidate applied only to temporary source | 29 | 29 | 0 | 23:00 IST |

All 27 existing tests passed in both runs. The only baseline failure was the
new fragment-entry contract. Raw outputs are `reference_existing_run.txt` and
`candidate_existing_run.txt`; `validation_summary.json` is reproducible using
`summarize_results.py`. The runner excludes one app-wide early-evening integration
test requiring `CaptureSummary` and `DailyAnalysis`; full iOS/native integration
has not been established by this standalone suite.

If the intended policy is to merge independently qualified 45–59-minute nocturnal fragments, the desired regression would require one combined window retaining the first onset. Also require negative controls: an isolated sub-hour fragment remains rejected, a daytime fragment remains subject to daytime rules, off-wrist or insufficiently covered interruptions do not qualify, and sustained active workouts do not merge.

### Why existing coverage is insufficient

[`SleepEarlyEveningAndWakeGapRegressionTests.swift:213–237`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/StrapTests/SleepEarlyEveningAndWakeGapRegressionTests.swift#L213-L237) creates `p1` and a 48-minute `p2` directly and calls `mergeNocturnalPeriods`. It verifies that helper's behavior, but never calls `detect` to establish whether `p2` can reach it. Other tests use HR splits inside longer full runs, which follow a different path.

**Production action:** None in this review. `fragment_entry_candidate.patch` changes only the initial candidate filter to allow the existing 45-minute downstream qualification to run; the final `minSleepS` filter remains. The runner applies this file only to a temporary source copy. Reconcile the intended fragment policy and replay retained nights before considering a production patch. The candidate may also admit other short nocturnal rests to the existing downstream gates; synthetic regression success cannot establish their physiological identity.

Before any production integration, require the full native iOS suite and IPA build,
algorithm guard, retained-history before/after replay, algorithm/cache versioning
review, preservation of saved corrections, and the actual installed-device
acceptance path. Keep this detector change separate from experimental stager
options. No guard/manifest is modified or bypassed by the supplied harness.

## 2. Automatic final-wake confirmation has an observation delay

**Evidence classification:** Confirmed source fact; its appropriateness is not independently PSG validated here.

[`SleepDetect.hasObservedFinalWake`, lines 900–978](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Analysis/SleepDetect.swift#L900-L978) requires worn, valid-HR, finite nonnegative-motion samples. Before any positive return it requires:

- At least 600 quiet reference seconds before wake.
- At least 180 observed seconds in the first five-minute bucket.
- At least 900 observed seconds in the first twenty minutes, with at least three buckets containing 210 seconds each.
- No disqualifying multi-minute gap or sustained resumed-sleep evidence.

Therefore fewer than 900 unique valid post-wake seconds cannot establish final wake through this function. With uninterrupted one-Hz observations, fifteen minutes is a lower bound on available evidence, not a promised finalization time. Strong HR/motion evidence and other gates still matter.

If the initial twenty-minute interval permanently contains fewer than 900 qualifying seconds, later activity alone cannot repair that particular boundary: the same early guard remains false before the extended two-hour path is evaluated. Backfilled observations, a different justified boundary, or a separate manual acknowledgment may change the result. This is a conservative missing-evidence rule, not proof of a code error.

Existing source tests distinguish a tolerated 61-second gap from an unobserved multi-hour gap: [`SleepUpgradeReconciliationTests.swift:555–571`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/StrapTests/SleepUpgradeReconciliationTests.swift#L555-L571). These tests were inspected, not re-executed by this reviewer.

The detector's selected wake timestamp and the wall-clock time at which the UI confirms that wake are separate measurements. A report of “recorded late” needs both to distinguish a boundary error from a publication delay.

## 3. Foreground gating and complete-session reuse are deliberate

**Evidence classification:** Confirmed source facts. System-level failure remains unproven.

`BandLink.scheduleMorningMetrics` returns when `historyForegroundActive` is false, preserving forced/manual/retry work where required ([lines 2061–2077](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Band/BandLink.swift#L2061-L2077)). Full retained-history recalculation also defers while backgrounded or draining ([lines 1352–1379](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Band/BandLink.swift#L1352-L1379)). Foreground activation forces a bounded pass and resumes eligible recovery/recalculation ([lines 1292–1300](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Band/BandLink.swift#L1292-L1300)). Automatic recording and background BLE persistence must not be confused with immediate background scoring.

`SleepReliabilityV5.shouldReDetectMorningSession` uses the newest observed timestamp and a 75-minute horizon to limit repeat detection of complete, already-confirmed sessions. Incomplete or pending sessions and upgrade reconciliation have separate eligibility. A same-tail payload correction or late-arriving earlier fragment is not detected by a tail timestamp alone, but it would be incorrect to conclude that the app never processes it: full-history recalculation rebuilds the summary and retained sessions, and drain completion invokes that path. See [`SleepReliabilityV5.swift:90–123`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Analysis/SleepReliabilityV5.swift#L90-L123), [`BandLink.swift:1445–1479`](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Band/BandLink.swift#L1445-L1479), and [4438–4453](https://github.com/ribhupanwar/whoop-mg-client/blob/5ef3e32d442843d3a469af88110c03565fad90c8/ios/Strap/Band/BandLink.swift#L4438-L4453).

## Existing protections verified in source

| Protection | Source |
|---|---|
| Provisional session may publish while onset/wake evidence is pending; unconfirmed scores are withheld | `BandLink.swift:2252–2349` |
| Full results reject stale tails and same-tail changes in published sleep generation | `BandLink.swift:1662–1707`; `SleepPublicationGuard.swift:43–70` |
| Morning results check canonical generation and correction/wake revisions | `SleepUpgradeReconciliation.swift:146–160`; `BandLink.swift:2280–2309,2412–2441` |
| Recovery retries are bounded, with token-based cancellation and foreground preservation | `BandLink.swift:1985–2059`; `SleepPublicationGuard.swift:178–191` |
| Upgrade completion waits for snapshot persistence acknowledgment and a repeated settlement check | `BandLink.swift:4631–4673` |
| Saved bounds and incomplete history are protected during session replacement | `SleepSession.swift:264–418` |
| Invalid motion is not treated as observed stillness | `SleepDetect.swift:70–81` |

These are source observations, not proof that the installed IPA executed every path correctly.

## Next evidence required for the owner's delayed night

Record the exact installed build SHA and preserve the already reported historical success. Replay the original private capture through `SleepDetect.detect`, `SleepSession.makeAll`, retention, boundary confirmation, and publication with trace timestamps. Compare the detected start/end, durable-row availability, foreground state, cached and candidate session IDs, generation/revision rejection reason, and persisted/UI snapshot. Do not commit private captures or personal golden outputs. A new detector regression should be kept separate from the experimental stager-option correction branch.

No claim is made here that all STRAP code has been audited, that the owner's issue is fixed, or that any sleep-stage accuracy has been established.
