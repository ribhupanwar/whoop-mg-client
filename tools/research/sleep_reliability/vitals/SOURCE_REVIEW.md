# Respiratory rate and oxygen availability: independent source review

Reviewed source: `5ef3e32d442843d3a469af88110c03565fad90c8`. Proposed patch base: main `8d226f5c7a53ac6d262edb821a5755a4a39b8e09`. The relevant decoder, Respiration, HealthMonitor, DayMetrics, and view implementations are identical between these revisions; BandLink gained unrelated staging research additions, so its line numbers below refer to `5ef3e32d`.

## Result

Calibrated SpO₂ is not an implemented output in the inspected app. The active oxygen card deliberately displays a dash, including when a candidate byte exists. Its research toggle cannot enable a measured oxygen percentage.

Respiratory rate is implemented as a qualified estimate from the historical RR stream. Two reproducible publication/diagnostic problems were identified: recorded-night timezone changes can hide existing measurements, and the active monitor drops the estimator's actual unavailability reason. A separate message bug claims a 900-second interval is shorter than 150 seconds when the real failure is absent qualifying modulation. Review-only patches preserve all physiological scoring and quality gates.

Native before/after execution used the same 14 XCTest tests. The unchanged main revision compiled and produced 21 failed assertions across 10 failing test cases; these are repeated assertions of the targeted regressions, **not 21 distinct bugs**. The patched source copy compiled and passed all 14 tests. The same 14 tests subsequently passed against the actual integrated reliability worktree; its manifest records the working-source hashes. A later independent counterexample exposed an incomplete diagnostic distinction in that first correction. Revision 2 adds the fifteenth test: it fails against the previous integrated source and passes after checking whether any eligible window was attempted. The current integrated suite passes all 15 cases; historical 14-case evidence is preserved separately. This is Linux Foundation/XCTest execution, not iOS, Combine scheduling, Bluetooth, on-device persistence, hardware accuracy, or PSG validation.

## What the oxygen pipeline actually does

| Step | Exact source | Implemented behavior |
|---|---|---|
| Candidate decoding | `ios/Strap/Protocol/V18Record.swift:270–281,330–358` | Byte 74 is categorized as absent, an in-band 70–100 candidate, a bit-7 sentinel, or a diagnostic. This is the implementation's interpretation, not independent confirmation of hardware meaning. |
| Candidate aggregation | `ios/Strap/Analysis/Recovery.swift:181–223` | Deduplicates seconds, prefers an eligible worn candidate, and averages eligible values. No calibrated raw-optical oxygen estimator is invoked. |
| Exact-night storage | `ios/Strap/Analysis/CaptureAnalysis.swift:455–457,507–528` | Saves `oxygenCandidatePct` from the selected canonical sleep interval. |
| Measured availability | `ios/Strap/Analysis/HealthMonitor.swift:133–137` | Always sets oxygen `value` to nil; preserves a same-night candidate separately as `nightlyOxygenCandidate`. |
| Active card | `ios/Strap/HealthView.swift:50–58` | Explicit `value: "—"`. |
| Research toggle | `ios/Strap/SettingsView.swift:672–682`; `ios/Strap/Band/BandLink.swift:4370–4380` | Writes a research summary after history sync. It does not enable a measured value or alter Recovery. |

The active oxygen reference text already says “Research estimate only — not a validated oxygen reading” (`HealthMonitor.swift:75–77`). It does not say seven nights will unlock calibrated oxygen. No oxygen wording or value-enabling patch was prepared.

Additional optical inputs exist in source, but they are not a completed oxygen estimator: `HistoricalOpticalK21Decoder` handles six raw arrays (`V18Record.swift:450–499`), and V26 supports reconstructed optical samples and a shadow respiratory candidate (`Gen5V26Record.swift:186–272`). Their availability in a particular owner's capture, wavelength identity, and calibration are not established by this audit. An optical decoder is not evidence of calibrated SpO₂ output.

## Respiratory availability gates and call sites

The native respiratory field is explicitly nil in the V18 decoder (`V18Record.swift:334–336`). Production respiratory estimation instead calls `Respiration.estimate`:

1. `beatSegments` keeps one RR payload per second, requires worn samples and finite dynamic acceleration in `0...0.10 g`, filters RR to the decoder's `200...3000 ms` range, and breaks on empty RR or disqualifying motion (`Respiration.swift:207–257`). These are different gates from the sleep stager's RR feature.
2. At least 30 eligible beats are needed. Each usable segment must have reconstructed RR duration between 80% and 105% of its wall-clock span, and at least 150 seconds of reconstructed beat time (`Respiration.swift:22–75`).
3. The production spectral estimator requires non-flat data, a sufficiently prominent peak, its existing beat-rate-dependent frequency ceiling, and an accepted rate in `8...25 rpm` (`Respiration.swift:346–409`).
4. At least half the attempted windows must agree within 2 rpm. Fewer than three accepted spectral windows also require time-domain corroboration (`Respiration.swift:78–89`).
5. Full analysis recomputes respiration over each exact canonical night and assigns rate/windows (`BandLink.swift:1616–1625`). The bounded morning path does the same at `2350–2375`, subject to its publication gates.
6. HealthMonitor requires an exact sleep-bound row, positive accepted windows, and a finite in-band value (`HealthMonitor.swift:103–115,155–179`). Seven prior nights are required for a personal reference range, **not for displaying an already-qualified respiratory value**. The native probe displayed 15 rpm with zero prior nights and “BUILDING BASELINE”.

`DailyAnalysis.metrics` initializes the daily row; respiration is added by these BandLink paths afterwards. Final days are merged at `BandLink.swift:4700–4733` and persisted with the summary in `SavedBandMetrics` at `4677–4696`; initialization restores this snapshot at `1093–1110`. The active AppStore monitor subscribes to days, summary, update/reconciliation state, and the immediate recovery row (`AppStore.swift:129–137`; `AppStoreHealthMonitorPipeline.swift:8–42`).

## Reproduced findings

### V1 — Recorded-night date identity can hide measurements

**Classification:** confirmed source fact and reproducible synthetic failure.

`HealthMonitor.make` uses its supplied/current calendar to derive the wake date (`HealthMonitor.swift:103`), and `DailyAnalysis.recoveryDay` does the same (`CaptureAnalysis.swift:323–330`). The bounded producer already uses the session's recorded timezone (`BandLink.swift:2352–2370`). A correctly saved India Dec 7 night ending at 01:00 UTC is Dec 6 in Los Angeles. Under the original lookup, the exact same saved interval returns no monitor value after the calendar changes; explicitly supplying the recorded timezone restores 15 rpm in the native probe.

**Patch 01:** prefer the recorded wake key, then permit the supplied-calendar key only among rows with the same physical start/end bounds. This preserves legacy/full-analysis rows that were re-keyed in a different calendar. Aliases of the current physical interval are excluded from its own prior-night baseline. Missing or invalid recorded timezones use the supplied calendar. The patch does not re-key stored history or relax measurement qualification.

### V2 — The active monitor discards the actual respiratory rejection reason

**Classification:** confirmed source fact; publication/serialization changes exercised by native regression tests.

`RespRate` contains a reason, but both nightly producer paths assign only rate and windows. `DayMetrics` has no corresponding field (`AnalysisTypes.swift:398–410`). The active grid renders generic availability/reference text. The sole existing `respiration.reason` UI use is `respirationChip` (`HealthView.swift:824–827`), referenced only from the old private `metricGrid` at `583–644`, which the active body never renders. The active body renders `fiveMetricGrid` at line 25.

Consequently, “no suitable RR”, insufficient coverage, missing modulation, failed consensus, and pending session analysis all appear without the estimator's exact-night explanation. A seven-night baseline does not cure a rejected current-night signal.

**Patch 02:** add optional `DayMetrics.respiratoryReason`, assign it from the actual night estimate in both producer paths, and expose it through the unavailable HealthReading's reference text. The active card shows it even when an earlier personal range exists. Legacy records still decode. Rate/windows/reason move as one group in `mergeDay`; unrelated sessions cannot supply a reason. A successful recomputation clears the old reason. Existing-row WHOOP imports preserve the local reason, while a chart-only imported respiratory replacement does not inherit a local estimator failure.

All production `DayMetrics(...)` construction sites were inspected. New analysis and imported/preview rows legitimately default to nil; the three explicit copying paths (`mergeDay`, `BandLink.importWhoopHistory`, and `WhoopImportedDay.fillingDisplayGaps`) are covered by the patch. Cached daily rows are followed by the existing nightly recomputation in BandLink; the authoritative persisted snapshot includes the optional field through synthesized Codable.

### V3 — The duration error message can be numerically false

**Classification:** confirmed source fact and reproducible synthetic failure; display-message correction only.

At `Respiration.swift:91–105`, all no-accepted-spectrum cases without over/undercoverage use the “short of 150 s” message. A flat 900-second fixture produces:

> no usable RSA peak train — longest unbroken stretch 900 s, short of 150 s

The estimator is correct to withhold a rate from a flat signal. The explanation is wrong.

**Patch 03, kept separate:** retain the duration explanation only when the reported interval is actually shorter than the minimum; otherwise report absent qualifying respiratory modulation. No spectral computation, threshold, accepted rate, beat count, or accepted-window count changes. A genuinely short 100-second fixture retains its duration explanation; a synthetic 15 rpm fixture still produces 15 rpm and three windows.

**Revision 2 qualification:** the first correction used wall-clock length alone to infer that an analysis window existed. The independent classification handoff supplied 150 one-Hz, still/worn samples with a single 800 ms RR each: 150 seconds wall time and exactly 80% beat coverage, but only 120 seconds reconstructed duration. This passes the coverage check and fails the cumulative-duration requirement before any spectral window is attempted. The previous integrated source incorrectly described absent modulation in eligible windows.

The native fifteenth test reproduced that exact wrong explanation while retaining a nil rate, 150 beats and zero accepted windows. The corrected reason selection now uses `attemptedWindows > 0` to distinguish attempted-but-unqualified modulation from zero eligible windows. With zero attempts, a genuinely short wall span retains its duration explanation; otherwise the reason says no continuous R-R segment met the 150-second analysis-window requirements. Existing over/undercoverage reason precedence is retained. The integrated 15-case suite passes; the unchanged main 15-case baseline has 22 failed assertions across 11 failing cases. This is a diagnostic correction, not an estimation or quality-gate change.


## Additional observations, not promoted into fixes

- Equal-RR duplicate packets with different motion availability produce order-dependent results in the standalone `Respiration.estimate` function: missing-motion-first withheld the synthetic 15 rpm value, valid-motion-first retained it. The raw reproduction is supplied. The normal durable archive has a separate canonical merge policy; no owner-night impact is established. Do not change protected RR selection based only on this counterexample.
- The AppStore projection prefers an already matching canonical day over `immediateRecoveryDay`, even if that canonical row lacks respiration. The bounded producer also avoids setting a transient row when canonical bounds already match. This is a source-level precedence policy, not yet demonstrated as the cause of the owner's stale screen. Changing it requires chronology/provenance evidence.
- Motion missing, RR missing, short fragments, flat signals, and low consensus can legitimately prevent a rate. No gate was relaxed to make a number appear.

## Artifacts and reproduction

This portable bundle lives at `tools/research/sleep_reliability/vitals/`.
`README.md` gives complete commands for arbitrary repository and output paths.

- `run_vitals.py` reads pinned git source, a separate override directory, or the actual working tree; it compiles unchanged Swift functions and emits observations or runs the two native XCTest fixtures.
- `prepare_patches.py` regenerates the three review-only patches from main `8d226f5...`; it does not edit app files.
- `evidence/source_probe/observations.json` and its manifest retain the executed source probe, source hashes, and extraction ranges.
- `patches/` contains the separate recorded-night lookup, respiratory-reason propagation, and message-only corrections.
- `patch_manifest.json` and `patch_application_manifest.json` retain the original before/after source hashes, cumulative patch hashes, and source wiring checks.
- `evidence/before_main/`, `evidence/isolated_patches/`, and `evidence/integrated_worktree/` retain the historical 14-case logs. Separate `evidence/revision2_*` directories contain the 15-case baseline, the new failure against the previous reason, and the corrected integrated result. `REVISION_HISTORY.md` identifies the immutable old bundle and current source hashes.
- `fixtures/` contains byte-identical copies of the two new tests in `ios/StrapTests/`: `HealthMonitorNightBindingRegressionTests.swift` and `RespirationAvailabilityRegressionTests.swift`.

The tests compile both before and after the patches; JSON fixtures exercise the new optional field without making the old model fail compilation. The integrated run used the actual repository test paths. The script makes no network calls and does not edit production files. It extracts unchanged functions and uses explicitly identified input-only adapters; full app, Combine, disk writer, and SwiftUI rendering still require native iOS verification.

## What remains necessary

The patches fix proven lookup and explanation problems. They do not establish the cause of the owner's particular missing respiratory night, improve respiratory accuracy, or implement calibrated SpO₂. Before claiming the daily reliability issue resolved, inspect the exact installed build and a redacted failing night through decoded RR/motion coverage, estimator rejection reason, saved canonical bounds, persisted day, and displayed state. Preserve previous owner-reported successful nights in that regression set.
