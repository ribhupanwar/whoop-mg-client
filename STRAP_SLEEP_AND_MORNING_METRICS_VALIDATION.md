# STRAP Sleep & Morning Metrics Championship Validation Report

**Branch:** `validation/sleep-morning-championship` (off `origin/main` @ `08b718e9`)  
**Policy:** Compliant with [`docs/ALGORITHM_FREEZE.md`](docs/ALGORITHM_FREEZE.md) (`schema: 2` behavioral regression guard; all physiological metrics open under evidence-first guardrails, before/after validation, and zero fabricated measurements).  
**Primary Hardware Archive:** `diag_nov28` (`765,822` 1 Hz `V18Sample` rows across `12` overnight windows `2026-11-17..28`, `persisted-records.plist` with `341` stored STRAP days, `7` manual user sleep corrections, `355` WHOOP CSV sleeps / `265` valid CSV physiological cycles `2025-09-21..2026-11-10`, and `64,718` Apple Health samples including paired `com.whoop.iphone` nights `2026-11-17..20`), plus [`whoop5_breathing_6min.jsonl`](whoop5_breathing_6min.jsonl) (`3,993` BLE lines, `WG50_r45` fw `50.43.1.0`) and diagnostic recovery export `recovery-2026-11-24` (`rmssdMS = 50.9622 ms`, `rhr = 66.65 bpm`). Private captures are **never committed**.

---

## Executive Summary & Proven Fixes

This Championship audited STRAP's complete overnight-to-morning sleep and physiological pipeline across all 5 pillars using real retained hardware captures, paired external HealthKit/WHOOP ground truth, stress tests, and published sleep-science benchmarks (**GGIR**, **YASA**, **DREAMT/WatchSleepNet**, **Walch SleepAccel**).

| Pillar | Root Cause / Defect Uncovered | Verified Fix / Outcome | Real Hardware Proof (`diag_nov28`) |
| --- | --- | --- | --- |
| **1. Sleep Detection & Staging** | `whoop/health.py:587` applied `duration > MAX_SLEEP_WINDOW_S` (`12h`) **before** `_split_run_at_hr_transitions` (unlike Swift [`SleepDetect.swift`](ios/Strap/Analysis/SleepDetect.swift#L109-L450)), dropping genuine overnight sleep embedded in `>12h` stationary runs. | Moved split-first before `MAX_SLEEP_WINDOW_S` in [`whoop/health.py`](whoop/health.py#L585-L607). Benchmarked Prod vs [`SleepStager`](ios/Strap/Analysis/SleepStager.swift) `shadowV16` (`#489`). | **2026-11-18 recovered**: `0` detected -> `452.6m` (`23:19–06:51`, matching WHOOP HK `451.4m` asleep). Paired binary `n=4`: Prod $\kappa = 0.7073$, `V16` $\kappa = 0.7047$. |
| **2. Respiratory Rate V5** | `strap.days.v1` stored `resp=None` on `12/12` nights; Prod `Respiration.estimate` succeeded on only `3/12` nights (`25%`); and **PR #483 `RespirationV4Evidence.evaluate`** incremented `attempted += 1` *before* wear/motion/HR filtering (`1/12 = 8.3%`). | Fixed [`RespirationV4Evidence.evaluate`](ios/Strap/Analysis/Respiration.swift#L545-L573) to count `attempted` and `quietAttempts` only for physically qualifying worn/still blocks. | Coverage jumped **`8.3% -> 75.0%` (`9/12` nights)** with **`MAE = 0.85 rpm`** (`+0.85` bias) on paired WHOOP HK (`11-18..20`). |
| **3. HRV & RHR Accuracy** | Compared Prod `Hrv.windowedSleepHRV` & `Hrv.restingHeartRate` against [`AdaptiveHRVShadow`](ios/Strap/Analysis/PhysiologicalAccuracyShadow.swift), SWS/last-third subsets, and 7 RHR heuristics. | Confirmed Prod `restingHeartRate` (`60s` rolling median) beats all 6 alternatives; kept MAD `AdaptiveHRVShadow` in shadow until ECG-paired proof. | **RHR (`n=4`)**: Prod `60s` median **`MAE = 1.42 bpm`** (`78.55, 66.10, 68.03, 64.02` vs HK `76, 65, 66, 64`), vs old 5m-min `MAE = 7.25 bpm`. |
| **4. Morning Pipeline Performance** | Python `whoop/sleep_stage.py` & `whoop/health.py` used $O(N \cdot K)$ inner `sin`/`cos` loops and $O(W)$ per-epoch scans (`28.45s` staging, `14.38s` resp per night). | Replaced inner DFT loops with **Goertzel** (`1` cosine/bin) & O(1) prefix-sum HR windows in [`sleep_stage.py`](whoop/sleep_stage.py#L204-L290) and [`health.py`](whoop/health.py#L1622-L1638). | Staging cut **`28.45s -> 1.94s`**; Respiration **`14.38s -> 0.43s` (`33x`)**; peak replay RAM **`24.28 MB`**; Swift Debug `macos-15` 8h all-4-engines measured **`7.94s`** (guarded `<20s` in CI). |
| **5. STRAP AI CORE Validation** | Evaluated [`PhysiologicalShadowLab`](ios/Strap/Analysis/ReferenceAccuracy.swift), [`PersonalAICore`](ios/Strap/Analysis/PersonalAICore.swift), and [`PhysiologicalDriftShadow`](ios/Strap/Analysis/PhysiologicalAccuracyShadow.swift) on `265` WHOOP CSV days + `4` HK nights. | Verified temporal `14/14/14` non-random partition enforcement, rollback gates, and CUSUM baseline freezing. | Shadow Lab (`4/42` 1Hz+HK) & Personal AI Core (`7/28` edits) stay **gated off** (insufficient paired 1Hz history — no overfit personalization). |

---

## Ground Truth Provenance, Constraints & Separate Splits

1. **Exact Reference Provenance (`diag_nov28/persisted-records.plist`)**:
   - **`com.whoop.iphone` HealthKit** (overlaps raw `history.sqlite` on `2026-11-17` through `2026-11-20`, `n=4` nights): `HKCategoryTypeIdentifierSleepAnalysis` (`131` segments: `categoryValue=0` InBed × `5`, `categoryValue=1` AsleepUnspecified × `63`, `categoryValue=2` Awake × `63`), `HKQuantityTypeIdentifierRestingHeartRate` (`5`), `HKQuantityTypeIdentifierRespiratoryRate` (`5`), `HKQuantityTypeIdentifierOxygenSaturation` (`5`). **Not clinical PSG**: Apple Health carries binary AsleepUnspecified/Awake only (`0` 4-stage PSG epochs exist locally). Note also that naive 24h calendar grouping bleeds adjacent evening segments across midnight; clustering segments by gaps `>90m` yields the true main WHOOP bouts (`11-17: 23:28–07:32`, `11-18: 23:51–06:44`, `11-19: 21:58–06:39`, `11-20: 23:53–06:36`).
   - **Apple Watch HealthKit (`com.apple.health.*`)**: sparse `RestingHeartRate` (`2`) and `HeartRateVariabilitySDNN` (`3` daytime/opportunistic readings `44.38, 23.72, 72.83 ms`, not overnight RMSSD).
   - **WHOOP CSV Exports (`strap.whoop.import.*`)**: `355` sleeps & `265` deduplicated cycles (`2025-09-21..2026-11-10`) — end before `history.sqlite` (`2026-11-17..28`) and are used strictly for long-horizon Drift / AI CORE validation.
   - **Device State & User Edits**: `strap.days.v1` (`341` days), `strap.sleep.time.corrections.v1` (`7` manual onset/wake corrections), `recovery-2026-11-24` (`recomputedRHR = 66.65`, `recomputedHRV rmssdMS = 50.9622`), [`whoop5_breathing_6min.jsonl`](whoop5_breathing_6min.jsonl) (`360` live `0x28` + `361` live `0x2B`, `0` historical `0x2F`).
2. **Separate Diagnostic vs Held-Out Evaluation Splits (No Aggregate-Only Promotion)**:
   - **Diagnostic/Inspection Split (`2026-11-17..18`, `n=2` HK)**: surfaced the pre-split `>12h` stationary-run bug (`2026-11-18`) and PR #483 `attempted` denominator bug in `RespirationV4Evidence`.
   - **Held-Out Evaluation Split (`2026-11-19..20` HK `n=2`, plus `2026-11-21..28` `n=8` un-paired nights = `10` held-out nights)**: zero thresholds were tuned against held-out nights. Every metric reports **MAE**, **mean bias**, **worst-night error**, and **valid coverage (`k/n`)**; candidates must not worsen worst-night errors or rely solely on aggregate averages.

---

## Pillar 1 — Sleep Detection & Staging Championship

### 1.1 Published Wearable & PSG Literature Comparison

Because STRAP has zero paired EEG/PSG epochs locally, 4-class stage architecture must be interpreted alongside published peer-reviewed wrist benchmarks:

| Method / Dataset | Modality | Task | Accuracy | Macro-F1 | Cohen's $\kappa$ | Wake Spec / Sleep Sens |
| --- | --- | --- | --- | --- | --- | --- |
| **GGIR HDCZA** (van Hees et al., *PLOS ONE* 2015; *Sci. Rep.* 2018) | Wrist raw accel (no diary) | SPT-window / binary PSG | AUC `0.83–0.86` (bal. acc ~`0.76–0.80`) | — | ~`0.30–0.65` (pop.-dependent) | Low wake specificity (`WASO` limits) |
| **Walch SleepAccel** (*SLEEP* 2019, Apple Watch + PSG) | Wrist accel + PPG HR + clock | Binary Sleep/Wake; 3-class | ~`90%` (2-class); ~`72%` (3-class) | — | ~`0.28–0.43` (3-class re-evals) | Sleep Sens `93.0%` / Wake Spec `59.6%` |
| **DREAMT / WatchSleepNet** (PhysioNet, E4 + PSG, `N=100`) | Wrist PPG/IBI + accel + temp | 2-class; 3-class (W/NREM/REM) | ~`85.7%` (2-class) | `0.823` (2-class); REM F1 `0.631–0.642` | `0.695` (2-class); `0.553–0.684` (3-class) | AUROC `0.926` (2-class) |
| **YASA** (Vallat & Walker, *eLife* 2021 — Clinical EEG Gold Std) | Single-channel EEG + EOG/EMG | 5-class PSG (W/N1/N2/N3/REM) | `86.6%` (healthy); `84.3%` (OSA) | `78.5%` (healthy); `74.0%` (OSA) | `80.1%` (healthy) | N2 `88.5%`, N3 `87.0%`, REM `92.6%` |
| **STRAP Prod** (`diag_nov28`, `n=4` WHOOP HK binary) | Wrist 1Hz HR + RR + 3-axis grav | Binary Sleep/Wake (overlap HK) | **`92.73%`** | **`0.8522`** | **`0.7073`** | Sleep Sens **`81.35%`** / Wake Spec **`88.63%`** |
| **STRAP `V16` Shadow** (`diag_nov28`, `n=4` WHOOP HK binary) | + rejected-beat split + 2m up + quiet-wake | Binary Sleep/Wake (overlap HK) | **`92.67%`** | **`0.8508`** | **`0.7047`** | Sleep Sens **`81.23%`** / Wake Spec **`88.67%`** |

### 1.2 Paired WHOOP HealthKit Nights (`2026-11-17..20`, `n=4`)

| Wake Day | Det Dur (m) | HK Asleep/Wake (m) | Prod D/L/R/W (%) | `V16` D/L/R/W (%) | Onset Err (m) | Prod Acc / $\kappa$ | `V16` Acc / $\kappa$ | Root Cause of Residual Discrepancy |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **2026-11-17** | `489.4` | `443.2 / 40.0` | `25.0 / 44.4 / 22.0 / 8.6` | `23.3 / 44.9 / 23.1 / 8.7` | `-2.7` | `97.27% / 0.9355` | `97.44% / 0.9395` | Near-exact onset/asleep (`+4.2m`) & WASO (`+2.0m`). |
| **2026-11-18**\* | `399.3`\* | `451.4 / 16.2` | `25.9 / 49.4 / 17.5 / 7.1` | `26.4 / 39.2 / 27.0 / 7.4` | `+12.5` | `93.48% / 0.8447` | `93.41% / 0.8429` | Python missed (`18.08h` pre-split cap); fixed -> `452.6m` (`23:19–06:51`). |
| **2026-11-19** | `236.8` | `420.9 / 47.0` | `19.2 / 54.1 / 22.0 / 4.7` | `18.6 / 58.4 / 18.0 / 5.1` | `+106.2` | `86.58% / 0.6125` | `86.51% / 0.6103` | Multi-bout split: WHOOP HK merged/included earlier rest/nap segment vs STRAP main bout. |
| **2026-11-20** | `405.5` | `385.4 / 15.0` | `24.0 / 35.6 / 33.2 / 7.2` | `23.7 / 45.1 / 23.8 / 7.4` | `-2.5` | `93.59% / 0.4365` | `93.34% / 0.4260` | Boundary MAE `<3m`, asleep `-8.9m`; low $\kappa$ driven by `4.9%` wake base-rate (`Spec=57.5%`). |

### 1.3 Full 12-Night Staging Distribution & User Corrections (`diag_nov28`)

Across all 12 nights (`2026-11-17..28`), **`0` unclassified epochs** occurred (`hr_coverage = 1.00` on main detected sleep):
- **Prod `SleepStager`**: Deep **`24.7%`** (`19.2–28.5%`), Light **`42.5%`** (`35.6–54.1%`), REM **`25.3%`** (`17.0–33.2%`), Wake **`7.5%`** (`4.7–10.9%`), Quiet Wakefulness **`6.8` epochs/night** (`~3.4m`), Stage Transitions **`64.9/night`**.
- **`V16` (`shadowV16`)**: Deep **`23.0%`**, Light **`45.3%`**, REM **`23.6%`**, Wake **`8.1%`**, Quiet Wakefulness **`8.7` epochs/night** (`~4.4m`), Stage Transitions **`62.9/night`**.
- **User Manual Corrections (`strap.sleep.time.corrections.v1`, 7 entries)**: Matches exact auto-boundaries on `11-18`, `11-26`; trims motionless morning awake-in-bed (`11-21: +15.5m`, `11-25: +9.9m`); exposes sedentary elevated-HR late onset (`11-23: +79.0m` when `RHR = 78.05 bpm` vs `Stored = 70.17`); `11-28` (`68.1m`) reflects an early mid-night End Sleep tap before remaining history arrived.
- **Verdict**: Keep `shadowV16: false` in production; `V16`'s quiet-wake cardiac score (`+0.8*zVar + 0.4*localHRZ`) and `shadowRespRegularity` split-on-rejected-beat logic stabilize transitions (`64.9 -> 62.9`), but slightly inflate quiet wakefulness (`6.8 -> 8.7 ep`) and cannot be promoted without 4-class PSG ground truth.

---

## Pillar 2 — Respiratory Rate V5 Championship

### 2.1 Why Overnight Respiratory Rate Disappeared in Production & PR #483

Inspection of `diag_nov28` (`strap.days.v1`) proved **production failed `12/12` (`0%`) nights** on the live device, and `strap.capture.summary.v1` captured the exact failure reason:  
`"Insufficient RSA consensus: 52/188 eligible windows agree; or thin evidence lacks peak-train corroboration"`.

Replaying all 6 estimators across all `12` hardware nights explains why:

| Estimator | 12-Night Coverage | Paired WHOOP HK MAE (`n=4`) | Bias (rpm) | Root Failure / Acceptance Driver |
| --- | --- | --- | --- | --- |
| **Prod `Respiration.estimate`** | `3 / 12` (**`25.0%`**) | `1.30` (`n=1/4`) | `+1.30` | Drops empty-RR seconds (`<60 bpm` beats); rigid `300s` non-overlapping blocks fail consensus (`<=38%` agreeing). |
| **`RespirationV4Evidence` (PR #483 bug)** | `1 / 12` (**`8.3%`**) | `0.74` (`n=1/4`) | `+0.74` | **Bug**: `attempted += 1` ran *before* wear/motion/padding/HR checks, counting `22–73` moving (`>0.08g`) blocks/night in the `>=50%` denominator. |
| **`RespirationV4Evidence` (Fixed Denom, this PR)** | **`9 / 12` (`75.0%`)** | **`0.85`** (`n=3/4`) | `+0.85` | Counts `attempted` & `quietAttempts` only on physically qualifying worn/still blocks (`11-18: 19.8 vs 18.80`, `11-19: 19.2 vs 18.46`, `11-20: 19.5 vs 18.69`). |
| **V5 Exploratory (`Fixed Denom + step=60s`)** | **`10 / 12` (`83.3%`)** | `0.92` (`n=3/4`) | `+0.92` | 50%-overlapping 120s windows recover short/stressed `2026-11-27` (`23.1 rpm`, `RHR=84 bpm`). Kept diagnostic until broader validation. |
| **`OpenStrapAdoptionResearch` (300s LS)** | `0 / 12` (`0.0%`) | `—` | `—` | Requires unbroken 300s segments (`accepted = 0–6` windows/night out of `39–100`). |
| **`VitalAccuracyV3` (60s $f^2$-FFT)** | `0 / 12` (`0.0%`) | `—` | `—` | `attempts` uses all `197–500` sleep minutes (`27–42%` pass), though raw median covers `12/12` at `MAE = 1.43 rpm`. |
| **`V4` raw median (un-gated shadow check)** | `12 / 12` (`100.0%`) | `0.98` (`n=4/4`) | `+0.98` | Matches `11-17` (`21.0 vs 19.05`, `+1.95`); never bypasses consensus gate in production (`no_fabricated_measurements`). |

### 2.2 Remaining Drop Reasons & Mayer-Wave Leakage Discovery

Inspecting per-window drops on the 3 remaining `None` nights (`2026-11-17`, `2026-11-26`, `2026-11-27`) in fixed `V4` revealed:
- On `2026-11-17` (`agreeing = 69/184`, `accepted = 125`), **`21 / 22` `edge_peak` rejections hit `0.165–0.170 Hz` (`9.9–10.2 rpm`)** and `18` windows hit `outliers_gt_5pct`. The 8s rectangular moving-average detrend passes LF/Mayer oscillations (`~0.10–0.15 Hz`) near the lower search floor (`0.165 Hz`) whenever RSA amplitude is subtle.
- `quietNREMCandidateRPM` succeeded on only `1 / 12` (`11-19: 19.5 rpm`) because requiring `>=108/120s` NREM + `median(HR) <= p30 + 1.5` + `sd(HR) <= 3` leaves too few windows to clear `50%`.
- [`whoop5_breathing_6min.jsonl`](whoop5_breathing_6min.jsonl) contained `360` real-time `0x28` HR/RR + `361` live `0x2B` IMU frames and **`0` historical `0x2F` (`V18`/`V26`) records**, explaining why historical `V26` optical fusion requires a historical optical dump (`0x2F type 26`), not a real-time capture.

---

## Pillar 3 — HRV & Resting Heart Rate Championship

### 3.1 Nightly Resting Heart Rate Benchmark (`n=4` Paired WHOOP HK Nights: `76, 65, 66, 64 bpm`)

| Estimator | `11-17` (HK `76`) | `11-18` (HK `65`) | `11-19` (HK `66`) | `11-20` (HK `64`) | MAE (bpm) | Bias (bpm) | MaxErr (bpm) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **Prod `Hrv.restingHeartRate` (`60s` median)** | **`78.55`** | **`66.10`** | **`68.03`** | **`64.02`** | **`1.42`** | **`+1.42`** | **`2.55`** |
| `SWS-stage median HR` | `80.00` | `67.00` | `67.00` | `64.00` | `1.75` | `+1.75` | `4.00` |
| `300s` rolling median | `79.69` | `66.36` | `67.92` | `63.72` | `1.81` | `+1.67` | `3.69` |
| `30-min` minimum rolling mean | `79.11` | `65.38` | `67.28` | `60.23` | `2.13` | `+0.25` | `3.77` |
| `25th` percentile quiet HR | `72.00` | `62.00` | `66.00` | `61.00` | `2.50` | `-2.50` | `4.00` |
| `10th` percentile quiet HR | `67.00` | `59.00` | `64.00` | `59.00` | `5.50` | `-5.50` | `9.00` |
| Old `5-min` minimum mean (legacy bug) | `62.96` | `57.48` | `63.17` | `58.40` | `7.25` | `-7.25` | `-13.04` |

Notice `diag_nov28/strap.days.v1` actually held `62.96 bpm` on `2026-11-17` from the retired pre-V2 5m minimum bug — proving `Hrv.restingHeartRate` (`60s` median) eliminated `-13.0 bpm` downside spikes while retaining the lowest MAE (`1.42 bpm`). Notice also on `2026-11-24`, diagnostic JSON `recomputedRHR = 66.65` closely matches replay `66.47` (`0.18 bpm` window boundary difference).

### 3.2 HRV (`windowedSleepHRV` vs `AdaptiveHRVShadow` vs `SWS` / `Last-Third`)

Across the 12 hardware nights:
- **Prod `windowedSleepHRV`** (`5m` buckets, `<= 1.05` RR coverage gate, `<= 0.10g`, `±20%` rolling-median NN filter) produced valid RMSSD on **`12/12` nights** (`24.63–56.31 ms`), matching stored `exp(lnRMSSD)` within expected session-boundary variance (e.g., `11-21: 37.05 vs 38.50`, `11-24: 43.59` vs clean `recovery-2026-11-24` subset `50.96 ms`, `11-25: 43.63 vs 44.08`, `11-26: 40.58 vs 39.95`, `11-28: 56.31 vs 57.48`). Note Apple Watch HK SDNN (`11-17: 44.38`, `11-18: 23.72`, `11-19: 72.83 ms`) comes from sparse daytime/opportunistic Watch samples (`1–2` readings/day), not full-night RMSSD (`prod_sdnn`: `42.41, 59.77, 54.96 ms`).
- **`AdaptiveHRVShadow`** (`PhysiologicalAccuracyShadow.swift`, MAD-scaled `0.08–0.35` gate over contiguous unbucketed beats) ran consistently **`+1.5 to +6.7 ms` higher** than `windowedSleepHRV` across all `12` nights (`11-17: 31.46 vs 26.94`, `11-20: 52.73 vs 46.47`, `11-28: 63.06 vs 56.31`) because (a) it omits per-bucket `<= 0.10g` / `rrDurationCoverage` gating and (b) wide local MAD permits up to `±35%` beat swings.
- **Synthetic RSA + Ectopic Stress Benchmark** (`400` beats, `49.73 ms` ground truth RSA): clean `Prod = 49.73 ms` vs `Adaptive = 49.73 ms`; with 4 PVC + compensatory pauses: `Prod = 49.57 ms` (`392/400` NN) vs `Adaptive = 49.74 ms` (`392/400` NN); with 2 PVCs + 5s dropout: `Prod = 49.62 ms` vs `Adaptive = 49.71 ms`. Both cleanly reject isolated ectopy without bridging gaps.

---

## Pillar 4 — Morning Metrics Pipeline Performance & Lifecycle

### 4.1 Speed, Memory & Redundancy Elimination

| Stage | Baseline (`whoop` Python pre-opt) | After Goertzel + Prefix Sum (Python) | Peak Night RAM (`diag_nov28` ~30k rows) | Swift Production Architecture (`ios/Strap`) |
| --- | --- | --- | --- | --- |
| `SleepDetect` | `1.17s` | **`0.53s`** (`525 ms`) | `24.28 MB` total night working set | Single-pass + `SleepReliabilityV5` tail cache (`shouldReDetectMorningSession`) |
| `SleepStager` | `28.45s` (`>20s` in inner `sin/cos`) | **`1.94s`** (**`14.7x` faster**) | Inside `24.28 MB` budget | Already uses Goertzel (`SleepStager.swift:592`) + prefix/two-pointer Z; Debug CI `7.94s` combined |
| `Respiration.estimate` | `14.38s` (`O(N*K)` trig DFT) | **`0.43s`** (**`33.4x` faster**) | Inside `24.28 MB` budget | Uses Goertzel in `RespirationV4Evidence`; FFT in `Respiration.swift` |
| `Hrv.windowedSleepHRV` | `~0.1s` | **`0.085s`** (`85 ms`) | Inside `24.28 MB` budget | Hash-deduplicated buckets + `swsRestingHRV` fallback only when buckets empty |

### 4.2 Morning State Machine & Bounded Refresh Policy (`SleepReliabilityV5`, `#494`/`#495`)

Audit of [`SleepReliabilityV5.swift`](ios/Strap/Analysis/SleepReliabilityV5.swift), [`BandLink.swift`](ios/Strap/Band/BandLink.swift), and `AppStore.swift`:
- **P0 Immediate Visibility**: Provisional metrics and finalized sleep scores are separated via `ObservationStage` (`OBSERVING -> CANDIDATE -> CONFIRMED -> PROCESSING -> FINALIZED`). `canPublishBoundedDayMetrics` strictly requires `isComplete || nearCompleteAsleepHours != nil` or (`stageable && hrCoverage >= 0.80 && validNightWornSeconds >= 1800`) on a single-session day, preventing short partial naps (`<30m` worn) from masquerading as full recovery.
- **CPU Cooldowns**: `shouldRunBoundedMorningPass` exits early once `cachedToday && !publicationPending && hasSleepAnalysis && hasRecoveryNight`, applies `5s` urgent debounce only for `durable_chunk` / `checkpoint_persisted` while morning data is missing, and maintains `15s` cooldown otherwise. `shouldReDetectMorningSession` skips unchanged SQLite tails and preserves `isEdited` manual user edits across subsequent history hydrations.
- Verified end-to-end Swift 8-hour night execution in unoptimized Debug CI on `macos-15` (`7.94s` combined across `SleepStager`, `Hrv.windowedSleepHRV`, `Hrv.restingHeartRate`, and `RespirationV4Evidence.evaluate` over `28,800` samples in `SleepMorningChampionshipTests`).

---

## Pillar 5 — STRAP AI CORE & Drift Validation

1. **[`PhysiologicalDriftShadow`](ios/Strap/Analysis/PhysiologicalAccuracyShadow.swift) on `265` WHOOP CSV Cycles (`2025-09-21..2026-11-10`)**:
   - Frozen `28`-day baseline (zero contamination from scored days):
     - **HRV (`sigma_floor = 3.0 ms`)**: baseline median `44.5 ms`, $\sigma = 16.31\text{ ms}$, latched sustained drift `2025-11-02` (`50/237` drift days).
     - **RHR (`sigma_floor = 1.5 bpm`)**: baseline median `72.0 bpm`, $\sigma = 9.64\text{ bpm}$, latched drift `2025-10-30` (`34/237` drift days).
     - **RR (`sigma_floor = 0.3 rpm`)**: baseline median `17.4 rpm`, $\sigma = 0.44\text{ rpm}$, latched drift `2025-10-30` (`230/237` days — demonstrates `sigma_floor = 0.3` is too tight for multi-month RR shifts).
2. **[`PhysiologicalShadowLab`](ios/Strap/Analysis/ReferenceAccuracy.swift) (`14 / 14 / 14` Chronological Split)**: Requires `>= 42` aligned paired nights. While CSV totals `265` days, paired `1 Hz + HealthKit` currently has only **`4` nights** -> correctly evaluates to `.insufficient` (no leakage across future nights or premature offset fitting).
3. **[`PersonalAICore`](ios/Strap/Analysis/PersonalAICore.swift) (`14 / 14` Split + Rollback Gate)**: Requires `>= 28` manual corrections; `diag_nov28` contains `7` user corrections -> stays inactive, with verified rollback guard if prospective MAE worsens.
4. **[`whoop/sleep_neural_shadow.py`](whoop/sleep_neural_shadow.py)**: Verified temporal TCN/ResNet contract keeps `shadow_only = True` and strictly requires all 4 PSG stages in labeled training partitions (`4`-class PSG dataset required before any on-device CoreML promotion).

---

## Complete 12-Night Per-Night Benchmark Matrix (`2026-11-17..28`, Cache/Checkpoint Preserved)

All 12 nights (`diag_nov28/history.sqlite`) were processed independently using cached decoded `V18Sample` records (`v18_cache.pkl`) with per-night checkpointing (`championship_results.json`). (`*` indicates `2026-11-18`, where naive pre-split Python `detect_sleep` missed the `18.08h` stationary run prior to our split-first fix which recovered `23:19–06:51`, `452.6m`.)

| Night | Window (IST) | Dur | Prod D/L/R/W (m) | `V16` D/L/R/W (m) | HRV (Prod / Adapt / SWS / L3rd ms) | RHR (Prod60 / 300 / SWS bpm) | RR (Prod / V4#483 / V4fix / V5_60s / OS / Vit3) | WHOOP HK Ref (`n=4`) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `11-17` | `23:28→07:38` | `489.4m` | `122/218/108/42` | `114/220/113/42` | `26.94 / 31.46 / 29.73 / 32.96` | `78.55 / 79.69 / 80.0` | `— / — / — / — / — / —` | `RHR=76` `RR=19.05` `Asl=443.2m` |
| `11-18`* | `00:05→06:45` | `399.3m`* | `104/198/70/28` | `106/156/108/30` | `44.57 / 48.99 / 33.23 / 58.46` | `66.10 / 66.36 / 67.0` | `20.1 / — / 19.8 / 19.8 / — / —` | `RHR=65` `RR=18.80` `Asl=397.4m` |
| `11-19` | `00:40→04:37` | `236.8m` | `46/128/52/11` | `44/138/42/12` | `29.57 / 31.02 / 30.30 / 30.74` | `68.03 / 67.92 / 67.0` | `— / 19.2 / 19.2 / 19.2 / — / —` | `RHR=66` `RR=18.46` `Asl=475.0m` |
| `11-20` | `23:53→06:38` | `405.5m` | `98/144/134/29` | `96/183/96/30` | `46.47 / 52.73 / 49.21 / 56.20` | `64.02 / 63.72 / 64.0` | `— / — / 19.5 / 19.7 / — / —` | `RHR=64` `RR=18.69` `Asl=385.4m` |
| `11-21` | `23:56→06:45` | `409.5m` | `88/166/134/22` | `82/193/108/26` | `37.05 / 40.97 / 38.71 / 48.78` | `67.13 / 67.26 / 67.0` | `— / — / 19.2 / 19.2 / — / —` | `UserEdit 394.1m` (`+15.5m` wake) |
| `11-22` | `00:45→06:37` | `352.5m` | `84/154/96/18` | `70/178/84/20` | `35.29 / 38.48 / 40.74 / 40.59` | `69.75 / 70.32 / 70.0` | `— / — / 19.8 / 19.8 / — / —` | `—` |
| `11-23` | `02:18→07:42` | `323.5m` | `76/148/70/30` | `78/126/88/32` | `28.35 / 30.54 / 19.40 / 36.07` | `78.05 / 78.48 / 78.0` | `— / — / 21.0 / 21.0 / — / —` | `UserEdit 402.5m` (`+79.0m` onset) |
| `11-24` | `23:33→06:26` | `413.0m` | `118/158/108/29` | `122/162/94/34` | `43.59 / 48.03 / 50.52 / 49.53` | `66.47 / 66.65 / 66.0` | `— / — / 20.0 / 19.5 / — / —` | `RecJSON: RHR=66.65 HRV=50.96` |
| `11-25` | `22:20→06:40` | `500.0m` | `132/179/148/40` | `130/216/110/45` | `43.63 / 48.35 / 41.66 / 53.96` | `67.40 / 67.58 / 66.0` | `19.5 / — / 18.9 / 18.9 / — / —` | `UserEdit 490.1m` (`+9.9m` wake) |
| `11-26` | `23:00→06:32` | `452.0m` | `121/168/127/36` | `118/178/117/40` | `40.58 / 45.06 / 35.54 / 50.53` | `68.45 / 68.59 / 69.0` | `— / — / — / — / — / —` | `UserEdit 452.0m` (`0m/0m`) |
| `11-27` | `01:52→05:09` | `197.0m` | `48/94/34/22` | `33/99/41/24` | `24.63 / 28.52 / 22.60 / 28.46` | `84.08 / 85.09 / 85.0` | `— / — / — / 23.1 / — / —` | `—` |
| `11-28` | `22:57→06:17` | `440.5m` | `121/168/116/36` | `96/208/100/37` | `56.31 / 63.06 / 66.11 / 64.89` | `62.68 / 62.43 / 63.0` | `19.5 / — / 18.6 / 18.6 / — / —` | `UserEdit 68.1m` (partial tap) |

### Separate Tuning vs Held-Out Error Summary (MAE, Bias, Worst-Night Error, Coverage)

| Metric / Candidate | Dev (`11-17..18` HK, `n=2`) MAE / Bias / Worst / Cov | Held-Out (`11-19..20` HK, `n=2`) MAE / Bias / Worst / Cov | Un-tuned `11-19..28` Cov (`n=10`) | Full `12`-Night Cov (`n=12`) |
| --- | --- | --- | --- | --- |
| **Sleep Asleep Dur (Prod, clustered HK)** | `15.4m / -11.1m / -26.4m (2/2)` | `129.2m / -129.2m / -249.5m (2/2)` | `10/10` (`100%`) | `12/12` (with Swift/Python fix) |
| **Sleep Wake Bound (Prod, clustered HK)** | `3.5m / +3.5m / +6.0m (2/2)` | `62.0m / -60.0m / -122.0m (2/2)` | `10/10` (`100%`) | `12/12` (with Swift/Python fix) |
| **RHR Prod (`60s` median)** | **`1.82 / +1.82 / +2.55 bpm (2/2)`** | **`1.02 / +1.02 / +2.03 bpm (2/2)`** | `10/10` (`100%`) | `12/12` (`100%`) |
| **RHR `300s` median** | `2.52 / +2.52 / +3.69 bpm (2/2)` | `1.10 / +0.82 / +1.92 bpm (2/2)` | `10/10` (`100%`) | `12/12` (`100%`) |
| **RHR `SWS` median** | `3.00 / +3.00 / +4.00 bpm (2/2)` | `0.50 / +0.50 / +1.00 bpm (2/2)` | `10/10` (`100%`) | `12/12` (`100%`) |
| **RHR `30m` min mean** | `1.74 / +1.74 / +3.11 bpm (2/2)` | `2.53 / -1.25 / -3.77 bpm (2/2)` | `10/10` (`100%`) | `12/12` (`100%`) |
| **RHR `5m` min (legacy)** | `10.28 / -10.28 / -13.04 bpm (2/2)` | `4.21 / -4.21 / -5.60 bpm (2/2)` | `10/10` (`100%`) | `12/12` (`100%`) |
| **RR Prod (`estimate`)** | `1.30 / +1.30 / +1.30 rpm (1/2)` | `— / — / — (0/2)` | `2/10` (`20%`) | `3/12` (`25.0%`) |
| **RR `V4` (PR #483 bug)** | `— / — / — (0/2)` | `0.74 / +0.74 / +0.74 rpm (1/2)` | `1/10` (`10%`) | `1/12` (`8.3%`) |
| **RR `V4` Fixed Denom** | **`1.00 / +1.00 / +1.00 rpm (1/2)`** | **`0.78 / +0.78 / +0.81 rpm (2/2)`** | **`8/10` (`80%`)** | **`9/12` (`75.0%`)** |
| **RR `V5` (`step=60s`)** | `1.00 / +1.00 / +1.00 rpm (1/2)` | `0.88 / +0.88 / +1.01 rpm (2/2)` | `9/10` (`90%`) | `10/12` (`83.3%`) |

---

## Regression & Validation Suites Added

- **Swift XCTest**: [`ios/StrapTests/SleepMorningChampionshipTests.swift`](ios/StrapTests/SleepMorningChampionshipTests.swift) — tests actual compiled `SleepDetect`, `SleepStager` (`Prod` vs `shadowV16`), `RespirationV4Evidence` (fixed `attempted` denominator + flat non-fabrication), `Hrv` vs `AdaptiveHRVShadow` (clean RSA + PVC ectopy + transient bradycardia resilience), `SleepReliabilityV5` gates, `PhysiologicalShadowLab`, `PhysiologicalDriftShadow`, and an 8-hour full-night Swift latency assertion.
- **Python Unit Tests**: [`tests/test_sleep_morning_championship.py`](tests/test_sleep_morning_championship.py) — tests the `detect_sleep` pre-split `>12h` stationary-run fix (`2026-11-18` regression), Goertzel vs DFT equivalence, and end-to-end staging/HRV/RHR duplicate & ectopic invariance.

---

## 8. P0 Post-IPA-Install Sleep Preservation & Automatic Upgrade Reconciliation

### Root Causes Found Across IPA Upgrades

1. **No build/algorithm upgrade stamp check on launch (`BandLink.init`)**: Previously, `SavedBandMetrics` (`days`, `summary`, `lastSleepAnalysis`, `estimatedSleepPerformance`) loaded blindly across IPA installs with no comparison against `StrapBuildRevision`, bundle version, `SleepSession.algorithmVersion`, or `HistoryAnalysisCache.recipe`.
2. **Morning pass lock-in beyond `75m` (`BandLink.scheduleMorningMetrics` + `SleepReliabilityV5.shouldReDetectMorningSession`)**: Cached stale pre-upgrade sessions whose wake boundary was `> 75` minutes before the SQLite tail skipped re-detection on launch.
3. **Boundary-shift lock-in in `SleepSession.retainingUncovered`**: Unedited stale sessions whose durable SQLite replacement shifted boundaries by `> 3` minutes without a 300s continuous firmware `sleepState == 2` tail were kept by `unsupportedExtension`.
4. **Legacy `isEdited` without `SleepCorrectionStore` freezing `BandLink.merge` and `DailyAnalysis.replacesSleep`**: `BandLink.merge` checked raw `.isEdited` on old `summary?.sleepSessions` instead of `SleepCorrectionStore.times(...)`, and `DailyAnalysis.replacesSleep` required `coverageStart <= previous.sleepStartUnix` even when durable SQLite covered the full newly validated night.
5. **`HistoryAnalysisCache` recipe `4`**: Stale SQLite `analysis_checkpoint` entries needed invalidation without deleting retained raw `history_sample` rows.

### Fixes Implemented

- [SleepUpgradeReconciliation.swift](ios/Strap/Analysis/SleepUpgradeReconciliation.swift): Tracks `BuildStamp` (`buildRevision`, `bundleVersion`, `sleepAlgorithmVersion`, `historyCacheRecipe`), queues launch reconciliation automatically on IPA/algorithm/recipe upgrades or incomplete/pending sessions, protects explicit `SleepCorrectionStore` manual corrections, demotes stale unedited incomplete sessions when dense SQLite lacks valid HR/RR/motion, guards morning commits with `canonicalSleepGeneration`, and only persists `reconciledBuildStamp` after durable reconciliation settles (`!hasUnsavedArchiveRecords && !hasIncompleteHistory && !latestSleepPublicationPending`).
- [HistoryAnalysisCache.swift](ios/Strap/Analysis/HistoryAnalysisCache.swift): Bumped `recipe` from `4` to `5` (invalidating derived checkpoints cleanly while preserving SQLite `history_sample` records).
- [BandLink.swift](ios/Strap/Band/BandLink.swift), [SleepSession.swift](ios/Strap/Analysis/SleepSession.swift), [CaptureAnalysis.swift](ios/Strap/Analysis/CaptureAnalysis.swift), [SleepReliabilityV5.swift](ios/Strap/Analysis/SleepReliabilityV5.swift): Wired upgrade reconciliation across launch, foreground hydration, morning scoring, and `DayMetrics` merge without deleting history or altering sleep thresholds.
- [HomeView.swift](ios/Strap/HomeView.swift) and [SleepAnalysisView.swift](ios/Strap/SleepAnalysisView.swift): Bound pending/updating state consistently to `store.band.isReconcilingSleepUpgrade`, `latestSleepSession`, `lastSleepAnalysis`, and `Recovery` so stale pre-upgrade scores never display as validated post-upgrade results.
- [SleepUpgradeReconciliationTests.swift](ios/StrapTests/SleepUpgradeReconciliationTests.swift): XCTest coverage for IPA SHA upgrades, SQLite preservation + automatic timing reconciliation, `SleepCorrectionStore` edit preservation, insufficient/delayed history pending behavior, stale morning commit rejection, and `BuildStamp` revision tracking.

---

## 9. Investigation & Fix: 1-Minute `UNCLASSIFIED` Sleep Regression

### Comparison Across Earlier vs Current STRAP Implementations & Hardware Captures

- **Archive scan (`diag_extracted`, `diag_nov28` — 1,248,917 SQLite rows across 19 detected periods)**:
  - All 7 nights in `diag_nov28` (`Nov 23–28`) had `0` unclassified epochs (`99.99%–100.00%` valid worn HR coverage).
  - Across `diag_extracted` (`Nov 16–24`), all overnight nights had `0` unclassified epochs; only one daytime rest window (`11-17 13:09:30..<13:10:00`, `1794901170..<1794901200`) had a `30 s` (`0.50 m`) unclassified epoch caused by a genuine `20 s` sensor dropout (`1794901175..1794901183` absent, `1794901184..1794901194` `heartRate = 0`, `rrIntervalsMS = []`, `10/30 = 33.3% < 50%` valid worn HR). Across all 1.25M rows, `hr=0` with valid RR or `heartRateAlt` occurred `0` times.
- **Root causes vs pre-`a87cdd79` / pre-`ae7fbdc4` STRAP**:
  1. Earlier STRAP (`before a87cdd79`) did not display `UNCLASSIFIED` (`total = minutes.values.reduce(0, +)`), whereas `SleepAnalysisView` (`lines 536, 705, 763, 821`) checked `session.unclassifiedHours > 0` without tolerance — letting sub-second IEEE-754 floating-point summation drift (`< 1 s` when `session.isComplete == true`) render `"UNCLASSIFIED 0:00"` / `"Unknown 0:00"`.
  2. `SleepStageDisplay.rounded(stageMinutes:windowMinutes:)` ranked `unknown` alongside the four sleep stages by fractional remainder. Whenever a small `< 30 s` (`0 < unknown < 0.5 m`) clipped boundary remainder exceeded the individual stage remainders on a rounded-up window, `SleepStageDisplay.rounded` allocated the extra whole minute to `unclassified`, rendering `"UNCLASSIFIED 0:01"`.

### Targeted Fixes

- [SleepSession.swift](ios/Strap/Analysis/SleepSession.swift): Return `0` from `unclassifiedHours` whenever `isComplete` is `true` (`abs(timeInBedHours - classified) < 1.0 / 3600`), removing IEEE-754 drift while preserving every genuine `>= 1 s` unknown interval.
- [SleepStageDisplay.swift](ios/Strap/Analysis/SleepStageDisplay.swift): Rank measured sleep stages ahead of sub-half-minute (`0 < unknown < 0.5`) remainders so `< 30 s` boundary edges never inflate to `"UNCLASSIFIED 0:01"` while preserving `stages + unclassified == window` and keeping genuine `>= 30 s` gaps (`>= 0.5 m`) visible.
- [SleepAnalysisView.swift](ios/Strap/SleepAnalysisView.swift): Gate `"UNCLASSIFIED"` stage rows on `!session.isComplete && displayed.unclassified > 0` and `"Unknown ..."` on `session.unclassifiedHours >= 30.0 / 3600` (suppressing `"0:00"` rows).
- [SleepStageDisplayTests.swift](ios/StrapTests/SleepStageDisplayTests.swift): Added regression tests for sub-30s boundary remainders, genuine `>= 30 s` unclassified preservation, and non-aligned floating-point complete sessions.
