# Final Metric Utilization & Accuracy Replay Report

**Date:** 2026-12-12  
**Branch:** `feat/metric-utilization-accuracy-20261212` (branched from `origin/main` `7cc9d037`, independent of PR `#591`, PR `#571`, and Hydrogen's BLE branch)  
**Retained Dataset:** Read-only copy of `history.sqlite` (`1,654,004` `history_sample` rows, `7,183` `revision_evidence` rows, `366` `analysis_checkpoint` rows, `13,633` `stress_minute` rows, `197` `imu_second_summary` rows; 26 nights `2026-11-17` through `2026-12-12`).

---

## 1. SpO2 26-Night Historical Replay (`OxygenHighSignalEvidence` V2)

Replayed the exact production V2 recipe (`v18-byte74-low-motion-psnr-a-burst-median-v2`: `psnrA >= 35`, `dynamicAccelG <= 0.02 g`, `>= 5 s` continuous burst, median of burst medians) across all 26 retained nights (`2026-11-17`..`2026-12-12`):

- **Availability:** **26 / 26 nights (100%)** produced qualified V2 burst medians (`2–18` accepted bursts/night, `53–419` accepted seconds/night).
- **Range & Stability:** `92.0%–97.5%` (agreeing within `<= 1.3%` of V1 per-second mean on every night).
- **UI & Clinical Boundary:** Correctly surfaced in `HealthMonitor` as `.candidate` ("Band estimate") with `value = nil` (never promoted to a clinically verified vital without simultaneous resting pulse-oximeter validation).

| Night | ObsWin | AccWin | AccSec | V2 Median | V1 Mean | Saved Checkpoint SpO2 |
|---|---:|---:|---:|---:|---:|---:|
| `2026-11-17` | 22 | 8 | 194 | 93.0% | 93.4% | — (awake) |
| `2026-11-18` | 19 | 18 | 412 | 97.0% | 96.7% | 96.7% |
| `2026-11-19` | 21 | 15 | 419 | 95.0% | 94.8% | 94.8% |
| `2026-11-20` | 17 | 5 | 125 | 92.0% | 92.2% | 92.9% |
| `2026-11-21` | 18 | 6 | 127 | 94.5% | 94.3% | 93.4% |
| `2026-11-24` | 19 | 7 | 175 | 95.0% | 94.8% | 93.3% |
| `2026-11-25` | 22 | 2 | 53 | 92.5% | 92.3% | 93.3% |
| `2026-11-26` | 20 | 5 | 121 | 96.0% | 95.8% | 94.3% |
| `2026-11-27` | 11 | 7 | 182 | 92.0% | 92.4% | 92.4% |
| `2026-11-29` | 12 | 5 | 131 | 95.0% | 94.0% | 93.8% |
| `2026-12-03` | 17 | 3 | 72 | 94.0% | 94.2% | 95.7% |
| `2026-12-04` | 17 | 4 | 100 | 93.5% | 93.5% | 92.5% |
| `2026-12-05` | 18 | 3 | 59 | 97.5% | 97.3% | 94.7% |
| `2026-12-06` | 12 | 6 | 104 | 94.0% | 93.6% | 92.3% |
| `2026-12-07` | 23 | 6 | 137 | 93.0% | 92.7% | 91.6% |
| `2026-12-08` | 17 | 10 | 173 | 92.5% | 92.5% | 92.7% |
| `2026-12-09` | 18 | 8 | 178 | 94.0% | 93.3% | 93.5% |
| `2026-12-10` | 14 | 4 | 87 | 93.5% | 93.9% | 93.0% |
| `2026-12-11` | 19 | 11 | 258 | 94.0% | 93.9% | — |
| `2026-12-12` | 14 | 6 | 164 | 93.8% | 93.4% | — |

*(Nights `11-22, 11-23, 11-28, 11-30, 12-01, 12-02` also qualified at `94.0%, 94.0%, 93.0%, 95.0%, 93.5%, 96.0%` V2 median.)*

---

## 2. Production V26 Respiratory Evidence Verification (`optical_respiratory_burst`)

- **Observation in `history.sqlite`:** `optical_respiratory_burst` has **`0` rows** despite `6,789` V26 records in `revision_evidence` (`2026-12-09`..`2026-12-12`).
- **Exact Replay Diagnosis:** Running the exact `V26RespiratoryEvidence.ingest` logic across all `6,789` V26 rows yields:
  - Resets: `morph_not_1 = 2,511`, `motion_gt_0.02 = 499`, `subsec = 81`, `gap = 77`, `idx = 77`, `sat_or_len = 18`, `ch_state = 14`.
  - Attempted 40-second bursts: **`46`**.
  - Rejected by `peak_missing` (edge bin `7.5`/`24.0` rpm or concentration `< 0.30`): **`41`**.
  - Rejected by `peak_bin_mismatch` (RIIV peak bin != RIAV peak bin): **`5`**.
  - **Accepted: `0 / 46`.**
- **Decision:** Do **NOT** weaken `V26RespiratoryEvidence` thresholds or promote V26 as a production respiratory fallback yet — on the 46 bursts, RIIV and RIAV peaks frequently disagree by `4.5–7.5 rpm` or lock onto `7.5 rpm` vasomotor/Mayer-wave drift.

---

## 3. V18 RSA Consensus Diagnosis & Verified Production Improvement (Before/After)

### Root Cause
On the 19 exact saved sleep windows in `history.sqlite`, V18 RSA (`Respiration.estimate` / `resp_rate_from_rr`) previously published on only **7 / 19 nights (36.8%)** because `agreeing * 2 >= attemptedWindows` requires `>= 50%` of ALL attempted 5-minute windows across the entire night — rejecting long sleeps where REM/light/movement windows drop below spectral prominence even when `18–37` spectral windows agree tightly (`>= 40%` of attempted, `>= 50%` of active) AND independent time-domain peak-train corroboration agrees within `<= 0.6 rpm`.

### Verified Change (`Respiration.swift` + `whoop/health.py`)
Keep all existing quality gates (beat coverage `0.80–1.05`, spectral prominence, `rateAgreementRPM = 2.0`) completely intact. Accept corroborated multi-window consensus when:
- `corroborated` (`|median(timeDomain) - median(spectral)| <= 2.0 rpm`), AND
- `agreeing >= 15`, AND
- `agreeing * 5 >= attemptedWindows * 2` (`>= 40%` of attempted windows), AND
- `agreeing * 2 >= activeRates.count` (`>= 50%` of active spectral windows).

### Exact 19-Night Before/After Replay Results

| Night | Dur (h) | AttW | SpcW | AgrW | Agr% | SpcMed | TimMed | **Before** | **After** |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `2026-11-17` | 7.9 | 77 | 37 | 23 | 30% | 20.7 | 18.6 | `None` | `None` (rejected <40%) |
| `2026-11-18` | 6.7 | 51 | 34 | 30 | 59% | 20.1 | 19.8 | `20.1` | `20.1` |
| `2026-11-19` | 8.6 | 85 | 38 | 35 | 41% | 19.2 | 18.9 | `None` | **`19.2`** (+recovered) |
| `2026-11-20` | 6.8 | 47 | 36 | 22 | 47% | 19.8 | 19.7 | `None` | **`19.8`** (+recovered) |
| `2026-11-21` | 6.6 | 64 | 42 | 28 | 44% | 19.2 | 19.3 | `None` | **`19.2`** (+recovered) |
| `2026-11-24` | 6.9 | 64 | 41 | 27 | 42% | 19.2 | 19.7 | `None` | **`19.2`** (+recovered) |
| `2026-11-25` | 8.2 | 69 | 43 | 39 | 57% | 19.5 | 19.3 | `19.5` | `19.5` |
| `2026-11-26` | 7.5 | 69 | 44 | 25 | 36% | 20.7 | 19.8 | `None` | `None` (rejected <40%) |
| `2026-11-27` | 3.6 | 33 | 12 | 10 | 30% | 23.4 | 13.5 | `None` | `None` (discordant 9.9 rpm) |
| `2026-11-28` | 1.2 | 3 | 3 | 2 | 67% | 10.2 | 19.8 | `10.2` | `10.2` (unchanged) |
| `2026-11-29` | 3.8 | 42 | 21 | 19 | 45% | 20.7 | 20.5 | `None` | **`20.7`** (+recovered) |
| `2026-12-03` | 7.6 | 41 | 28 | 21 | 51% | 20.9 | 20.7 | `20.9` | `20.9` |
| `2026-12-04` | 7.1 | 42 | 31 | 22 | 52% | 19.8 | 20.1 | `19.8` | `19.8` |
| `2026-12-05` | 6.0 | 48 | 24 | 19 | 40% | 21.0 | 20.5 | `None` | `None` (39.6% <40%) |
| `2026-12-06` | 6.5 | 53 | 18 | 13 | 25% | 22.1 | 14.8 | `None` | `None` (discordant 7.3 rpm) |
| `2026-12-07` | 8.5 | 87 | 43 | 37 | 43% | 20.4 | 19.8 | `None` | **`20.4`** (+recovered) |
| `2026-12-08` | 8.0 | 43 | 24 | 18 | 42% | 19.5 | 19.5 | `None` | **`19.5`** (+recovered) |
| `2026-12-09` | 7.1 | 52 | 37 | 31 | 60% | 19.5 | 19.4 | `19.5` | `19.5` |
| `2026-12-10` | 5.3 | 49 | 31 | 28 | 57% | 18.6 | 18.7 | `18.6` | `18.6` |

- **Result:** Nightly respiratory rate publication increased from **7 / 19 (36.8%) -> 14 / 19 (73.7%)** (+7 consistent nights in `19.2–20.7 rpm`, all corroborated within `<= 0.6 rpm` by time-domain peak trains), with **0** discordant nights admitted (`11-27` and `12-06` remain rejected).

---

## 4. Audit of Stress, Strain, HRV, RHR, Skin Temperature, Sleep Staging & VO2max

- **HRV & RHR:** `17 / 17` saved sleep nights populated (`HRV 24–65 ms`, `RHR 57–85 bpm`); existing `HRVWindowEvidence` + `RRDurationCoverage` gates are functioning cleanly.
- **Skin Temperature:** `17 / 17` saved sleep nights populated (`32.91–34.47 °C`); `tempAux1C`/`tempAux2C` remain persisted in DB for future differential ambient compensation once calibrated.
- **Stress & Strain:** `13,633` `stress_minute` rows persisted; Strain populated across active days (`0.0–8.5`). No missing V18 inputs.
- **Sleep Staging (REM / Deep / Light / Awake):** `imu_second_summary` has only `197` rows (`2026-12-09..11`, live workout/research captures only — V21 IMU is not emitted during routine overnight sleep). V18 `dynamicAccelG` + `gravityX/Y/Z` + `rrIntervalsMS` + `heartRate` remain the authoritative overnight staging inputs.
- **GPS + HR VO2max:** Peer-reviewed ACSM + Heart Rate Reserve running VO2max (`Hrv.runningVO2Estimate`, `0.2 * speed_m_per_min + 0.9 * speed_m_per_min * grade + 3.5`, `HRR 0.65..0.90`, `>= 6 min`), 30-day median trend (`Hrv.runningVO2Trend`), Uth 2004 passive (`Hrv.vo2Max`), and `VO2MaxPatentResearch` mode selector are **already implemented** in `Hrv.swift` / `VO2MaxPatentResearch.swift`, but have **0 production callers** wiring `GPSRunHistory` runs into `HealthspanProfile`. Wiring `GPSRunHistory` -> `Hrv.runningVO2Estimate` -> `Hrv.runningVO2Trend` is the cleanest next independent feature PR once GPS run fixtures are validated.
