# Recovery Parity Lab — Per-Night Error Report

- Lab version: `2026.12.01-recovery-parity-r1`
- Mode: **read-only** (production HRV/RHR/RR/Recovery/steps unchanged)
- Nights: 3
- Nights with genuine WHOOP reference: 1
- Aligned nights scored: 1
- Coverage: 33.3%
- Accuracy established: True
- Error stats: MAE=20.900 RMSE=20.900 bias=+20.900

> Benchmarked 1 aligned nights (MAE 20.900, bias +20.900).

## Baseline window in force

`Baseline.from_daily` consumes **all** supplied days; the 28-day (`ROLLING_BASELINE_DAYS`) and 7-day horizons are shown for sensitivity only and are not applied by production.

- horizon=`all` days_used=14 ln_rmssd_mean=3.3386 score=81.9

## Per-night table

| date | prod | ref | err | hrv_c | rhr_c | sleep_c | rr_acc/raw | acf1 | 7d | 28d | all |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 2026-11-24 | 81.9 | 61.0 | 20.90 | 82.0 | 85.9 | 79.0 | n/a/n/a | n/a | 84.4 | 81.9 | 81.9 |
| SYNTH-rest-1 | 96.6 | n/a | n/a | 97.0 | 100.0 | 93.8 | n/a/n/a | n/a | 97.8 | 96.6 | 96.6 |
| SYNTH-strain-1 | 22.5 | n/a | n/a | 0.0 | 0.0 | 75.0 | n/a/n/a | n/a | 22.5 | 22.5 | 22.5 |

## Overnight HRV window candidates (patent-inspired, shadow)

## Recovery error attribution (genuine WHOOP reference only)

### 2026-11-24

- production=81.9 reference=61.0 total_error=20.90
- hrv_component=82.0 reference_hrv_component=82.2 contribution=-0.162
- rhr_component=85.9 reference_rhr_component=85.9 contribution=0.004
- dominant_driver=hrv

## Baseline-window investigation (unbounded vs 28d vs 7d)

- unbounded(production) matches `Baseline.from_daily`: True
- max |all-28d| lnRMSSD drift: 0.0000
- max |all-7d|  lnRMSSD drift: 0.0086

| night_idx | days | all_mean | 28d_mean | 7d_mean | all-28d | all-7d |
|---|---|---|---|---|---|---|
| 0 | 1 | 0.0000 | n/a | n/a | n/a | n/a |
| 1 | 2 | 3.3200 | 3.3200 | 3.3200 | 0.0000 | 0.0000 |
| 2 | 3 | 3.3167 | 3.3167 | 3.3167 | 0.0000 | 0.0000 |
| 3 | 4 | 3.3275 | 3.3275 | 3.3275 | 0.0000 | 0.0000 |
| 4 | 5 | 3.3280 | 3.3280 | 3.3280 | 0.0000 | 0.0000 |
| 5 | 6 | 3.3317 | 3.3317 | 3.3317 | 0.0000 | 0.0000 |
| 6 | 7 | 3.3300 | 3.3300 | 3.3300 | 0.0000 | 0.0000 |
| 7 | 8 | 3.3312 | 3.3312 | 3.3357 | 0.0000 | -0.0045 |
| 8 | 9 | 3.3344 | 3.3344 | 3.3386 | 0.0000 | -0.0041 |
| 9 | 10 | 3.3340 | 3.3340 | 3.3414 | 0.0000 | -0.0074 |
| 10 | 11 | 3.3355 | 3.3355 | 3.3400 | 0.0000 | -0.0045 |
| 11 | 12 | 3.3358 | 3.3358 | 3.3414 | 0.0000 | -0.0056 |
| 12 | 13 | 3.3377 | 3.3377 | 3.3429 | 0.0000 | -0.0052 |
| 13 | 14 | 3.3386 | 3.3386 | 3.3471 | 0.0000 | -0.0086 |

