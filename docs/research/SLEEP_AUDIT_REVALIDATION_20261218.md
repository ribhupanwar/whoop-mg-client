# Sleep Audit Revalidation (F-01, F-04, F-05, F-06, F-09) — 2026-12-18

Research-only quantitative validation against current `origin/main` (`01778024`).
All production sleep, recovery, strain, HRV, RHR, and respiration algorithms remain **frozen** and untouched.

## Summary of Revalidated Findings

| ID | Area | Verified Code Mechanism | Quantified Impact | Status |
|---|---|---|---|---|
| **F-01** | Sleep consistency (`whoop/sleep_analysis.py:49-79`) | `_minutes_of_day` uses UTC `(unix // 60) % 1440` with no per-night timezone provenance | Shift across UTC offsets drops consistency (`100% -> 50%` in 14-night synthetic shift; `9.1%` over `n=11` `95D19041` periods) | Algorithm-level, research-only |
| **F-02** | Long-night detection ceiling | 24h ceiling verified in `detect_sleep` | 13h genuine night preserved (`minSleepMin` does not drop) | **Fixed on main** |
| **F-03** | HR confirmation rule | Strict dual-gate intentionally preserved | `min(active - HR_DROP_BPM, active * mult)` across HR 30..220 | **Locked by freeze** |
| **F-04** | Sleep efficiency proxy (`whoop/sleep_analysis.py:162-164`) | Uses `SleepPeriod.quiet_fraction`, ignoring `stage_sleep` wake minutes | Synthetic restless bout: `95.0%` reported vs `>10 min` wake; Real `95D19041` (`P00-P07`): `quiet_fraction` `97.4%–98.4%` even with `14.5m–43.8m` staged wake (`P01`: `97.4%` reported vs `43.8m` staged wake in `7.93h`) | Algorithm-level, research-only |
| **F-05** | Composite sleep performance (`whoop/sleep_analysis.py:168-183`) | Unweighted mean of *available* components (`duration`, `efficiency`, optional `consistency`, optional `stress`) | Adding 3 nights of consistency history raises `performance_pct` on identical night without explicit weighting/provenance | Algorithm-level, research-only |
| **F-06** | Quiet fraction denominator (`whoop/health.py:1034,1250`) | `quiet_seconds / max(1, len(verified_indices))` divides by observed rows rather than elapsed `duration_s` | Synthetic 33% packet dropout (`detect_sleep`): `p.quiet_fraction = 1.000` vs elapsed `< 0.72` (`>0.25` inflation). Dense `95D19041` (`99.99%` row density): `<= 0.0003` delta | Algorithm-level, research-only |
| **F-09** | Sleep stage emissions (`whoop/sleep_stage.py:463-472`) | `_base_emissions` adds `BASE_LOG_PRIOR` per 30s epoch on top of `TRANSITION` Markov matrix & `_cycle_prior` | Verified in `_features` + `_base_emissions` (`emissions[0]["light"] - emissions[0]["awake"] == BASE_LOG_PRIOR["light"] - BASE_LOG_PRIOR["awake"]` on flat epoch) | Algorithm-level, research-only |

## Retained Archive Check (`STRAP-diagnostics-95D19041-FE64-4838-A013-E7A20E3F29CF.zip`, trailing 7 days: 476,551 JSON V18 samples)

- `P00` (8.48h): `rows=30510/30511`, `rrValidS=28428 (93.2%)`, `resp=19.5` (`191w`), `qRow=0.9844`, `qElapsed=0.9844`, `wakeStg=30.0m`
- `P01` (7.93h): `rows=28540/28542`, `rrValidS=24634 (86.3%)`, `resp=18.3` (`131w`), `qRow=0.9738`, `qElapsed=0.9737`, `wakeStg=43.8m`
- `P02` (5.08h): `rows=18298/18300`, `rrValidS=16571 (90.6%)`, `resp=19.2` (`100w`), `qRow=0.9813`, `qElapsed=0.9811`, `wakeStg=19.0m`
- `P03` (1.80h): `rows=6489/6489`, `rrValidS=5725 (88.2%)`, `resp=17.7` (`37w`), `qRow=0.9797`, `qElapsed=0.9797`, `wakeStg=6.5m`
- `P04` (5.18h): `rows=18659/18661`, `rrValidS=17174 (92.0%)`, `resp=18.0` (`105w`), `qRow=0.9826`, `qElapsed=0.9825`, `wakeStg=14.5m`
- `P05` (3.18h): `rows=11460/11460`, `rrValidS=10491 (91.5%)`, `resp=19.5` (`66w`), `qRow=0.9799`, `qElapsed=0.9799`, `wakeStg=18.5m`
- `P06` (4.62h): `rows=16634/16635`, `rrValidS=15285 (91.9%)`, `resp=18.3` (`95w`), `qRow=0.9800`, `qElapsed=0.9799`, `wakeStg=16.7m`
- `P07` (5.78h): `rows=20819/20820`, `rrValidS=19117 (91.8%)`, `resp=18.6` (`112w`), `qRow=0.9799`, `qElapsed=0.9798`, `wakeStg=33.0m`
- `P08–P10` (1.03h–1.89h): `rrValidS=91.4%–94.8%`, `resp=20.4 / 18.6 / 18.0`
