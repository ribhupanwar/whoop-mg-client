# Sleep classification correctness — autonomous handoff

## Scope and immutable starting points

- Repository: `ribhupanwar/whoop-mg-client`.
- Audit reference / PR #515 head: `c9ebda6626ad8a70894ae9a84acac088692b3539`.
- Working branch: `fix/sleep-classification-correctness`.
- Resumed head: `5ef3e32d442843d3a469af88110c03565fad90c8`, including previous
  `28e9953c` shadow-option work. No reset or force push. PR #515 remains unchanged.
- Target base: `feat/sleep-staging-v2-shadow-validation`; verified reference is
  an ancestor. No merge authorized. Classification only; another agent owns
  detection/sync/lifecycle/publication.

## Checkpoint 1 — native, reproducible correctness (2026-12-08 IST)

Current commit at checkpoint start: `5ef3e32d442843d3a469af88110c03565fad90c8`.
The containing commit records the completed checkpoint; use `git rev-parse HEAD`
and the branch log to recover its exact SHA without a self-referential hash.

### Completed changes

- `SleepStager.swift`: bounded arithmetic for experimental score coefficients;
  validate quality domains and positive pair requirement; ignore malformed
  personal baselines. Keep positive impossible coverage/pair requirements as
  intentional fail-closed ablations. Expose the actual transition builder for
  tests; invalid scales retain V1 and large finite scales redistribute only the
  available probability mass.
- Replaced the unsupported HR-only continuity relaxation with opt-in
  `strictRRContinuity`. It preserves decoded, staging-rejected RR positions and
  splits RSA at invalid/artifact beats. It never infers that an empty RR second
  had no physiological beat. Decoder-discarded slots and timestamp semantics
  remain unavailable; no new hardware claim.
- Added `flatness_midrank` and `strict_rr_continuity` to one-factor replay list.
  Both default off. Midrank is not asserted to improve PSG accuracy.
- RR diagnostics export eligible adjacent clean pairs and retained fraction
  separately from NN beat coverage. Denominator is observed array candidates,
  not a count of true consecutive beats.
- `SleepStagerReplay.swift`: transition count excludes unclassified gaps.
- `tools/replay_staging_v2.sh`: remove unused detector/archive dependency that
  pulls in `HistoryDatabase` and prevents standalone replay compilation.
- `tools/test_sleep_classification.py`: disposable source-exact SwiftPM/XCTest
  runner and raw-sample JSON probe; records source hashes. No source equations
  transcribed into Swift. Only Foundation support types are extracted.
- New `SleepClassificationCorrectnessTests.swift`: 20 deterministic regressions.
  Existing protected tests/manifest/guard are untouched.

### Executed evidence

Actual toolchain: Swift 6.2.1 (`swift-6.2.1-RELEASE`), x86_64 Linux, Python 3.12.
Compiler was downloaded from Swift.org; no claim this is an iOS simulator.

- Before: run the same three existing-API regression bodies against source at
  `5ef3e32d`; all 3 fail (67 assertions): finite parameter overflow, malformed
  personal baseline affecting HR reference, and replay counting across gaps.
- After: native `SleepClassificationCorrectnessTests`: **20 tests, 0 failures**.
- Logs and source hashes:
  `tools/research/sleep_classification_native/results/`.
- Full existing native sleep test suite and current-vs-reference raw-fixture
  comparison are running at this checkpoint. Do not report them as passed yet.
- No retained private STRAP captures were available. No PSG staging accuracy
  evaluation has been performed. Synthetic input is not clinical evidence.

Reproduce (Swift on PATH, or set `SWIFT=/absolute/path/to/swift`):

```sh
python tools/test_sleep_classification.py --ref 5ef3e32d442843d3a469af88110c03565fad90c8 --before-after-regressions
python tools/test_sleep_classification.py --filter SleepClassificationCorrectnessTests
python tools/test_sleep_classification.py
```

### Next exact actions

1. Finish source-exact native suite, raw-input Swift/Python comparison and V1
   comparison against `c9ebda6`; retain actual outputs and limitations.
2. Integrate scoped Python reference gap/coverage corrections and deterministic
   experiments, independent audit, and offline PSG pipeline after review.
3. Open/update draft PR against #515 branch; inspect exact-head protocol matrix,
   algorithm guard, native iOS/IPA and watch jobs. Fix actionable failures; never
   alter guard policy or weaken assertions.
4. Update this file with exact commits, CI links and unresolved validation.

## Boundaries and unresolved evidence

- V1 physiological coefficients, transition matrix, jerk fallback, HR floor,
  latency guards and final overrides are not tuned.
- Quiet Wake cannot be called mathematically impossible: a new native test
  supplies a lower local Wake score with a winning global Wake path.
- Prior stacking is an uncalibrated model-design concern, not a proven defect.
- Plateau absorption, quantization, low-HR timing and RSA run-length effects
  need hardware/PSG evidence before any production interpretation.
- Native Linux tests do not replace iOS/watch/IPA CI or real device validation.
- Other untracked work appeared concurrently in this workspace (an independent
  continuity review, lifecycle review and experimental-options test file). It
  is preserved, and is not blindly staged or rewritten by this task.
