# Sleep Staging V2 — engineering handoff

Date: 2026-12-07
Branch: feat/sleep-staging-v2-shadow-validation
Starting main HEAD: 9e73b9d47397b28fde603f4706e5756db01e6c5b
Open PRs at start: #485 only (UI parity, feat/ui-pixel-parity-v2). No existing staging-V2 branch or PR found.
Tooling in this session: GitHub read/write via connector only. No local Xcode, no Swift compiler, no test execution, no real-night data.

## Done
- Phase A (partial): SleepStager.swift audited line by line; see docs/research/SLEEP_STAGING_V2_SOURCE_AUDIT.md.
- Found prior art to reuse: `shadowV16` opt-in path, `StageDecisionEvidence`/`decisionSink`, docs/research/SLEEP_AI_MAX_PHASE1.md, python `whoop.sleep_ai_max` and `whoop.sleep_neural_shadow` research tools.

## Not done
- Phase A remainder: SleepSession, SleepDetect, SleepReport, SleepPublicationGuard, caches, UI aggregation, and rounding/duration conservation not yet read.
- Phase B external research: nothing consulted yet.
- Phases C-I: no code, tests, or CI.

## Tests
Added: none. Executed: none. CI: not yet run on this branch.

## Next steps
1. Extend `StageDecisionEvidence` (additive fields only) to carry HR, hrVar, hrFlat11, moveFrac, dynamic fraction, respReg, per-stage scores, prior terms, missing flags; CSV/JSON export from Sleep Analysis diagnostics. This needs edits inside SleepStager.swift because Epoch is private.
2. Add an unclassified-time field to SleepStaging and a conservation check.
3. Build V2 candidate behind an opt-in flag (same pattern as shadowV16), default path unchanged, comparing V1 / V16 / V2 on identical epochs.
4. Replay harness over exported traces; ask owner to export the Dec 7 night trace locally (never commit it).
5. Literature/repo review with citations before choosing V2 features.

## Blockers
- Real Dec 7 data and a compile/test loop. Swift changes pushed from this connector can only be validated by GitHub Actions on this branch.
