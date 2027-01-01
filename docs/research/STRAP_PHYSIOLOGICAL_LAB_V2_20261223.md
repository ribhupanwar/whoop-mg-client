# STRAP Physiological Intelligence Lab V2 — Paired Accuracy Benchmarking (2026-12-23)

- **Base `origin/main` SHA**: `8d8d5ca27d97efe99cdff2b2f625f5ff41b9d7f7` (includes `#699`; open drafts `#703`–`#713` untouched and preserved)
- **Status**: **RESEARCH / SHADOW ONLY** — zero edits to production physiological algorithms, BLE, persistence, UI, or freeze manifests.
- **Privacy**: Aggregate anonymized statistics only; zero raw sensor rows, device identifiers, exact personal timestamps, or private captures committed. All private evaluation outputs remain outside git.

## 1. Frozen Cohorts & Provenance

| Dataset / Cohort | Split (frozen before evaluation) | Size / Coverage | Source Provenance & Reference Caveat |
|---|---|---|---|
| WHOOP imported physiological cycles | Chronological 50/50 (no tuning on 2nd half) | 332 cycles (166 first / 166 holdout; 315–322 valid per metric) | `strap.whoop.import.physiological_cycles.v1` — oracle reference inputs (zero sensor error) |
| Frozen matched-night sleep cohort | Unchanged SHA-256 `7f1b6d58...390d0` | 19 nights (12 development / 7 preserved held-out) | `history.sqlite` V18 (`>=80%` window coverage) + WHOOP Dec 12 CSV + Apple Health `com.whoop.iphone` binary `SleepAnalysis` |
| Paired waking Day Strain overlap | All cycles overlapping archive with `>=80%` worn HR | 16/26 cycles qualified (`10` excluded `<80%`), mean coverage `87.34%`, `11` non-lifting | `history.sqlite` 1-Hz worn HR vs Dec 12 CSV `Day Strain`; observed workout `HRmax=193 bpm` |
| R26 25 Hz optical waveforms + co-time R18 | Chronological 50/50 | 51,777 unique seconds (`25,888` dev / `25,889` unseen holdout); `R20=21,442`, `R21=21,442`, `R22=0` | Co-time R18 HR (same strap, **not** ECG) and R18 RR-derived RSA (**not** capnography/chest band) |
| Activity / TITAN frozen public sets | Subject-disjoint 4-fold DSADS CV; unseen MHEALTH `(8,9,10)`; GeoTec TUG | DSADS `2,240` known + `800` OOD; MHEALTH `288` known; GeoTec `223` smartwatch files | Independent public IMU corpora; **zero** independent labeled HYROX station trials locally |

> **Clinical & ground-truth boundary**: WHOOP exports, API summaries, and co-time R18 signals are cross-device/internal reference benchmarks, **not** PSG, clinical ECG, capnography, arterial pulse oximetry, or CPET ground truth.

## 2. Oracle Formula Comparison — STRAP vs wearable5.0 vs NOOP (332 Cycles, Identical Inputs)

Clean-room independent implementations in `whoop/research_paired_lab.py` (mitigating any cross-input confounding). `wearable5.0` base need (`451.88 min`) was estimated solely from the first chronological half (`n=166`); `holdout` reports the unseen second chronological half (`n=166`).

| Metric & Candidate | Holdout n | Cov | MAE | Bias | Pearson r | 95% CI (MAE) | Worst | Notes / Data Req |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| **Sleep Performance (0–100)** | | | | | | | | |
| STRAP legacy `asleep/need` proxy | 157 | 1.000 | 9.79 | +0.78 | 0.727 | [8.79, 10.89] | 39.0 | asleep, need |
| STRAP guarded SP-C2 / wearable5.0 SP-C2 | 153 | 0.975 | **4.99** | +4.02 | **0.872** | [4.10, 5.95] | 29.0 | asleep, need, consistency (`4` ratio-domain exclusions) |
| **Sleep Need (min)** | | | | | | | | |
| STRAP Kitamura coach | 157 | 1.000 | 44.63 | +34.26 | 0.255 | [38.39, 51.46] | 240.8 | 14-night asleep + base need |
| NOOP `SleepDebt` (55% carry, 10m deadband) | 157 | 1.000 | 41.97 | -14.17 | 0.408 | [35.93, 48.88] | 291.0 | 14-night asleep + base need |
| wearable5.0 need chain (debt + strain-need) | 157 | 1.000 | **25.67** | +2.20 | **0.710** | [20.13, 31.98] | 263.2 | base need, debt, prior day strain, nap |
| **Recovery (0–100)** | | | | | | | | |
| STRAP `health.recovery_score` (28d) | 157 | 1.000 | **8.02** | -0.77 | 0.900 | [7.02, 9.10] | 38.8 | 28d HRV/RHR/resp + sleep |
| NOOP Charge EWMA (HRV/RHR/resp/temp/sleep) | 157 | 1.000 | 9.00 | -5.49 | **0.913** | [7.82, 10.18] | **36.4** | EWMA HRV/RHR/resp/temp + sleep |
| wearable5.0 `whoop-formulas` (30d log-HRV) | 157 | 1.000 | 9.50 | +3.30 | 0.842 | [8.23, 10.98] | 62.3 | 30d log-HRV + sleep perf + consistency |

- **Paired holdout Recovery deltas** (`n=157`): `wearable5.0 − STRAP = +1.48` (95% CI `[-0.21, +3.31]`, 79 vs 78 wins); `NOOP − STRAP = +0.97` (95% CI `[-0.37, +2.45]`, 79 vs 78 wins). Neither alternative establishes statistically significant superiority over STRAP on oracle inputs.
- **Paired Day Strain** (`16` qualified cycles, `10` excluded `<80%` coverage, mean worn coverage `87.34%`, `11` non-lifting, observed `HRmax=193 bpm`):
  - `noop_banister`: ALL MAE **`3.55`** (`[-0.68]` bias, `r=0.619`, CI `[2.43, 4.75]`, worst `8.00`); non-lifting MAE **`3.07`** (`r=0.647`)
  - `strap_banister`: ALL MAE **`3.62`** (`+1.72` bias, `r=0.565`, CI `[2.49, 4.79]`, worst `7.54`); non-lifting MAE `3.90` (`r=0.502`)
  - `strap_whoop_derived_lookup`: ALL MAE `5.04` (`-4.94` bias, **`r=0.761`**, CI `[3.38, 6.71]`, worst `11.50`); non-lifting MAE `4.02` (`-3.87` bias, `r=0.737`)
  - `wearable5_dsm_cardio`: ALL MAE `5.71` (`-5.69` bias, **`r=0.776`**, CI `[3.90, 7.52]`, worst `12.34`); non-lifting MAE `4.57` (`-4.53` bias, **`r=0.786`**)
  - `noop_edwards` (50% HRR floor): ALL MAE `9.92` (`-9.92` bias, `r=0.671`, worst `17.12`); misses light waking load.
  - Note: negative bias on reserve-gated log curves (`WhoopDerivedStrain`, `DS-M`) reflects both ~12.7% uncaptured cycle seconds (never imputed) and unmodeled muscular load on lifting days.
- Runtime: `949 ms` for all 332 oracle cycles; `35.9 s` for matched vitals + Day Strain.

## 3. Sleep Boundary vs Downstream Formula Error Decomposition (Frozen 19 Nights)

Exact additive decomposition (`total_err = formula_err + boundary_propagated_err`):

| Split | Onset MAE (bias) | End MAE (bias) | TST Detected Legacy | TST Detected V4 | TST Oracle Bounds | SP-C2 E2E MAE (bias) | SP-C2 FormulaOnly MAE (bias) | SP-C2 BoundaryProp MAE (bias) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Dev (`n=12`) | 13.15 (-8.16) | 7.35 (+1.99) | 14.15 (+6.33) | **12.53** (-1.13) | **4.07** (+0.01) | 3.68 (+3.35) | 3.86 (+0.43) | 3.54 (+2.92) |
| Held-out (`n=7`) | 14.37 (-12.63) | 14.23 (+13.45) | 26.49 (+24.60) | **20.78** (+14.39) | **12.87** (+9.67) | 5.88 (+4.96) | 4.32 (+3.83) | 1.73 (+1.13) |
| All 19 (desc.) | 13.60 (-9.80) | 9.88 (+6.21) | 18.69 (+13.06) | **15.57** (+4.59) | **7.31** (+3.57) | 4.49 (+3.94) | 4.03 (+1.69) | 2.87 (+2.26) |

- **Stage aggregates (all 19, detected → oracle bounds, MAE min)**: Awake `8.80 → 7.39`, Light `25.81 → 21.58`, Deep `14.53 → 16.30`, REM `28.66 → 21.11`, Restorative `27.09 → 22.82`. Even with exact oracle boundaries, **stage-labeling bias dominates** (REM `+16.74`, Deep `-12.12`).
- **Timestamped epoch agreement**:
  - **Binary wake/asleep** (`com.whoop.iphone` Apple Health `SleepAnalysis` overlap): `3` dev nights (`2,597` 30-s epochs, `77,979` common s, `0` conflicts) → Accuracy **`94.30%`**, sleep sensitivity **`97.10%`**, wake specificity **`47.62%`**, Cohen's **κ = `0.456`**. Held-out nights have `0` timestamped binary labels.
  - **4-class (awake/light/deep/REM) epoch agreement**: **BLOCKED** — zero timestamped 30-s stage reference exports exist locally.

## 4. Matched-Night Vitals (Explicit Provenance & Missing-Data Accounting)

Evaluated on oracle `[a, z)` bounds across all 19 frozen nights (`100%` coverage unless noted).

| Vital & Candidate | n/N (Cov) | Dev12 MAE (r) | Held-out 7 MAE (bias, r) | All19 MAE [CI95] | Worst |
|---|---:|---:|---:|---:|---:|
| **RHR** STRAP median-60s | 19/19 (1.00) | **0.92** (0.992) | **1.12** (+0.43, 0.964) | **0.99** [0.70, 1.29] | 2.58 bpm |
| RHR min-HR baseline | 19/19 (1.00) | 14.33 (0.756) | 15.00 (-15.00, 0.930) | 14.58 [13.47, 15.79] | 22.00 bpm |
| **HRV** STRAP prod 300s longest-quiet | 19/19 (1.00) | 7.66 (0.814) | 9.06 (-7.94, 0.685) | 8.17 [5.34, 11.09] | 22.89 ms |
| HRV pooled SWS (shadow) | 19/19 (1.00) | 3.60 (0.947) | 7.03 (-6.90, 0.965) | 4.87 [3.27, 6.57] | 12.02 ms |
| HRV OpenStrap 5m median (shadow) | 19/19 (1.00) | — | 5.66 (-5.20, 0.944) | 4.11 [3.04, 5.33] | 10.11 ms |
| HRV quiet pooled (shadow) | 19/19 (1.00) | 2.46 (0.969) | 4.48 (-4.48, **0.989**) | 3.20 [2.07, 4.39] | **8.30 ms** |
| **HRV NOOP 5m mean (shadow)** | 19/19 (1.00) | **2.40** | **3.79** (-3.74, 0.968) | **2.91** [1.81, 4.12] | 9.46 ms |
| **Resp** STRAP prod RSA (`>=80%` RR) | 19/19 (1.00) | **0.23** (0.908) | **0.19** (-0.13, 0.904) | **0.21** [0.14, 0.30] | **0.80 rpm** |
| Resp v5 irregular-beat RSA | 0/19 (0.00) | — | — | unavailable (coverage gate) | — |
| **Skin Temp** STRAP `night_skin_temperature` | 19/19 (1.00) | 0.37 (0.077) | **0.27** (+0.13, 0.616) | **0.33** [0.22, 0.44] | **0.87 °C** |
| **SpO₂** byte-82 mean (`spo2_candidate_summary`) | 19/19 (1.00) | 1.19 (0.274) | 1.86 (+1.20, 0.436) | 1.43 [0.99, 1.97] | 5.00 pp |
| **SpO₂** byte-82 burst-median (`spo2_windows`, `>=3` win) | 19/19 (1.00) | **1.17** (0.400) | **1.60** (+1.18, 0.516) | **1.33** [0.86, 1.91] | 5.00 pp |

- SpO₂ raw provenance across the 19 nights: `absent=458,209`, `pct=5,464`, `saturated=2,481`, `diagnostic=2,023`; `7–19` accepted bursts/night. Burst-median improves correlation (`r: 0.39 → 0.49`, HO7 `rho: 0.57 → 0.73`), but worst-case `5.0 pp` error keeps it **candidate-only**.
- Production HRV (`resting_hrv` single longest quiet run) remains untouched; shadow multi-window aggregation (`2.91–3.20 ms` MAE vs `8.17 ms`) warrants prospective multi-wearer ECG/RR validation before any change.

## 5. R26 Optical Pulse & Respiratory Shadow Evaluation (51,777 Unique Seconds)

Chronological 50/50 split (`25,888` dev / `25,889` unseen holdout). New shadow module: `whoop/research_r26_shadow.py`.

| Arm (Unseen Holdout, `n=25,889` s) | Accepted / Cov | Overall MAE [CI95] | Bias | r | Still `<=0.015g` MAE (Cov) | Low `0.015–0.05g` MAE (Cov) | Active `>0.10g` MAE (Cov) | Asleep st.2 MAE (Cov) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Baseline `V26PulseEvidence` (int lag, `>=0.70`) | 4,719 (18.2%) | 2.29 [2.17, 2.42] | +0.88 | 0.880 | 2.25 (30.3%) | 2.86 (4.5%) | — (0.0%) | 2.14 (35.1%) |
| **Shadow parabolic** (same coverage) | 4,719 (18.2%) | **2.12** [1.99, 2.25] | +0.88 | 0.877 | **2.07** (30.3%) | **2.73** (4.5%) | — (0.0%) | **1.96** (35.1%) |
| **Shadow parabolic + subharm** (`15` fixes) | 4,719 (18.2%) | 2.13 [2.02, 2.26] | **+0.74** | **0.892** | 2.09 (30.3%) | 2.87 (4.5%) | — (0.0%) | 1.97 (**r=0.899**) |
| Shadow relaxed (`>=0.60` + para + subharm) | **6,376 (24.6%)** | 2.26 [2.15, 2.38] | +0.85 | 0.863 | 2.19 (**40.7%**) | 2.81 (**6.5%**) | **44.82** (0.1%) | 2.09 (**47.6%**) |

- **Measurable shadow gain verified on unseen holdout**: parabolic sub-sample lag refinement reduces MAE by **`-0.18 bpm` (`-7.7%`)** on dev (`2.39 → 2.20`) and holdout (`2.29 → 2.12`) with **zero coverage loss** and identical compute (`~14.7 s` per 51.8k records, `~0.28 ms/record`).
- **Critical motion finding**: relaxing periodicity to `0.60` boosts asleep coverage from `35.1% → 47.6%` (`+35%` relative) while staying under baseline MAE (`2.09 < 2.14`), **but leaks catastrophic `44.8 bpm` errors when `motion > 0.10 g`**. Gate any relaxation strictly by motion `<=0.05 g`.
- **R26 Respiratory (`V26RespiratoryEvidenceMirror`, `min_conc=0.65`, same-bin RIIV+RIAV consensus)**: **`0/284`** dev and **`0/282`** unseen holdout accepted (`0/650` even with motion gate removed). **0.0% coverage** proves the current exact-bin `0.65` concentration gate is unusable on real MG R26 bursts.

## 6. VO₂ Repeatability & Uncertainty (Zero Invented Lab Reference)

- **Reference availability**: `0` lab CPET tests, `0` WHOOP API VO₂ points, `0/227` GPS-enabled workouts (`51` running workouts `>=15 min` lacked GPS routes). **GPS VO₂ accuracy: BLOCKED**.
- **Uth passive repeatability** (`322` nights, `RHR SD = 7.68 bpm`, observed workout `HRmax=197 bpm` vs P95 `185 bpm`):
  - Using `HRmax=197`: mean `43.63` (SD `4.54`, CV **`10.41%`**, `SDC95 = 12.59 ml/kg/min`, CI95 `[43.13, 44.10]`).
  - Using `P95 HRmax=185`: mean `40.97` (`-2.66 ml/kg/min` anchor shift from `HRmax` choice alone!).
  - 30-day block means (`n=11` blocks): mean `43.67`, SD `1.72`, CV **`3.93%`**, `SDC95 = 4.76 ml/kg/min`.
- **First-order anchor sensitivity** (analytical, not lab truth): Uth `-0.63 ml/kg/min per +1 bpm RHR`, `+0.22 per +1 bpm HRmax`, propagated `SDC95 = 13.61`; analytical ACSM-HRR (`3.0 m/s @ 75% HRR`, `±2 bpm HR`, `±3 bpm HRmax`) propagated `SDC95 = 4.95 ml/kg/min`.

## 7. Healthspan Research — Dependence, Missingness & Overlap Leakage

- **Availability**: `7/9` contributors have any rows across `332` cycles; **`vo2_max` = `0`**, **`lean_body_mass` = `0`**, **`steps` = `18/332` (`5.4%`)**, leaving only **`14` complete-case days** (far below any 180-day covariance requirement).
- **Dependence evidence** (pairwise Pearson correlations on observed days): `steps–RHR r = +0.580`, `steps–strength r = +0.414`, `Z1–3–strength r = +0.406`, `consistency–RHR r = -0.313`, `sleep_dur–RHR r = -0.234`. Additive hazard-year summing would double-count correlated contributors.
- **Window overlap & persistence**: `30d` recent window overlaps **`16.7%`** (`30/180`) of the 6-month baseline window. RHR rolling SD drops from `2.67 bpm` (30d) to `0.93 bpm` (180d).
- **Release gate**: `age_output_available = false`, `pace_of_aging_available = false`. Keep unvalidated biological age and Pace of Aging unavailable until missing contributor curves, longitudinal references, and covariance adjustment are validated.

## 8. TITAN Targeted Error Analysis & Shadow Candidates (`#703` CNN Rejected)

Standalone 1D CNN from `#703` remains **REJECTED** (`0/6` unknown rejection on frozen MHEALTH). All evaluations below use subject-disjoint splits in shadow mode (`whoop/titan_shadow_v2.py`).

| DSADS 4-Fold CV (`2,240` known, `800` OOD, `0.092 ms/window`) | Coverage | Accepted Acc | Overall Known Acc | OOD Rejected | `unknown_stepper` Rej |
|---|---:|---:|---:|---:|---:|
| Baseline ExtraTrees + box limits | 74.20% (`1,662`) | **97.59%** | 72.41% | **81.00% (`648/800`)** | **117/160** |
| Shadow Conformal gate (`alpha=0.08`) | **85.67% (`1,919`)** | 95.36% | **81.70%** | 71.75% (`574/800`) | 92/160 |

- **Rejection root cause**: `low_probability` dominates every class (walking `157`, rest `95`, stair `75`, cycling `60`, elliptical `54`, running `26`, rowing `22`); `ood_z_radius` caused only **`10`** total rejections.
- **Cycling / elliptical / rowing confusion vs real bottleneck**: triad confusion is already low (`rowing` `159/160` forced, `133/133` accepted; `elliptical` `150/160` forced, `101/101` accepted; `cycling` `302/320` forced, `236/237` accepted). The largest actual confusion is **`walking ↔ stair_climbing`** (`64` forced `walking→stair`, `23` accepted; `23` forced `stair→walking`).
- **Motion placement rotation test** (MHEALTH `n=288`, 90° XY rotation): `WRIST_STANDARD` and `MOUNT_INVARIANT` both hold exact **`271/288` (`94.10%`)** invariance under 90° rotation.
- **GeoTec TUG false-set control** (`223` smartwatch `*_sw.csv` files, 100 Hz): standalone `count_reps_physics_v2` emits **`16/223`** periodic false sets with **high vigor** (`dyn_rms = 0.303–0.809 g`, `acf = 0.461–0.702`, `ibi_cv = 0.061–0.343`). A shadow RMS/ACF/CV floor blocked **`0/16`** — proving false-set suppression requires an **upstream gait/activity-family veto**, not raising Stage E's energy floor.
- **Decision**: keep conformal gate shadow-only (Pareto tradeoff hurts `unknown_stepper` OOD rejection); do not promote CNN.

## 9. HYROX Readiness (`#711` Contract)

Reusing `#711`'s marked-replay schema (`tools/research/hybrid_session.py`, untouched on its draft branch), `hyrox_station_readiness_audit` enforces `>=3` independent subjects and `>=10` labeled motion examples per station across all 8 stations. With **`0`** independent owner station trials locally, `new_station_classifier_permitted = false` and `shadow_mode_required = true`. No speculative station classifiers were added.

## 10. Verification & Reproducibility

- New modules & tests (all shadow/research-only):
  - `whoop/research_paired_lab.py`
  - `whoop/research_r26_shadow.py`
  - `whoop/titan_shadow_v2.py`
  - `tools/research/benchmark_paired_lab_v2.py`
  - `tools/research/benchmark_r26_strata_v2.py`
  - `tools/research/benchmark_titan_shadow_v2.py`
  - `tests/test_lab_v2.py` (**11/11 passed**)
- Protected regression tests & guard:
  - `python scripts/check_algorithm_freeze.py --base origin/main` → **PASS** (16 protected regression tests present)
  - Protected Python suite (`79` tests) → **79 passed in 5.49s**
- Native iOS/watchOS build and Swift parity checks were **not** executed on this Windows host (Swift toolchain unavailable). No production Swift files changed.
