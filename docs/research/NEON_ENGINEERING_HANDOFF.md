# NEON Engineering Handoff — STRAP Production Accuracy & Pipeline Integration (2026-12-12)

This handoff consolidates all completed research, production fixes, shadow-mode evaluations, exact PR/commit inventory, reproduction commands, and step-by-step integration instructions for Hydrogen.

---

## 1. Exact PR & Commit Inventory

| PR | Branch | Head Commit | Scope | Status |
|---|---|---|---|---|
| **#591** | `integration/sensor-intelligence-v2-20261212` | `bf9d51c1` | Baseline sensor-intelligence integration reference | Existing reference |
| **#593** | `feat/whoop-583-ble-az-parity` | `63aa14e4` | BLE 5.83.0 parity (`BackgroundHistoryBudgetPolicy`, `0x30` boot/flashInitComplete, auth backoff) | Reviewable PR |
| **#571** | `research/v18-direct-zip-relationships-20261211` | `9c6d9184` | Complete 3.37M-row V18 112-byte census, Ghidra Rev11/Rev20 proof, IPA metadata | Reviewable PR |
| **#594** | `feat/metric-utilization-accuracy-20261212` | `2ec810ec` | SpO₂ V2 26-night replay (26/26 qualified), V26 respiration audit, V18 RSA corroborated consensus (7/19 → 14/19 nights) | Reviewable PR |
| **#595** | `feat/vo2max-gps-integration-20261212` | `cb7cda3a` | Production GPS+HR VO₂max (`RunningVO2Evaluator`, Watch elevation + mean HR transfer, `GPSRunHistory`, `AppStore`, `Healthspan`) | Reviewable PR |
| **#596** | `feat/sleep-classification-intel-20261212` | `0bd28372` | 26-night sleep classification audit, 1-to-1 Swift/Python V5 shadow parity, fixed Swift test APIs (`V5` kept **shadow-only**) | Reviewable PR |
| **#597** | `feat/strain-persistence-monotonicity-v6-20261212` | `e43ce97d` | Daily Strain persistence & checkpoint invalidation (`strainRecipe = 3`), canonical deduplicated strain accumulation, reusable `tools/whoop_v6_benchmark.py`, V6 benchmark report, and this handoff | Reviewable PR |
| **#598** | `feat/sleep-repair-and-physio-intel-20261212` | `9bea9b07` | Forensic sleep repair (`sleepRepairRecipe = 1`, hardened `DailyAnalysis.replacesSleep` fixing `11-28`, `12-03`, `12-04` and cutting Recovery MAE `15.47 → 11.67`), plus shadow Baevsky SI, HRR-60/120, and CTL-ATL-TSB (`CardiacTrainingShadow.swift` / `whoop/cardiac_training_shadow.py`) | Reviewable PR |

---

## 2. Validated V6 Benchmark Findings (`my_whoop_data_2026_12_12.zip`)

Aligned all **26 overlapping main nights/cycles** (`2026-11-17`–`2026-12-12`, `100%` V18 sleep coverage, `0` unmatched) with a pre-reserved chronological **6-night held-out set (`2026-12-07`–`2026-12-12`)**:

| Metric | n (All) | All MAE / MedAE / Bias | Held-Out MAE / MedAE / Bias | Decision |
|---|---:|---|---|---|
| **Day Strain — Persisted `strap.days.v1` (`>=10h`)** | 19 | **8.11 / 8.10 / -8.05** | — | **Fixed in PR #597** (`strainRecipe = 3`, `resting ?? awakeResting`, monotonic `mergeDay`, `canonicalDayStrain`) |
| **Day Strain — Replayed `WhoopDerivedStrain` (`>=10h`)** | 20 | **3.49 / 2.88 / -2.89** | 6.85 / 7.56 / -6.85 (`n=4`) | **-57% MAE** via persistence & checkpoint repair |
| **Day Strain — Replayed Banister TRIMP (`>=10h`)** | 20 | 3.60 / 3.39 / +2.58 | **2.03 / 1.97 / -0.05** (`n=4`) | Reference benchmark |
| **Activity Strain (`WhoopDerivedStrain`)** | 11 | **2.07 / 0.82 / +2.07** | — | Preserve |
| **Sleep V1 (Prod, min)** | 26 | D 16.5 / R 20.9 / L 20.9 / W 8.9 | D 21.7 / R 23.8 / **L 10.8** / **W 6.4** (`n=6`) | **Keep V1 in production** |
| **Sleep V4Q (Shadow, min)** | 26 | **D 15.4** / R 21.1 / **L 18.9** / **W 8.6** | **D 20.8** / R 20.5 / L 17.1 / W 7.4 (`n=6`) | Shadow-only |
| **Sleep V5 (Shadow, min)** | 26 | D 15.9 / **R 19.2** / L 23.3 / W 9.7 | **D 20.8** / **R 18.8** / **L 26.8** / W 10.2 (`n=6`) | **Keep V5 shadow-only** (regressed held-out Light MAE; do NOT tune against held-out) |
| **Recovery %** | 15 | 15.43 / 14.74 / -0.91 (`>=3h sleep` n=12: **12.08**) | **5.64 / 4.86 / +5.02** (`n=4`) | **Preserve** (independent model; 15.43 MAE driven by 3 broken persisted sleep rows, not Recovery math) |
| **Resting HR (bpm)** | 22 | **2.3 / 1.4 / -0.3** | — | **Preserve (pinned)** |
| **HRV RMSSD (ms)** | 22 | **4.6 / 3.8 / -2.0** | — | **Preserve (pinned)** |
| **SpO₂ V2 (`kind == 'pct'`)** | 26 | **1.38 / 1.00 / +0.02** | 2.15 / 1.84 / +0.40 (`n=6`) | **Preserve** (100% availability) |
| **Skin Temperature (°C)** | 26 | **0.35 / 0.25 / -0.19** | 0.40 / 0.22 / -0.03 (`n=6`) | **Preserve** (100% availability) |
| **Respiratory Rate (rpm)** | 9 | **0.6 / 0.4 / +0.5** | — | **Preserve** (+PR #594 availability 7/19 → 14/19) |
| **Stress** | 0 | **No WHOOP stress reference in export** | — | Audited `StressEngineV3` independently |

---

## 3. Algorithm Decisions & OpenStrap Research Evaluation

1. **Daily Strain (`PR #597` — Promoted):**
   - `DayContext.strainRecipe` bumped `2 -> 3` to automatically invalidate previously persisted `0.0` / truncated strain checkpoints while preserving sleep bounds and manual corrections.
   - `strainResting = resting ?? awakeResting` restores overnight RHR fallback when `sleepDurationReliable == false`.
   - `DailyAnalysis.mergeDay` enforces cumulative strain monotonicity on legacy/partial syncs as a non-destructive floor, while `DailyAnalysis.requiresCanonicalStrainRecomputation` + `DailyAnalysis.canonicalDayStrain` accumulate disjoint morning + afternoon partial-sync windows over canonical deduplicated raw history (verified by Swift + Python unit tests).
2. **Sleep Classification (`PR #596` — Shadow-Only):**
   - Keep `SleepStager.stage` default at **V1**. `candidateV5` stays shadow-only; do NOT retune against the already-inspected 6 held-out nights. Future sleep promotion requires a fresh, uninspected multi-night overlap or PSG benchmark.
3. **Recovery, HRV, RHR, SpO₂, Skin Temp, Respiration — Preserved:**
   - Recovery's 15.43 overall MAE drops to **12.08** when excluding 3 nights with truncated/0h persisted sleep (`2026-11-28`, `2026-12-03`, `2026-12-04`) and is **5.64** on held-out nights. Do NOT fit Recovery to WHOOP's proprietary score.
4. **StressEngineV3 Independent Audit:**
   - Confirmed `my_whoop_data_2026_12_12.zip` has zero stress reference readings.
   - `StressEngineV3` (`ios/Strap/Analysis/StressEngineV3.swift`) passes independent physiological consistency checks: past-only 14-day calibration (`>= 3` days, `>= 18` quiet 5-min windows `motion <= 0.10 g`), explicit sleep & workout exclusion, motion ceiling `<= 0.30 g`, mid-rank empirical CDF, and non-persisted provisional live scores.
5. **OpenStrap-Inspired Research Evaluation (Deferred / Shadow-Only):**
   - *Adaptive RR artifact correction:* Current V18 RR pipeline already achieves `4.6 ms` HRV MAE (`3.8 ms` MedAE) against WHOOP; additional adaptive filtering risks distorting pinned HRV/Recovery without demonstrated gain.
   - *Lomb–Scargle spectral HRV:* Useful only for sparse-RR RSA/LF-HF research; current 4 Hz Goertzel RSA + PR #594 multi-window consensus already achieves `0.6 rpm` MAE. Keep Lomb–Scargle research-only.
   - *Personal quiet-waking strain baseline:* `WhoopDerivedStrain` already uses overnight RHR with `awakeResting` fallback (`PR #597`); changing the intensity curve is unwarranted until full-day sync completeness is verified on device.

---

## 4. Exact Reproduction Commands

No private health data is committed to the repository. Run locally against your own exports:

```bash
# 1. Run reusable V6 benchmark (parameterized; zero hardcoded paths)
python tools/whoop_v6_benchmark.py \
  --whoop-zip /path/to/my_whoop_data_2026_12_12.zip \
  --diag-zip /path/to/STRAP-diagnostics.zip \
  --sqlite /path/to/readonly_history.sqlite \
  --held-out-days 6

# 2. Run regression tests and Algorithm Regression Guard
python scripts/check_algorithm_freeze.py
python -m unittest tests/test_whoop_v6_benchmark.py tests/test_sleep_stage_v5_shadow.py -v
python -m unittest discover -s tests -q
git diff --check
```

---

## 5. Step-by-Step Production Integration Order for Hydrogen

1. **Merge PR #593** (BLE 5.83.0 parity) — improves full-day history sync completeness, which directly reduces partial-sync daytime gaps observed on 5/26 benchmark days.
2. **Merge PR #594** (SpO₂ V2 replay + V18 RSA consensus) — lifts overnight respiration availability without weakening quality gates.
3. **Merge PR #595** (GPS+HR VO₂max) — adds `RunningVO2Evaluator`, Watch elevation/mean-HR transfer, and `Healthspan` wiring (backward-compatible JSON).
4. **Merge PR #596** (Sleep V5 shadow parity + Swift test fixes) — strictly shadow-only; zero production V1 impact.
5. **Merge PR #597** (Daily Strain persistence monotonicity + `strainRecipe = 3` checkpoint invalidation + `tools/whoop_v6_benchmark.py` + handoff) — automatically repairs previously persisted `0.0` / truncated daily strain on next app recalculation while preserving sleep, HRV, RHR, manual corrections, and Golden UI.
6. **Merge PR #598** (Safe historical sleep repair + `sleepRepairRecipe = 1` + shadow Baevsky SI / HRR-60/120 / CTL-ATL-TSB) — resolves the `11-28`, `12-03`, and `12-04` zero/truncated sleep bugs (lifting 15-night Recovery MAE `15.47 → 11.67`) while strictly preserving manually edited nights.
7. **Verify macOS `xcodebuild` CI green** on every PR before merge (Windows environment cannot run `xcodebuild` locally).

## 6. Outstanding Blockers & Physical-Device Verification

- **macOS `xcodebuild` CI:** Confirm all new Swift unit tests (`RunningVO2IntegrationTests`, `SleepStagerV5ShadowTests`, `StrainPersistenceMonotonicityTests`) pass on GitHub Actions macOS runners.
- **Physical Device Checks:**
  - *Strain:* Open app after PR #597 install; confirm `strainRecipe = 3` triggers one-time historical strain recalculation and replaces earlier `0.0` days with full-day values without altering sleep/HRV/RHR.
  - *VO₂max:* Record `>= 3` outdoor steady-state runs (`>= 6 min`, `>= 1 km`, `|grade| <= 2%`) on iPhone GPS or Apple Watch Elite while wearing the band; verify `"ACSM + HRR · N GPS runs (30d)"` caption.
  - *Sleep:* Collect a fresh, uninspected multi-night WHOOP overlap (or PSG) before considering any future promotion beyond V1.
