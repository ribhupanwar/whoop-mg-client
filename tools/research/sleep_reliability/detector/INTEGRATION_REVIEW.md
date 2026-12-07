# Independent integration review — December 7, 2026

## Result and scope

No additional blocking source-level interaction was found in the integrated detector, algorithm-version, arithmetic-boundary and recorded-timezone changes. The separately reported zero-window respiration diagnostic edge case remains assigned to its own workstream; it is described below and must not be hidden by a general approval. This conclusion is bounded to the reviewed diff and the supplied native detector execution. It is not an iOS/device acceptance result.

The reviewed checkout is based on `8d226f5c7a53ac6d262edb821a5755a4a39b8e09`, with the coordinator's uncommitted reliability changes. `reviewed_source_hashes.json` identifies the files reviewed. This independent reviewer changed only this research package, not production or application tests.

## Detector, custom minimum and saved history

`ios/Strap/Analysis/SleepDetect.swift:107–138` lets full runs of at least 45 minutes reach the already-existing nocturnal fragment rules when `minSleepS >= 3600`. Below one hour, the caller's existing entry minimum is unchanged. The later segment rules retain their own hour-of-day, positive evidence and other quality requirements. The final `.filter { $0.durationS >= minSleepS }` at lines 690–692 still applies the actual caller-selected minimum after merging. The short-resumption path extends an already-qualified period and cannot shorten it below this floor. No one-hour limit was hardcoded in place of a custom final minimum.

The tested defect is that the old initial one-hour guard made one existing merge contract unreachable for an entire separately motion-delimited short run. It did not make all short fragments unreachable: HR-transition splitting inside a longer run could already reach the later rules. This distinction explains why merge-helper tests alone did not establish correctness of full `detect()`.

The patch can admit additional candidate fragments for all callers whose minimum is at least one hour. This is intentional candidate admission; downstream acceptance is retained. It may also expose an early-evening 45–60 minute candidate to existing corroboration rules. The evidence does not establish that every newly admitted candidate is true sleep. Retained direct-band replay remains necessary to measure practical false-positive and timing effects.

`ios/Strap/Analysis/SleepSession.swift:20–22` increases the algorithm version to 15. The existing cache does not depend only on its global recipe number:

- `HistoryAnalysisCache.swift:24–31` hashes the encoded context and exact sample values.
- `HistoryAnalysisCache.swift:49–66` includes `SleepSession.algorithmVersion`, detected source bounds, resumption wake, validated manual times and timezone in the night context.
- `ios/Strap/Band/HistoryDatabase.swift:126–134` reads cached values only when both key and fingerprint match.
- `CaptureAnalysis.swift:406–437` includes related complete `SleepSession` values in daily-cache context. Version and session-bound changes therefore invalidate affected daily entries too.

An additional global cache-recipe bump is not needed to invalidate the affected night/day fingerprints for this detector change. `SleepUpgradeReconciliation.swift:58–60` queues reconciliation on a version change, and `BandLink.swift:1049–1068` resets transient score/recovery state and queues history hydration and refresh. A prior cached result is not silently accepted under the new night fingerprint.

Manual corrections remain protected by the existing correction lookup, edit assignment and retained-history logic. `SleepSession.swift:294–305` passes the saved edit into upgrade replacement decisions; lines 309–365 preserve manual boundaries and distinguish usable complete replacement data from merely spanning archive endpoints. A partial archive can intentionally retain an older saved night. That behavior is a history-preservation policy, not proof of an incorrect cache hit. The exact preserved-database upgrade path was reviewed, not executed in this Linux detector harness.

## Display estimate, vitals binding and respiration explanation

`SleepSession.swift:83–98` admits only floating-point roundoff around the existing smaller-of-120-seconds-or-1% near-complete allowance. The extra allowance is derived from arithmetic ulps and itself must remain below one second. Stageability, 95% HR coverage, finite/nonnegative quantities and positive asleep duration remain required. Incomplete staging still does not become canonical complete `asleepHours`; this path supplies the separately identified estimate.

`CaptureAnalysis.swift:323–334` and `HealthMonitor.swift:105–135` prefer the session's recorded wake-date calendar and fall back to the supplied calendar only among rows with the identical physical start and end. This cannot widen a match to another night's measurements. The health baseline excludes alternate date-key representations of that same physical session. HRV, RHR, respiration, temperature and oxygen qualification gates remain unchanged.

`AnalysisTypes.swift:407–409` adds an optional unavailable reason, preserving legacy decoding. `CaptureAnalysis.swift:559–596` merges respiration rate, windows and explanation as one group. `BandLink.swift:1556–1559` and `2307–2310` populate all three from the same estimator result in both full and bounded analysis. The daily-analysis cache is an intermediate checkpoint; the existing BandLink enrichment computes respiration afterwards, now retaining its explanation too. An old intermediate checkpoint is not by itself a reason to skip that enrichment.

`WhoopImportedHistory.swift:34–40` clears the local estimator's failure explanation only when a chart-only imported respiratory rate actually fills the empty local rate. It does not change raw band records or metric qualification. This is preservation of the existing chart overlay semantics, not an accuracy target or a dependency for independent band operation.

`Respiration.swift:96–106` changes only the text selected when the estimator returns no usable windows. It distinguishes a genuinely too-short continuous span from a long enough span that produced no qualifying modulation. `HealthMonitor.swift:167–169` and `HealthView.swift:157–161` expose the exact-night reason when the rate remains unavailable. No respiratory value is synthesized, no RR qualification is relaxed, and SpO₂ remains a research candidate.

The classification-to-reliability handoff subsequently identified a narrower text defect in this first version: 150 observed seconds with one 800 ms interval each pass the 80% beat-coverage boundary but contain only 120 seconds of beat duration, so no 150-second spectral window is attempted. Calling this "no qualifying modulation in eligible windows" is inaccurate. The assigned respiration reviewer is correcting the attempted-window distinction independently. The hashes in this review identify the initial integrated snapshot, not that later correction; no respiratory success claim is inferred from the detector suite.

## Actual validation and remaining gates

The portable native run executed the integrated full detector with current production dependencies and 27 unchanged existing detector-test bodies plus two new contract tests: **29 passed, 0 failed**. The existing bodies also passed in both earlier before/after runs. `validation_summary.json` contains the raw-log links and source hashes. The integrated detector is exactly the original source plus the supplied patch.

The broader arithmetic, timezone and respiration tests were reviewed as source; this detector reviewer does not claim their execution from the detector run. Other evidence packages, native iOS CI and exact-build acceptance must be assessed independently.

Before describing the owner's problem as resolved, the remaining acceptance evidence is a retained direct-band night replay and preserved-database device upgrade showing automatic canonical sleep start/end, finalization, score/recovery availability or a truthful pending state, and consistent Home/analysis presentation. Sensor metrics must be shown only when their actual independent qualification succeeds. A consumer app's displayed times or scores are not treated as ground truth. No hardware capture or PSG-labelled sleep data was available to this detector experiment.
