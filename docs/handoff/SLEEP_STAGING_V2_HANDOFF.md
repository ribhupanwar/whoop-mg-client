# Sleep Staging V2 — engineering handoff

Branch: feat/sleep-staging-v2-shadow-validation. Draft PR: #515. Base main: 8d226f5c7a53ac6d262edb821a5755a4a39b8e09 (includes #485, #502, #509, #514).
Updated: 2026-12-07 (fourth session). Head at start of this session: 5ad5fa78a00e9e1e6ebddc90a0d687be03a0f26a (ChatGPT: UI export). Latest head after this session's commits: see commit log below.
Tooling: GitHub read/write via connector only. No Swift compiler, no Xcode, no test execution, no real-night data here. The connector shows job status and IDs, not job logs. Compile and XCTest results must be read from GitHub Actions by the owner or ChatGPT.

## Source of truth
This file is a log, not the spec. Re-read the code and the PR diff before relying on it. Research: docs/research/SLEEP_STAGING_V2_RESEARCH.md (round 1) and docs/research/SLEEP_STAGING_V2_RESEARCH_ROUND2.md (round 2). Audit: docs/research/SLEEP_STAGING_V2_SOURCE_AUDIT.md.

## Commit log (this branch, recent)
- 9987199 personal HR baseline builder, V2 feature tests, offline replay CLI, research round 1, handoff.
- 712f2e8 bounded deterministic diagnostics exporter (new file `ios/Strap/Analysis/SleepStagingDiagnosticsExport.swift`).
- e9f76b6 export-to-replay round-trip test (new file `ios/StrapTests/SleepStagingDiagnosticsExportTests.swift`).
- 593bf97 merge of main 8d226f5.
- 8b13c46 handoff (third session).
- 5ad5fa7 ChatGPT: opt-in export from the saved archive. Changes:
  - `SleepStagingDiagnosticsExport.swift`: sensor CSV computed once; `write` uses `[.atomic, .completeFileProtection]`.
  - `BandLink.swift`: new `exportSleepStagingDiagnostics()` reads `archiveWriter.samples(from:through:)`, runs the diagnostics in `Task.detached(priority: .utility)`, writes to Caches/sleep-staging-exports/<UUID>, adds provenance.txt, and cancels if the session changes.
  - `SleepAnalysisView.swift`: button "Export Sleep Staging Diagnostics" (accessibility id `sleep.exportStagingDiagnostics`), ShareLink for the CSV files, hint about privacy.
- 0074995 research round 2 (new file `docs/research/SLEEP_STAGING_V2_RESEARCH_ROUND2.md`).
- (this session) handoff update: this file.

## Review of ChatGPT commit 5ad5fa7 (read from diff, not compiled)
- UI export is opt-in, runs off the main thread, is cancelled when the session changes, and is labelled as experimental. Production V1 is not touched.
- UNVERIFIED compile dependencies: `archiveWriter.samples(from:through:)` with a `Result`-based completion (`continuation.resume(with:)`), `session.lifecycleID`, `session.movementBouts` used as `wakeEvents`, and `SleepPeriod` argument types. Compile result must be checked on the exact head.
- Bounded memory: the export reads up to 24 hours of samples into one array and then runs 10+ replay variants. The bound is the 24-hour cap, not a streaming design. "Bounded" is therefore true only in the sense of a fixed cap. Not measured.
- Storage gap: each export creates a UUID folder under Caches and nothing deletes old folders. Add a cleanup policy (delete on next export or keep the last N).
- Privacy: the sensor CSV contains raw per-second HR, accelerometry and gravity for the night. The hint in the view warns about this. Keep it.

## CI status
- Head e9f76b6, run 47751632686: protocol-tests (5 of 6 jobs) SUCCESS, protected-algorithms SUCCESS. The windows 3.11 protocol job was in progress at the last check.
- iOS build-test-ipa and build-test-watch: not seen on e9f76b6 or 8b13c46. Earlier, on 9987199, build-test-watch passed and build-test-ipa was in progress. No check runs were visible on 8b13c46 at the last check (total_count 0). Whether iOS jobs ran on 5ad5fa7 or later heads is UNVERIFIED.
- Algorithm-freeze job: not visible in any check-run list read this session. UNVERIFIED.
- Action for owner or ChatGPT: confirm iOS build-test-ipa, build-test-watch and algorithm-freeze on the exact head. Report failing run and job IDs. The connector cannot read the logs.

## Done and verified by reading code (not executed)
- Production V1 default path: `V2Options()` adds exact zeros/ones, keeps the original transition table, and keeps latency guards on. V2 features are computed but scored only when a non-default option is set. `stage(v2: nil)` and `stage(v2: V2Options())` are asserted equal by tests.
- RR features (SleepStager.rrQuality): RMSSD is the root mean square of successive differences between consecutive clean beats within one packet-second step (floor difference <= 1), withheld below 20 pairs. SDNN is the sample SD of clean NN beats over a ±90 s window, withheld below 20 beats. Artifact rule: beat outside 300–2000 ms, or more than 20% from the median of its ±2 neighbours. Rejected beats break pairs. Nothing is bridged.
- Packet semantics (V18Decoder, read this session): at most 4 RR slots per second (`maxRRCount = 4`). Decoder accepts RR in 200–3000 ms; the stager further filters to 300–2000 ms. Identical consecutive RR values are legitimate and are NOT deduplicated at beat level. Record-level dedupe keeps one packet per second (SleepStager.preferRecord).
- NN coverage (current behaviour): clean beats / beats implied by measured HR over the same ±90 s window. CLAMPED to 1, so over-delivery is hidden. Raw-ratio field NOT yet added (see Not done).
- RMSSD Deep term is gated on artifact fraction, optional NN coverage and optional positive motion quiescence. The z-score population uses the same gate.
- SDNN and NN count: computed and exported; NOT used in any emission. Diagnostic only. Round-2 research supports keeping SDNN diagnostic.
- Respiratory regularity (RSA peakedness, 0.15–0.40 Hz) IS used in V1 (weight 0.6 on Deep versus REM). It is RR-derived and contributes to production V1 classification.
- Non-causal normalization: per-night z-scores of HR, HR SD, motion and RSA use the whole night, including future epochs. Local HR z uses ±45 min. The in-night reference is non-causal. These are retrospective-analysis properties, not real-time inference. The 30 s grid is also whole-night.
- Personal HR baseline: `nightHRSummary`, `personalBaseline` (>=5 usable nights, median of medians, median of MADs), `priorNightBaselines` (only earlier nights, 28-night window), `leaveOneOutBaselines` (retrospective only). Blend weight min(0.5, nights/28) in the scorer.
- Personal baseline in the replay CLI: NOT connected. `tools/replay_staging_v2.swift` runs only `SleepStagerReplay.standardVariants`. `personalizedVariants` is not called by the CLI.
- Trace CSV (`SleepStagerReplay.traceCSV`): per-epoch HR, HR SD, flatness percentile, motion, RSA, RMSSD, SDNN, NN count/coverage, local and robust HR z, gate and latency penalties, V2 terms, per-stage scores, local margin, overrides and missing-feature flags.
- Ablations present (default off): deep latency guard, missing flatness neutral, flatness gate scale, Deep log-prior offset, Light->Deep transition scale, robust relative-HR Deep term, RMSSD Deep term, and bundled `rmssd_deep_0_3_gated` (weight + NN coverage + quiescence together).
- Ablations still missing (mission list): NN coverage alone, quiescence alone, SDNN evidence (intentionally not added per round-2 research), Deep entry and exit transition costs separately (only Light->Deep scale exists), REM temporal prior, Awake override behaviour.
- Diagnostic exporter: `sensorCSV` writes raw per-second input in the replay CLI schema, unmodified records, refuses empty windows and >200,000 rows. `diagnostics()` bundles sensor.csv, trace CSVs and summary.csv. Round-trip test added (synthetic).
- UI export: present (ChatGPT, 5ad5fa7). See review above.

## Research status
- Round 1 (`SLEEP_STAGING_V2_RESEARCH.md`): excerpt-level. PhysioNet multi-night HR+accelerometry dataset identified (no RR, so only HR-level terms can be tested on it).
- Round 2 (`SLEEP_STAGING_V2_RESEARCH_ROUND2.md`): excerpt-level. Key findings:
  - RMSSD outperforms SDNN in ultra-short windows (PLoS One 2015 PMC4586373; PMC6932379).
  - Coverage correlates with PPG-based staging agreement (PMC7653690, ρ≈0.25).
  - WHOOP breathing-variability idea is a secondary report only (UNVERIFIED).
  - NOOP repository README confirms a comparable project with cited methods. Its stager source was NOT read.
- Research corrections (must be fixed in round 2):
  1. PMC7653690 is labelled "Sleep Breath / PMC" in the doc. The journal name was not verified. Treat as unknown until checked.
  2. The row "RSA and HRV by sleep stage" cites PMC10244431 and PMC8923916. The LF/HF and RSA statement actually comes from the Dovepress article "It is All in the Wrist" (https://dovepress.com/it-is-all-in-the-wrist-wearable-sleep-staging-in-a-clinical-population-peer-reviewed-fulltext-article-NSS). Correct the citation.
  3. The attribution "Altini and Kinnunen" for PMC8271886 is inferred from a different article's text. Verify the authors from the PMC record.
- Not done in research: full-text reading of any source; NOOP stager source; Atria source; OpenStrap sleep-stager source; WHOOP patent claims; PhysioNet data itself.

## Not done / blocked (this session)
- Raw NN coverage ratio and over-delivery diagnostic in `SleepStager.rrQuality`. Requires editing the 1000-line `SleepStager.swift`. The connector can only rewrite whole files, and a full rewrite of that file in one call is too error-prone without a compiler.
- Personal baseline in the replay CLI. Needs a multi-night input design (CLI takes one export). Requires a deliberate rewrite of the CLI file and a test.
- Remaining default-off ablations (listed above). Same blocker as the NN raw ratio: they require hooks inside `SleepStager.baseEmissions` and `stageEpochs`.
- REM, Light and Awake candidates: no evidence-backed term added. Round-2 research suggests REM-specific terms should come from LF, HR-level and RSA differences, tested separately. No retained-night traces are available.
- UI cleanup for old export folders (see Review above).

## Recommended next steps (in order)
1. Owner or ChatGPT: check iOS build-test-ipa, build-test-watch and algorithm-freeze on the exact head. Report run and job IDs for any failure.
2. Owner or ChatGPT: inspect the compile dependencies in BandLink export (see review).
3. Owner or ChatGPT: add a cleanup policy for `sleep-staging-exports` in Caches.
4. Connector or next session: add the raw NN coverage field and over-delivery flag to `SleepStager.rrQuality`, as new fields only, with a test that default output is unchanged. Do this from a local checkout if possible, to avoid rewriting the whole file.
5. Connector or next session: connect `personalizedVariants` to the CLI using `priorNightBaselines`. Needs a CLI design: accept a directory of prior-night exports.
6. Add the missing ablation switches one at a time, each default-off, each with a test and a row in `ablations`.
7. Only after owner-run replay on retained nights: REM, Light and Awake hypotheses, default-off.
8. Fix the three research citation corrections above.
9. Keep V2 shadow-only. No promotion without independent real-night multi-night validation and owner approval.

## Known limitations to keep in mind
- RR statistics use synthetic within-second beat times. Pairs break across seconds with no beat start (more often at low HR).
- RMSSD and SDNN windows (±90 s, about 3.5 minutes) are not comparable to published epoch-level or 5-minute values.
- `percentileRank` of a missing flatness value returns 0.5 in V1 (Deep penalty 1.25). `missingFlatnessNeutral` is the V2 ablation.
- NN coverage denominator comes from measured HR, which can itself be a sensor artifact.
- The Dec 7 comparison is agreement with a consumer product on one night. Do not tune to it.
- Agreement with a consumer wearable is agreement, not accuracy.
- Non-causal in-night normalization. Not usable for real-time inference without redesign.
