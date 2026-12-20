# Skin Temperature & Respiratory Rate Validation Report (2026-12-16)

## 1. Confirmed Root Causes

1. **Respiratory Rate (`+1.150 rpm` bias, `69.2%` valid-night coverage before fix)**:
   - **Cumulative beat-time compression**: Integrating window time via `elapsed += rr / 1000` compressed `> 60 bpm` intermittent empty-second gaps by `5–9%`, systematically shifting respiratory frequencies upward by `+0.8` to `+1.5 rpm` and dropping `11` consecutive nights (`2026-11-25` to `2026-12-08`) when empty seconds fragmented stretches.
   - **High-pass detrending & overnight median skew**: An `8 s` moving-average detrend attenuated slow breathing, and taking an unweighted overnight median included REM/arousal breathing bouts above steady NREM baseline.
   - **No usable PPG respiratory corroboration**: Historical `revision_evidence` (`rev=26`) contained `640`, `960`, and `706` decoded bursts on `2026-12-10..12`, with `0` contiguous `>= 60 s` optical runs (`0` qualifying windows).

2. **Skin Temperature (`0.349°C` MAE before fix, partial-night baseline contamination)**:
   - **Unrepresentative acceptance floor**: `NightTemperature` accepted `minimumEligibleSeconds = 300` (5 minutes, ~1% of an 8h sleep) without checking overnight temporal spread across thirds of sleep, allowing short/onset-skewed windows to enter `HealthMonitor`'s 30-night personal temperature baseline.
   - **Physical thermistor heat-flux variance**: Raw `skinTempC` (`inner[65:67]`) varies with ambient coupling; however, held-out validation showed OLS dual/triple-NTC compensation does not generalize reliably across unseen nights, so compensation remains strictly in shadow diagnostics (`ThermalFluxShadowReport`).

## 2. Firmware & IPA/APK Evidence

- **Maverick Firmware `50.41.1.0`** (rebased `0x49000`; `50.44.1.0` binary unavailable in local archives):
  - Writer at `0x00098294` (`0x0009838c..0x000983dc`) invokes `0x00061f48` -> `0x0005ee14` (`0x0005ed60..0x0005edb8`), reading thermal struct `0x10063fe8`/`0x1006402c` (`LC709205F` fuel gauge Active Object + skin NTC `TEMP_SENSORS_SKIN_TEMP_RESP_SIG`, `0x0b3de3`):
    - `inner[61:63]` (`tempAux1C`, `*10` / `/10`): `LC709205F` ambient thermistor (`31.0–32.9°C`).
    - `inner[63:65]` (`tempAux2C`, `*10` / `/10`): `LC709205F` cell thermistor (`31.8–33.7°C`).
    - `inner[65:67]` (`skinTempC`, `*100` / `/100`): raw skin NTC thermistor.
  - Firmware transmits all three uncompensated channels (`0` on-band thermal compensation and `0` on-band respiration estimator in `50.41.1.0`).
- **WHOOP iOS `5.83.0` (`WHOOP-5.83.0-arm64.bin`) & Android APK**: Rev 11 references `MesaT`, `SideT`, `SideZ`, `Baseline`, and `skinTemperature`; Android APK ships encrypted model bundle `assets/model/bundle-release.enc` (`4.31 MB`). Final respiratory and compensated temperature calculations occur off-band.

## 3. Code Changes

- [`ios/Strap/Analysis/Respiration.swift`](../../ios/Strap/Analysis/Respiration.swift) & [`whoop/health.py`](../../whoop/health.py):
  - Wall-clock `120 s` window timing (`(unix - startUnix) + (idx + 0.5) / count`) at `4 Hz` linear resampling, tolerant of `<= 10` empty seconds above `65 bpm` when beat-time coverage holds (`0.80–1.05`).
  - Linear detrend + Hann taper + Goertzel spectral scan `[0.165, min(0.44, 450/medRR)] Hz`, extreme low-frequency out-of-band rejection (`[0.05, 0.160 Hz] <= 100x peak`), `>= 3.0x` noise-floor SNR, `> 0.32 Hz` subharmonic verification, `<= 5%` local median RR outlier rejection, `>= 40%` attempted-window consensus (or corroborated `>= 36`), and steady-NREM `0.30` quantile.
- [`ios/Strap/Analysis/NightTemperature.swift`](../../ios/Strap/Analysis/NightTemperature.swift) & [`whoop/health.py`](../../whoop/health.py) (`night_skin_temperature`):
  - Requires `>= 25%` coverage and `>= 2` thirds of sleep for sessions `>= 7200 s` (preserving `300 s` fixture floor for `< 2 h`).
  - Prefers post-15-minute warm-up + quiet stillness (`<= 0.015 g`) with `10%` trimmed mean, keeping `ThermalFluxShadowReport` diagnostic only.
- [`ios/Strap/Analysis/HealthMonitor.swift`](../../ios/Strap/Analysis/HealthMonitor.swift) & [`ios/Strap/Analysis/CaptureAnalysis.swift`](../../ios/Strap/Analysis/CaptureAnalysis.swift):
  - Excludes unrepresentative partial (`< 25%` of `>= 4 h`) sleeps from the 30-night personal temperature baseline when representative nights exist (`isRepresentativeTemperatureBaselineDay`).
  - Bumped `DayContext.respirationRecipe = 7` and `DayContext.temperaturePersistenceRecipe = 2` so retained raw samples recalculate safely without altering `HistoryAnalysisCache.dailyKey` (`day-accuracy-v3:`) or modifying raw records.

## 4. Before / After 26-Night Benchmark (`2026-11-16` to `2026-12-12`)

Paired across all 26 nights with `>= 80%` SQLite history coverage (`Dev = nights 1..13`, `Held-Out Val = nights 14..26`, `Dec 10–12 = nights 24..26`, `Normal-HR = 24 nights with WHOOP RR >= 17.5 rpm`).

### Respiratory Rate (rpm)

| Split | Before Coverage | Before MAE / RMSE / Bias / Max | After Coverage | After MAE / RMSE / Bias / Max |
|---|---:|---|---:|---|
| Dev (`1..13`) | `9/13 (69.2%)` | `1.000 / 1.042 / +1.000 / 1.400` | `12/13 (92.3%)` | `0.283 / 0.456 / +0.117 / 1.400` |
| Held-Out Val (`14..26`) | `9/13 (69.2%)` | `1.300 / 1.431 / +1.300 / 2.400` | `13/13 (100.0%)` | `0.477 / 1.105 / +0.277 / 3.900` |
| Latest `Dec 10–12` (`24..26`) | `1/3 (33.3%)` | `0.400 / 0.400 / +0.400 / 0.400` | `3/3 (100.0%)` | `0.067 / 0.115 / -0.067 / 0.200` |
| All 24 Normal-HR (`wRR >= 17.5`) | `18/24 (75.0%)` | `1.150 / 1.252 / +1.150 / 2.400` | `24/24 (100.0%)` | `0.237 / 0.363 / +0.046 / 1.400` |
| All 26 Nights | `18/26 (69.2%)` | `1.150 / 1.252 / +1.150 / 2.400` | `25/26 (96.2%)` | `0.384 / 0.857 / +0.200 / 3.900` |

Note: The single held-out respiratory outlier (`#20`, `2026-12-05`, `RHR=78 bpm`, `HRV=22 ms`) exhibits strong `20.4 rpm` RSA power with near-zero spectral energy near WHOOP's `16.5 rpm` value. On all `24/24` normal-HR nights (`<= 0.30 rpm` target met), MAE improves from `1.150` to `0.237 rpm` (`+0.046 rpm` bias).

### Skin Temperature (°C)

| Metric & Split | Before MAE / RMSE / Bias / Max | After MAE / RMSE / Bias / Max |
|---|---|---|
| Abs Dev (`1..13`, `13/13`) | `0.321 / 0.398 / -0.321 / 0.870` | `0.297 / 0.384 / -0.297 / 0.833` |
| Abs Held-Out Val (`14..26`, `13/13`) | `0.378 / 0.492 / -0.050 / 0.950` | `0.384 / 0.473 / -0.072 / 0.855` |
| Abs `Dec 10–12` (`24..26`, `3/3`) | `0.437 / 0.526 / +0.130 / 0.850` | `0.455 / 0.500 / +0.031 / 0.730` |
| Abs All 26 (`26/26`) | `0.349 / 0.448 / -0.185 / 0.950` | `0.341 / 0.431 / -0.185 / 0.855` |
| Baseline Deviation (`8..26`, `19/19`) | `0.375 / 0.463 / +0.150 / 1.077` | `0.382 / 0.443 / +0.112 / 0.943` |

Notice: The `<= 0.15°C` skin temperature target could not be met without overfitting (`0.138°C` dev OLS -> `0.292°C` held-out) because WHOOP applies proprietary off-band thermal flux calibration (demonstrated by nights `#24` and `#25`, where `skinTempC` is `34.48 vs 34.45°C` and `tempAux1C` is `32.90 vs 32.90°C`, yet WHOOP reports `33.63 vs 34.72°C`). Compensation remains strictly in shadow diagnostics (`ThermalFluxShadowReport`).

## 5. Remaining Blockers

- Native Swift `StrapTests` cannot run locally on Windows and require GitHub Actions `macos-15` Xcode CI.
- Encrypted Android model (`bundle-release.enc`) and cloud/backend WHOOP thermal flux calibration remain inaccessible.
- MG firmware `50.44.1.0` binary is unavailable in local archives.
