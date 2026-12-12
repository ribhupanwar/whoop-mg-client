# STRAP — WHOOP Reference Accuracy Benchmark V6 (2026-12-12)

## 1. Phase 1 — Exact Data Alignment (`my_whoop_data_2026_12_12.zip`)

Aligned the fresh same-user WHOOP export (`my_whoop_data_2026_12_12.zip`, covering `2026-10-24` through `2026-12-12`, timezone `UTC+05:30`) against STRAP's retained diagnostic archive (`STRAP-diagnostics-6A13A522-505D-4CE3-A315-18B4A51DCFCB.zip`, `history.sqlite` `1,654,004` V18 1 Hz samples from `2026-11-16 17:09:57 UTC` through `2026-12-12 05:54:22 UTC` + `persisted-records.plist`).

- **WHOOP Export Inventory:**
  - `physiological_cycles.csv`: `49` cycles (`2026-10-24`–`2026-12-12`)
  - `sleeps.csv`: `47` sleeps (`2026-10-24`–`2026-12-12`); **no timestamped epoch-level stages** (per-night stage totals only)
  - `workouts.csv`: `59` workouts (`2026-10-25`–`2026-12-12`; `11` overlap SQLite with `>= 2 min` V18 HR)
  - `journal_entries.csv`: `188` entries
  - **Stress reference readings:** **Absent** (zero stress columns in any CSV)
- **Exact Overlap & Pre-Reserved Held-Out Split:**
  - **Matched overlapping main sleeps (`>= 50%` V18 coverage):** **26 / 26** (`2026-11-17`–`2026-12-12`, 100% V18 coverage on all 26 nights; `0` unmatched; `0` naps in overlap window).
  - **Pre-reserved chronological held-out set (`n = 6`):** `2026-12-07`, `2026-12-08`, `2026-12-09`, `2026-12-10`, `2026-12-11`, `2026-12-12`.
  - **Well-covered daytime cycles (`>= 10h` awake V18 synced):** **20 / 26** (`16` dev + `4` held-out: `2026-12-08`–`2026-12-11`); 5 days (`2026-11-22`, `2026-11-23`, `2026-11-29`, `2026-12-06`, `2026-12-07`) had partial daytime sync (`1.3h–7.2h` awake).

---

## 2. Master Metric Benchmark Summary (STRAP − WHOOP)

| Phase / Metric | n (All) | All MAE | All MedAE | All Bias | n (Held-Out) | HO MAE | HO MedAE | HO Bias | Decision |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| **P2: Sleep Deep (V1 Prod, min)** | 26 | 16.5 | 13.5 | -12.7 | 6 | 21.7 | 22.0 | -18.8 | Keep V1 prod |
| **P2: Sleep Deep (V4Q Shadow, min)** | 26 | **15.4** | 10.5 | -11.9 | 6 | **20.8** | 21.2 | -19.4 | Shadow only |
| **P2: Sleep Deep (V5 Shadow, min)** | 26 | 15.9 | 10.5 | -12.0 | 6 | **20.8** | 21.2 | -19.4 | Shadow only (PR #596) |
| **P2: Sleep REM (V1 Prod, min)** | 26 | 20.9 | 17.4 | +15.6 | 6 | 23.8 | 20.2 | +12.9 | Keep V1 prod |
| **P2: Sleep REM (V4Q Shadow, min)** | 26 | 21.1 | 16.7 | +16.9 | 6 | 20.5 | 18.0 | +13.2 | Shadow only |
| **P2: Sleep REM (V5 Shadow, min)** | 26 | **19.2** | 18.2 | -11.4 | 6 | **18.8** | 13.0 | -15.2 | Shadow only (over-corrects Light) |
| **P2: Sleep Light (V1 Prod, min)** | 26 | 20.9 | 16.3 | +2.5 | 6 | **10.8** | 7.8 | +5.7 | Keep V1 prod |
| **P2: Sleep Light (V4Q Shadow, min)** | 26 | **18.9** | 16.3 | -6.6 | 6 | 17.1 | 17.4 | +0.1 | Shadow only |
| **P2: Sleep Light (V5 Shadow, min)** | 26 | 23.3 | 16.9 | +20.1 | 6 | 26.8 | 25.4 | +26.8 | **Do NOT promote V5** |
| **P2: Sleep Awake (V1 Prod, min)** | 26 | 8.9 | 5.6 | -5.0 | 6 | **6.4** | 5.6 | +0.8 | Keep V1 prod |
| **P2: Sleep Awake (V4Q Shadow, min)** | 26 | **8.6** | 6.8 | +2.1 | 6 | 7.4 | 8.0 | +6.6 | Shadow only |
| **P2: Sleep Awake (V5 Shadow, min)** | 26 | 9.7 | 8.0 | +3.6 | 6 | 10.2 | 10.5 | +8.2 | Shadow only |
| **P3: Recovery % (STRAP baseline)** | 15 | 15.43 | 14.74 | -0.91 | 4 | **5.64** | **4.86** | +5.02 | Preserve (independent) |
| **P4: Resting HR (bpm)** | 22 | **2.3** | **1.4** | -0.3 | — | — | — | — | Preserve (pinned) |
| **P4: HRV RMSSD (ms)** | 22 | **4.6** | **3.8** | -2.0 | — | — | — | — | Preserve (pinned) |
| **P5: Day Strain (Persisted `strap.days.v1`, `>=10h`)** | 19 | **8.11** | **8.10** | **-8.05** | 3 | — | — | — | **BUG FOUND & FIXED** |
| **P5: Day Strain (Replayed `WhoopDerivedStrain`, `>=10h`)** | 20 | **3.49** | **2.88** | -2.89 | 4 | 6.85 | 7.56 | -6.85 | **Fixed via persistence + RHR fallback** |
| **P5: Day Strain (Replayed Banister TRIMP, `>=10h`)** | 20 | 3.60 | 3.39 | +2.58 | 4 | **2.03** | **1.97** | -0.05 | Documented reference |
| **P5: Activity Strain (`WhoopDerivedStrain`)** | 11 | **2.07** | **0.82** | +2.07 | — | — | — | — | Preserve |
| **P6: Stress** | 0 | — | — | — | 0 | — | — | — | **No WHOOP stress reference** |
| **P7: SpO₂ V2 (`kind == 'pct'`)** | 26 | **1.38** | **1.00** | **+0.02** | 6 | 2.15 | 1.84 | +0.40 | Preserve (100% avail) |
| **P7: Skin Temperature (°C)** | 26 | **0.35** | **0.25** | -0.19 | 6 | 0.40 | 0.22 | -0.03 | Preserve (100% avail) |
| **P7: Respiratory Rate (rpm, persisted)** | 9 | **0.6** | **0.4** | +0.5 | — | — | — | — | Preserve (+PR #594 availability) |

---

## 3. Phase 5 — Production Day Strain Bug Root Cause & Fix

Persisted `strap.days.v1` Day Strain showed `MAE = 8.11, Bias = -8.05` (reporting `0.0` on **6 full days** with `10.5–14.5 h` of awake HR in `history.sqlite`), whereas replaying the **exact same `WhoopDerivedStrain` formula** over the same `history.sqlite` data cut MAE by **57%** (`8.11 -> 3.49`).

Two concrete production bugs in `ios/Strap/Analysis/CaptureAnalysis.swift` caused this:
1. **Unnecessary overnight RHR drop (`CaptureAnalysis.swift:570`):** `let strainResting = (sleepReliable ? resting : nil) ?? awakeResting` discarded a verified overnight `resting` HR whenever `sleepReliable == false` (even though `zoneResting = resting ?? awakeResting` on line 576 already kept it). When a day lacked a 5-minute completely quiet awake window, `strain` dropped to `nil`/`0.0`.
   - **Fix:** `let strainResting = resting ?? awakeResting` (matching `zoneResting`).
2. **Non-monotonic `DailyAnalysis.mergeDay` on legacy/partial syncs (`CaptureAnalysis.swift:703-722`):** When `previous.zoneCoverageStartUnix == nil` (legacy row), `freshPreservesDaytimeCoverage` returned `true`, allowing a short partial sync or midnight rollover tail (`0.0`–`1.0` strain) to overwrite a full day's cumulative strain downward. Even when `freshPreservesDaytimeCoverage == false`, a higher fresh strain was ignored if `previous.strain` was lower.
   - **Fix:** Preserve cumulative strain monotonicity: when `previous` has no known coverage window or `fresh` does not provably cover a superset of `previous`'s daytime span, keep `max(previous, fresh)` rather than letting a truncated sync erase accumulated daily strain.

## 4. Phase 6 — Stress Intelligence Audit

- **WHOOP Reference Availability:** `my_whoop_data_2026_12_12.zip` contains **zero** stress columns across all four exported CSVs. No WHOOP stress parity is claimed.
- **`StressEngineV3` Independent Consistency Audit (`ios/Strap/Analysis/StressEngineV3.swift`):**
  - Requires `>= 3` calibration days and `>= 18` quiet 5-minute windows (`motion <= 0.10 g`, excluding both sleep and workouts) from a past-only 14-day window (no future leakage).
  - Enforces motion ceiling `<= 0.30 g`, mid-rank empirical CDF (no artificial extremes from ties), adaptive HR/HRV weighting, and marks provisional live scores as low-confidence and non-persisted.

## 5. Coordination & Safety

- PR #596 (`0bd28372`) carries the Swift/Python V5 shadow parity fix and keeps V5 strictly shadow-only.
- PR #594 (SpO₂ / V18 RSA respiration), PR #595 (GPS+HR VO₂max), PR #593 (BLE), and PR #591 remain untouched.
- Golden UI, raw SQLite archive integrity, manual sleep corrections, and pinned HRV/RHR/Recovery algorithms are preserved.
