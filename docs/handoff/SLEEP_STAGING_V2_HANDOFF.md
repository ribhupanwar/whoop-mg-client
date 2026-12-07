# Sleep Staging V2 — engineering handoff

Branch: feat/sleep-staging-v2-shadow-validation. Draft PR: #515. Base main at start: 9e73b9d47397b28fde603f4706e5756db01e6c5b.
Updated: 2026-12-07 (second session). Previous session ended at c8ecbe9eab13af0f6287087baac588630394f0c4.
Tooling: GitHub read/write via connector only. No Swift compiler, no Xcode, no test execution, no real-night data in this session. Swift is verified only by GitHub Actions on this branch; the connector cannot read job logs, only job status.

## Source of truth
This file is a log, not the spec. Re-read the code and the PR diff before relying on it. Detailed audit: docs/research/SLEEP_STAGING_V2_SOURCE_AUDIT.md. Literature and external sources: docs/research/SLEEP_STAGING_V2_RESEARCH.md.

## Done and verified by reading code (not executed)
- Production V1 default path: `V2Options()` adds exact zeros/ones (`+= 0.0`, `*= 1.0`), keeps the original transition table, and leaves latency guards on; V2 features are computed but not scored. Tests assert `stage(v2: V2Options()) == stage()`. All new switches default to neutral (`minNNCoverage` 0, `rmssdRequiresQuiescence` false).
- RR features: RMSSD (pairs of consecutive clean beats, one packet-second apart, withheld below 20 pairs), SDNN (clean NN beats only, withheld below 20), NN count, artifact fraction, and NN coverage (clean beats / beats implied by measured HR; clamped to 1). Statistics span epoch +-90 s. Never repairs or invents beats.
- RMSSD Deep term is gated on artifact fraction, optional NN coverage and optional positive motion quiescence; the z-score population uses the same gate. The candidate turns both optional gates on (0.5 coverage is a quality gate chosen a priori, not fitted).
- Epoch decision trace (additive `StageDecisionEvidence` fields, CSV via `SleepStagerReplay.traceCSV`): HR, HR SD 5/11 min, flatness percentile, motion, RSA regularity, RMSSD, SDNN, NN count/coverage, local/robust HR z, gate and latency penalties, V2 terms, per-stage scores, local margin, overrides (state-3 vs pre-onset wake), missing-feature flags.
- Replay harness: shared input for V1, V16 shadow, nine V2 ablations incl. `rmssd_deep_0_3_gated`, conservation check with explicit unclassified time, signed errors against an optional reference, multi-night aggregate CSV. Offline CLI for the UI's CSV export: `bash tools/replay_staging_v2.sh <export.csv> <out-dir> [deep=.. light=.. rem=.. wake=..]` (reference minutes only print errors; they tune nothing).
- Personal nocturnal HR baseline: `SleepStager.nightHRSummary`, `personalBaseline`, `priorNightBaselines` (production-faithful, 28-night window, >=5 usable nights, no future leakage), `leaveOneOutBaselines` (retrospective only), and `SleepStagerReplay.personalizedVariants`. In-scorer blend weight is min(0.5, nights/28).
- UI access that already exists: Sleep Analysis > "Export Recovery diagnostics" writes JSON whose `stageDecisionEvidence` is the V1 trace and now carries the extended fields automatically (BandLink.exportRecoveryDiagnostics). "Export sleep + wake context" writes the raw-sample CSV the replay CLI consumes.

## Not done / blocked
- V1-vs-V2 shadow trace button in the STRAP UI. `BandLink.archiveWriter` and `retainedHistoricalSamples` are `private` inside a ~300 KB BandLink.swift, so a sibling file cannot reach them, and the connector can only rewrite whole files. Wiring needs a small edit inside BandLink plus one control in SleepAnalysisView, both overlapping active PRs (#485 UI parity, #502/#509 publication). Needs a local checkout or a coordinated change; do not rewrite those files blind.
- Candidate scoring changes beyond Deep (REM, Light, Awake). No hypothesis was added because the trace for the Dec 7 night is not available to this session; adding REM/Awake terms without it would be guesswork. Next: owner exports the Dec 7 sleep CSV, runs the replay CLI, and attaches only the summary (never raw data) to the PR.
- Real-night results, independent multi-night validation, PhysioNet adaptation, external-repository review (see research doc).
- CI: iOS build/test jobs were still running on c8ecbe9 when last checked; protocol, freeze and protected-algorithm jobs passed. Current head must be re-checked; compile errors cannot be diagnosed without job logs.

## Known limitations to keep in mind
- RR statistics use synthetic within-second beat times; pairs break across seconds with no beat start (more often at low HR).
- RMSSD/SDNN windows (+-90 s) are not comparable to published epoch features.
- `percentileRank` of a missing flatness value returns 0.5 in V1 (Deep penalty 1.25); `missingFlatnessNeutral` is the V2 ablation.
- The Dec 7 comparison is agreement with a consumer product on one night. Do not tune to it.

## Next steps
1. Confirm CI on the current head; fix real failures only.
2. Owner-run replay on retained nights (summary only in PR). Aggregate with `ablationAggregateCSV`.
3. Only after trace evidence: REM/Light/Awake hypotheses as default-off switches, each with a test and an ablation entry.
4. UI shadow-trace export via a coordinated BandLink/SleepAnalysisView change.
5. Keep V2 shadow-only; no promotion without independent multi-night validation and owner review.
