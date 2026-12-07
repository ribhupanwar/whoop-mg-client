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

## Checkpoint 1 — native, reproducible correctness (2026-12-07 IST)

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
- At checkpoint 1, the full native suite and raw-fixture equivalence were still
  running. Their completed results are recorded in checkpoint 2 below.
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


## Checkpoint 2 — completed native and reference verification (2026-12-07 IST)

Remote checkpoint 1 is **`87dae547c78f28668c7702e56892540724a6d6bd`**, tree
`c4280a2a841752547480e5b588cc1a09fd8c8009`. Local checkpoint `7fc6ddee`
had the exact same tree. The connector created the remote commit after CLI push
was unavailable; the branch advanced normally from `5ef3e32d`, without a force
push or branch reset. The containing checkpoint-2 commit records these additions.

Draft PR: https://github.com/ribhupanwar/whoop-mg-client/pull/516
Base remains `feat/sleep-staging-v2-shadow-validation`; main/#515 are untouched.

### Completed and actually executed

| Verification | Observed result | Evidence location |
|---|---|---|
| Full Foundation-compatible native staging/replay/personalization/export suite | **117 tests, 0 failures**, Swift 6.2.1 Linux | `tools/research/sleep_classification_native/results/native_all_tests.txt` |
| Native V1 vs reference `c9ebda6` | **21/21** exact staging outputs and all original trace fields | `native_{reference,current}.json.gz`, `v1_reference_equivalence.json` in the same directory |
| Swift vs Python raw-input comparison | **17/21** exact segment outputs; 12 nonempty cases match all compared fields; four label mismatches retained | `tools/research/sleep_classification_audit/results/native_parity.json` |
| New Python reference regressions | Before: 8 failures/1 pass; after: **9/9 pass** | Audit results directory |
| Local Python protocol suite | **861 tests**, OK; 2 skips, 7 expected failures; final CI count below | `sleep_classification_native/results/python_protocol_tests.txt` |
| Actual standalone Swift replay wrapper | Before: compile failure; after: all **21 variants** execute, defaults equal V1 and all conserve duration | `sleep_classification_audit/results/replay_smoke*` |
| PSG evaluator regression suite | **13 passed** separately; final CI includes the added label-mapping test | `psg_validation/results/test_results.json` |
| Algorithm regression guard | All **16** protected test files present; guard policy unchanged | Run against trusted `c9ebda6` policy |

These are native Linux/CPU and reference-software results, not device or clinical
accuracy measurements. The iOS/watch/IPA workflows remain separate evidence.
No implementation from a competitor app was added. User clarified the product
objective: an independent standalone STRAP client using directly captured band
signals and its own validated calculations, without needing the official app.

### Python fixes and deterministic experiments

`whoop/sleep_stage.py` now preserves clipped boundary epochs and unclassified
intervals, measures HR coverage by unique observed seconds, splits HMM/onset
runs at gaps, and does not interpret separated/missing gravity as measured quiet.
The championship test now counts both clipped edge epochs (481) and additionally
checks exact duration; its HRV/RHR assertions are unchanged. Python remains an
older reference: HR acceptance/wear, duplicate policy, dynamic motion, RR timing
and firmware override differences are explicitly retained in the parity matrix.

The executable audit retains 648 HR plateau cases, 49 feature-sequence quiet-Wake
cases, two full-input quiet cases, 75 transition cases, 144 quantization cases,
four spike cases, 372 HR/RR-pair cases and 225 RSA cases. Inputs and full outputs
are retained; large JSON traces use lossless deterministic gzip. No synthetic
label was used as PSG truth or for promoting a feature.

### Real PSG access and compatibility work

All 31 public Sleep-Accel HR/label files were downloaded and checked against
published SHA-256 checksums. The 27,211 label epochs contain **zero epochs with
15 observed HR seconds**, because native HR is about one sample per five seconds.
The unchanged Swift coverage gate therefore cannot produce a valid full
comparison on these inputs. Interpolation would not create measured coverage.
This is a real dataset compatibility result, not a staging accuracy score.
DREAMT 2.2 remains blocked by registered-account/DUA access and uninspected
restricted signal files. The offline evaluator enforces participant separation,
retains abstentions, and computes confusion/per-stage metrics, duration/onset
bias and participant-level bootstrap intervals. No V1/V2 PSG accuracy is claimed.

### Broader reliability findings: coordinated ownership

The user subsequently requested recording/start-time/UI/score/vital reliability.
Independent native work reproduced three bounded issues: early rejection of a
qualifying nocturnal fragment; exact-night vitals hidden after a timezone change;
and false respiratory-unavailable wording for long or beat-duration-short input.
These were implemented and tested locally. A live independent worker already
owns overlapping production work on `fix/sleep-recording-reliability`, based on
main. To avoid competing implementations, **#516 does not duplicate those four
production-file edits**. Instead it preserves an executable candidate patch,
new test fixtures and before/after evidence in
`tools/research/reliability_handoff/`, with a shared handoff in
`docs/handoff/INDEPENDENT_RELIABILITY_REVIEW.md`.

Observed candidate evidence: detector 9/9 new and 28/28 combined native tests
under UTC; respiration 5/5 native tests; timezone 13/13 source-subset checks
against 6/13 before. The timezone subset explicitly uses fixture-only support
types and is not a full app build. An ambient-timezone failure in an existing
hardcoded-UTC bathroom test is retained, not hidden or fixed by weakening tests.
The independently reconstructed temporary candidate subsequently passed all
33 combined native XCTest cases and all 13 timezone subset checks, with all four
candidate file hashes verified. Cache source review supports sleep algorithm
version 15 with cache recipe 6;
production integration/version tests belong to the reliability worker.

SpO₂'s main value is intentionally absent; the candidate signal is not a
calibrated measurement. Respiratory rate still requires supported, continuous,
qualified RR evidence. No provided private night or reachable PC bridge was
available in this session to establish the owner's individual failure. Existing
Windows bridge code is present; actual bridge connection/capture details are
requested non-blockingly while software work proceeds. Private captures must
not be committed to this public repository.

### CI observation at checkpoint assembly

For remote checkpoint `87dae547`:

- Algorithm guard succeeded: run `47842027195`.
- Protocol run `47842027403`: Ubuntu 3.11/3.13 and Windows 3.11/3.13 succeeded;
  both macOS jobs were still queued at inspection.
- iOS run `47842027300`: simulator build in progress, watch queued.
- Visual regression `47842027320`: queued.

These are dated observations, not final-green claims. The PR and subsequent
handoff update record the exact final-head runs after checkpoint 2 is pushed.

### Remaining next exact action

1. Inspect the containing commit's exact-head six protocol jobs, algorithm guard,
   iOS simulator/XCTest/IPA and watch jobs; fix actionable compile/regression
   failures and retain any external CI blockers. Do not merge.
2. Reliability worker integrates its independently reviewed fixes and verifies
   upgrade/cache/UI behavior in its own draft PR; do not apply both copies.
3. Given a private affected-night export plus installed build, replay original
   raw packets through decoder, coverage/quality, staging and published metrics.
   The existing Windows bridge can supply data; no live connection is claimed.
4. Validate selected physiological candidates on suitable held-out PSG subjects
   and real device signal semantics before proposing any production promotion.


### Final protocol-count clarification and committed checkpoint

Checkpoint 2 was committed and pushed as
**`8f08429f4095c337a474ea0b3a14f1e212750fad`**. The local named branch now tracks
that remote branch. The earlier local same-tree commit is preserved as
`local/sleep-classification-checkpoint-7fc6ddee`; it was not reset or discarded.

Actual logs for checkpoint-2 jobs `146721552149` (Ubuntu/Python 3.13) and
`146721552046` (macOS/Python 3.11) each report **862 tests OK**, with two skips and
seven expected failures. This differs from the retained local 861-test run by
exactly one later-added regression:
`test_source_defined_n4_and_unscored_labels_are_explicit`. Comparing all named
tests confirms no local test is absent from CI. The 13 PSG tests also passed
separately. The local 861-test log is retained as actually executed, not relabeled.

At this annotation's assembly, checkpoint-2 protocol had five of six jobs green,
the algorithm guard was green, iOS/watch were queued and visual captures running.
This documentation-only clarification does not change tested executable files;
consult draft PR #516 for the containing commit's live exact-head CI status.
No installed-device or final Apple-target pass is asserted.
