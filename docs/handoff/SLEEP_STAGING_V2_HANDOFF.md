# Sleep Staging V2 — engineering handoff

Branch: feat/sleep-staging-v2-shadow-validation. Draft PR: #515. Base main: 8d226f5c7a53ac6d262edb821a5755a4a39b8e09.
Updated: 2026-12-07 (sixth session). Head at start of session: 7d5c022fe52d95e82cf53a0c24742aedc7651937 (ChatGPT). Head after this session: see commit log.
Tooling: GitHub read/write via connector only. No Swift compiler, no Xcode, no test execution, no real-night data here. The connector shows job status and IDs, not logs. Compile and XCTest results must be read from GitHub Actions by the owner or ChatGPT.

## Source of truth
This file is a log, not the spec. Re-read the code and the PR diff before relying on it.
Research: docs/research/SLEEP_STAGING_V2_RESEARCH.md (round 1); docs/research/SLEEP_STAGING_V2_RESEARCH_ROUND2.md (round 2, corrected in 2af7738); docs/research/SLEEP_STAGING_V2_RESEARCH_ROUND3.md (round 3, citation verification and retractions, 5dfc8eb).
Audit: docs/research/SLEEP_STAGING_V2_SOURCE_AUDIT.md.

## Commit log (recent)
- 9987199 personal HR baseline builder, V2 feature tests, offline replay CLI, research round 1.
- 712f2e8 diagnostics exporter (new). e9f76b6 export round-trip test (new).
- 593bf97 merge of main 8d226f5. 8b13c46, 7f18936, 7016fcf handoff updates.
- 0074995, 2af7738 research round 2 and corrections.
- 5ad5fa7 ChatGPT: UI export from saved archive.
- 0fe70db ChatGPT: raw NN coverage, over-delivery flag, prior-night CLI baseline, RMSSD coverage-only and quiescence-only ablations.
- 4297e89, 3d16468 cleanup policy (new file and tests).
- 7d5c022 ChatGPT: export cleanup in BandLink, concurrent export guard, Deep-to-Light sensitivity ablations, REM clock prior off, state-3 override off, unclipped quiet-wake cardiac ablation, test updates.
- b344b54 streaming diagnostics writer `writeDiagnostics` (one stage pass per variant, chunked sensor write, per-file write, .partial then move). `diagnostics`/`write` unchanged.
- cf6f773 streaming export tests (chunk boundary, byte-for-byte match with in-memory path, no partials, refusal before writing).
- 5dfc8eb research round 3.
- (this session) handoff update: this file.

## CI status
- Head e9f76b6, run 47751632686: protocol-tests (5 of 6) SUCCESS, protected-algorithms SUCCESS. Windows 3.11 protocol job was in progress at last check.
- Heads 0fe70db through 5dfc8eb: no check runs visible to the connector.
- iOS build-test-ipa, build-test-watch and algorithm-freeze: NOT visible on any recent head. UNVERIFIED.
- Action for owner or ChatGPT: check the iOS and algorithm-freeze jobs on the current head. Report any failing run and job IDs. ChatGPT handles log inspection.

## Physiological review of 7d5c022 (read from diff, not compiled)
- All new switches default to V1 behaviour (`deepToLightTransitionScale` 1, `remClockPriorEnabled` true, `state3WakeOverrideEnabled` true, `quietWakeCardiacUnclipped` false). `V2Options()` remains V1.
- Deep-to-Light transform: redistributes only the Light and Deep mass of the Deep row and leaves Rem and Wake unchanged, so the row still sums to one. Scale 0.5 gives Deep-to-Light about 0.063; scale 2 gives about 0.252. Both are shadow-only.
- REM clock prior off: sets only the clock term to zero. The latency guard is a separate term applied in stageEpochs, so this ablation is independent of it. Correct.
- State-3 override off: disables only the post-classification override. Trace fields for state-3 remain computed. Correct.
- Quiet-wake unclipped: when set, cardiac evidence stays signed during measured quiescence. This allows positive wake evidence from high HR while motion is quiet, which is the intended hypothesis. The shadowV16 quiet-wake branch is skipped when this flag is set. Acceptable, because the flag is only reachable through V2Options.
- BandLink export: cleanup keeps the new folder plus two recent older folders, and cleanup failures are ignored. Correct.
- Concern: `stagingExportInFlight` is a plain Bool on BandLink. Thread safety depends on BandLink being MainActor-isolated. VERIFY.
- Concern: BandLink still calls the in-memory `write` path. The streaming writer (b344b54) is not used by the app yet, so the memory benefit does not apply yet. ChatGPT to switch the call site to `writeDiagnostics`.
- No issue found that changes V1 output.

## Export memory (estimate, not measured on device)
- Worst case, 24-hour window: ~86,400 sample rows held in one array (~17–35 MB). The in-memory path also holds all variant traces and all CSV strings at once (~60–90 MB peak, estimate).
- Streaming writer (b344b54): one variant trace at a time, the V1 trace kept for the agreement column, and chunked sensor writes of 2,000 rows. Each variant is staged once, where the old path re-ran V1 inside every comparison. Memory from traces and strings drops substantially; the sample array remains. Not measured.
- Still to do: (1) switch BandLink to `writeDiagnostics`; (2) optionally release the BandLink `rows` array as soon as the call returns; (3) measure peak memory and wall-clock time on device for a real night and record the numbers here.
- Cleanup item: `summary` construction in `writeDiagnostics` contains a no-op `dropLast(0)` line. Harmless. Remove on next edit.

## Research status
- Verified in source pages this round: PMC4586373 (Munoz ML et al., PLoS ONE 2015;10(9):e0138921), PMC8271886 (Altini M, Kinnunen H, Sensors 2021;21(13):4302, Oura conflict of interest).
- Retracted: round-2 identifier flag on PMC6932379 (the identifier is correct).
- Corrected: "hardware-verified" WHOOP 5.0/MG attribution (from a fork, not NoopApp/noop); first author of PMC4586373 is Munoz, not Snieder.
- NOOP (NoopApp/noop README fetched): comparable documented stager, attribution to my-whoop and goose. Stager source not read.
- OpenStrap organisation page fetched: edge app; cites Banister TRIMP, Cole-Kripke, Lomb-Scargle. Analytics repository not found.
- ryanbr/noop PR 883 (excerpt): respiration from RSA is confidently wrong when beat timing is inaccurate. Directly relevant to gap 1 below.
- Atria: not found by name. Not cited.
- Still UNVERIFIED: PMC7653690 journal; PMC8160717 numbers; patents 10321871, 9655559, 11207021, 11877861 (assignees and claims); PMC6592508 transition values; the breathing-variability report.

## Deep dwell-duration model (design only, round 3 section 4)
- Hidden semi-Markov shadow model. Deep dwell parameters (gamma shape and scale) are estimated leave-one-night-out from retained nights. No fixed minimum-run threshold.
- Option `deepDwellModel`, default off. Implementation requires a SleepStager Viterbi change. Not started.
- Needs several retained nights to estimate anything. Cannot run on the Dec 7 night alone.

## Validation gaps (ranked; round 3 section 5)
1. Synthetic beat timing feeds the production RSA term (V1 weight 0.6). Highest priority. Determine whether the strap packet has sub-second beat timing. If not, quantify RSA bias on retained nights. No V1 change without owner approval. Lomb-Scargle is a candidate for a timing-robust shadow estimate.
2. No epoch-level reference labels. Only a consumer product's one-night totals. Epoch accuracy and kappa cannot be claimed.
3. Non-causal in-night normalisation. Retrospective only.
4. Prior-night baseline built from V1 staging. Systematic V1 bias enters the baseline.
5. PhysioNet multi-night data has no RR and about 0.2 Hz HR cadence. Tests HR-level terms only.
6. Ablation interactions untested. Factorial design needed over Deep, REM and Awake switches.
7. Export memory unmeasured; BandLink not yet on the streaming path.
8. Export guard thread-safety unverified.
9. CI unverified for all new files.
10. Industry-authored literature (Oura conflict) for the main 4-class figures.
11. Consumer-wearable agreement is not accuracy.

## Ablations present (default off)
- Deep: latency guard, missing-flatness neutral, flatness gate scale, Deep prior offset, Light-to-Deep scale, Deep-to-Light half and double.
- Deep evidence: robust relative-HR; RMSSD weight; RMSSD coverage-only; RMSSD quiescence-only; RMSSD gated (combined).
- REM: clock prior off. Awake: state-3 override off; quiet-wake cardiac unclipped.
- Candidate (combined; not the default).
- SDNN: no classification weight (diagnostic only; research supports this).

## Not done in this session
- Switching BandLink to the streaming writer (ChatGPT's file).
- Deep dwell model implementation.
- Factorial ablation design and runs (needs retained nights).
- Reading PMC6592508, PMC8160717 full text, patent claims, NOOP stager source.
- Device measurement of export memory and time.
- Compile and XCTest verification of every file added in this session.

## Known limitations to keep in mind
- RR statistics use synthetic within-second beat times. Pairs break across seconds with no beat start (more often at low HR).
- RMSSD and SDNN windows (±90 s, about 3.5 minutes) are not comparable to published epoch-level or 5-minute values.
- `percentileRank` of a missing flatness value returns 0.5 in V1 (Deep penalty 1.25). `missingFlatnessNeutral` is the V2 ablation.
- NN coverage denominator comes from measured HR, which can itself be a sensor artifact.
- Non-causal in-night normalisation.
- The Dec 7 comparison is agreement with a consumer product on one night. Do not tune to it.
- Agreement with a consumer wearable is agreement, not accuracy.

## Recommended next steps (in order)
1. Owner or ChatGPT: check iOS build-test-ipa, build-test-watch and algorithm-freeze on the current head. Report failing run and job IDs.
2. ChatGPT: switch BandLink to `SleepStagingDiagnosticsExport.writeDiagnostics` (streaming), verify MainActor isolation of `stagingExportInFlight`, and measure peak memory on device.
3. Owner or local checkout: determine whether the strap packet carries sub-second beat timing; quantify RSA bias on any retained night (gap 1). This is the most important validity question for the production RSA term.
4. Read PMC6592508 transition values and patent claims before any transition or attribution change.
5. Once several retained nights exist: run the factorial ablation over the Deep, REM and Awake switches, and the Deep dwell model, with the aggregate CSV and no tuning to the Dec 7 night.
6. Keep V2 shadow-only. No promotion without independent real-night multi-night validation and owner approval.
