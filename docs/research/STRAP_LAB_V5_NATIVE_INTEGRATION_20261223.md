# STRAP Lab V5 — Native Parity, Partial-Overlap Step Fix, Unseen RecoFit Finding & R26 V5 Shadow Report

- **Date**: 2026-12-23
- **Base**: PR #721 (`e43fd80a`, built on `4c4bc506` + PR #719 `d9bad87e` + `origin/main` `8d8d5ca2`).
- **Privacy**: Aggregate metrics only; zero raw sensor rows, device IDs, UUIDs, serials, tokens, or proprietary weights committed.

## Summary: Production Changes vs Shadow / Blocked

| Priority | Item | Verified Finding / Change | Status |
|---|---|---|---|
| **P0** | **Native HRV** (`BandLink.swift:4358`) | Confirmed `CaptureSummary.hrv` (`CaptureAnalysis.swift:211` whole-capture `restingHRV`) does **not** overwrite `Recovery`, `Health Monitor`, or `Dashboard`. Fixed `BandLink.exportRecoveryDiagnostics` (`4358`) to pass `lateWeightingBounds: session.isComplete && session.endUnix > session.startUnix ? session.startUnix..<session.endUnix : nil` so diagnostics match `CaptureAnalysis.swift:631`. Noted `StrapAICoachView.swift:54` still passes `store.lastCapture?.hrv.rmssdMS` (left untouched to avoid conflicting with open PR #710). Verified `< 1e-12` Python/Swift parity on `lateWeightedRMSSD`. | **Integrated (Swift)** — macOS CI required |
| **P0** | **Healthspan 366-Day Step Ledger** (`AppleHealthStepHistory.swift`, `whoop/apple_health_steps.py`) | Fixed two verified defects in both Swift & Python: (1) **partial interval overlaps** previously discarded entire longer Watch/iPhone samples — now subtracts covered union intervals via `subtractIntervals`/`_subtract_intervals` and credits proportional non-overlapping steps; (2) **cache fingerprint & partial-import overwrite** — added `lastImportedStartUnix` + `lastImportedValueSum` to `Store` and prevented partial re-imports (`sampleCount` & `steps` both smaller) from overwriting fuller cached historical days. Verified DST/midnight bucketing, third-party `com.whoop.*` exclusion, and `stepBackfill` isolation (`day?.steps == nil`). | **Integrated (Swift + Python twin)** — macOS CI required |
| **P0** | **Healthspan Contributors** | Traced all 9 contributors (`sleepDuration`, `sleepConsistency`, `steps`, `heartRateZones1To3`, `heartRateZones4To5`, `strengthActivity`, `vo2Max`, `restingHeartRate`, `leanBodyMass`). WHOOP Age & Pace of Aging remain honestly **Unavailable** because STRAP does not fabricate WHOOP's undisclosed age coefficients, multi-month aging-rate calibration, DXA/sourced lean mass, or CPET VO₂ Max. | **Verified** (zero fabrication) |
| **P0** | **TITAN 51-D Swift Port & Unseen `RecoFit`** (`TitanLabV3.swift`, `whoop/titan_lab_v3.py`) | Ported pure-Swift 8-D gravity-aligned extra features (43-D→51-D), `HybridConformalMahalGate`, and `evaluateGymSetWithGaitVeto` with `< 1e-12` Python/Swift parity and 90° XY rotation invariance. Added explicit **`isCardioUpstream` / `is_cardio_upstream`** protection so fast rowing/cardio is never vetoed as a gym false rejection. **Critical unseen validation on `RecoFit` (`99` records, `876` 5-s windows)** disproved universal separation by `gyro_grav_par_ratio >= 0.50` alone (see table below). | **Shadow-only / disabled** |
| **P1** | **R26 Pulse V5 & Mayer-Wave Guard** (`whoop/research_r26_shadow.py`) | Added `V26PulseShadowEstimatorV5` combining V4 subharmonic protection (`min_halve_bpm=120`, `double_check_below_bpm=42`) with clean-room RE V3 self-consistency beat morphology MSE (zero proprietary weights, rejects flat/non-positive segments). Fixed real spectral-leakage defect in `band_limited_resp_peak`: a pure `0.05 Hz` Mayer-wave drift (`low_frac=0.999993`) previously leaked into edge bin 6 and reported `9.0 rpm` (`conc=0.835`); added `max_low_drift_frac=0.85` edge-leakage guard while preserving interior breathing peaks (e.g. `15 rpm` under `10x` drift). | **Shadow-only** (needs unseen multi-subject R26 dataset) |
| **P1** | **Recovery, Sleep & Day Strain** | Preserved `SP-C2`, production `recovery_score`, and zero Day Strain coefficient fitting on `n=16` cycles. | **Preserved** |

## Unseen Validation Finding: `gyro_grav_par_ratio >= 0.50` on `RecoFit`

Read-only evaluation across **99 unseen `RecoFit` 6-axis wrist IMU recordings (`876` 5-second windows, ~25 Hz effective)**:

| Exercise | Windows (`n`) | Median `gyro_grav_par_ratio` | p90 | `>= 0.50` |
|---|---:|---:|---:|---:|
| `Chest Press (rack)` | 252 | `0.557` | `0.694` | **`186/252` (`73.8%`)** |
| `Lateral Raise` | 261 | `0.344` | `0.627` | `72/261` (`27.6%`) |
| `Squat Rack Shoulder Press` | 363 | `0.543` | `0.710` | **`236/363` (`65.0%`)** |
| **Total `RecoFit`** | **876** | **`0.522`** | — | **`494/876` (`56.4%`)** |

Because forearm pronation/supination/pressing aligns angular velocity with gravity on **`56.4%` of unseen `RecoFit` resistance windows** (plus `62.5%` of DSADS rowing), **`gyro_grav_par_ratio >= 0.50` must NOT be enabled standalone or promoted to production** without conjunctive cadence/locomotion gating verified on unseen pressing, rowing, and gait recordings.

## Validation Summary (Windows Host)

- **Swift 6.2.3 syntax parse**: All 4 modified/new Swift files (`BandLink.swift`, `AppleHealthStepHistory.swift`, `TitanLabV3.swift`, `LabV5NativeParityTests.swift`) **PASSED**.
- **Swift 6.2.3 cross-language parity XCTest (`LabV5WindowsParityTests.testCrossLanguageParity`)**: **PASSED (`0.008s`)** — `< 1e-12` parity on `Hrv.lateWeightedRMSSD` and `TitanLabV3.extractExtraFeatures` + 90° rotation invariance + `upstream_cardio_preserved` + `AppleHealthStepHistory` partial overlap credit (`1,400` steps) & `com.whoop.iphone` exclusion.
- **Python tests & freeze guard**: see PR validation output below.
- **External / hardware blockers**: native macOS/Xcode build & XCTest execution, physical WHOOP MG / iPhone / Apple Watch validation, PSG / 30-s sleep labels, independent unseen multi-subject R26 + respiratory archive (existing owner holdout errors were already inspected), clinical SpO₂ / CPET / DXA-LBM references, and > 16 paired Day Strain cycles.
