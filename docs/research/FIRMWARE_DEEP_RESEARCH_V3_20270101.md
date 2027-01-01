# STRAP Firmware Deep Research V3 — PDAF Formula Proof, Stress Migration & Activity Audit (`2027-01-01`)

**Base:** PR `#775` (`ceedee6615adf25865e3850198f38c568f649c78`)  
**Firmware Analyzed:** `maverick-50.41.1.0.bin` (`1,734,960 B`, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`).  
**Governance:** `docs/ALGORITHM_FREEZE.md` preserved. Zero personal raw rows, IDs, MACs, tokens, or proprietary weights committed. Active backup PRs `#764`–`#773` untouched. Zero changes to protected physiological scoring algorithms.

---

## P0 — `signalQualityLogVariance` (`inner[105..108]`): **Instruction-Exact Firmware Proof (Grade A)**

Disassembling `maverick-50.41.1.0.bin` (`capstone 5.0.7`) closes `inner[105..108]` completely:

| Step | File Offset (VA) | Instruction Evidence | Meaning |
|---|---|---|---|
| 1. PDAF predict | `0x670e4` (`0xb00e4`) | `s0 = [r0+4] + [r0+0x18]^2 * [r0+0x14]` | Textbook 1D linear Kalman prediction $P_{\text{pred}} = F^2 P + Q$ |
| 2. PDAF update | `0x63cd0` (`0xaccd0`) | `bl 0xb01c8` (`0x671c8`) | Updates `pdaf_filter.variance` at `[r6 + 0x14]` |
| 3. Safety checks | `0x63cd4..0x63d04` | `NaN` / `<= 0` logs `SIGPROC_HR_TRACKER: pdaf_filter.variance is NaN / non-positive` | Strictly positive variance required |
| 4. Natural log | `0x63d08..0x63d0c` | `vldr s0, [r6, #0x14]; bl 0xf4fb8` (`0xabfb8 → 0xac374`) | `newlib` `ef_log.c` (`ln(2)_hi = 0x3f317180` at `0xac570`, `1/3` at `0xac568`, `0x004afb20` at `0xac534`) → exact **`ln(x)`** |
| 5. Units proof | `0x63d56..0x63d84` | `vldr s0, [r6, #0x10]; bl 0xa8ad0` (`0x5fad0`: `s0 * 60.0f`) → `u8` | `pdaf_filter.state` is in **Hz**; therefore `pdaf_filter.variance` is in **$\text{Hz}^2$** |
| 6. Output buffer | `0x589d0..0x589ec` | `vldr s15, [0x1009a920+0xa44]` → `NaN` check (`SIGPROC: log_tracker_variance is NaN`) → `vstr s15, [r4, #0x21c]` | Copies `log_tracker_variance` to serializer struct `+0x21c` |
| 7. R18 wire write | `0x4f336..0x4f33a` | `ldr.w r3, [r5, #0x21c]; str.w r3, [r4, #0x71]` | `outer[113..116]` = **`inner[105..108]`** |

$$\text{signalQualityLogVariance} = \ln\!\left(\text{Var}_{\text{PDAF}}(f_{\text{HR}}\;[\text{Hz}])\right) \implies \sigma_{\text{HR}}\;[\text{bpm}] = 60 \cdot \exp\!\left(\frac{\text{signalQualityLogVariance}}{2}\right)$$

### Cross-Check on `50.44.1.0` Telemetry (`n = 125,830` contiguous tail; no binary equivalence assumed)
- **Update cadence:** Updated every second (`exact_unchanged_1s_pct = 0.20%`, median `|Δ| = 0.0338`, p95 `0.2781`, max `3.2088`).
- **Observed bounds:** `min = -5.287` (`σ_HR = 4.267 bpm`, `Var = 0.005057 Hz²`), `max = 0.0` (`σ_HR = 60.0 bpm`, `Var = 1.0 Hz²`).
- **Calibration vs empirical `RMSE(HR − RR_HR)` (`n = 92,966` in `[-5.5, -5.0)`):** predicted **`4.346 bpm`** vs observed **`4.727 bpm`** (**ratio `1.087×`**). In high-variance bins (`-5.0` to `-3.5`), empirical RMSE exceeds tracker 1-sigma by `2.35×–3.17×` (non-Gaussian multimodal harmonic jumps).
- **Additive Python/Swift parity added (non-gating):** `pdaf_hr_sigma_bpm` (`whoop/accuracy/quality.py`) and `DataQuality.pdafHRSigmaBPM` (`ios/Strap/Analysis/DataQuality.swift`).

---

## P0 — Sleep Termination (Expanded 38.7-Day Non-Circular Audit)

Scanning `38.70 d` of `primary-archive` downsampled to 1-min bins **without band `sleepState`**:
- Identified `79` brief awakenings (returned to `<= 0.12` motion in `post[15..75)`), `12` final wakes (`>= 0.25` motion in `post[15..75)`), and `5` prolonged-still ambiguous wakes (`0.12–0.25`).
- **Important Negative Finding (Honest Limitation):** Separating brief vs final wake *solely from the initial 15 minutes* after arousal is weak and unstable across halves (`train` `n=45`: `AUC = 0.4361–0.4774`; `holdout` `n=46`: `AUC = 0.6805–0.7659`; overall `n=91`: `hr_rise = 0.6160`, `rr_drop = 0.5469`, `sq_shift = 0.5316`, `combined_phys = 0.5897`).
- Combined with V2's 7 manual corrections (where 6/6 overnight wakes had `52.4%–86.3%` post-wake stillness yet clear `HR rise +4.15..+21.98 bpm`), **short-window physiological features are insufficient alone to declare final wake without longer lookahead or explicit End Sleep confirmation**.
- Audited `origin/main` `SleepSession.swift`: manual `isEdited` / `savedEdit` guards already block silent override (`lines 133, 171, 370, 406, 542, 567, 614, 640`). Preserved unchanged.

---

## P1 — Stress Reliability (`2,503` RR-Present HR-Only Fallbacks + Safe Metadata Classifier)

Audited all `953` `HR-only` minutes with `rrBeats >= 20` against raw `history_sample` rows in the exact same minute:
- **`923 / 953` (`96.9%`)** had **`motion > 0.10 g` inside the minute** (median `7 s`), causing `StressEngineV2.swift` to disqualify HRV even when raw beats existed.
- Even more telling: **`raw_rr_med = 29.0`** dropped to **`clean_rr_med = 15.0`** after the 20% successive-difference artifact filter (below `Hrv.minCleanBeats`).
- `23 / 953` (`2.4%`) failed purely on clean RR count `< 20`; `3` off-wrist; `3` other; `1` gap `> 15 s`.
- **Safe negative control:** `76 / 100` sampled `HRV` minutes *also* had `motion > 0.10 g` on some seconds while still retaining enough quiet rolling 5-min beats (`windowSeconds = 300`).
- **Safe versioned migration design (`whoop/accuracy/stress_provenance.py`):** Non-mutating classifier separates `legacy_ema_conflated_estimated` (`model_version == 1`, `estimated == True`, suffix `"; 3-min EMA smoothed"`, measured/historical source) from genuine provisional live rows and `hr_only_rr_present` vs `hr_only_no_rr`. Never mutates persisted rows or invents RR.

---

## P1 — Activity & Gym Intelligence (`346` HandStill + `281` Proxy + `mHealth` Benchmark)

### Taxonomy vs Sensor Gaps (Fixed Word-Boundary Classification)
- **`HandStillExercises.json` (`346` total):**
  - `lower_core_fixed_wrist`: `109` (`31.5%`) — sensor-limited (wrist fixed/quiet)
  - `mobility_stretch_yoga`: `105` (`30.4%`) — sensor-limited (low wrist motion)
  - `other_strength_accessory`: `86` (`24.9%`) — needs labeled wrist IMU validation
  - `isometric_static_hold`: `42` (`12.1%`) — sensor-limited (static hold)
  - `ergometer_cardio_carry`: `4` (`1.2%`: `BIKE_ERG`, `DB_SUITCASE_CARRY_`, `LATERALWALK_SLED`, `SINGLEPUSH_SLED`) — rhythm/HR distinguishable
- **`ProxyExercises.json` (`281` keys → `144` unique targets):** `92` (`32.7%`) same-movement equipment swaps; `189` (`67.3%`) cross-movement fallbacks; `58/281` keys in `ActivityClassifier` & `RepDetector`; `139/144` targets in `RepDetector`; **`0` overlap with `HandStillExercises.json`**.

### `mHealth` Leave-2-Subjects-Out Benchmark (`10` subjects, `6,624` windows, `50 Hz`)
| Activity / Metric | Accel-Only (`10f`) | + Gyro + Spectral (`21f`) | Δ |
|---|---:|---:|---:|
| Macro-F1 (all 12 classes) | `0.7318` | **`0.8194`** | **`+8.76 pp`** |
| `cycling_erg` (ergometer) | `0.9821` | **`1.0000`** | `+1.79 pp` |
| `arm_elevation_strength` | `0.9869` | **`0.9939`** | `+0.70 pp` |
| `knees_bending_squat` | `0.4767` | **`0.6282`** | **`+15.15 pp`** |
| `waist_bends_mobility` | `0.5427` | **`0.6066`** | `+6.39 pp` |
| `static` misclassified as active | **`0 / 1,789`** | **`0 / 1,789`** | exact |
| `standing_vs_sitting` (static posture) | `0.5471` | `0.5923` | sensor-limited |

*Key insight:* Wrist IMU cleanly separates **active vs static** (`100.0%`) and **ergometer cycling** (`100.0%`), but cannot reliably separate static postures (`standing vs sitting`, `F1 = 0.59`) — directly confirming why WHOOP routes `346` exercises into `HandStillExercises.json`.

---

## Remaining Genuine Blockers
1. `50.44.1.0` firmware binary remains absent locally (disassembly proven on `50.41.1.0`; `50.44.1.0` equivalence inferred only empirically via telemetry).
2. No independent multi-night wake/nap diary or PSG labels overlapping `primary-archive`.
3. `DSADS` (`19` activities) and `MM-Fit` / `uLift` full multi-dataset ablation deferred; `mHealth` already demonstrates the static-posture sensor limit.
4. Native macOS `xcodebuild`/`XCTest` runner unavailable on this Windows host.
