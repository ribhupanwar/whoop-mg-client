# Sleep Staging V2 — engineering handoff

Branch: feat/sleep-staging-v2-shadow-validation. Draft PR: #515. Base main: 8d226f5c7a53ac6d262edb821a5755a4a39b8e09.
Updated: 2026-12-07 (seventh session). Head at start of session: b3f79e04c3af60d9ce8e37a723c4fa11714c371b (ChatGPT, BandLink streaming export and MainActor guard). Head after this session: see commit log.
Tooling: GitHub read/write via connector. Python 3.12 with numpy and scipy is available in the research sandbox for simulations only. No Swift compiler, no Xcode, no test execution in this environment, and no real-night data. The connector shows job status and IDs, not logs. Compile and XCTest results must be read from GitHub Actions by the owner or ChatGPT.

## Source of truth
This file is a log, not the spec. Re-read the code and the PR diff before relying on it.
Research index (all under docs/research/):
- SLEEP_STAGING_V2_RESEARCH.md (round 1)
- SLEEP_STAGING_V2_RESEARCH_ROUND2.md (round 2, corrected in 2af7738)
- SLEEP_STAGING_V2_RESEARCH_ROUND3.md (round 3: citation verification, retractions, NOOP/OpenStrap/Atria, validation gaps, 5dfc8eb)
- SLEEP_RSA_BEAT_TIMING_FINDINGS.md (this session: beat timing and RSA, 734a8c5)
- SLEEP_STAGING_V2_SOURCE_AUDIT.md (audit)
Simulation: tools/research/rsa_timing_sim.py (7ff73e0). Shadow research only. Not imported by the app.

## Commit log (recent)
- 9987199 personal HR baseline builder, V2 feature tests, offline replay CLI, research round 1.
- 712f2e8 diagnostics exporter (new). e9f76b6 export round-trip test (new).
- 593bf97 merge of main 8d226f5. 8b13c46, 7f18936, 7016fcf, d1021fd handoff updates.
- 0074995, 2af7738 research round 2 and corrections.
- 5ad5fa7 ChatGPT: UI export from saved archive.
- 0fe70db ChatGPT: raw NN coverage, over-delivery flag, prior-night CLI baseline, RMSSD coverage-only and quiescence-only ablations.
- 4297e89, 3d16468 cleanup policy (new file and tests).
- 7d5c022 ChatGPT: export cleanup in BandLink, export guard, Deep-to-Light sensitivity, REM clock prior off, state-3 override off, unclipped quiet-wake cardiac ablation.
- b344b54 streaming diagnostics writer `writeDiagnostics`. cf6f773 its tests.
- 5dfc8eb research round 3.
- b3f79e0 ChatGPT: streaming exporter integrated into BandLink; export guard on MainActor.
- 7ff73e0 simulation script (research only).
- 734a8c5 RSA and beat-timing findings.
- (this session) handoff update: this file.

## CI status
- Head e9f76b6, run 47751632686: protocol-tests (5 of 6) SUCCESS, protected-algorithms SUCCESS. Windows 3.11 protocol job was in progress at last check.
- Heads after e9f76b6: no check runs visible to the connector.
- iOS build-test-ipa, build-test-watch, algorithm-freeze: NOT visible on any recent head. UNVERIFIED.
- Action for owner or ChatGPT: check the iOS and algorithm-freeze jobs on the current head and report failing run and job IDs.

## Verified packet semantics (separate from hypotheses)
VERIFIED-REPO (WHOOP_BLE_FIELD_VALIDATION.md, WHOOP5_MG_REFERENCE_IMPLEMENTATION_MATRIX.md):
- V18 header: record_index u32, unix u32, subsec_q15 u16. t = unix + subsec_q15/32768. The timestamp belongs to the record.
- RR count at inner[15] (declared, at most 4). RR int16 LE in milliseconds at offsets 16–23, accepted 200–3000 ms.
- Hrv.swift: multiple genuine beats can share a packet-second timestamp; packets must be deduplicated as whole units.
NOT ESTABLISHED: whether subsec_q15 refers to the first beat, the last beat, emission time or another reference; the temporal order of RR values inside a packet; whether packets are emitted for seconds with no beats; any sub-second beat timing.
Caution: PHASE15_RR_PACKET_QUALITY_AUDIT.md describes a different RR layout (up to 7 intervals). Do not apply it to V18.

## Beat-timing and RSA findings (simulated where stated)
CODE: the app assigns beats within a packet second evenly (s + i/n). RMSSD uses RR values, not times, except for pair contiguity. Respiratory regularity resamples on times, so it depends directly on the timing assumption.
SIMULATED (synthetic physiology, not STRAP data):
- Synthetic spread error: 190–480 ms RMS at 40–65 bpm. Anchor-based reconstruction is exact by construction, which shows the upper bound only.
- Gap rule (floor-second difference at most 1) keeps only 50% of pairs at 40 bpm, 67% at 45, 80% at 50, 91% at 55, 98% at 60. RMSSD is biased by up to about 7% at 45 bpm.
- Respiratory run unavailable for every seed at 40, 45 and 50 bpm under the current rule. Available at 55 bpm and above. This is a systematic absence that tracks low heart rate, which is the stage of interest for Deep.
- V1 peak-fraction baseline with no respiratory modulation depends on run length: 0.65 at 55 bpm (short runs, about four DFT bins), 0.07 at 60, 0.04 at 65. A statistic-validity defect, independent of timing.
- Synthetic timing shows spuriously high discrimination at 65 bpm (d′ 18.4, truth 7.3). Artefact of whole-second quantisation. Do not compare absolute d′ across timing models.
- Lomb-Scargle has a stable no-modulation baseline (0.04–0.08) at 55–65 bpm and handles irregular times, but has lower discrimination than FFT at 55 bpm. Shadow comparator only.
- Packet loss 10% reduces discrimination by about a third at 65 bpm. Duplicates deduplicated per second: no effect.
- 5% of packets anchored 0.5 s late: d′ halves (7.6 to 3.4) and the baseline rises (0.08 to 0.12). Anchor hypotheses need discontinuity detection before use.
- Four-slot cap is not binding within 40–65 bpm.
HYPOTHESIS (not measured): the low-heart-rate absence and the run-length baseline could move Deep and REM classification. The effect needs retained nights. The trace CSV already exports resp_regularity per epoch, so the check needs no new code.

## Questions answered (short form)
1. Record timestamp reference: not established by the repository. Needs a capture test.
2. Cumulative RR timeline: reliable only within a packet, if the anchor is correct and RR order is known; across packets it needs continuity and discontinuity checks.
3. Synthetic versus RR-derived timing: 190–480 ms RMS difference under the simulation, zero under exact anchors. Real difference unknown.
4. Lomb-Scargle versus interpolated spectral: LS more stable at baseline; not uniformly better in discrimination.
5. 40–65 bpm: summarised above. Below 55 bpm the feature is unavailable.
6. Missing seconds, duplicates, slots, discontinuities: summarised above.
7. Effect on respiratory regularity: availability and baseline quantified. Effect on Deep/REM not measured.
8–10. Alternatives shadow-only; production respiration and V1 unchanged; verified semantics separated.

## Deep dwell-duration model
Design only (round 3 section 4). Not implemented. No model trained on STRAP's own predicted stages, as instructed. Any future dwell model must be estimated from retained nights with owner-reviewed stage evidence, never from STRAP's predicted stages as if they were ground truth.

## Validation gaps (ranked)
1. Beat-time semantics of subsec_q15 unknown. Decisive for RSA. Capture test (see below).
2. Respiratory statistic baseline depends on run length. Needs a run-length-normalised or Lomb-Scargle shadow comparator, validated on retained nights.
3. Gap rule removes low-heart-rate pairs and runs. Needs packet-emission check and retained-night tabulation by heart-rate band.
4. Synthetic timing inflates apparent discrimination at high heart rate. Any comparison must use one timing model at a time.
5. No epoch-level reference labels. No epoch accuracy claims.
6. Non-causal in-night normalisation (retrospective only).
7. Prior-night baseline built from V1 staging.
8. PhysioNet multi-night data: no RR; cannot test RSA or RMSSD.
9. Ablation interactions untested.
10. Export memory unmeasured on device; ChatGPT has now switched BandLink to the streaming path, so the next device measurement applies to it.
11. Export guard thread-safety: now on MainActor per ChatGPT; verify on CI.
12. CI unverified for all new files.
13. Industry-authored literature (Altini and Kinnunen; Oura conflict).
14. Consumer-wearable agreement is not accuracy.

## Ordered validation plan
1. Owner (device, retained raw capture): determine whether subsec_q15 aligns with the first beat, the last beat or neither. For packets with two or more RR values, check whether the offset implied by cumulative RR sums is constant under each anchor. Decisive, and needs no stager.
2. Owner: check whether packets are emitted for seconds with no beats.
3. Retained nights (summary only in PR): tabulate resp_regularity availability by heart-rate band and by stage from the existing trace CSV. Test the low-heart-rate absence and baseline hypotheses.
4. Only after 1–3: shadow Lomb-Scargle comparator and a run-length-normalised respiratory statistic, each default off, compared with V1 on retained nights. No change to V1 weight or definition without owner approval.

## Ablations present (default off)
- Deep: latency guard, missing-flatness neutral, flatness gate scale, Deep prior offset, Light-to-Deep scale, Deep-to-Light half and double.
- Deep evidence: robust relative-HR; RMSSD weight; RMSSD coverage-only; RMSSD quiescence-only; RMSSD gated (combined).
- REM clock prior off. Awake: state-3 override off; quiet-wake cardiac unclipped.
- Candidate (combined; not default). SDNN: diagnostic only.

## Not done in this session
- Capture-based timestamp test (requires owner device data).
- Retained-night respiratory tabulation (requires owner summary).
- Any shadow implementation of Lomb-Scargle or a normalised statistic in the Swift code (deliberately deferred until the capture test answers question 1).
- Deep dwell model implementation.
- Swift compile and XCTest for any file added in this session (none added to Swift code).

## Known limitations
- RR statistics use synthetic within-second times in the app, pending the capture test.
- RMSSD and SDNN windows (±90 s) are not comparable to published epoch-level or 5-minute values.
- percentileRank of a missing flatness value returns 0.5 in V1 (Deep penalty 1.25). missingFlatnessNeutral is the V2 ablation.
- NN coverage denominator comes from measured HR, which can itself be an artifact.
- The Dec 7 comparison is agreement with a consumer product on one night. Do not tune to it.
- Agreement with a consumer wearable is agreement, not accuracy.

## Recommended next steps (in order)
1. Owner or ChatGPT: check iOS build-test-ipa, build-test-watch and algorithm-freeze on the current head. Report failing run and job IDs.
2. Owner: run the subsec_q15 anchor test on one retained raw capture and record the result (offset constancy under each anchor) in this handoff.
3. Owner: confirm whether empty seconds produce packets.
4. Owner or local checkout: tabulate resp_regularity availability by heart-rate band and stage on retained nights (summary only).
5. Keep V2 shadow-only. No promotion without independent real-night multi-night validation and owner approval.


## 2026-12-17 conflict reconciliation

The current main implementation, including its newer V2–V5 shadow options, retained-history and memory protections, V1 defaults, and five exact matching native V2/export test files, is retained unchanged. SleepStagerReplay now counts only contiguous stage transitions, matching current main. The existing BandLink diagnostics export method is also retained. The old SleepAnalysisView export control is **not reintroduced**: re-exposing this potentially memory-intensive export needs native device stress validation following the RAM/Jetsam work. The original UI proposal remains in the first-parent history of this draft. This reconciliation adds only the previously absent research documents and offline replay utilities; no candidate staging is promoted, no production physiological behavior is changed. The offline shell harness follows the current main Foundation-only capture-recovery extraction. Exact-head CI and actual local Swift replay/retained-device validation remain pending.
