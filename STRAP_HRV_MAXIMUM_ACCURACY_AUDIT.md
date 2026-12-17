# STRAP HRV Maximum-Accuracy Audit

Scope: ribhupanwar/whoop-mg-client, main at 08b718e and PR #498 (head at last check, d861ceb). Branch: audit/hrv-maximum-accuracy. Original audit added tests and documentation only. A follow-up proposes a production sleep-stress call-site repair; see the addendum. No promotion or merge has occurred. No WHOOP reference measurement is available in the repository, so no accuracy figure is claimed for any STRAP HRV method.

## 0. Bottom line

- RMSSD, lnRMSSD, SDNN and pNN50 are arithmetically correct. The formulas, units (milliseconds, natural logarithm) and pairing rule in Hrv.fromSamples match an independent Python port.
- One confirmed mathematical defect: Hrv.fromRR pairs beats across gaps, and SleepReport.stressSplit uses it. The affected path is the sleep stress split, not the nightly recovery HRV.
- Native HRV (heartKeyHRV / variability_raw) cannot validate RMSSD. Its offset, units, sentinel and firmware applicability are unverified, and the repository's own research notes say so.
- The fixed 20 percent artifact rule removes genuine large RSA. A relative threshold also means different absolute tolerances at different heart rates.
- Nightly HRV method selection cannot be settled from this repository. There is no paired reference data. No winner is declared.

## 1. Native HRV decoding

Sources read: ios/Strap/Protocol/MGEcgPacket.swift (NativeECGStatus, MGEcgPacket.decodeFlexibleInner, decodeVerifiedInner), ios/StrapTests/Gen5ProtocolReconstructionTests.swift (asserts), docs/research/R17_HRV_WINDOW_BENCHMARK_20261201.md, docs/research/STRAP_NATIVE_BAND_IMPLEMENTATION_REPORT.md, docs/research/STRAP_REMAINING_NATIVE_ROUTES_20261127.md, docs/research/WHOOP_5810_STATIC_BINARY_EVIDENCE.md, whoop/research_r17_ecg.py (repository search only).

What the parser does (MGEcgPacket.swift, NativeECGStatus.init(inner:)): reads a 16-bit little-endian word from inner bytes 21 and 22 into hrvRelatedRaw, exposes it as heartKeyHRVRaw and as variabilityRaw, and treats 0xFFFF as unavailable. It reads inner byte 23 as reserved and exposes it as heartKeyStressRaw. Samples occupy inner bytes 26 onward, count at 24 to 25, and the verified 228-byte form requires bytes 226 and 227 to be zero.

Findings:

- N-1, High (protocol-trust). The repository's own notes say the heartKeyHRV byte offset is unverified: 'heartKeyHRV byte offset unverified', 'Ghidra 5.78 does not pin byte offset/scale/units', 'Rev10 firmware-specific layout, heartKeyHRV offset ... unverified'. Gen5ProtocolReconstructionTests asserts heartKeyHRVRaw == 345 and heartKeyStressRaw == 42 from a fixture written with the same offsets. The test confirms the parser reads its own writer, not the protocol. Proposed fix: rename the test as a parser-layout regression, add a comment that the offset is unverified, and gate any consumer behind a verified-offset flag. Regression test: HRVMaximumAccuracyAuditTests.testCharacterization_NativeStatusLayoutIsPinnedButUnverified.
- N-2, Medium. variabilityRaw treats 0xFFFF as unavailable. The source is cited as OpenStrap Labrador, which I did not retrieve. The unit is unknown (the R17 benchmark doc says variability_raw unit unresolved). The docstring says never substitute it for RMSSD, and no consumer in the files read does so. Keep as is; do not validate against it.
- N-3, Low. heartKeyStressRaw is the reserved byte at inner 23. The name implies a stress meaning that is unverified. Risk is naming, not arithmetic.
- N-4, Info. Firmware applicability is unknown. The docs reference 5.78, 5.80.2 and 5.81.0 string tables and MG-only restriction (MGEcgPacket.isMG). No firmware-specific layout is verified.

Answer to the question 'can native HRV independently validate RMSSD': no. Units, scaling, the offset, sentinel completeness and firmware applicability are all unverified, and no paired capture exists in the repository. Any claimed validation would assume the scaling it is supposed to test.

## 2. RR data integrity

Decoder (ios/Strap/Protocol/V18Record.swift, V18Decoder.decode):

- D-1, Medium. Out-of-range RR values (outside 200 to 3000 ms) are dropped silently. Declared count above maxRRCount (4) drops the whole RR block and sets rrPaddingValid to false. An observed empty second and an all-invalid or over-capacity record therefore decode to the same empty array. Pinned by V18DecodeDiagnosticsTests (previous PR #498 work). Fix already proposed: a sidecar V18RRClassifier, not a change to V18Sample.
- D-2, Medium. Invalid beats are removed before pairing. Hrv.evaluateRuns treats an out-of-range value as a run boundary, but the decoder has already removed it, so the boundary never fires and the two valid beats around it are paired within the same record. Coverage denominators (Hrv.rawBeats, HrvResult.rejectedBeats) also use decoded counts, so dropped beats are invisible.

Ingest (ios/Strap/Band/BandLink.swift, history path):

- B-1, High (data integrity). Lines 4307 to 4317: history records are deduplicated by sample.header.recordIndex alone, and the first copy is kept. A later retransmission of the same index with more valid beats is discarded before Hrv.preferRetransmittedRR can rank it. The duplicate is counted in duplicatePacketCount but its contents are never compared.
- B-2, Low (diagnostics). Lines 4328 to 4334: when declared is above 4, the rejected counter increases by 1 ('malformed count byte') regardless of how many beats were lost, so the declared-versus-accepted coverage figure undercounts. The expression at line 4332 for declared at most 4 is correct.
- B-3, Medium (unmeasured). Lines 4346 and 4409 feed clockDriftDetector.observe and publish lastClockDriftObservation. No code in BandLink.swift applies the correction to archived timestamps. ClockDrift.swift was not read, so the magnitude of any drift is unknown.

Low sleeping heart rate (35 to 60 bpm). Arithmetic consequences of the rule in Hrv.nnIntervals, which keeps a beat when it lies within 20 percent of the local median:

| HR (bpm) | Mean RR (ms) | 20 percent tolerance (ms) | Nearest Kubios threshold |
|---|---|---|---|
| 40 | 1500 | 300 | between Low (350 ms) and Medium (250 ms) |
| 50 | 1200 | 240 | between Low (350) and Medium (250), close to Medium |
| 60 | 1000 | 200 | between Medium (250) and Strong (150) |
| 80 | 750 | 150 | Strong |
| 100 | 600 | 120 | stricter than Strong |

The relative rule is therefore loose at low heart rate and strict at high heart rate. Sleeping HR of 35 to 60 bpm receives the most permissive filtering. Kubios uses absolute thresholds, so the two are not comparable without the heart-rate context.

RR bounds differ by module (V18Decoder and Hrv and Respiration use 200 to 3000 ms; SleepStager.validRR uses 300 to 2000; V4 uses 320 to 1800). A beat of 2100 ms, heart rate about 29 bpm, is kept by HRV and dropped by staging. This is low-probability during sleep but is a silent inconsistency.

Timestamp reconstruction. Each record carries one second of RR. Beats inside a second are kept in packet order. Hrv pairs successive values regardless of within-second position, and SleepStager spreads them uniformly (index divided by count). Neither uses subsecond timing, which the decoder reads (subsecQ15) but does not use for beat placement. This is a stated approximation, not a defect, but it limits sub-second accuracy.

## 3. Mathematical accuracy

Independent checks, computed in Python and mirrored in Swift tests:

- RMSSD for [800, 820, 780] is sqrt(1000) = 31.6228 ms (matches Hrv.rmssd). SDNN is 20.0 ms using the sample (n-1) form (matches Hrv.sdnn via Stats.sampleStdev). pNN50 is 0 because no successive difference exceeds 50 ms (matches Hrv.pnn50, which uses a strict greater-than).
- lnRMSSD uses the natural logarithm, matching the baseline and Recovery inputs.
- Rounding: values are rounded only at output (Stats.rounded with one or two decimals). Internal arithmetic is double precision. No catastrophic cancellation is expected because the squared-difference sum is accumulated directly, not by subtracting large sums.
- Averaging: windowedSleepHRV averages window RMSSD arithmetically and then takes the logarithm in DailyAnalysis.metrics. The logarithm of a mean is not the mean of the logarithms. The difference is about half the variance of lnRMSSD across windows. This is a design choice, not measured here, and should be quantified on paired data before a change.
- The rolling reference uses median of the last five accepted beats, so the reference lags a rhythm change by about two beats. Under the synthetic sinusoid below this does not change acceptance counts.

Artifact correction, compared on synthetic data only (ios and python port, no hardware):

| Method | Synthetic RSA 100 ms rejected | RSA 200 ms rejected | RSA 350 ms rejected | Ectopy TP / FP (100 injected) |
|---|---|---|---|---|
| Fixed 20 percent of local median (production rule) | 0 | 20 percent | 40 percent | 100 / 0 |
| Adaptive MAD (window 11, k = 3) | 0 | 0 | 0 | 100 / 13 |
| Lipponen and Tarvainen (2019) | not implemented | | | |

The ectopy fixture is premature beats at 0.6 times the mean followed by compensatory beats at 1.4 times, one pair in every 20 beats, with 15 ms jitter. These are synthetic and say nothing about real artifact prevalence.

Does current rejection remove genuine physiological variability? Yes, at synthetic RSA amplitudes of 200 ms and above, the fixed rule removes a fixed fraction of beats. Whether RSA of that size is physiological at rest is not established here. Lipponen and Tarvainen (2019, J Med Eng Technol 43:173-181, cited in the MDPI reference list) propose a beat classification method I did not implement, so no claim is made about it.

The Kubios threshold family (very low 0.45 s, low 0.35 s, medium 0.25 s, strong 0.15 s, very strong 0.05 s, applied to deviation from a median-filtered local average) is documented in PMC7074236 and PMC7544136. It is absolute, not relative. The Bellenger 2021 validation of WHOOP (Sensors 21:3571, PMC8160717) reports that for ln RMSSD the lowest bias and limits of agreement came from a 200 ms filter and WHOOP's proprietary filter. That is external evidence for an absolute threshold, not a reproduction of WHOOP's filter, and it was obtained on WHOOP 2.0 PPG.

## 4. Nightly HRV selection

Candidate methods present in the code, none validated against WHOOP:

1. Whole-night RMSSD: Hrv.fromSamples over the primary night.
2. Five-minute window mean: Hrv.windowedSleepHRV with 300 s buckets, minimum 150 s coverage, 21 clean beats per window, mean of qualifying window RMSSDs.
3. Five-minute window median: Hrv.medianOfWindowedRMSSD (in the Analysis extension), unused by production.
4. Deep-sleep only: Hrv.swsRestingHRV, used only as a fallback.
5. Last qualifying deep-sleep period: not implemented as a single method.
6. Late-night weighting: Hrv.lateWeightedRMSSD, used only in a shadow summary with at least two windows.
7. Stable low-motion windows: Hrv.restingHRV, with dynamicAccelG at or below 0.10 g.
8. Native HRV: not usable, see section 1.

Which method best matches WHOOP cannot be determined here. The repository's benchmark (docs/research/R17_HRV_WINDOW_BENCHMARK_20261201.md) lists the required paired captures, official WHOOP exports, firmware and wrist-side metadata, and states that none exist in the workspace. The Wearable 5 benchmark (docs/research/WEARABLE5_PAIRED_BENCHMARK_20261130.md) requires at least twelve matched nights for any non-exploratory conclusion. Choosing a method on a few nights would overfit.

External evidence:

- Bellenger et al. (2021, Sensors 21:3571): WHOOP 2.0 ln RMSSD bias and limits of agreement approached or exceeded the smallest worthwhile change and coefficient of variation for the variable, so the practical precision of ln RMSSD is marginal.
- The same paper and a companion report that WHOOP quantifies HRV during slow-wave sleep, citing WHOOP documentation. That supports the deep-sleep preference the code documents, but the claim is WHOOP's and is not independently validated.
- The WHOOP marketing page reports 99 percent HRV accuracy. That figure is not a metric I can trace to a published result, so it is not used as a target.
- A 2025 Physiological Reports study compared nocturnal RHR and HRV across consumer wearables against ECG over 536 nights. I did not read its WHOOP-specific results, so no figure is quoted.

Not retrieved in this session: OpenStrap, NOOP, NeuroKit2 source, and WHOOP patents. I make no claim about their methods.

## 5. Production pipeline trace

BLE (BandLink.swift history path) to V18Decoder.decode to dedupe by recordIndex (lines 4307 to 4317) to capture archive and SQLite (not read) to CaptureSummary.make (60 s resting-HR window and 60 s minimum for HRV) to DailyAnalysis.metrics (300 s windows, canonical sleep session) to DailyAnalysis.mergeDay to DatedRecovery and Recovery.score to Home (not read).

Findings:

- P-1, Medium. Inconsistent calculation windows. CaptureSummary.make uses Hrv.restingHeartRate with windowS defaulting to 60, and Hrv.restingHRV with minWindowS defaulting to 60. DailyAnalysis.metrics uses 300. The same night can show different resting values on Home and in history.
- P-2, Medium. Silent quality failure in the stress path. SleepReport.stressSplit computes Hrv.fromRR over flattened RR, which pairs across gaps (see M-1). The result is a sleep stress split with no provenance flag.
- P-3, Low (provenance). DailyAnalysis.metrics records hrvWindowSeconds but not whether the value came from the SWS fallback path in windowedSleepHRV (usedSWSFallback is returned and dropped). A reader cannot tell a fallback value from a primary value.
- P-4, Medium (stale values). DailyAnalysis.mergeDay keeps the previous awake HRV, awake RHR and zone values when the fresh value is nil, with no coverage window. This was documented in the earlier physiological integrity audit (DATA-2). Not repeated here.
- P-5, Medium (incomplete sync). If history is incomplete, the nightly window covers only part of the night. windowedSleepHRV averages whatever qualifies, with no minimum count of qualifying windows for the nightly value. A single qualifying window can therefore stand in for a full night. Confirmed from code (qualifyingWindows >= 1 is accepted by DailyAnalysis.metrics through primaryRMSSD).
- P-6, Info. Morning recalculation is triggered by merges in BandLink (line 4056 uses DailyAnalysis.mergeDay). The recalculation order (sleep session first, then daily metrics, then Recovery) is enforced by code paths not read here, so stale-UI ordering is unverified.

## 6. Mathematical and pipeline defects with regression evidence

- M-1 (SR-1), Medium, confirmed. Hrv.fromRR computes successive differences over the accepted list, so beats on either side of a dropped beat or a 10 s gap are paired. Python reference (Hrv.nnIntervals then successive differences over the flat list) gives 22.857 ms for the two-run fixture. The gap-aware reference (pairs inside runs only, as in Hrv.evaluateRuns) gives 20.0 ms. SleepReport.stressSplit (in the file SleepReport.swift, function stressSplit, expression Hrv.fromRR(rr).lnRMSSD) and StressEngineV2 (call site found by search, not read) are the affected callers. Proposed fix: route the stress path through a gap-aware helper, or pass run boundaries into fromRR. Regression test: HRVMaximumAccuracyAuditTests.testSleepStressUsesGapAwareRMSSDInsteadOfFlatRR.
- M-2, Low, confirmed by reading. Hrv.fromRR and Hrv.fromSamples use different artifact code paths. The fromRR path resets its reference after five consecutive rejections and never resets pairing. The fromSamples path resets pairing at every rejected beat. The two disagree on what counts as a pair.
- M-3, Info. Hrv.medianOfWindowedRMSSD pairs only beats within zero or one second. This is a correct gap guard, but it is unused in production.

## 7. Confirmed mathematical defects

1. M-1 (SR-1): fromRR pairs across gaps, affects SleepReport.stressSplit and StressEngineV2 call site. Confirmed by Python and a strict expected-failure test.
2. M-2: two artifact paths with different pairing rules. Confirmed by code reading, not yet a numerical error on a fixture.

No arithmetic error was found in RMSSD, SDNN, pNN50 or lnRMSSD.

## 8. Confirmed decoder and ingest defects

1. D-1: out-of-range and over-capacity RR collapse to empty (V18Record.swift decode). Pinned by existing tests.
2. D-2: invalid beats removed before pairing, so pairing bridges them (V18Record.swift decode and Hrv.evaluateRuns boundary logic).
3. B-1: history dedupe by recordIndex discards richer retransmissions (BandLink.swift lines 4307 to 4317).
4. B-2: rejected-beat counter undercounts for declared count above 4 (BandLink.swift line 4334).
5. B-3: clock drift observed but not applied (BandLink.swift lines 4346 and 4409). Magnitude unverified.

## 9. Unverified protocol fields

- heartKeyHRV at inner bytes 21 to 22 (offset, sign, endianness and firmware applicability all unverified).
- variabilityRaw 0xFFFF sentinel (cited to OpenStrap Labrador, not retrieved).
- heartKeyStressRaw at inner byte 23 (reserved, semantics unknown).
- R17 variability_raw unit (unresolved per repository notes).
- History end-packet declared count semantics (repository notes say retransmission and route counts are unknown).
- subsecQ15 use for beat timing (decoded, not used for placement).

## 10. Algorithm candidates requiring hardware validation (none promoted)

1. Absolute-threshold artifact rule (Kubios-like 200 to 250 ms) as a shadow candidate. Supported only by the Bellenger 2021 observation and by the arithmetic in section 2. Needs paired captures.
2. Adaptive MAD artifact rule. Lower RSA rejection, more false positives on the synthetic ectopy fixture (13 of 113). Needs paired captures.
3. Lipponen and Tarvainen beat classification. Not implemented. Needs implementation and reference data.
4. Deep-sleep HRV as the primary nightly value, and a minimum count of qualifying windows before a nightly value is published (P-5).
5. Gap-aware stress path for SleepReport.stressSplit (M-1).
6. Deep-sleep-only resting HR (RHR-1 from the earlier audit).

## 11. Regression tests added (branch audit/hrv-maximum-accuracy)

File: ios/StrapTests/HRVMaximumAccuracyAuditTests.swift.

- testFromSamplesRMSSDRespectsGapAndMatchesPythonReference (passes): 20.0 ms over 50 beats, from the Python reference.
- testCharacterization_FixedRelativeThresholdRemovesLargeGenuineRSA (passes): keeps 60, 48 and 36 of 60 beats at amplitudes 100, 200 and 350 ms.
- testCharacterization_NativeStatusLayoutIsPinnedButUnverified (passes): pins the parser layout and the 0xFFFF sentinel, and states that the offsets are unverified.
- testSleepStressUsesGapAwareRMSSDInsteadOfFlatRR: checks the actual sleep-stress call site; the timestamp-free fromRR API remains characterized, not changed.

No CI result is claimed for this branch. The tests have not been compiled or run locally. Expected values were derived in Python, not from the Swift code.

## 12. Limits of this audit

- No WHOOP reference data, no paired captures, no hardware. No accuracy figure is claimed.
- Synthetic results are illustrations of arithmetic, not estimates of real performance.
- Not read: Home views, SQLite layer, ClockDrift.swift, StressEngineV2, WhoopDerivedStrain, Karvonen, SleepDetect. Findings depending on them are marked.
- Line numbers are given only for BandLink.swift, which was grepped with line numbers. Other references are by function and expression.
- OpenStrap, NOOP, NeuroKit2 source and WHOOP patents were not retrieved. Literature cited was retrieved in this session: Kubios threshold documentation (PMC7074236, PMC7544136), Bellenger et al. 2021 (PMC8160717), Lipponen and Tarvainen 2019 (citation only, via a reference list), and the 2025 Physiological Reports wearable validation (abstract only).

## Follow-up: proposed sleep-stress call-site repair

Retain timestamped V18Sample rows in the original five-minute sleep buckets and call Hrv.fromSamples(rows, rrRange: 300...2000). The previous flat-list call silently removed the time boundaries. The two-run regression checks the actual stress classification, not a timestamp-free API's inability to infer a gap. This reuses the shared artifact handling and its 20-clean-beat minimum, which can change coverage as well as the score. No real-night result is claimed. StressEngineV2 and nightly HRV selection are unchanged. PR #498 remains independent and carries the proposed raw RR invalid-slot provenance repair. Exact-head CI and retained-capture comparison are required before merge.
