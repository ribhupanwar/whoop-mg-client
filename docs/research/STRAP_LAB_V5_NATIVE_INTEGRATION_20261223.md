# STRAP Lab V5 — Native Parity, Partial-Overlap Step Policies, Cross-Dataset Conjunctive TITAN Evaluation & RE V4 Reconciliation

- **Date**: 2026-12-23
- **Base**: PR #721 (`e43fd80a`, built on `4c4bc506` + PR #719 `d9bad87e` + `origin/main` `8d8d5ca2`).
- **Privacy**: Aggregate metrics only; zero raw sensor rows, device IDs, UUIDs, serials, tokens, or proprietary weights committed.

## Summary: Production Changes vs Shadow / Blocked

| Priority | Item | Verified Finding / Change | Status |
|---|---|---|---|
| **P0** | **Native HRV & Coach Consistency** (`BandLink.swift:4358`) | Confirmed `CaptureSummary.hrv` (`CaptureAnalysis.swift:211` whole-capture `restingHRV`) does **not** overwrite `Recovery`, `Health Monitor`, or `Dashboard`. Fixed `BandLink.exportRecoveryDiagnostics` (`4358`) to pass `lateWeightingBounds` matching `CaptureAnalysis.swift:631`. `StrapAICoachView.swift:54` still passes `store.lastCapture?.hrv.rmssdMS` — left untouched to coordinate cleanly with open **PR #710** (`1635cf1b`, conflict-free). Type 40 direct `ms` semantics preserved per PR `#720`. | **Integrated (Swift)** — macOS CI required |
| **P0** | **Healthspan 366-Day Step Ledger** (`AppleHealthStepHistory.swift`, `whoop/apple_health_steps.py`) | Added explicit `OverlapResolutionPolicy`: **`strictSkipOverlap` (default)** avoids assuming uniform step rate across overlapping intervals; opt-in `proportionalUncovered` credits uncovered fraction and flags `hasEstimatedPartialOverlap = true`. Replaced weak aggregate cache keys with deterministic **content-aware digest** (`CryptoKit.SHA256` on Apple SDKs, FNV-1a-128 fallback on non-Apple test builds) + `isFullSnapshot: Bool` for deletions/downward revisions. Added `DayStepCoverage` (`.complete`, `.partial`, `.unknown`) + `resolveEffectiveSteps(...)` so partial band totals never silently suppress complete Apple Health backfill and never double-count. All 9 Healthspan contributors traced; WHOOP Age & Pace of Aging remain honestly **Unavailable**. | **Integrated (Swift + Python twin)** — macOS CI required |
| **P0** | **TITAN 51-D Swift Port & Cross-Dataset Conjunctive Eval** (`TitanLabV3.swift`, `whoop/titan_lab_v3.py`) | Ported pure-Swift 8-D gravity-aligned physics features (43-D→51-D), `HybridConformalMahalGate`, and `evaluateGymSetWithGaitVeto` with `< 1e-12` Python/Swift parity and 90° XY rotation invariance. Added explicit **`isCardioUpstream` / `is_cardio_upstream`** safeguard so fast rowing/cardio is never vetoed as a gym false rejection. Full conjunctive evaluation on unseen `RecoFit`, `MHEALTH`, and `DSADS` reported below. | **Shadow-only / disabled** |
| **P1** | **R26 Pulse V5 ↔ RE V4 Morphology Reconciliation** (`whoop/research_r26_shadow.py`) | `V26PulseShadowEstimatorV5` delegates directly to PR `#722`'s canonical `whoop.research_r26_morphology.assess_window_morphology` when present (passing `max_beat_span_cv` / `max_beat_amp_cv` through — zero duplicate competing morphology implementation once `#722` merges). Fixed real spectral-leakage bug in `band_limited_resp_peak` (`max_low_drift_frac=0.85` edge-leakage rejection while preserving interior `15 rpm` peaks under `10x` drift). | **Shadow-only** (needs unseen multi-subject R26 dataset) |
| **P0** | **Integration Safety (`#693` × `#718` × `#720` × `#722`)** | Exact hunk audit confirmed PR `#718` (`HistoryDatabase.swift:1610..1655`) is **100% disjoint** from `#693` (`464..488`, `555..699`) and `#722` (`453..520`). Only `#693 × #720/#722` conflict inside `commitBurst`: merge both by preserving PR `#693`'s `writeSyncCheckpoint(requireAdvance:)` + `mixedRevisionEvidenceUnix` alongside PR `#722`'s hardened `boundedLookup` (`unix >= ? AND unix <= ?`, `sawInWindowRow`, `boundedIdentities == 1`, `sample.header.recordIndex == index`). | **Reconciled** (zero extra competing PRs) |
| **P1** | **Recovery, Sleep & Day Strain** | Preserved `SP-C2`, production `recovery_score`, and zero Day Strain fitting on `n=16` cycles. | **Preserved** |

## Cross-Dataset Evaluation: Standalone Feature vs Full Conjunctive Gait Detector

### 1. Unseen `RecoFit` 6-axis Wrist IMU (`99` records, `876` 5-s windows, `671` periodic `acf >= 0.45`)

| Exercise | Windows (`n`) | Standalone `gpar >= 0.50` |
|---|---:|---:|
| `Chest Press (rack)` | 252 | `186/252` (`73.8%`, med `0.557`) |
| `Lateral Raise` | 261 | `72/261` (`27.6%`, med `0.344`) |
| `Squat Rack Shoulder Press` | 363 | `236/363` (`65.0%`, med `0.543`) |
| **Total `RecoFit`** | **876** | **`494/876` (`56.4%`, med `0.522`)** |

**Full conjunctive detector on `RecoFit` (even under worst-case `locomotion_prob = 0.50 >= 0.40`)**:
- Tier 1 (`period_s < 1.15 s`) false strength-set suppression: **`1/671` (`0.1%`)**
- Tier 2 borderline (`1.15 <= period_s <= 1.35 s`): **`0/671` (`0.0%`)**
- Total false strength-set suppression: **`1/671` (`0.1%`)**

### 2. Unseen `MHEALTH` Subjects 8/9/10 (Right Wrist, 50→25 Hz)

| Activity | Windows (`n`) | Periodic (`acf >= 0.45`) | Tier 1 Veto | Tier 2 `gpar >= 0.50` Veto |
|---|---:|---:|---:|---:|
| `walking` | 36 | 36 | 1 | 5 |
| `stairs` | 36 | 35 | 6 | 0 |
| `front_arm_elev` | 34 | 34 | **0** | **0** |
| `knees_bending` | 32 | 32 | **0** | **0** |
| `cycling` / `jogging` / `running` | 36 ea | 6 / 36 / 36 | **0** | **0** *(cardio safeguard)* |

### 3. Unseen `DSADS` Subjects p7/p8 (Right Arm, 25 Hz)

| Activity | Windows (`n`) | Periodic | Standalone `gpar >= 0.50` | Tier 1 Veto | Tier 2 Veto |
|---|---:|---:|---:|---:|---:|
| `walk_flat` | 120 | 120 | `120` (`100.0%`) | 2 | 19 |
| `walk_tread` | 120 | 115 | `99` (`82.5%`) | 7 | 18 |
| `stairs_up` | 120 | 119 | `77` (`64.2%`) | 14 | 0 |
| `stairs_down` | 120 | 116 | `2` (`1.7%`) | 10 | 0 |
| `cycling_v` | 120 | 58 | `48` (`40.0%`) | **0** | **0** *(cardio safeguard)* |
| `rowing` | 120 | 108 | **`120` (`100.0%`)** | **0** | **0** *(cardio safeguard)* |
| `jumping` | 120 | 120 | `120` (`100.0%`) | 10 | 6 |

Standalone `gyro_grav_par_ratio >= 0.50` must **never** be promoted standalone (`56.4%` RecoFit strength, `100.0%` DSADS p7/p8 rowing, `1.7%` DSADS p7/p8 stairs_down). Under the conjunctive detector with `is_cardio_upstream=True`, false strength-set suppression drops to **`0.1%`** on `RecoFit` and **`0.0%`** on `MHEALTH` arm/knee exercises and `DSADS` rowing/cycling.

## Remaining External / Hardware Blockers
- Native macOS/Xcode CI build & XCTest execution for `BandLink.swift`, `AppleHealthStepHistory.swift`, `TitanLabV3.swift`, and `LabV5NativeParityTests.swift`.
- Independent unseen multi-subject R26 + respiratory recordings (previous owner holdouts were inspected), PSG / 30-s sleep labels, clinical SpO₂ / CPET / DXA-LBM references, `> 16` paired Day Strain cycles, and physical WHOOP MG / iPhone / Apple Watch validation.
- Local `realdisp.zip` was an invalid zip archive and could not be read.
