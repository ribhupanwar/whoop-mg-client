# STRAP Sleep Classification Intelligence Audit & V5 Shadow Candidate (2026-12-12)

## 1. Objective & Scope

Audit four-stage sleep classification accuracy (**Deep, REM, Light, Awake**) across all retained historical nights in STRAP's diagnostic archive, diagnose systematic failure modes (quiet-awake misclassification, REM vs Light discrimination & fragmentation, Deep sleep fragmentation, sleep onset/final awakening, naps, and stage transitions), and implement validated improvements in **shadow mode first** with Swift/Python parity while preserving production sessions, manual corrections, Algorithm Regression Guards, and Golden UI.

## 2. Data Inventory & Multimodal Sensor Availability

Audited `STRAP-diagnostics-6A13A522-505D-4CE3-A315-18B4A51DCFCB.zip` (`history.sqlite` + `persisted-records.plist`):

- **V18 1 Hz Archive (`history_sample`):** `1,654,004` rows spanning `2026-11-16 17:09:57 UTC` through `2026-12-12 05:54:22 UTC` (**23** persisted local sleep windows: **21** main nights `>= 3h` and **2** short sessions/naps: `2026-11-28` 1.16h and `2026-12-03` 1.45h).
- **V21 High-Frequency Motion (`imu_second_summary`):** `197` rows total, **`0` seconds overlapping** any of the 23 retained overnight sleep windows (all 197 rows are daytime IMU diagnostic captures).
- **V26 Optical Respiratory Bursts (`optical_respiratory_burst`):** `0` rows in `history.sqlite`.
- **WHOOP Historical Reference Export (`strap.whoop.import.sleeps.v1`):** `355` historical sleeps of the **same wearer** (`322` main nights from `2025-09-21` to `2026-11-10`, plus `33` naps, median nap asleep duration `85.0 min`). Note: the WHOOP export ends `2026-11-10`, 6 days before the SQLite archive begins (`2026-11-16`), so it provides a **322-night personal distributional benchmark** rather than same-night epoch-aligned ground truth.

### Wearer's 322-Night WHOOP Personal Reference Distribution
| Metric | Mean Minutes | Mean % | Median % | SD % |
|---|---:|---:|---:|---:|
| **Deep (SWS)** | 100.7 min | **25.9%** of asleep | 25.4% | 7.2% |
| **REM** | 94.6 min | **22.9%** of asleep | 23.1% | 5.7% |
| **Light** | 211.5 min | **51.3%** of asleep | 51.5% | 8.1% |
| **Awake** | 63.2 min | **13.1%** of in-bed | 12.6% | 6.1% |
| **Asleep / In-Bed** | 406.8 / 470.2 min | — | — | — |

## 3. Corrected Swift-Parity 26-Night Same-Night Replay (`my_whoop_data_2026_12_12.zip`)

Following independent review, Python `stage_sleep_shadow` was aligned 1-to-1 with Swift `SleepStager.swift` (`preferRecord` deduplication, `strictRRContinuity`, 210 s RR/RSA windows, `observedMotionFraction` with `dynamicAccelG >= 0.12`, `motionQuiescent`, `robustHRReference`, `qualifiedRMSSD`, and sustained active `sleepState == 3` override requiring `>= 10` consecutive `>= 80%` state-3 epochs with active motion). Epoch-by-epoch parity is verified in both `tests/test_sleep_stage_v5_shadow.py` and `ios/StrapTests/SleepStagerV5ShadowTests.swift` on an identical 360-epoch fixture.

Using the fresh WHOOP export (`my_whoop_data_2026_12_12.zip`, `2026-10-24` through `2026-12-12`), **all 26 overlapping main nights** (`2026-11-17` through `2026-12-12`, 100% V18 coverage, 0 unmatched, 0 naps in window) were replayed on exact WHOOP sleep windows with a pre-reserved chronological **6-night held-out set (`2026-12-07`–`2026-12-12`)**. Note: WHOOP exports do not include timestamped epoch-level stages, so per-night stage-duration MAE, median AE, and systematic bias are reported rather than epoch-level kappa/F1. The earlier 322-night WHOOP export (`2025-09-21`–`2026-11-10`) is treated strictly as a historical benchmark, not ground truth.

### All 26 Matched Main Nights (Per-Night Stage Duration Error vs Same-Night WHOOP, minutes)

| Model | Deep MAE / MedAE / Bias | REM MAE / MedAE / Bias | Light MAE / MedAE / Bias | Awake MAE / MedAE / Bias | Deep Bouts | REM Bouts | Trans/hr |
|---|---:|---:|---:|---:|---:|---:|---:|
| **V1 (Production)** | 16.5 / 13.5 / -12.7 | 20.9 / 17.4 / +15.6 | 20.9 / 16.3 / +2.5 | 8.9 / 5.6 / -5.0 | 5.5 | 9.4 | 7.8 |
| **V4Q (Shadow)** | **15.4** / 10.5 / -11.9 | 21.1 / 16.7 / +16.9 | **18.9** / 16.3 / -6.6 | **8.6** / 6.8 / +2.1 | 6.0 | 11.5 | 9.6 |
| **V5 (Shadow)** | 15.9 / 10.5 / -12.0 | **19.2** / 18.2 / **-11.4** | **23.3** / 16.9 / **+20.1** | 9.7 / 8.0 / +3.6 | 5.8 | **7.7** | 9.1 |

### Held-Out 6 Main Nights (`2026-12-07`–`2026-12-12`, Reserved Before Evaluation)

| Model | Deep MAE / MedAE / Bias | REM MAE / MedAE / Bias | Light MAE / MedAE / Bias | Awake MAE / MedAE / Bias |
|---|---:|---:|---:|---:|
| **V1 (Production)** | 21.7 / 22.0 / -18.8 | 23.8 / 20.2 / +12.9 | **10.8** / 7.8 / +5.7 | **6.4** / 5.6 / +0.8 |
| **V4Q (Shadow)** | **20.8** / 21.2 / -19.4 | 20.5 / 18.0 / +13.2 | 17.1 / 17.4 / +0.1 | 7.4 / 8.0 / +6.6 |
| **V5 (Shadow)** | **20.8** / 21.2 / -19.4 | **18.8** / 13.0 / -15.2 | **26.8** / 25.4 / +26.8 | 10.2 / 10.5 / +8.2 |

### Key Conclusion: Keep V5 Shadow-Only (Do Not Promote)
- Once Swift-exact `strictRRContinuity` and sustained active `sleepState == 3` parity were restored, **V5 over-corrected REM** (flipping bias from `+16.9 min` to `-11.4 min` overall and `-15.2 min` on held-out) and **regressed Light MAE** (`18.9 -> 23.3 min` overall; `10.8 -> 26.8 min` on held-out) and Awake MAE (`6.4 -> 10.2 min` on held-out).
- **V5 therefore remains strictly shadow-only** and is **not** promoted to production. Production V1 remains untouched.

### Root-Cause Findings Across All Six Audit Axes

1. **Quiet-Awake Misclassification:**
   - Production **V1** clips `awake_cardiac = min(0, awake_cardiac)` whenever wrist motion is quiescent, suppressing quiet wakefulness to **6.9%** (nearly half the wearer's 13.1% WHOOP reference).
   - **V4_QG / V5** combine `quietWakeCorroboratedV4` (requiring simultaneous elevated night-relative or local HR and 5-min HR variability, protecting low-variability REM) with firmware `sleepState == 3` wake evidence. Disabling `sleepState == 3` drops Wake from `13.7%` back to `8.6%` (e.g., on `2026-12-06`, which had `92.5 min` of `sleepState == 3` and elevated RHR 77.4 bpm, Wake dropped from `128 m` to `50 m`), confirming both signals are necessary.
2. **REM vs Light Discrimination & REM Fragmentation:**
   - **V4_QG** added `+0.45 * z_autonomic_ratio` (`log(SDNN / RMSSD)`) on top of V1's full late-night synthetic REM clock bonus (`+0.60 * clock`) and permissive `Light -> REM` entry (`0.06`). On real nights, this inflated REM to **33.0%** (+10.1% over WHOOP, well above the 20–25% adult physiological norm in Walch et al. 2019 / Fonseca et al. 2017) and fragmented REM into **12.0 bouts/night** (`1.7` micro-slivers `< 3 min`), stealing 10% of the night from Light sleep (`41.2%`).
   - **V5 Shadow (`candidateV5`)** adds two clean, physiologically grounded switches—`lightToRemTransitionScale = 0.5` (`Light -> REM` `0.06 -> 0.03`, renormalized into `Light -> Light`) and `remClockPriorScale = 0.5` (`+0.60*clock -> +0.30*clock`, letting autonomic evidence lead instead of a synthetic clock ramp)—cutting REM over-calling from `33.0% -> 24.8%`, restoring Light from `41.2% -> 49.9%`, and cutting REM bouts from `12.0 -> 8.6` (`< 3 min` slivers halved from `1.7 -> 0.8`).
3. **Deep Sleep Fragmentation:**
   - V1's upper-bound percentile rank and missing-flatness penalty under-called Deep (`23.7%`). V4/V5's `missingFlatnessNeutral`, `midrankFlatnessRank`, and `-2/3 * autonomicRatioWeight` bring Deep to **25.4%–25.8%**. Adding gentle `deepToLightTransitionScale = 0.75` preserves consolidated SWS bouts (`5.6` bouts/night, `0.2` slivers `< 3 min`).
4. **Sleep Onset, Final Awakening & Naps:**
   - On short naps (`2026-11-28` 1.16h and `2026-12-03` 1.45h), `V4_QG` and `V5` eliminate spurious REM on the 70-minute nap (`2026-11-28`: V1 `6m` REM → V4Q/V5 `0m` REM) while preserving physiological Light/Deep nap structure.
   - `SleepStager.swift` already guards multi-run latency onset via `sessionSleepOnsetMinutes` (requiring an evidenced Wake-to-sleep transition before anchoring latency).
5. **Comparison with NOOP / OpenStrap & Peer-Reviewed Literature:**
   - NOOP `SleepStagerV2` / OpenStrap use the same 30 s cardiorespiratory HMM backbone (HR z-score, 5-min HR variance, 12-min HR flatness gate, RSA regularity, sticky Viterbi) that STRAP V1 implemented. Both share the known wrist-actigraphy limitation of under-detecting quiet wake and over-relying on late-night clock priors (Walch et al. 2019 *Sleep*; Fonseca et al. 2017 *Sleep*; Radha et al. 2019 *Sci Rep*). STRAP's V5 shadow candidate addresses both using quality-gated autonomic balance (`log(SDNN/RMSSD)`), corroborated quiet-wake gating, and consolidated ultradian transitions.

## 4. Shadow-Mode First Implementation & Promotion Gate

Per STRAP's evidence-first policy:
- **Production V1 (`SleepStager.stage(samples:period:)` / `whoop.sleep_stage.stage_sleep`) is unchanged**—preserving all historical sessions, manual sleep corrections, Algorithm Regression Guards, and Golden UI.
- **Shadow Candidate V5** is implemented with Swift/Python parity:
  - Swift: `SleepStager.V2Options.candidateV5` (registered in `V2Options.ablations` for `SleepStagerReplay` and `SleepStagingDiagnosticsExport`).
  - Python: `whoop.sleep_stage.SleepStageShadowOptions.candidate_v5()` and `stage_sleep_shadow(...)`.
- **Promotion Gate:** Promote `candidateV5` to production only after validating against `>= 5` same-night overlapping WHOOP (or PSG) sleep exports confirming improved per-night stage MAE and wake/REM F1 without regressing total asleep duration or sleep-onset accuracy.
