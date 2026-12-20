# Sleep Audit Revalidation (F-01, F-04, F-05, F-06, F-09) — 2026-12-18

Research-only quantitative validation against current `origin/main` (`01778024`).
All production sleep, recovery, strain, HRV, RHR, and respiration algorithms remain **frozen** and untouched.

## Summary of Revalidated Findings

| ID | Area | Verified Code Mechanism | Quantified Impact | Status |
|---|---|---|---|---|
| **F-01** | Sleep consistency (`whoop/sleep_analysis.py:49-79`) | `_minutes_of_day` uses UTC `(unix // 60) % 1440` with no per-night timezone provenance | Shift across UTC offsets drops consistency (`100% -> 50%` in 14-night synthetic shift) | Algorithm-level, research-only |
| **F-02** | Long-night detection ceiling | 24h ceiling verified in `detect_sleep` | 13h genuine night preserved (`minSleepMin` does not drop) | **Fixed on main** |
| **F-03** | HR confirmation rule | Strict dual-gate intentionally preserved | `min(active - HR_DROP_BPM, active * mult)` across HR 30..220 | **Locked by freeze** |
| **F-04** | Sleep efficiency proxy (`whoop/sleep_analysis.py:162-164`) | Uses `SleepPeriod.quiet_fraction`, ignoring `stage_sleep` wake minutes | Synthetic restless bout: `95.0%` reported vs `>10 min` wake | Algorithm-level, research-only |
| **F-05** | Composite sleep performance (`whoop/sleep_analysis.py:168-183`) | Unweighted mean of *available* components (`duration`, `efficiency`, optional `consistency`, optional `stress`) | Adding 3 nights of consistency history raises `performance_pct` on identical night without explicit weighting/provenance | Algorithm-level, research-only |
| **F-06** | Quiet fraction denominator (`whoop/health.py:1034,1250`) | `quiet_seconds / max(1, len(verified_indices))` divides by observed rows rather than elapsed `duration_s` | Synthetic 33% packet dropout (`detect_sleep`): `p.quiet_fraction = 1.000` vs elapsed `< 0.72` (`>0.25` inflation) | Algorithm-level, research-only |
| **F-09** | Sleep stage emissions (`whoop/sleep_stage.py:463-472`) | `_base_emissions` adds `BASE_LOG_PRIOR` per 30s epoch on top of `TRANSITION` Markov matrix & `_cycle_prior` | Verified in `_features` + `_base_emissions` (`emissions[0]["light"] - emissions[0]["awake"] == BASE_LOG_PRIOR["light"] - BASE_LOG_PRIOR["awake"]` on flat epoch) | Algorithm-level, research-only |

## Validation scope

The executable tests use synthetic fixtures for reproducibility. Retained-device diagnostics were used for a separate local spot check; archive identifiers and individual measurements are not included here.
