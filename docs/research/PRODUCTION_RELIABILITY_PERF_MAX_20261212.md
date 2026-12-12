# STRAP — Production Reliability & Performance MAX Report (2026-12-12)

## 1. Priority 1 — Metric Migration & Production Integrity

### 1.1 SpO₂ V2-to-V3 Provenance Preservation (`Recovery.swift`, `AnalysisTypes.swift`, `CaptureAnalysis.swift`)
- Added `OxygenHighSignalEvidence.recipeV2` (`"v18-byte74-low-motion-psnr-a-burst-median-v2"`), `OxygenHighSignalEvidence.recipeV3` (`"v18-byte74-low-motion-psnr-a-burst-median-v3"`), and `OxygenHighSignalEvidence.qualifiedRecipes` (`[recipeV2, recipeV3]`).
- `DayMetrics.qualifiedOxygenCandidate` now accepts any recipe in `qualifiedRecipes`, ensuring previously qualified V2 oxygen readings are never dropped during migration.
- `DailyAnalysis.mergeDay` now preserves the exact `(pct, recipe)` provenance tuple from whichever side (`fresh` or `previous`) supplied `oxygenCandidate`—eliminating the bug where `mergeDay` overwrote `previous`'s `oxygenCandidateRecipe` with `OxygenHighSignalEvidence.recipe` (never relabeling V2 as V3).

### 1.2 Beyond-72h Historical Sleep Repair & Manual Edit Protection (`CaptureAnalysis.swift`, `BandLink.swift`)
- Added `DayContext.sleepRepairRecipe = 1` and hardened `DailyAnalysis.replacesSleep` to block incomplete/zero-hour overwrites of reliable nights, prevent rolling-window `< 2.5h` fragments from truncating `>= 3h` overnight sleeps, and allow complete archive-covered nights to repair broken/truncated rows.
- Added `DailyAnalysis.reconcilingHistoricalBrokenSleep(_:excludingDateKeys:sleepCorrections:sex:maxHR:calendar:loadSleepContextSamples:)` and wired it into `BandLink.recalculateRetainedMetrics()` (passing `repairedHistoricalSleepDays` to `BandLink.merge(...)`).
- Because `BandLink.recalculateRetainedMetrics()` previously only analyzed the active 72-hour `retainedHistoricalSamples` window, broken/truncated historical records older than 72 hours (`2026-11-28`, `2026-12-03`, `2026-12-04`) could never be repaired automatically. Now `BandLink` repairs those non-edited rows using the shared read-only SQLite handle while strictly skipping any session with a `SleepCorrectionStore` manual override.

### 1.3 Canonical Strain Downward Corrections (`AnalysisTypes.swift`, `CaptureAnalysis.swift`, `BandLink.swift`)
- Added `DayMetrics.withStrain(_:)`, `DayContext.strainRecipe = 3`, `DailyAnalysis.requiresCanonicalStrainRecomputation`, `DailyAnalysis.canonicalDayStrain`, and `DailyAnalysis.reconcilingCanonicalStrain`.
- Unlike earlier `max(previous, fresh)` flooring, `reconcilingCanonicalStrain` permits `canonicalDayStrain` (computed over the full calendar day's deduplicated raw SQLite history excluding canonical sleep windows) to correct previously inflated strain values **downward** when repaired sleep bounds remove nocturnal HR from awake strain.

## 2. Priority 2 & 3 — Incremental Analytics Engine & HyperSync Architecture
- **Shared Read-Only SQLite Connection (`BandLink.swift`):** `BandLink.recalculateRetainedMetrics()` now opens a single `HistoryDatabase(url:databaseURL, readOnly: true)` handle reused across `reconcilingHistoricalBrokenSleep`, `reconcilingCanonicalStrain`, and `StressEngineV3.buildBoundedCalibrationReference`, eliminating duplicate SQLite connection overhead.
- **L1/L2 Cache Equivalence (`ProductionReliabilityPerfMaxTests.swift`):** Verified bit-for-bit equality between uncached full `DailyAnalysis.metrics`, cold cache write, and warm L1/L2 `HistoryAnalysisCache` hits.
- **HyperSync Verification:** Existing `BandLink` pipeline preserves raw capture & SQLite durability before `durablePrefixTracker` ACK, evicts sealed prefix memory (`capturedSamples.evictDurablePrefix`), tracks stuck-frontier detection (`stuckStrapDetector`), and aborts zero-record completions without sending destructive trim ACKs. BLE 5.83.0 `BackgroundHistoryBudgetPolicy` and `0x30` recovery remain isolated on PR #593.

## 3. Priority 5 — Real Measured SQLite & Incremental Analytics Benchmark

Measured directly via `tools/benchmark_incremental_analytics.py` on the retained SQLite diagnostic archive (`1,654,004` V18 rows, 26 days):

| Metric | Measured Value |
|---|---|
| **SQLite DB Size** | `1,207.1 MB` (`1,654,004` V18 rows) |
| **Metadata Index Query (`MIN/MAX/COUNT`)** | `575.40 ms` |
| **Full 26-Day Hydration Throughput** | `4.13 s` (`400,221 rows/s`) |
| **Full 26-Day Compute Total** | `10.12 s` (peak Python heap: `471.7 MB`) |
| **Incremental 24h Delta (`75,320` rows)** | `0.609 s` (peak Python heap: `20.3 MB`) |
| **Incremental Speedup vs Full Compute** | **`16.6x`** |
| **Peak Heap Reduction** | **`95.7%`** (`471.7 MB -> 20.3 MB`) |
| **Full vs Split Equivalence Error** | **`0.000000000`** |

*Note: Cold iOS app launch, device battery/CPU energy gauge, and UI frame drops during live iPhone BLE sync cannot be measured on Windows and require an on-device Instruments / XCTest UI pass.*
