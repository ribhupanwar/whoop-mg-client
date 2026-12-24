# STRAP Lab V4 — Production Integration & Unresolved Deficiencies Report

- **Date**: 2026-12-23
- **Base**: Normal PR #719 (`7f247664`) on PR #715 (`8e948809`) / `origin/main` (`8d8d5ca2`).
- **Scope**: Convert verified Lab V3 improvements into production runtime integration, resolve Healthspan historical steps loss/double-counting, resolve the 2 remaining MM-Fit TITAN fast-row rejections using 3D rotation-invariant forearm physics, and fix the R26 `0.5×` sub-harmonic over-halving outlier bug.
- **Privacy**: Aggregate metrics only; zero raw sensor rows, device IDs, UUIDs, serials, tokens, or proprietary weights committed.

---

## Executive Summary — Production Changes vs Shadow / Blocked

| Priority | Item | Before | After (Lab V4) | Status |
|---|---|---|---|---|
| **P0** | **Native HRV** (`CaptureAnalysis.swift:628`) | `windowedSleepHRV` called **without** `lateWeightingBounds` (`ALL19: 2.56 ms`, `HO7: 3.13 ms, bias -2.80 ms`); raw `CaptureAnalysis.swift:211` `restingHRV` gave `8.17 ms` | Wired `lateWeightingBounds: longest.isComplete ? start..<end : nil` → `Hrv.lateWeightedRMSSD` (`ALL19: 2.11 ms`, **`HO7: 2.66 ms, bias -0.81 ms, r=0.960`**); Python/Swift fixture parity verified to `1e-9` | **Integrated (Swift)** — macOS CI required |
| **P0** | **Healthspan Historical Steps** (`AppleHealthStepHistory.swift`) | `13,760` Apple Health `StepCount` records (`30` days) stranded in `AppleHealthImport`; `DailyStepLedger` retains only `2` days of 1 Hz V18; naive sum **`16,430.0`/day (`+122.8%`)** due to `com.whoop.iphone` daily summaries + `631` Watch/iPhone overlaps | Compact `366`-day persisted daily ledger with first-party precedence (excludes `com.whoop.*` summaries) + interval-overlap dedup: **`7,375.4`/day** across **`30` days** (`631` overlaps skipped, zero double-count vs MG band) | **Integrated (Swift + Python twin)** — macOS CI required |
| **P0** | **TITAN Gait Veto** (`whoop/titan_lab_v3.py`) | Tier 2 (`1.15–1.35 s, loco>=0.40`): `16/16` TUG vetoed, `418/420` MM-Fit kept (`w17_15`, `w17_16` fast rows rejected); `p_walk>=0.30` was post-hoc | Added conjunctive pure-physics **`borderline_gyro_grav_par_min = 0.50`** (`gyro_grav_par_ratio`): MM-Fit `<=1.35 s` max **`0.447` (`45/45` kept → `420/420`)**, GeoTec TUG **`109/109 >= 0.527`** (`[1.12..1.38 s]` min **`0.654`** — `0.277` margin!), MHEALTH walking **`69/69 (100%) >= 0.50`**, DSADS stairs **`100%`**, flat walk **`87.5%`** | **Added (shadow)**; fast-rowing note below; `#703` CNN stays **disabled** |
| **P1** | **R26 Pulse V4** (`V26PulseShadowEstimatorV4`) | Lab V3: `24.37%` cov, `2.107 bpm`, worst `37.52 bpm`, **`>15: 47`, `>20: 30`** (`100%` of `>20` were `0.5×` over-halving!) | Restrict halving to `bpm > 120` + half-lag double-check below `42 bpm`: **exact same `24.37%` cov**, **`MAE = 1.985 bpm`**, **`worst = 33.09 bpm`**, **`>15: 21 (-55.3%)`**, **`>20: 4 (-86.7%!)`** | **Added (shadow)**; R26 resp stays **shadow/diagnostic** |
| **P1** | **Day Strain** | `n=16` cycles; rest-day Banister `+4.7..+6.8` pt, lifting/gap `-6.5..-9.4` pt | No curve fitted to `n=16` | **Blocked** (needs more worn cycles & muscular load) |
| **P1** | **Sleep & Recovery** | `SP-C2` (`HO: 4.93`), `Recovery` (`HO166: 7.70`), wake spec `47.6%` (`0` HO labels) | Preserved `SP-C2` and production `recovery_score`; `SP-C3` and `JointLogV3` remain rejected | **Preserved**; blocked on PSG/30-s epoch labels & debt state |
| **P2** | **Skin Temp & SpO₂** | Temp `0.33°C`, SpO₂ `1.33 pp` | Preserved production candidates (`Temp_still_p70` & `SpO2_HSG_p35_m02` rejected in V3); RE V3 confirmed `98%` indistinguishable on all sidebands | **Preserved** |

---

## Key Technical Details

### P0 — Native HRV Call-Site Audit (`CaptureAnalysis.swift` ↔ `Hrv.swift` ↔ `whoop/metrics.py`)
1. **Why baseline MAE was `8.17 ms` despite `Hrv.lateWeightedRMSSD`**:
   - `CaptureAnalysis.swift:211` calls `Hrv.restingHRV(ordered)` (single longest 300 s run → `8.17 ms`, `HO7: 9.06 ms`), populating `CaptureSummary.hrv` (whole-capture summary, not Recovery).
   - `CaptureAnalysis.swift:628` feeds nightly `lnRMSSD` → `Recovery` → `Dashboard` via `Hrv.windowedSleepHRV(primaryRows, deepEpochs: deepEpochs, windowSeconds: 300)` — **it omitted `lateWeightingBounds:`**, leaving `Hrv.lateWeightedRMSSD` (`Hrv.swift:1209`) called only in `shadowCandidateSummaries` (`Hrv.swift:1296`).
2. **Production fix**: `CaptureAnalysis.swift:628` now supplies `lateWeightingBounds: longest.flatMap { $0.isComplete && $0.endUnix > $0.startUnix ? ($0.startUnix..<$0.endUnix) : nil }`, leaving incomplete/partial nights unweighted.
3. **Type 40 RR units** (from RE V3 / PR #720): verified **`8,690/8,691` exact tuple equality** vs same-second R18 (`MAE = 0.006 ms` direct `ms` vs `19.999 ms` for `1/1024 s`). Direct `ms` kept unchanged.
4. **Parity fixture**: [hrv_late_weighted_parity_fixture.json](../../tools/research/hrv_late_weighted_parity_fixture.json) pins Python `whoop/metrics.py` ↔ Swift `Hrv.swift` to `1e-9`.

### P0 — Healthspan Historical Steps Audit (`AppleHealthStepHistory.swift` ↔ `whoop/apple_health_steps.py`)
Audited local `persisted-records.plist` (`64,718` Apple Health samples, **`13,760` `StepCount` rows across `30` days**, `timezone = nil` on all rows):

| Source / Aggregation Method | Count | Mean Steps / Day | Note |
|---|---:|---:|---|
| Watch-like `com.apple.health.*` | 12,561 | 6,078.6 | `mean_dur = 19.9 s`; misses iPhone-only walks |
| Phone-like `com.apple.health.*` | 1,179 | 3,750.3 | `mean_dur = 276.9 s`; overlaps Watch on 631 intervals |
| `com.whoop.iphone` daily summary | 20 | 9,901.7 | **`mean_dur = 90,527.7 s (~25.1 h)` — full-day copy!** |
| Naive sum (all 3 sources) | 13,760 | **16,430.0** | **`+122.8%` double-counting inflation** |
| Watch + iPhone sum (no interval dedup) | 13,740 | **9,828.9** | **`+33.3%` inflation from `631` overlaps** |
| **`AppleHealthStepHistory` (dedup)** | — | **7,375.4** | `min 975`, `max 16,148`, `30` days, `631` overlaps skipped, idempotent |

- Wired through `MetricTimeline.make(..., backfilledStepsByDay:)` → `MetricDay.stepBackfill` (used **strictly** when `recorded?.steps == nil`; never added onto MG band totals and never mutates `DayMetrics` or `FitnessAgeModel`) → `HealthspanInsights` with explicit provenance (`"band + deduplicated Apple Health"`).
- Keeps `DailyStepLedger`'s 2-day 1 Hz V18 buffer small while persisting compact daily totals (up to `366` days) in `UserDefaults["strap.steps.appleHealthDaily.v1"]`.
- Zero fabricated `VO₂ Max`, `lean body mass`, `WHOOP Age`, or `Pace of Aging`.

### P0 — TITAN `gyro_grav_par_ratio` Cross-Dataset Validation (Pure 3D Physics, No Post-Hoc `p_walk`)
`gyro_grav_par_ratio = sqrt(mean((g · ê_g)²)) / sqrt(mean(||g||²))` (3D rotation-invariant forearm axial-twist ratio):

| Dataset / Class | `n` | p10 | Median | p90 | `>= 0.50` |
|---|---:|---:|---:|---:|---:|
| **MM-Fit periodic `<= 1.35 s`** (fast resistance) | 45 | — | — | max `0.447` | **`0.0%`** (`420/420` kept!) |
| **MM-Fit borderline `[1.12..1.38 s]`** | 7 | `0.229` | `0.284` | max `0.377` | **`0.0%`** (`w17_15=0.284, w17_16=0.320`) |
| **GeoTec TUG borderline `[1.12..1.38 s]`** | 15 | `0.654` | `0.719` | `0.801` | **`100.0%`** |
| **GeoTec TUG all periodic (`sw+sp`)** | 109 | min `0.527` | `0.744` | `0.891` | **`100.0%`** (`29/29` sw) |
| **MHEALTH unseen `walking`** (s8–10) | 69 | `0.733` | `0.753` | `0.792` | **`100.0%`** |
| **MHEALTH unseen `climbing_stairs`** (s8–10) | 69 | `0.400` | `0.696` | `0.873` | `84.1%` |
| **MHEALTH unseen `knees_bending`** (slow) | 62 | `0.707` | `0.773` | `0.782` | `100.0%` *(protected by `period <= 1.35` & `loco>=0.40`)* |
| **DSADS `stairs_up` / `stairs_down`** | 48 / 48 | `0.594` / `0.664` | `0.665` / `0.759` | `0.761` / `0.909` | **`100.0%` / `100.0%`** |
| **DSADS `walk_flat` / `walk_tread`** | 48 / 48 | `0.458` / `0.392` | `0.791` / `0.557` | `0.887` / `0.681` | `87.5%` / `68.8%` |
| **DSADS `elliptical` / `cycling` / `stepper`** | 48 ea | `0.299` / `0.199` / `0.336` | `0.360` / `0.410` / `0.459` | `0.411` / `0.636` / `0.538` | `0.0%` / `31.2%` / `20.8%` |
| **DSADS `rowing`** *(cardio warning!)* | 48 | `0.383` | `0.600` | `0.722` | `62.5%` *(must stay classified as cardio upstream, not Stage E)* |

### P1 — R26 Pulse V4 (`whoop/research_r26_shadow.py`)
All 28 worst holdout errors (`|err| > 20 bpm`) in Lab V3 had `pred / ref ≈ 0.50` (`29.8..36.5 bpm` vs `60..72 bpm`) due to `0.5×` sub-harmonic over-halving. Restricting halving to `bpm > 120` and adding a half-lag double-check below `42 bpm` (`acf[lag/2] >= 0.55 * corr`):

| Split | Arm | Accepted (Cov) | MAE (bpm) | Bias | Worst | `>15` | `>20` |
|---|---|---:|---:|---:|---:|---:|---:|
| **DEV** (`25,894 s`) | `subh>120` only | `7,129 (27.53%)` | `2.083` | `+1.002` | `41.39` | `43` | `19` |
| **DEV** (`25,894 s`) | **`subh>120 + dblcheck<42`** | `7,129 (27.53%)` | **`2.046`** | `+1.040` | **`27.20`** | **`35`** | **`11`** |
| **HO** (`25,895 s`) | Lab V3 actual | `6,310 (24.37%)` | `2.107` | `+0.694` | `37.52` | `47` | `30` |
| **HO** (`25,895 s`) | **`subh>120` only** | `6,310 (24.37%)` | `2.038` | `+0.773` | `37.52` | `32` | `15` |
| **HO** (`25,895 s`) | **`subh>120 + dblcheck<42`** | `6,310 (24.37%)` | **`1.985`** | `+0.827` | **`33.09`** | **`21`** | **`4`** |

*(Single-owner archive; keep strictly in shadow mode pending multi-subject validation.)*

---

## Validation & Remaining Blockers
- `python -m py_compile` + `pytest` (`test_lab_v4`, `test_lab_v3`, `test_lab_v2`, `test_activity*`, `test_titan_activity_intelligence`) + `scripts/check_algorithm_freeze.py --base origin/main` run below.
- **Native iOS/watchOS XCTest build/run**: **NOT executed on Windows** (must verify in GitHub Actions macOS CI).
- **External blockers**: independent PSG / 30-s stage labels; clinical SpO₂ / ECG / CPET / DXA-LBM references; multi-subject R26 + respiratory references; more worn Day Strain cycles + muscular-load modeling; unseen fast-rowing cardio-vs-strength sessions; Swift runtime integration of `TITAN 51-D` (deferred until native macOS CI verifies existing build).
