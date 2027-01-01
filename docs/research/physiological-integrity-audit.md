# Physiological data-integrity audit: raw BLE to Home (research and regression note)

Scope: main and PR #498, including commit 8a8c9b8 (raw-backed shadow replay). This note records what was read, what was confirmed by a test, and what remains unverified. No production code, scoring, gate or threshold is changed. Algorithm-freeze is not bypassed. No measurement is invented: where a number is needed it is marked as pending replay.

## Method

Read from main: ios/Strap/Analysis/Recovery.swift, RecoveryDiagnostics.swift, CaptureAnalysis.swift (CaptureSummary, DailyAnalysis.metrics, mergeDay, awakeBaseline), AnalysisTypes.swift (Stats, Baseline, DayMetrics, RecoveryResult), Hrv.swift, SleepStager.swift, Respiration.swift (already read in PR #498), V18Record.swift, and the history ingest in Band/BandLink.swift. BandLink.swift was grepped with line numbers rather than read in full. Not read: Home views, JournalStore, SleepDetect, SleepSession, ClockDrift.swift, WhoopDerivedStrain, Karvonen, and the SQLite layer. Findings that depend on those files are marked.

## Trace

Raw BLE frame (Gen5Frame) to V18Decoder.decode (V18Record.swift) to BandLink history ingest (dedupe by recordIndex, then capturedSamples) to CaptureWriter and SQLite to CaptureSummary.make and DailyAnalysis.metrics (per-day HRV, RHR, awake baseline inputs, strain, skin temperature, oxygen candidate) to BandLink merge (DailyAnalysis.mergeDay, replacesSleep) to Recovery.score and RecoveryDiagnostics to Home.

## Confirmed defects (each has a strict expected-failure test in PhysiologicalIntegrityAuditTests)

R-1, High. Recovery.score (Recovery.swift) renormalizes the weighted average over the components that are present. With identical physiology at baseline (HRV and RHR z = 0, so each component is 50), 90% sleep performance gives 62 and no sleep measurement gives 50. A missing sleep measurement therefore lowers recovery by about 12 points. The same renormalization is repeated in RecoveryDiagnostics.Breakdown.init (activeWeight). Smallest safe fix: a documented neutral sleep component with a partial-score flag, or publishing a recovery only when all three components are present. Either changes production scores, so it needs validation and owner approval.

R-2, Low to medium. The respiratory illness penalty in Recovery.score and again in Breakdown.init is zero below a 1.2 rpm elevation and jumps to 2% at 1.2. A 0.1 rpm change therefore moves the score by about 1.5 points. The duplicated penalty in Breakdown also creates a drift risk. Smallest safe fix: a continuous ramp that starts at the threshold, with the two copies sharing one function.

RHR-1, Medium to high. The nightly RHR in DailyAnalysis.metrics is Hrv.restingHeartRate(primaryRows, windowS: 300). That is the median of every motion-verified quiet five-minute rolling mean across the whole primary night. Deep-sleep epochs are not used, so the median is pulled toward light sleep and quiet wakefulness. The doc comment cites an 8.1 to 1.5 bpm error reduction over five nights. That is not a validation: five retrospective nights with no confidence interval cannot support it. Smallest safe fix: publish a deep-sleep RHR alongside the current value as a shadow, and validate before any change.

RHR-2, Medium. Definitions differ between the Home summary and the daily history. CaptureSummary.make uses Hrv.restingHeartRate(ordered) with the default 60 s window and Hrv.restingHRV(ordered) with a 60 s minimum window. DailyAnalysis.metrics uses 300 s for both. The same night can therefore show different RHR and HRV on Home and in history. Smallest safe fix: one shared definition, passed explicitly.

HRV-1, Medium. Hrv.windowedSleepHRV accepts deepEpochs but uses them only in the fallback path. When any five-minute window qualifies, the nightly value is the mean over all qualifying windows. This contradicts the swsRestingHRV comment, which says SWS is preferred. Pinned by a characterization test. Needs a policy decision and a shadow comparison before any change.

HRV-2, Medium. Invalid beats are dropped at the decoder (V18Decoder.decode keeps only 200 to 3000 ms values), so Hrv never sees them. The 'invalid beat is a boundary' logic in Hrv.evaluateRuns therefore never fires, and RMSSD pairs the two valid beats on either side of a dropped beat within the same record. Hrv.rawBeats and rejectedBeats are computed from decoded counts, so dropped beats are invisible to every coverage figure. The decoder behaviour is pinned by V18DecodeDiagnosticsTests (testPartiallyInvalidBeatsKeepValidValues). The magnitude of the RMSSD error is not quantified. Smallest safe fix: a per-record disposition sidecar (V18RRClassifier) that feeds coverage denominators and boundary handling.

BLE-1, High for data integrity. BandLink.swift lines 4307 to 4317 deduplicate history by recordIndex alone and keep the first copy. A later retransmission of the same index with more valid beats is discarded at ingest, before Hrv.preferRetransmittedRR can rank it. The duplicate is counted in duplicatePacketCount, but its content is never compared. Silent loss of RR in replayed history. Smallest safe fix: compare the duplicate's disposition with the kept record, keep the preferred one, and log conflicts. This needs BLE review and cannot be unit-tested without refactoring the BandLink class.

BLE-2, Low, diagnostics only. BandLink.swift line 4334 counts a declared count above 4 as one rejected beat. The real number of lost beats is unknown from the decoded data, so the history RR rejection counter undercounts. Fix: count the declared slots, or report the over-capacity case separately.

BLE-3, Medium, unverified magnitude. BandLink.swift lines 4346 and 4409 feed clockDriftDetector.observe and publish lastClockDriftObservation. Grep shows no code path in BandLink that corrects archived timestamps. ClockDrift.swift was not read. If the strap clock drifts, the 300 s buckets, day keys and sleep boundaries are all shifted. Needs ClockDrift.swift review before a claim is made.

RESP-1, Medium (production respiration). Respiration.beatSegments filters out-of-range RR values in place and builds the cumulative time axis from what remains, so a dropped beat removes its duration from the axis. The shadow candidate avoids this by ending the segment instead, but production is unchanged. Owner review needed.

SLP-1, Medium. SleepStager.baseEmissions sets awakeCardiac to min(0, awakeCardiac) whenever motionQuiescent holds. Any positive cardiac wake evidence is therefore removed in quiet epochs, so quiet wakefulness with elevated HR variability is labelled light. shadowQuietWake (V16 shadow) is a research alternative and has not been validated. Needs before-and-after comparison on retained nights.

SLP-2, Medium. DailyAnalysis.metrics computes sleepHours as the sum of asleepHours over every scored session on the wake day, including daytime naps. sleepStartUnix and sleepEndUnix refer only to the primary night. Recovery uses reliableSleepHours in its fallback path when performance is missing, so a nap inflates the sleep component on that day. Verified by reading the constructor call. Needs a fixture around DailyAnalysis.metrics before a fix.

SLP-3, Low. SleepStaging carries no per-epoch or per-night confidence. Minute totals are shown to a precision the classifier does not support. This is a presentation issue.

SLP-4, Low. SleepStager.validRR accepts 300 to 2000 ms. The decoder, Hrv and Respiration accept 200 to 3000 ms, and V4 accepts 320 to 1800 ms. Replay selection also differs (SleepStager.preferRecord versus Hrv.preferRetransmittedRR). Shared decoded data is therefore interpreted under three different gates.

DATA-1, Low. Recovery.level classifies calibrating by a substring match on the reason text ('baseline'). A reword would silently change the category.

DATA-2, Medium (provenance). mergeDay keeps the prior awakeLnRMSSD, awakeRestingHR, zoneSeconds and strain when the fresh value is nil. This is deliberate protection against partial syncs, and the strain comment says so. The gap is that persisted awake values carry no coverage window, unlike sleep and zones. Pinned by a characterization test. Fix: store the coverage interval with each awake value.

## Checked and intentional, not defects

steps uses a max() merge in mergeDay. The comment states that a short later capture must not erase a fuller day, and that the merge is a lower bound. A partial capture would otherwise reduce the total, so this is not an error. It cannot correct an overcount, which is a limitation.

RMSSD, SDNN and pNN50 match hand computation (test above). Baseline uses the sample standard deviation (n-1), consistent with Stats. The logistic origin is 50 (test above). The TRIMP coefficients for male and female match the Banister constants cited in the code. The strain baseline subtraction is a design choice, not verified against any reference.

## Not confirmed, needs more evidence

OxygenHighSignalEvidence gates on the signed legacy psnrA view at 35. The decoder documents that opticalRawA is the unsigned byte. Whether 35 was calibrated on the signed view is unknown, so this is not called a defect.

Respiration regularity in SleepStager.contiguousRespRegularity is computed without detrend or taper, so low-frequency leakage into the 0.15 to 0.40 Hz band is possible. The Hann variant exists only in the V16 shadow path. The size of the effect is not measured.

RunningVO2 trend buckets days with unix/86400, which is UTC rather than local. Effect unquantified.

Recovery and HRV literature: RMSSD and pNN50 follow the Task Force of the ESC and NASPE (1996) definitions. The HF band is 0.15 to 0.40 Hz (Shaffer and Ginsberg, 2017). RR estimation comparisons are from Charlton et al. (2018, RRest). The sleep HRV and resting-HR methods are not compared against a published reference here; no independent reference algorithm was retrieved for them.

## Complexity note

Recovery.score and the Breakdown are O(1). RecoveryDiagnostics.hrvWindowEvidence calls stageSeconds per row over every segment, which is O(rows times segments) per bucket. That is acceptable for one night but should be indexed if segment counts grow.

## Test status

PhysiologicalIntegrityAuditTests contains six tests. Two are strict expected failures for R-1 and R-2. Four are passing checks: HRV formula scaling, logistic origin, nocturnal-stress continuity, and two characterization tests for H-1 and DATA-2. Strict expected failures turn an unexpected pass into a test failure, so fixing R-1 or R-2 requires removing the marker in the same change.

No CI result is claimed for this commit. The tests have not been compiled or run locally.

## Open items for owner decision (none implemented)

1. R-1 policy for missing sleep, and the matching change in RecoveryDiagnostics.Breakdown.
2. R-2 continuous ramp.
3. RHR-1 deep-sleep RHR: validate before any change.
4. HRV-1 whether SWS should be preferred.
5. HRV-2 and BLE-1 per-record disposition sidecar and duplicate-content comparison.
6. BLE-3 ClockDrift review.
7. RESP-1 production time-axis correction.
8. SLP-1 quiet-wake clipping and SLP-2 nap inclusion in sleepHours.
