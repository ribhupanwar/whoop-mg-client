# Sleep classification: independently checked source findings

Audit date: 2026-12-07 IST. Reference PR: #515. Reference commit:
`c9ebda6626ad8a70894ae9a84acac088692b3539`. Resumed working branch base:
`5ef3e32d442843d3a469af88110c03565fad90c8`.

**All line ranges in this document are pinned to `5ef3e32d`, unless explicitly
marked otherwise.** This avoids moving references as the fixes add lines. Use
`git show 5ef3e32d:<path> | nl -ba` to reproduce any citation. The previous branch
had added numerical sanitization, midrank and observed-second continuity after
the PR #515 reference; this document distinguishes those additions from V1.

The primary inspected source is Swift. Python-only behavior is not evidence of
an iOS defect. Native execution results and final commit/CI links belong in
`docs/handoff/SLEEP_CLASSIFICATION_CORRECTNESS_HANDOFF.md`; this audit does not
substitute a mathematical replica for executing Swift.

Native evidence inspected after the fixes: Swift 6.2.1 on Linux executed all
20 `SleepClassificationCorrectnessTests` with zero failures. The three new
regressions that use only pre-existing APIs were also executed against
`5ef3e32d`; all three failed (67 assertion failures). See
`tools/research/sleep_classification_native/results/native_before.txt` and
`native_regressions.txt`. These are source-exact Foundation/XCTest executions,
not an iOS device/IPA validation.

## Inspection scope

Read in full: `SleepStager.swift`, `SleepStagerReplay.swift`,
`SleepStagerPersonalization.swift`, `SleepStagingDiagnosticsExport.swift`,
`SleepStagingExportCleanup.swift`; directly relevant tests in `SleepStageTests`,
`SleepStagingV2Tests`, `SleepStagingV2FeatureTests`,
`SleepStagingDiagnosticsExportTests`, `SleepStagingStreamingExportTests`,
`SleepStagingExportCleanupTests`, and stage-evidence portions of the sleep
integration tests. Read `Hrv.swift` in full, the V18 decoder's RR, timestamps,
wear and gravity paths, replay CLI, freeze manifest/script, staging handoff and
staging research rounds 1–3/RSA findings. The broader
BLE/sync/sleep-detection/publication work is intentionally outside this task.

The algorithm guard is schema 2. `scripts/check_algorithm_freeze.py:31–89`
checks protected test presence, trusted policy membership and unchanged guard
files. Passing that script alone does **not** run those test cases. Native and
protocol executions are separate evidence.

## Confirmed implementation problems and focused regressions

### S1. Finite experimental coefficients can still overflow

**Evidence classification: confirmed mathematical defect. Scope: opt-in V2.**

- Source: `ios/Strap/Analysis/SleepStager.swift:128–144,1344–1349,1384–1401`.
- Actual expressions: `value.isFinite ? value : neutral`,
  `gate *= v2.flatnessGateScale`, and
  `detail.hrTerm = -v2.robustHRDeepWeight * z`.
- Expected: experimental settings cannot introduce NaN/infinite decoder scores.
- Before: `Double.greatestFiniteMagnitude` passes `isFinite`, but multiplying
  the constant-population flatness penalty `3.75` by it produces infinity.
  Relative-HR or RMSSD terms can similarly multiply a coefficient by up to 3.
  Finite per-epoch priors near that limit can also overflow accumulated scores.
- Fix: reject unsafe score coefficients using an arithmetic headroom bound,
  while preserving ordinary existing ablations and neutral defaults. Validate
  quality parameter domains; retain deliberate fail-closed requirements such
  as `minNNCoverage > 1` and a very large positive `minRMSSDPairs`.
- Reproduction:
  `SleepClassificationCorrectnessTests.testFiniteExtremeCoefficientsCannotOverflowEmissions`
  and `testSanitizationPreservesFailClosedCoverageAndValidExperimentalValues`.
- Confidence: high for arithmetic failure. This is not evidence of an actual
  user's night being affected; current declared ablations use small values.

### S2. Observed HR does not justify relaxed RR continuity

**Evidence classification: reproducible synthetic failure. Scope: the earlier
working-branch shadow addition, not production V1.**

- Source: `ios/Strap/Analysis/SleepStager.swift:119–123,580–595,665–667`.
- Actual control flow: create `Set(secHR.keys)`; for a beat-time jump larger
  than one second, accept it when every intervening integer second is in that
  set. The comment asserted a measured second "simply contained no beat".
- Expected: HR presence must not be treated as proof that RR transport did not
  drop beats. Invalid timestamps must not trap during an integer conversion.
- Before: times 0 and 100 are accepted with `Set(0...100)`, even though HR alone
  cannot establish 100 seconds of adjacent beats. A NaN endpoint can reach
  `Int(lo)`, which is a runtime trap. Non-increasing times can return true from
  the helper's `hi - lo <= 1` branch (callers provide some additional guards).
- Fix: reject nonfinite/non-increasing endpoints and retain the floor-second
  rule. An optional observed set may only restrict known endpoints. Remove
  the unsupported empty-second relaxation. Offer `strictRRContinuity` as an
  independent, default-off candidate that preserves rejected slots and splits
  RSA at artifacts, without reconstructing missing beats.
- Reproduction: `testObservedEmptySecondsAloneCannotEstablishBeatContinuity`,
  `testBeatContinuityRejectsInvalidAndNonmonotonicEndpoints`,
  `testStrictRespiratoryCandidateDoesNotPoolAcrossRejectedBeat`.
- Confidence: high for the acceptance/trap mechanism; packet anchor and real
  low-HR pair retention remain hardware-dependent questions.

### S3. Replay transition count crosses an unclassified gap

**Evidence classification: confirmed source fact, with a reproducible synthetic
diagnostic failure. Scope: replay summary, not production labels.**

- Source: `ios/Strap/Analysis/SleepStagerReplay.swift:58–73`.
- Actual expression: count consecutive entries with unequal `.stage`, without
  checking `previous.endUnix == next.startUnix`.
- Expected: report observed stage transitions within contiguous labelled time.
- Before: Light `[0,30)`, missing `[30,90)`, Wake `[90,120)`, REM `[120,150)`
  reports two transitions. Only Wake→REM is observed; the gap is unknown.
- Fix: count a transition only when the two segments meet at the same time.
  Stage totals and unclassified minutes remain unchanged.
- Reproduction:
  `testReplayDoesNotCountStageChangesAcrossUnclassifiedGaps` expects one
  transition and one minute unclassified.
- Confidence: high. This corrects a reported diagnostic, not PSG accuracy.

### S4. Malformed personal baseline can silently suppress HR evidence

**Evidence classification: reproducible synthetic failure. Scope: opt-in V2
external parameters.**

- Source: `ios/Strap/Analysis/SleepStager.swift:128–144,1288–1305`.
- Actual control flow: baseline is accepted when its median/MAD are finite and
  MAD is nonnegative, then `weight * 1.4826 * baseline.madHR` enters the scale.
- Expected: a malformed external baseline must not override the valid nightly
  reference.
- Before: a finite MAD near `Double.greatestFiniteMagnitude` creates an enormous
  scale, suppressing relative-HR z-scores to approximately `1e−308` in the
  native regression. It does **not** overflow this expression: Swift's
  left-associative multiplication starts with `weight * 1.4826`, and weight
  is at most 0.5. Such a summary cannot arise from accepted 35–220 BPM epoch
  means. An out-of-range median separately saturates the z-score at −3.
- Fix: discard invalid external baselines at the options boundary; preserve
  the current-night reference. The native summary builder's normal results
  remain accepted. Personalization stays opt-in.
- Reproduction: `testInvalidPersonalBaselineCannotAlterRobustHRReference`.
- Confidence: high for malformed input behavior, no demonstrated hardware case.

## Source facts that must not be promoted into accuracy claims

| ID | Source at `5ef3e32d` | Actual behavior, expected interpretation and reproducible check | Evidence classification |
|---|---|---|---|
| F1: quiet Wake | `ios/Strap/Analysis/SleepStager.swift:36–64,983–989,1344–1364` | At measured quiescence, `awakeCardiac = min(0, awakeCardiac)` in V1; Light remains `log(0.50)`. This establishes a local cardiac limitation. It does not prohibit a global Wake label: with a preceding strong Wake, one quiet epoch remains Wake through the 0.90 self-transition. Two quiet epochs can instead decode Light. `testLocalLightWinnerDoesNotMakeQuietWakeSequenceImpossible` directly calls the unchanged decoder equations. | Confirmed source fact; synthetic counterexample to the old impossibility claim. |
| F2: flatness ties | `ios/Strap/Analysis/SleepStager.swift:945–970,1344–1349` | Upper-bound rank `#(x≤v)/n` makes a constant population rank 1 and its gate 3.75. Midrank makes that rank 0.5 and gate 1.25; it also shifts untied ranks by half an observation. Neither result establishes which stage is physiologically correct. `testFlatnessMidrankChangesTiesAndUntiedRanksButNotMissingFallback`; end-to-end `testMidrankCandidateIsSelectableAndDoesNotChangeV1Defaults`. | Confirmed source fact. |
| F3: missing flatness | `ios/Strap/Analysis/SleepStager.swift:953–955,1344–1349` | `nil` rank fallback is 0.5, giving a 1.25 Deep penalty. Midrank alone does not remove it; `missingFlatnessNeutral` is a separate switch. A one-second, one-HR-sample epoch reproduces missing variance and the penalty in `testMissingFlatnessPenaltyIsSeparateFromMidrank`. | Confirmed source fact. |
| F4: window documentation | `ios/Strap/Analysis/SleepStager.swift:725–726` | Full-epoch variability is `[epochStart−150, epochEnd+150)` = 330 seconds, and flatness `[epochStart−330, epochEnd+360)` = 720 seconds. The flatness name `hrFlat11` and CSV name `hr_sd_11min` are legacy identifiers. Explain the actual 12-minute window; do not silently change it while fixing documentation. | Confirmed source fact. |
| F5: local HR normalization | `ios/Strap/Analysis/SleepStager.swift:1261–1285` | Window is `[epoch.start−2700, epoch.start+2700)` within the current valid run. Centre is its median; scale is `max(1,sqrt(mean((HR−median)^2)))`. Long plateaus can become their own baseline. This is normalization behavior, not proof of misclassified Wake/REM. Raw-input plateau experiments must inspect `localHRZ`, emissions and final stages separately. | Confirmed source fact; staging consequence unverified without independent labels. |
| F6: gravity quantization | `ios/Strap/Analysis/SleepStager.swift:686–701,747–755`; `ios/Strap/Protocol/V18Record.swift:318–345` | Consecutive within-epoch gravity norms form jerks. Median zero invokes `1e−6`; movement and Wake gates use 38 and 55 times that value. Constant gravity itself yields zero jerk and can satisfy quiescence. Quantized nonzero steps may exceed the tiny fallback. V18 decodes float32 axes and rounds to four decimals, but no actual capture's jerk distribution was supplied. A single spike adds a score; it does not necessarily force the global label. | Confirmed source fact; real impact is a hardware-dependent hypothesis. |
| F7: HR floor and coverage | `ios/Strap/Analysis/SleepStager.swift:260–317,676–679` | `sample.wearing && (35...220).contains(sample.heartRate)` controls the whole selected record, including auxiliary channels. Coverage uses unique accepted seconds, and epoch validity uses the actual clipped duration. Below-floor sample rejection is real code behavior; frequency of affected real nights is unknown. Existing `SleepStageTests.testPhysiologicallyInvalidHRDoesNotCountAsWear` and partial-epoch tests cover the gate. | Confirmed source fact; real impact is a hardware-dependent hypothesis. |
| F8: gaps and totals | `ios/Strap/Analysis/SleepStager.swift:1116–1173,383–417` | Each unclassified HR epoch splits a valid HMM run. Output skips nil labels and only coalesces equal stages with exactly adjacent boundaries. No missing whole epoch is credited to the prior stage. `testMissingEpochAndPartialBoundariesConserveOnlyLabelledTime` and existing `SleepStageTests` validate this. Sufficiently covered epochs label their whole epoch; they are not second-by-second labels. | Confirmed source fact. |
| F9: onset and final labels | `ios/Strap/Analysis/SleepStager.swift:1081–1113,1141–1158,1176–1258,335–381` | Sustained onset uses ten non-Wake provisional epochs within runs. Multiple-run sessions use only an observed first-run Wake→sleep origin; a single valid run retains the legacy recording-start fallback. Guards then apply and pre-onset labels are forced Wake. State-3 override requires a sustained covered run plus activity. Trace `finalStage` is updated after overrides. `testFinalTraceLabelsAgreeWithPublishedSegmentsAfterOverrides`. | Confirmed source fact. |
| F10: repeated priors | `ios/Strap/Analysis/SleepStager.swift:37–64,1004–1012,1015–1078,1355–1383` | Base/cycle/latency scores and transition log potentials all enter the path objective. This is coherent as an unnormalized conditional sequence model. Handcrafted emissions have not been demonstrated to be calibrated conditional likelihoods; calling this automatic "double counting" is unjustified. No matrix change follows from that concern. | Confirmed source fact; model-design concern, not established defect. |
| F11: durations and ties | `ios/Strap/Analysis/SleepStager.swift:48–52,1015–1093` | There is no hard per-stage minimum dwell constraint. Persistence is soft; ten non-Wake epochs are an onset rule. Viterbi strict `>` tie-breaking follows `[deep,rem,light,wake]`. It initializes with first-epoch emissions. `log(max(value,1e−9))` makes nominal zero entries tiny possible transitions. `testEqualScoreTieUsesExistingStageOrder`. | Confirmed source fact. |

## RR-specific interpretation

`SleepStager.swift:429–431` filters 300–2000 ms before the legacy timeline is
built. `V18Record.swift:294–306` already filters declared slots to 200–3000 ms
while decoding. Therefore the stager cannot recover evidence of intervals the
decoder has removed, and an empty decoded RR array does not encode why it is
empty. Neither proposed timing anchors nor beat order follow from the record
timestamp alone. The preserved payload order is the observed array order.

Legacy times are `second + index/values.count` (`SleepStager.swift:706–715`).
These are synthetic locations inside a second, not measured subsecond beat
times. The current `rrQuality` uses a 20% local five-value median screen and
requires adjacent clean entries plus increasing timestamps and floor-second
continuity (`:531–578`). Normal HRV production filtering in `Hrv.swift` is a
different path and has not been replaced by this staging candidate.

The new strict candidate keeps available staging-rejected slots as boundaries.
For 60 synthetic packets `[valid,2500,valid]`, legacy staging removes the 2500 ms
slot and makes 119 pairs; strict staging retains the boundary and makes 59
pairs. The fixture deliberately tests array topology; its beat delivery is not
a claim about physical device behavior. `testStrictRRShadowPreservesRejectedSlotsAsPairBoundaries`
captures this distinction.

The added pair-retention denominator is adjacent clean **observed array
entries before the timestamp gate**, not the true count of physiological
consecutive beats. This must remain separate from `nnCoverage = clean beats /
sum(measured HR/60)`. A 100% NN coverage value can coexist with zero retained
pairs. `testPairRetentionIsDistinctFromCleanBeatCoverage` demonstrates it.

RSA still uses V1's 4 Hz interpolation and 0.15–0.40 Hz peak-bin/band-power
ratio (`SleepStager.swift:783–871`). Run selection tries longer runs first but
can fall back to a shorter usable run. A change in run length changes the DFT
bin count and the null distribution of that ratio. This is a statistic-design
concern. No claim that Lomb–Scargle or a new frequency band improves sleep
staging is justified by those facts alone. The strict candidate changes
rejection/continuity only; it does not introduce a new respiratory estimator.

## Personalization, replay and export review

`SleepStagerPersonalization.swift:24–48` requires 120 valid epoch-HR values per
night and five usable nights; it takes median nightly medians and median MADs.
These HR summaries do not use predicted stage labels to decide which HR values
enter the population. The “one hour” comment assumes full 30-second epochs:
120 entries with clipped boundaries can represent slightly less elapsed time.
This is a documentation qualification, not proven staging error.

`priorNightBaselines` (`:54–64`) takes only earlier **array positions**, bounded
to 28 positions; it does not receive dates and cannot validate caller chronology.
`leaveOneOutBaselines` (`:67–75`) intentionally includes later nights and must
not support a prospective validation claim. The CLI checks earlier nonoverlapping
windows, sorts them chronologically and uses `priorNightBaselines`
(`tools/replay_staging_v2.swift:96–117`). New test
`testPersonalBaselineUsesOnlyEarlierUsableNights` changes current/future entries
and verifies the target baseline is unchanged. Participant independence is an
additional validation requirement; none of these helpers establish it.

`SleepStagerReplay.swift:98–134` runs one canonical sample/window pair and
compares final trace stages on common epochs. Common-epoch agreement can hide
coverage differences; inspect unclassified time alongside agreement. Its
`conservationHolds` verifies segments and reported totals rather than assuming
labelled time equals the entire window. V1-equivalent defaults are asserted by
actual fixture outputs; unchanged option defaults alone are insufficient.

`SleepStagingDiagnosticsExport.swift:43–61,64–101,146–216` retains duplicate
rows for replay selection, exports stage-relevant inputs and streams each
variant once. Four-decimal gravity/motion export matches the current decoder's
four-decimal outputs. Arbitrary externally constructed higher-precision
`V18Sample`s are rounded by that export; this is not proof of a device defect.
`writeAtomically` (`:266–276`) protects individual files with partial names;
it is not a transaction across an entire export folder. Existing streaming
tests compare bytes and reject unavailable input. No exporter change was
needed for an established classification defect in this review.

`SleepStagingExportCleanup.swift:20–58` limits deletion to direct UUID-named
directories, excludes symlink children and protects explicitly kept URLs.
No classification defect was established in this cleanup path. Its caller's
cache-root provenance is outside this classification-only assignment.

## Limits and rejected overstatements

- A local Light score advantage does not establish impossible Wake decoding.
- Constant gravity does not automatically make quiescence fail.
- The flatness gate can penalize Deep; it does not prove every real Deep epoch
  is unreachable.
- An isolated jerk adds a Wake emission contribution; transition context and
  final overrides still determine the published stage.
- Long HR plateaus becoming locally ordinary does not itself prove an error.
- NN beat coverage and adjacent-pair retention measure different quantities.
- Consumer wearable agreement is not PSG staging accuracy.
- No real captured STRAP night or subject-independent PSG result was supplied
  to this source-review subtask. Clinical accuracy and hardware prevalence are
  unverified. Confirmed numerical/diagnostic fixes do not authorize promoting
  midrank, strict RR continuity, personalized baselines or changed physiological
  weights into the production baseline.
