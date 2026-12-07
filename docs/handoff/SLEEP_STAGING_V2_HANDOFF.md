# Sleep Staging V2 — engineering handoff

Branch: feat/sleep-staging-v2-shadow-validation. Draft PR: #515. Base main: 8d226f5c7a53ac6d262edb821a5755a4a39b8e09 (includes #485, #502, #509, #514 merged).
Updated: 2026-12-07 (third session). Head after main integration: 593bf97f193d16d04e1819436ffa247b45eaf674 (merge of main into e9f76b6).
Tooling: GitHub read/write via connector only. No Swift compiler, no Xcode, no test execution, no real-night data in this session. The connector shows job status and IDs, not job logs. Compile and XCTest results must be read from GitHub Actions by the owner or ChatGPT.

## Source of truth
This file is a log, not the spec. Re-read the code and the PR diff before relying on it. Detailed audit: docs/research/SLEEP_STAGING_V2_SOURCE_AUDIT.md. Literature and external sources: docs/research/SLEEP_STAGING_V2_RESEARCH.md.

## Commit log for this branch (recent)
- 9987199 feat(sleep): personal HR baseline builder, V2 feature tests, offline replay CLI, research review, handoff.
- 712f2e8 feat(sleep): bounded deterministic sleep-staging diagnostics export (standalone). New file `ios/Strap/Analysis/SleepStagingDiagnosticsExport.swift`. No existing file changed.
- e9f76b6 test(sleep): export-to-replay round trip for sensor diagnostics (synthetic). New file `ios/StrapTests/SleepStagingDiagnosticsExportTests.swift`.
- 593bf97 merge of main 8d226f5 into the branch (via update_pull_request_branch). No conflicts were reported; main changes did not touch the new files.

## CI status at last check
- Head e9f76b6, run 47751632686: protocol-tests (ubuntu 3.11, ubuntu 3.13, macOS 3.11, macOS 3.13, windows 3.13) SUCCESS; protocol-tests (windows 3.11) was still in progress at the last check. protected-algorithms SUCCESS.
- iOS build-test-ipa and build-test-watch had NOT appeared on e9f76b6 at the last check. Earlier (9987199) they ran: build-test-watch passed and build-test-ipa was in progress. Whether they re-ran on 593bf97 is UNVERIFIED. The owner or ChatGPT must confirm on the exact head.
- Algorithm-freeze job was not visible in check runs on 9987199 or e9f76b6. UNVERIFIED.
- Swift compile and XCTest results for the new files are UNVERIFIED. If a job fails, report run and job IDs; logs are not visible to this connector.

## Done and verified by reading code (not executed)
- Production V1 default path: `V2Options()` adds exact zeros/ones, keeps the original transition table, and keeps latency guards on. V2 features are computed but scored only when a non-default option is set. `stage(v2: nil)` and `stage(v2: V2Options())` are asserted equal by tests.
- RR features (SleepStager.rrQuality): RMSSD is the root mean square of successive differences between consecutive clean beats within one packet-second step (floor difference <= 1), withheld below 20 pairs. SDNN is the sample SD of clean NN beats over a +-90 s window, withheld below 20 beats. Artifact rule: a beat is rejected if it is outside 300-2000 ms or deviates more than 20% from the median of its +-2 neighbours. Rejected beats break pairs; nothing is bridged.
- Packet semantics (V18Decoder, read on 593bf97): at most 4 RR slots per second (maxRRCount = 4). Identical consecutive RR values are legitimate and are NOT deduplicated at beat level. Record-level dedupe keeps one packet per second (SleepStager.preferRecord).
- NN coverage (current behaviour): clean beats / beats implied by measured HR over the same +-90 s window. CLAMPED to 1, so over-delivery is hidden. Raw-ratio diagnostic NOT yet added.
- RMSSD Deep term is gated on artifact fraction, optional NN coverage and optional positive motion quiescence. The z-score population uses the same gate.
- SDNN and NN count: computed and exported, but NOT used in any emission. They are diagnostic only.
- Respiratory regularity (RSA peakedness, 0.15-0.40 Hz) IS used in V1 (weight 0.6 on Deep vs REM). It is an RR-derived feature that contributes to production V1 classification.
- Non-causal normalization: per-night z-scores of HR, HR SD, motion and RSA use the whole night (including future epochs). Local HR z uses a +-45 min window. These are retrospective-analysis properties, not real-time. The 30-second feature grid and the in-night reference are both non-causal.
- Personal HR baseline: `nightHRSummary`, `personalBaseline` (>=5 usable nights, median of medians, median of MADs), `priorNightBaselines` (only earlier nights, 28-night window, no future leakage), `leaveOneOutBaselines` (retrospective only). Blend weight is min(0.5, nights/28) in the scorer.
- Personal baseline in the replay CLI: NOT connected. `tools/replay_staging_v2.swift` runs only `SleepStagerReplay.standardVariants`. `personalizedVariants` exists but is not called by the CLI. Gap is open.
- Trace CSV (`SleepStagerReplay.traceCSV`): per-epoch HR, HR SD, flatness percentile, motion, RSA, RMSSD, SDNN, NN count/coverage, local and robust HR z, gate and latency penalties, V2 terms, per-stage scores, local margin, overrides, and missing-feature flags.
- Ablation switches present (default off): deep latency guard (`deepLatencyGuardEnabled`), missing flatness neutral, flatness gate scale, Deep log-prior offset, Light->Deep transition scale, robust relative-HR Deep term, RMSSD Deep term, and the bundled `rmssd_deep_0_3_gated` (weight + NN coverage + quiescence together).
- Ablation switches still missing (required by mission): NN coverage gate alone, quiescence gate alone, RMSSD evidence alone without the coverage gate (partly present), SDNN evidence (none), Deep entry and exit transition costs (only Light->Deep scale exists), REM temporal prior (none), Awake override behaviour (none).
- Diagnostic export (standalone, new): `SleepStagingDiagnosticsExport.sensorCSV` writes raw per-second input in the replay CLI schema (unix, record_index, subsec_q15, heart_rate_bpm, rr_ms, dynamic_accel_g, gravity_x/y/z_g, skin_temp_c, band_state, cardiac_flags, hr_quality_flags, signal_quality_log_variance, window_start_unix, window_end_unix). Records are not deduplicated, so replay sees the same input as the stager. Refuses empty windows and more than 200,000 rows. `diagnostics()` bundles sensor.csv, trace CSVs and summary.csv. `write()` is synchronous and must run off the main thread. NOT yet connected to retained sleep data or to any UI.
- Export-to-replay round-trip test (synthetic, new): parses the exported CSV with the same field handling as the CLI and checks every field, including identical consecutive RR. UNVERIFIED until CI runs it.
- UI access that already exists: Sleep Analysis > "Export Recovery diagnostics" (JSON with extended stageDecisionEvidence), and "Export sleep + wake context" (raw-sample CSV the replay CLI consumes).

## Not done / blocked
- "Export Sleep Staging Diagnostics" button in SleepAnalysisView: NOT added. PR #485 is now merged, so the overlap is gone, but `BandLink.archiveWriter` and `retainedHistoricalSamples` are `private` inside a ~300 KB BandLink.swift. The connector can only rewrite whole files, and that is unsafe for files this size. Needs a local checkout, or a small coordinated edit inside BandLink.
- Connecting the exporter to actual retained sleep data: depends on the same access. Not done.
- Background execution and bounded memory for the UI export: design only. The exporter is synchronous; the caller must use a background task.
- Personal baseline in the CLI: not done (see above).
- Raw NN coverage ratio and over-delivery diagnostic: not done.
- Remaining ablation switches (listed above): not done.
- SDNN classification evidence: research not completed; no SDNN weight added (correct, per mission).
- REM, Light and Awake candidate hypotheses: not added. Without retained-night traces, any term would be guesswork.
- External research (OpenStrap, NOOP, Atria, WHOOP patents, PhysioNet, PSG-validated methods): only excerpt-level review exists (docs/research/SLEEP_STAGING_V2_RESEARCH.md). No full source-code or full-paper review was done in this session.
- Real-night results and independent multi-night validation: NOT available. Dec 7 data is not in this session.

## Known limitations to keep in mind
- RR statistics use synthetic within-second beat times; pairs break across seconds with no beat start (more often at low HR).
- RMSSD/SDNN windows (+-90 s, about 3.5 minutes) are not comparable to published epoch-level or 5-minute HRV values.
- `percentileRank` of a missing flatness value returns 0.5 in V1 (Deep penalty 1.25); `missingFlatnessNeutral` is the V2 ablation.
- NN coverage denominator comes from measured HR, which can itself be a sensor artifact. Coverage is not an absolute measure of beat loss.
- The Dec 7 comparison is agreement with a consumer product on one night. Do not tune to it.
- Agreement with a consumer wearable is agreement, not accuracy.

## Next steps
1. Owner or ChatGPT: confirm iOS build-test-ipa, build-test-watch and algorithm-freeze on the exact head 593bf97. Report failing run and job IDs.
2. Add the raw NN coverage ratio and over-delivery flag to SleepStager.rrQuality as new fields (default behaviour unchanged).
3. Connect `personalizedVariants` to the replay CLI using `priorNightBaselines`, and add a test.
4. Add the missing ablation switches one at a time, each default-off, each with a test and a row in `ablations`.
5. Add the UI button in SleepAnalysisView via a local checkout (BandLink private access), using the diagnostics exporter in a background task.
6. Only after owner-run replay on retained nights: REM, Light and Awake hypotheses as default-off switches.
7. Keep V2 shadow-only. No promotion without independent multi-night validation and owner approval.
