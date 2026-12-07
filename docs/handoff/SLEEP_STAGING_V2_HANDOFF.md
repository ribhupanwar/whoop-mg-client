# Sleep Staging V2 — engineering handoff

Branch: feat/sleep-staging-v2-shadow-validation. Draft PR: #515. Base main: 8d226f5c7a53ac6d262edb821a5755a4a39b8e09 (includes #485, #502, #509, #514).
Updated: 2026-12-07 (fifth session). Head at start of session: 0fe70db4b0a45ceb0c0396a2ef08d85b17b5af9c (ChatGPT). Latest head after this session: see commit log.
Tooling: GitHub read/write via connector only. No Swift compiler, no Xcode, no test execution, no real-night data here. The connector shows job status and IDs, not logs. Compile and XCTest results must be read from GitHub Actions by the owner or ChatGPT.

## Source of truth
This file is a log, not the spec. Re-read the code and the PR diff before relying on it.
Research: docs/research/SLEEP_STAGING_V2_RESEARCH.md (round 1), docs/research/SLEEP_STAGING_V2_RESEARCH_ROUND2.md (round 2, corrected in 2af7738).
Audit: docs/research/SLEEP_STAGING_V2_SOURCE_AUDIT.md.

## Commit log (this branch, recent)
- 9987199 personal HR baseline builder, V2 feature tests, offline replay CLI, research round 1.
- 712f2e8 diagnostics exporter (new file).
- e9f76b6 export-to-replay round-trip test (new file).
- 593bf97 merge of main 8d226f5.
- 8b13c46, 7f18936 handoff updates.
- 0074995 research round 2.
- 5ad5fa7 ChatGPT: opt-in UI export from saved archive (BandLink.swift, SleepAnalysisView.swift, exporter).
- 0fe70db ChatGPT: unclamped NN coverage ratio, over-delivery flag, prior-night CLI baseline, RMSSD coverage-only and quiescence-only ablations, test updates.
- 2af7738 research round 2 corrections and new sections (REM/Light/Awake, transitions).
- 4297e89 cleanup policy for export folders (new file `ios/Strap/Analysis/SleepStagingExportCleanup.swift`).
- 3d16468 cleanup policy tests (new file `ios/StrapTests/SleepStagingExportCleanupTests.swift`).
- (this session) handoff update: this file.

## CI status
- Head e9f76b6, run 47751632686: protocol-tests (5 of 6) SUCCESS, protected-algorithms SUCCESS. Windows 3.11 protocol job was in progress at last check.
- Head 0fe70db and later: no check runs visible to the connector at last check.
- iOS build-test-ipa, build-test-watch and algorithm-freeze: NOT visible on any head this session. UNVERIFIED.
- Action for owner or ChatGPT: confirm the iOS and algorithm-freeze jobs on head 4297e89 or later. Report failing run and job IDs. ChatGPT handles log inspection.

## Physiological review of 0fe70db (read from diff, not compiled)
- NN coverage raw ratio: computed before clamping. Over-delivery flag = raw > 1. Correct. The clamped gate (>= minNNCoverage) is unchanged, so production and candidate decisions are unchanged.
- Coverage denominator: beats implied by measured HR in the same ±90 s window. Over-delivery means more clean beats than HR implies. This can indicate HR under-counting, duplicated beats, or RR from a neighbouring second. It is a diagnostic, not a classification input. Keep it so.
- Prior-night baseline in the CLI: each prior night is staged with production V1 and reduced to a small HR summary. Validation rejects prior windows that overlap or follow the target night, and rejects overlapping priors. Only summaries are retained. No future data enters the baseline. Correct.
- Caveat: prior nights are staged on the same device with V1, so a systematic V1 bias would also be inside the baseline. Acceptable for a baseline; note it when reporting results.
- Minor: the CLI accepts at most 28 priors and passes the trace-derived summary into `priorNightBaselines`, which uses only the last 28. Consistent.
- Compile dependency: the replay script now compiles `SleepStagerPersonalization.swift`. Verify in CI that the script compile list matches file names exactly.
- No issue found that changes V1 output. No issue found in the RMSSD ablations.

## Research status
- Round 2 corrections applied in the document (not only here): PMC7653690 journal unverified and title given; RSA/LF attribution moved to the Dovepress article; Altini and Kinnunen marked UNVERIFIED; PMC6932379 identifier mismatch flagged; WHOOP 2.0 validation title given.
- Round 2 new findings:
  - SDNN weaker than RMSSD at 10–120 s windows (PLoS One 2015; PMC6932379 identifier unverified).
  - NN coverage correlates with PPG staging agreement (PMC7653690, rho ~0.25, excerpt).
  - REM is the weakest class in wrist staging (Nat Sci Sleep 2021, kappa 0.55 for REM vs 0.62 overall).
  - Main confusions are light/REM and light/wake (Embletta study, PMC IOP 10.1088/1361-6579/aa9047).
  - Quiet wake is the main actigraphy failure; HR rise during quiet periods is the cue to use (review excerpts).
  - Transition matrices: STRAP's current values are not literature values. Literature table PMC6592508 still to read.
- Still UNVERIFIED: WHOOP breathing-variability report, patents 10321871 / 9655559 / 11207021 / 11877861 assignees and claims, NOOP and Atria stager source.
- Not done: full-text reading of any source; NOOP/Atria/OpenStrap stager source.

## Export memory analysis (estimate, not measured)
Worst case, 24-hour window (86,400 seconds):
- `archiveWriter` result: ~86,400 V18Sample values, each with several arrays and optionals. Rough estimate 200–400 bytes each, so ~17–35 MB.
- `SleepStagingDiagnosticsExport.sensorCSV`: one string of ~86,400 lines of ~100 bytes, so ~9 MB, plus the array of formatted line strings before joining (roughly 2x peak during join).
- `SleepStagerReplay.run`: 10–13 variants, each with a trace of ~2,880 StageDecisionEvidence rows (~300 bytes each), all retained in `comparison.allResults` until the function returns. ~8–10 MB.
- `traceCSV` per variant: builds a line array and a joined string, ~1 MB each at peak; all trace CSV strings are held in the `files` dictionary before writing.
- Estimated peak: ~60–90 MB in the worst case, dominated by the sample array and the simultaneous retention of all variant traces and CSV strings. Not measured on device.

Bounded-processing opportunities (in order of value):
1. Write each variant's trace CSV to disk as soon as it is produced, and release that variant's trace. Removes the simultaneous retention of all variants.
2. Stream the sensor CSV to a FileHandle in chunks instead of building the full string and joining. Removes the ~2x join peak.
3. Compute the summary CSV from the per-variant summaries as they are produced, not from retained results.
4. Hold the raw sample array only as long as the sensor CSV and the replay run need it. Release it before writing trace files.
5. Keep the 24-hour cap, but add a tighter default (for example 14 hours) and report the cap in provenance.txt when it trims a window.
6. Keep `Task.detached(priority: .utility)` as is. Measure the wall-clock time on device before tuning.

These changes touch `SleepStagingDiagnosticsExport.swift` (owned by this branch) and the call site in BandLink (owned by ChatGPT). Do items 1–4 in the exporter first, which is safe to do here.

## Cleanup policy (new)
- `SleepStagingExportCleanup.prune(root:keepCount:keep:)` keeps the newest N UUID folders (default 3), never deletes folders in `keep`, ignores non-UUID entries, files and symlinks, and returns the removed URLs. Tests added (3d16468).
- Not yet called. BandLink should call it after a successful export, with the folder just created in `keep`, and run it off the main thread. This is a one-line call in BandLink (ChatGPT's file).

## Done and verified by reading code (not executed)
- Production V1 default path: `V2Options()` adds exact zeros/ones, keeps the transition table, and keeps latency guards on. `stage(v2: nil)` and `stage(v2: V2Options())` asserted equal by tests.
- RR features: RMSSD over consecutive clean beats within one packet-second step (floor difference <= 1), withheld below 20 pairs. SDNN over clean NN beats in ±90 s, withheld below 20. Artifact rule: beat outside 300–2000 ms or >20% from the median of ±2 neighbours. Rejected beats break pairs.
- Packet semantics: at most 4 RR slots per second. Identical consecutive RR values are kept (not deduplicated). Record-level dedupe keeps one packet per second.
- NN coverage: clamped gate plus raw ratio and over-delivery flag (0fe70db).
- RMSSD ablations: `rmssd_deep_0_3`, `rmssd_deep_0_3_coverage_only`, `rmssd_deep_0_3_quiescence_only`, `rmssd_deep_0_3_gated`.
- Respiratory regularity is used in V1 (weight 0.6, Deep versus REM).
- SDNN and NN count: diagnostic only. No weight. Research supports keeping it so.
- Non-causal normalization: per-night z-scores and in-night HR reference use the whole night. Retrospective analysis only, not real-time.
- Personal HR baseline: built from prior nights only (CLI and library). Blend weight min(0.5, nights/28).
- Personalized variants in the CLI: connected by ChatGPT (0fe70db) when at least five usable prior nights are supplied.
- Export: sensor CSV in replay schema; round-trip test (synthetic); UI export by ChatGPT.

## Ablations still missing (default-off, require SleepStager edit)
- NN coverage gate alone (exists as coverage-only variant; treated as done for RMSSD).
- Quiescence gate alone (done for RMSSD).
- Deep exit cost (separate from entry, which exists as `lightToDeepTransitionScale`).
- Deep dwell guard (minimum-run requirement for Deep, applied in a post-pass so V1 is untouched when off).
- REM temporal prior off.
- Awake override behaviour off (state-3 override).
- Cardiac wake evidence kept on when quiet and HR clearly above baseline (candidate from section 4 of the research).
- Missing-flatness handling: exists as `missingFlatnessNeutral`. Done.

These need hooks inside `SleepStager.baseEmissions`, `stageEpochs` and `viterbi`. The connector cannot safely edit that 1000-line file. Next session with a local checkout, or ChatGPT, should implement them one at a time, each with a test.

## Not done in this session
- Ablations listed above (need SleepStager edit).
- Memory changes in the exporter (items 1–4 above). Could be done next session in the exporter file.
- Calling the cleanup policy from BandLink (ChatGPT).
- Reading NOOP / Atria / OpenStrap stager source.
- Reading PMC6592508 transition table values.
- Device measurement of export memory and wall-clock time.

## Known limitations to keep in mind
- RR statistics use synthetic within-second beat times. Pairs break across seconds with no beat start (more often at low HR).
- RMSSD and SDNN windows (±90 s, about 3.5 minutes) are not comparable to published epoch-level or 5-minute values.
- `percentileRank` of a missing flatness value returns 0.5 in V1 (Deep penalty 1.25). `missingFlatnessNeutral` is the V2 ablation.
- NN coverage denominator comes from measured HR, which can itself be a sensor artifact.
- Non-causal in-night normalization. Not usable for real-time inference without redesign.
- The Dec 7 comparison is agreement with a consumer product on one night. Do not tune to it.
- Agreement with a consumer wearable is agreement, not accuracy.

## Recommended next steps (in order)
1. Owner or ChatGPT: check iOS build-test-ipa, build-test-watch and algorithm-freeze on head 4297e89 or later. Report failing run and job IDs.
2. ChatGPT: call `SleepStagingExportCleanup.prune` from BandLink after a successful export, off the main thread, with the new folder in `keep`.
3. Exporter memory items 1–4 (safe to do in `SleepStagingDiagnosticsExport.swift`), with a test that output is unchanged.
4. SleepStager ablation hooks (deep exit cost, Deep dwell guard, REM prior off, Awake override off, cardiac wake when quiet), one at a time, each default-off, each with a test. Local checkout or ChatGPT.
5. Read PMC6592508 transition values and the NOOP stager source before any change to transition values.
6. Device run: measure export peak memory and wall-clock time on a real night, and record the numbers here.
7. Keep V2 shadow-only. No promotion without independent real-night multi-night validation and owner approval.
