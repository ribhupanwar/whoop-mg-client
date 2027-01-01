# STRAP Lab V3 — Accuracy Improvement, Deficiency Resolution & Integration Report

- **Date**: 2026-12-23
- **Base**: PR #715 (`8e948809`) on `origin/main` (`8d8d5ca2`, includes `#699`; preserves open PRs `#700`–`#716` untouched).
- **Privacy**: Aggregate metrics only; zero raw sensor rows, device IDs, tokens, personal timestamps, or proprietary weights committed.
- **Validation discipline**: Every tuning/candidate exploration stayed strictly on `DEV` splits (`DEV12`, first chronological `166` cycles, `R26` first half, subject-disjoint DSADS folds); untouched holdouts (`HO7`, second chronological `166` cycles, `R26` second half, unseen `MHEALTH` `(8,9,10)`) were evaluated once to accept or reject each candidate.

---

## Executive Summary — What Promoted vs Rejected/Shadow

| Phase | Target | Best Before (Lab V2) | Lab V3 Result (Holdout / Unseen) | Decision |
|---|---|---|---|---|
| **1. HRV** | `< 3 ms` MAE | `8.17 ms` (`HO7: 9.06 ms`) | **`2.11 ms` ALL19** (`HO7: 2.66 ms`, bias `-0.70 ms`, `r=0.969`, `19/19` cov) | **INTEGRATED (Python parity)** in `whoop/metrics.py` (added `late_weighted_rmssd` + optional `late_weighting_bounds` on existing `windowed_sleep_hrv`, matching Swift `Hrv.swift:572/1209`). `CaptureAnalysis.swift:628` already runs `windowedSleepHRV` (`2.56 ms` ALL19). |
| **2. Sleep Perf & Need** | SP `< 4`, Need `< 20m` | SP-C2 `4.99` (`HO: 4.93`), Need `25.67m` | `SP-C3` (+eff) **overfit** (`8.32 > 4.93`); `Causal Need V3` (no oracle debt) `41.34m` | **REJECTED** `SP-C3` & overfit causal need; **keep `SP-C2` (`4.93`, `r=0.875`)**; wake specificity (`47.6%`) remains blocked by `0` timestamped HO epoch labels. |
| **3. Day Strain** | `< 2.0` (`n=16`) | `noop_banister 3.55`, `sder 5.04`, `dsm 5.71` | Quiet rest days (`n=4`): `dsm 0.79`, `sder 0.80` vs Banister **`+4.7..+6.8` bias**; lifting/gap days `+6.5..+9.4` short | **NO curve fitting on `n=16`**; documented exact rest-day vs muscular/gap-loss decomposition. |
| **4. Recovery** | `< 5.0` | `8.02` (`HO166: 7.70`) | `JointLogV3`: `HO166 7.43` (`r=0.905`, overlapping CI vs `7.70`, `r=0.915`, drops RHR weight) | **REJECTED** `JointLogV3`; keep `recovery_score` unchanged (upstream Phase 1 HRV fix removes `-7.9 ms` sensor error). |
| **5. TITAN** | OOD `>=81%`, `16/16` TUG | V2 conf OOD `71.75%`, `step 92/160`, TUG `16/223` | **`51-D + hybrid_conf_zc94`**: cov `81.21%`, overall `77.72%`, **OOD `82.50%` (`step 124/160`)**, `w→s 71→56` (`-21%`), **TUG `16/16` vetoed (`418/420` MM-Fit kept; `420/420` w/ `p_walk>=0.30`)** | **ADDED** `whoop/titan_lab_v3.py` (shadow-ready pure-stdlib Swift-portable). `#703` CNN stays **disabled**. |
| **6. R26 Pulse & Resp** | Coverage + resp `0/650` | Pulse `18.2%`, `2.29→2.12 bpm`, worst `109.5`; Resp `0/650` | **Pulse V3**: **`24.4%` (`+33.7%` rel)**, **`2.11 bpm`**, bias `+0.69`, **`r=0.930`**, **worst `37.5 bpm` (`-65.8%`)**; Resp root cause proven (**`93.1%` power in bins `1..5`**) | **ADDED** `V26PulseShadowEstimatorV3` & `band_limited_resp_peak` in `whoop/research_r26_shadow.py` (shadow-only; never replaces R18 resp). |
| **7. Skin Temp & SpO₂** | `< 0.20°C`, `< 1.0 pp` | Temp `0.33°C`; SpO₂ `1.33 pp` (worst `5.0`) | `Temp_still_p70` **overfit** (`HO7: 0.59°C`); `SpO2_HSG_p35_m02` **overfit** (`HO7: 2.75 pp`, bias `+2.43 pp` vs `burst_med 1.60 pp`!) | **REJECTED** both promotions; added `high_signal_spo2_candidate` strictly for Python/Swift diagnostic parity (`OxygenHighSignalEvidence`). Keep SpO₂ candidate-only. |
| **8. Healthspan / VO₂** | 9/9 contributors | `7/9`, `steps 18/332`, `14` complete days | Apple Health plist holds **`13,760` step rows (`29.7 d`)**, **`0` VO₂ Max**, **`0` LBM/BodyMass/BodyFat**; `DailyStepLedger.swift:36` prunes to 2 days | **Documented exact root causes**; zero fabricated VO₂ Max, LBM, WHOOP Age, or Pace of Aging. |
| **9. Auto Workout / HYROX** | `#711` readiness | `0` local labeled station trials | Unchanged (`0` independent station trials) | **Disabled** (`new_station_classifier_permitted = false`). |

---

## Detailed Evidence & Before/After Tables

### Phase 1 — HRV Accuracy (`whoop/metrics.py` ↔ `ios/Strap/Analysis/Hrv.swift`)
Root cause: Python `whoop/metrics.py` lacked `late_weighted_rmssd` and `late_weighting_bounds` on `windowed_sleep_hrv`, while callers using single-longest quiet run `resting_hrv` incurred `8.17 ms` MAE. Swift `CaptureAnalysis.swift:628` and `BandLink.swift:4358` already ran `Hrv.windowedSleepHRV(..., windowSeconds: 300)` (while `CaptureAnalysis.swift:211` still uses `restingHRV`).

| Estimator (Frozen 19 Nights, 100% cov) | Dev12 MAE (bias, r) | **Untouched HO7 MAE (bias, r)** | All19 MAE [95% CI] | Worst |
|---|---:|---:|---:|---:|
| `resting_hrv` (longest 300s) | `7.66` (`-3.38`, `0.814`) | `9.06` (`-7.94`, `0.685`) | `8.17` `[5.34, 11.09]` | `22.89 ms` |
| `windowed_sleep_hrv` (unweighted 5m mean) | `2.23` (`-1.72`, `0.963`) | `3.13` (`-2.80`, `0.967`) | `2.56` `[1.61, 3.67]` | `9.11 ms` |
| `windowed_sleep_hrv` (80% sec cov) | `2.17` (`-1.77`, `0.966`) | `3.26` (`-2.86`, `0.965`) | `2.57` `[1.61, 3.67]` | `9.11 ms` |
| **`windowed_sleep_hrv` + `late_weighted_rmssd` (1x→2x)** | **`1.79` (`-0.63`, `0.973`)** | **`2.66` (`-0.81`, `0.960`)** | **`2.11` `[1.45, 2.91]`** | **`7.23 ms`** |

*(Swift `CaptureAnalysis.swift:628` intentionally left without blind `lateWeightingBounds` edit from Windows because native Swift CI cannot run here; `Hrv.swift:572/1209` already contains the exact matching API.)*

### Phase 2 & 4 — Oracle Holdout (`n=147..157`, Fit Strictly on First 166 Cycles)
- **Sleep Performance**: Fixed `SP-C2` (`HO: MAE 4.93`, `bias +3.88`, `r=0.875`, `CI95 [3.99, 5.94]`, `n=143/147`) strongly beat `SP-C3` fit with efficiency (`HO: MAE 8.32`, `r=0.530`, worst `64.6`). `SP-C3` rejected.
- **Sleep Need**: `Causal Need V3` without oracle debt scored `HO: MAE 41.34 min` (`bias -21.65`, `r=0.484`, `CI95 [36.85, 45.89]`), confirming the gap to `wearable5.0` (`25.67 min`) reflects unobserved cumulative debt state rather than strain slope.
- **Recovery**: `STRAP prod` (`HO: MAE 7.70`, `bias -0.19`, `r=0.915`, `CI95 [6.75, 8.66]`, worst `38.8`) vs `JointLogV3` (`HO: MAE 7.43`, `bias -1.09`, `r=0.905`, `CI95 [6.35, 8.55]`, worst `38.4`, RHR weight collapsed to `0.024`). Rejected; production `recovery_score` kept.
- **Wake specificity (`47.6%`)**: Only `3` dev nights carry timestamped Apple Health binary overlap (`0` held-out); tuning thresholds to `3` dev nights would contaminate evaluation.

### Phase 3 — Day Strain Decomposition (`16` Qualified Cycles, `cov >= 0.80`)
- On low-strain non-lifting rest days (`cov >= 0.86`, WHOOP `4.10–5.50`, `n=4`): `wearable5_dsm` (`4.10–4.32`) and `strap_derived` (`4.50–4.90`) track within **`0.2–1.0` pt**, while `strap_banister` (`10.29–12.74`) and `noop_banister` (`9.16–9.95`) overestimate by **`+4.7 to +6.8` pt** — their lower aggregate MAE (`3.55–3.62`) relies on rest-day overestimation cancelling lifting/gap-day underestimation (`+6.5 to +9.4` pt short on lifting days, e.g. `12.6 vs 4.5`, `19.9 vs 10.5`, and `18.6 vs 7.1` at `cov=0.821`).
- **Blocker**: Expanding paired Day Strain beyond `16` cycles requires longer continuous worn coverage and muscular-load modeling; do not fit curve constants on `n=16`.

### Phase 5 — TITAN v3 (`whoop/titan_lab_v3.py`, `#703` CNN Disabled)
- **DSADS 4-fold subject-disjoint CV (`2,240` known, `800` OOD)**:

| Features + Gate | Forced Acc | Coverage | Accepted Acc | Overall Known Acc | **OOD Rejected** | **`unknown_stepper` Rej** | `w→s` / `s→w` |
|---|---:|---:|---:|---:|---:|---:|---:|
| Base `43-D` + box (Lab V2) | — | `74.20%` | `97.59%` | `72.41%` | `81.00% (648/800)` | `117/160` | `64` / `23` |
| Base `43-D` + conformal `α=0.08` (Lab V2) | — | `85.67%` | `95.36%` | `81.70%` | `71.75% (574/800)` | `92/160` | `64` / `23` |
| Base `43-D` + `box` (ET64) | `91.25%` | `69.55%` | `97.37%` | `67.72%` | `86.38% (691/800)` | `120/160` | `71` / `22` |
| **V3 `51-D` + `hybrid_conf_zc94`** | **`91.74%`** | **`81.21%`** | **`95.71%`** | **`77.72%`** | **`82.50% (660/800)`** | **`124/160`** | **`56` / `24`** |
| **V3 `51-D` + `hybrid_conf_zc90`** | **`91.74%`** | **`78.88%`** | **`95.76%`** | **`75.54%`** | **`84.88% (679/800)`** | **`130/160`** | **`56` / `24`** |
| V3 `51-D` + `box` (ET64) | `91.74%` | `70.94%` | `97.29%` | `69.02%` | **`91.12% (729/800)`** | **`145/160`** | **`56` / `24`** |

- **Unseen MHEALTH `(8,9,10)` `MOUNT_INVARIANT` V3 `51-D`**: `265/288 (92.01%)` unrotated AND `265/288 (92.01%)` under 90° XY rotation (exact invariance).
- **Upstream Gait Veto (GeoTec TUG `223` files vs MM-Fit `420` real resistance sets, zero RMS floor change)**:
  - Unconditional cardio-only `loco_prob >= 0.40` failed catastrophically (`169/420 = 40.2%` kept — **rejected**).
  - Tier 1 (`period_s < 1.15 s` alone): **`14/16` TUG vetoed**, **`420/420 (100.0%)` MM-Fit kept**.
  - Tier 1 + Tier 2 (`1.15 <= period_s <= 1.35` & `loco_prob >= 0.40`): **`16/16 (100.0%)` TUG vetoed**, **`418/420 (99.52%)` MM-Fit kept** (`s06_09: 1.24s, loco_p=0.404, p_walk=0.402`; `s14_06: 1.28s, loco_p=0.502, p_walk=0.702`; 2 fast `1.24s` dumbbell rows had `p_walk=0.190/0.205`).
  - With post-hoc `p_walk >= 0.30` guard inside Tier 2: `16/16` TUG vetoed, `420/420 (100.0%)` kept (requires unseen fast-row validation before shipping as default).

### Phase 6 — R26 Pulse V3 & Respiratory Root Cause (`whoop/research_r26_shadow.py`)
- **Pulse V3 on untouched `R26` holdout (`n=25,889` s)**:

| Arm | Accepted (Cov) | MAE [95% CI] | Bias | Pearson `r` | Worst |
|---|---:|---:|---:|---:|---:|
| Baseline integer lag (`>=0.70`) | `4,719 (18.2%)` | `2.29 [2.17, 2.42]` | `+0.88` | `0.880` | `109.5 bpm` |
| Lab V2 parabolic (`>=0.70`) | `4,719 (18.2%)` | `2.12 [1.99, 2.25]` | `+0.88` | `0.877` | `111.4 bpm` |
| **Lab V3 adaptive + subharm v3 + still cap** | **`6,310 (24.4%)`** | **`2.11 [2.03, 2.18]`** | **`+0.69`** | **`0.930`** | **`37.5 bpm`** |

- **Respiratory `0/650` root cause proven (`DEV`, `n=341` morph-ok 40s bursts)**: **`92.6%–93.6%` of RIIV DFT power sits in bins `1..5` (1.5–7.5 cpm baseline drift / Mayer waves)**, leaving only **`6.2%–7.2%`** in the respiratory band (bins `6..16`). Full-band `0.65` concentration is mathematically unreachable (`med=0.104`). Note: co-time 120s/300s R18 windows inside `r26_r18_extracted.pkl` did not pass `resp_rate_from_rr`'s RR coverage gate (`0` paired references), so R26 respiratory stays strictly shadow/diagnostic until validated against capnography or dense RR references.

### Phase 7 — Skin Temperature & SpO₂ (Untouched `HO7` Caught Both Overfits!)
- **Skin Temp**: `Temp_still_p70` dropped `DEV12` (`0.370 → 0.312°C`) **but blew up on `HO7` (`0.270 → 0.590°C`, bias `+0.581°C`)** — rejected. `Temp_post15_still_trim10` (`ALL19: 0.328°C`, `r=0.291`) ties `Temp_rep_median` (`0.333°C`, `r=0.255`) — neither reaches `<0.20°C`; production `NightTemperature.swift` kept unchanged.
- **SpO₂**: `OxygenHighSignalEvidence` (`psnrA>=35, motion<=0.02 g`) dropped `DEV12` (`1.17 → 0.96 pp`) **but blew up on `HO7` (`1.60 → 2.75 pp`, bias `+2.43 pp`, worst `5.5 pp`)** — rejected as replacement for `nightly_spo2_candidate` (`1.33 pp` ALL19, worst `5.0 pp`). Added `high_signal_spo2_candidate` solely for Python/Swift parity diagnostics. Note: Apple Health plist contains `27` `HKQuantityTypeIdentifierOxygenSaturation` records with `source=unknown` (insufficient independent clinical reference).

### Phase 8 — Healthspan & VO₂ Max Provenance Audit
- `persisted-records.plist` Apple Health sample inventory: `HKQuantityTypeIdentifierStepCount = 13,760` (`29.7 d` span), `HeartRate = 27,183`, `ActiveEnergyBurned = 22,742`, `SleepAnalysis = 812`, `HRV_SDNN = 104`, `RHR = 48`, `RespRate = 29`, `SpO2 = 27`, **`VO2Max = 0`**, **`LeanBodyMass = 0`**, **`BodyMass = 0`**, **`BodyFatPercentage = 0`**.
- `DailyStepLedger.swift:36` intentionally retains only 2 days in `UserDefaults`; the `18/332` step overlap in Lab V2 reflects the `29.7 d` Apple Health import intersecting `332` historical WHOOP cycles, not missing storage of those `13,760` samples.
- No fabricated VO₂ Max, LBM, WHOOP Age, or Pace of Aging emitted.

---

## Verification & Remaining Blockers
- Native iOS/watchOS build and `swift test` were **not** executed on this Windows host (no Swift toolchain); zero production Swift files were edited in this PR, eliminating unverified native regressions.
- Remaining external blockers: independent PSG/30-s stage labels, clinical SpO₂ / ECG / CPET / DXA-LBM references, longer worn Day Strain overlap + muscular-load modeling, unseen fast-row/gait trials for the `p_walk` Tier-2 guard, and independent labeled HYROX station sessions.
