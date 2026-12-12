# STRAP — Production Reliability & Performance MAX Report (2026-12-12)

## 1. Priority 1 — Metric Migration & Production Integrity

### 1.1 SpO₂ V2-to-V3 Provenance Preservation (`Recovery.swift`, `AnalysisTypes.swift`, `CaptureAnalysis.swift`, `BandLink.swift`)
- Preserved `OxygenHighSignalEvidence.recipeV2` (`"v18-byte74-low-motion-psnr-a-burst-median-v2"`), `OxygenHighSignalEvidence.recipeV3` (`"v18-byte74-low-motion-psnr-a-burst-median-status-v3"`), and `OxygenHighSignalEvidence.qualifiedRecipes` (`[recipeV2, recipeV3]`).
- `DayMetrics.qualifiedOxygenCandidate` accepts any recipe in `qualifiedRecipes`, ensuring previously qualified V2 oxygen readings are never dropped during migration.
- `DailyAnalysis.mergeDay`, `WhoopImportedHistory`, and `BandLink` preserve the exact `(pct, recipe)` provenance tuple from whichever side (`fresh` or `previous`) supplied `oxygenCandidate` (never relabeling V2 as V3).

### 1.2 Respiratory Corroborated RSA Consensus (`Respiration.swift`, `whoop/health.py`, `CaptureAnalysis.swift`)
- Integrated PR #594's `respirationRecipe = 6` (`DayContext.respirationRecipe = 6`) and corroborated multi-window consensus (`>= 15` agreeing spectral windows, `>= 40%` of attempted windows, `>= 50%` of active spectral windows, and time-domain peak-train corroboration within `2.0 rpm`) with Swift/Python parity and regression tests (`RespirationQualityRegressionTests.swift`, `tests/test_respiration.py`).

### 1.3 Beyond-72h Historical Sleep Repair & Manual Edit Protection (`CaptureAnalysis.swift`, `BandLink.swift`)
- Added `DailyAnalysis.hasArchiveSleepCoverage(in:from:through:minimumCoverageRatio:maxInteriorGapSeconds:)` proving dense archive wearing/HR coverage (`>= 85%` unique worn HR seconds, boundary slack `<= 600 s`, interior gaps `<= 1800 s`) before allowing historical sleep replacement—preventing boundary-only or gapped archives from overwriting stored nights.
- Added `DailyAnalysis.reconcileHistoricalBrokenSleep(...) -> HistoricalSleepRepairResult` (returning both repaired `DayMetrics` and canonical `SleepSession`s, backed by `HistoryAnalysisCache` checkpoints) and wired it into `BandLink.recalculateRetainedMetrics()` before `reconcilingCanonicalStrain`, `SleepReport.analyze`, `StressEngineV2`, and `StressEngineV3`.
- Merged repaired canonical `SleepSession`s into `fresh.sleepSessions` and loaded archived night samples for repaired rows so `Summary`, `DayMetrics`, and `sleepPerformancePct` stay consistent while strictly preserving manually edited sessions (`SleepCorrectionStore`).

### 1.4 Authoritative Canonical Strain Survival (`AnalysisTypes.swift`, `CaptureAnalysis.swift`, `BandLink.swift`)
- Updated `DailyAnalysis.reconcileCanonicalStrain(...) -> CanonicalStrainReconciliationResult` to verify dense daytime SQLite archive coverage (`hasArchiveDaytimeStrainCoverage`) and cache canonical strain computations in `HistoryAnalysisCache`.
- Updated `DailyAnalysis.mergeDay(..., canonicalStrainIsAuthoritative:)` and `BandLink.merge(..., canonicalStrainDays:)` so authoritative full-day canonical strain corrections—including legitimate downward corrections when repaired sleep bounds exclude sleep HR—survive the final `mergeDay` persistence step rather than falling back to `max(previous, fresh)`.

## 2. Priority 2 & 3 — Incremental Analytics Engine & HyperSync Architecture
- **Durable SQLite Checkpoints (`CaptureAnalysis.swift`, `BandLink.swift`):** Extended `HistoryAnalysisCache` checkpointing across `DailyAnalysis.metrics`, `reconcileHistoricalBrokenSleep`, and `reconcileCanonicalStrain` so unchanged historical windows reuse persisted SQLite checkpoints on subsequent launches without sacrificing bit-exact invalidation.
- **Shared Read-Only SQLite Connection (`BandLink.swift`):** `BandLink.recalculateRetainedMetrics()` opens a single read-only `HistoryDatabase` handle shared across `reconcileHistoricalBrokenSleep`, repaired-night `SleepReport.analyze`, `reconcileCanonicalStrain`, and `StressEngineV3.buildBoundedCalibrationReference`.
- **HyperSync Preservation:** Preserves raw capture & SQLite durability before trim ACK (`durablePrefixTracker`), evicts sealed memory (`capturedSamples.evictDurablePrefix`), and aborts zero-record completions without destructive trim ACKs.

## 3. Priority 5 — Real Measured Production Analytics Benchmark (`tools/benchmark_incremental_analytics.py`)

Measured directly on the retained SQLite archive (`1,654,004` V18 rows across `27` UTC days) running the full Python production analytics pipeline (`hydrate_v18_payload`, `detect_sleep`, `stage_sleep`, `resting_hrv`, `resting_heart_rate`, `resp_rate_from_rr`, and deduplicated daily strain) cold vs warm with durable SQLite `analysis_checkpoint` persistence:

| Metric | Measured Value |
|---|---|
| **SQLite DB Size** | `1,207.1 MB` (`1,654,004` V18 rows, `27` days) |
| **Metadata Index Query (`MIN/MAX/COUNT`)** | `733.22 ms` |
| **Cold Full Hydration Throughput** | `7.10 s` (`232,824 rows/s`) |
| **Cold Full Production Run (27 days)** | `95.72 s` (`+1,307.3 MB` net process private memory delta) |
| **Warm Checkpointed Pass (`26` SQLite hits, `1` dirty day recomputed)** | `5.681 s` (`+0.0 MB` additional net private memory delta above warm baseline) |
| **Checkpointed Speedup** | **`16.85x`** |
| **Max Equivalence Error (Sleep / HRV / RHR / Resp / Stages / Strain)** | **`0.000000000`** |

*Note: Native iOS app launch, Instruments UI responsiveness, and energy gauge metrics cannot be executed on Windows; native Swift compilation and unit tests run on macOS GitHub Actions (`build-test-ipa`, `build-test-watch`).*
