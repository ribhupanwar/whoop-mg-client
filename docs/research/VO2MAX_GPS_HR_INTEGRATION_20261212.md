# STRAP Production VO₂max GPS + HR Integration (2026-12-12)

## 1. Objective

Wire STRAP's existing, pinned running VO₂max primitives (`Hrv.runningVO2Estimate` and `Hrv.runningVO2Trend` in `ios/Strap/Analysis/Hrv.swift`) into production `GPSRunHistory`, iPhone/Apple Watch Elite running capture, `AppStore`, `MetricTimeline`, `HealthspanInsights`, and existing VO₂max UI surfaces—while preserving Golden UI, existing physiological algorithms, and strict anti-fabrication gates.

## 2. Scientific Basis & Quality Gates

1. **ACSM Running Metabolic Equation** (*ACSM's Guidelines for Exercise Testing and Prescription*, 10th/11th ed.):
   $$\text{VO}_2\ (\text{ml}\cdot\text{kg}^{-1}\cdot\text{min}^{-1}) = 0.2 \cdot v + 0.9 \cdot v \cdot G + 3.5$$
   where $v = 60 \cdot \text{speed}_{\text{m/s}}$ is running speed in $\text{m}\cdot\text{min}^{-1}$ and $G = \Delta h / \Delta d$ is fractional grade.
2. **Heart Rate Reserve Submaximal Extrapolation** (Swain et al., 1994; Swain & Leutholtz, 1997, *Med Sci Sports Exerc* 29(3):410–414):
   $$\text{HRR} = \frac{\text{HR}_{\text{mean}} - \text{HR}_{\text{rest}}}{\text{HR}_{\max} - \text{HR}_{\text{rest}}}, \qquad \text{VO}_{2\max} \approx \frac{\text{VO}_2(v, G)}{\text{HRR}}$$
   evaluated strictly inside the vigorous steady-state intensity band $\text{HRR} \in [0.65, 0.90]$ (`Hrv.runningVO2Estimate`), where %HRR and %VO₂max closely converge.
3. **Passive Baseline Fallback** (Uth et al., 2004, *Eur J Appl Physiol* 91:111–115):
   $$\text{VO}_{2\max} \approx 15.3 \times \frac{\text{HR}_{\max}}{\text{HR}_{\text{rest}}}$$
   retained unchanged when fewer than 3 distinct qualifying GPS+HR running days exist in the trailing 30-day window.

### Pre-Estimation Quality Gates (`RunningVO2Evaluator`)

Every saved `GPSRunRecord` must pass **all** of the following before `Hrv.runningVO2Estimate` is invoked:

| Gate | Threshold | Rationale |
|---|---|---|
| Moving duration | `>= 360 s` (6 min) | Aerobic steady-state kinetics (matches `Hrv.runningVO2Estimate`) |
| Distance | `>= 1000 m` | Prevents short-track GPS quantization error |
| Moving ratio | `movingSeconds / wallClock >= 0.85` | Rejects pause-heavy sessions that decouple HR from steady-state VO₂ |
| GPS fixes & coverage | `>= 10` fixes, span `>= 75%` of moving time, median horizontal accuracy `<= 25 m` | Ensures reliable GPS pace |
| Pace stability | Split pace CV `<= 0.12` (when `>= 2` full km splits exist) | Rejects intervals / stop-and-go workouts |
| Verified elevation | `>= 10` fixes (`>= 50%` of route) with finite altitude and `verticalAccuracy <= 25 m` | Requires real elevation evidence; never assumes `grade = 0` when altitude is absent |
| Grade & terrain | `|netGrade| <= 0.02` and `meanAbsoluteGrade <= 0.04` (1 m deadband) | Rejects steep hills and roller-coaster out-and-back loops |
| Heart rate evidence | Time-aligned 1 Hz band HR (`>= 270` samples & `>= 75%` coverage, excluding initial 120 s warm-up when `duration >= 480 s`) OR Watch `meanHeartRate` (`>= 30` samples & `>= 75%` duration coverage) | Never fabricates mean HR from a single `lastHeartRate` snapshot |
| Trend publication | `>= 3` distinct qualifying run days in trailing 30 days (`Hrv.runningVO2Trend`) | Suppresses single-run noise from heat, dehydration, or cardiac drift |

## 3. iPhone & Apple Watch Elite Running Data Audit

| Pipeline | Previously Captured | Gaps Identified | Fix Implemented |
|---|---|---|---|
| **iPhone (`GPSRunRecorder`)** | `latitude`, `longitude`, `unix`, `horizontalAccuracy`, distance, 1 km splits | Dropped `CLLocation.altitude` and `verticalAccuracy` on save | Persist optional `altitudeMeters` and `verticalAccuracyMeters` on `GPSRunPoint` when `0 <= verticalAccuracy <= 25 m` |
| **Apple Watch Elite (`WatchWorkout` + `WatchRun` + `WatchRunLink`)** | Already recorded `WatchFix.elevationMeters` (`verticalAccuracy <= 25 m`) and `hrHistory` during runs | `WatchRunLink` dropped `elevationMeters` on iPhone transfer and only transferred instantaneous `lastHeartRate` | Persist optional `meanHeartRate`, `heartRateSampleCount`, `heartRateCoverageSeconds` on `WatchRun` -> `GPSRunRecord.WatchMetrics`, and forward `WatchFix.elevationMeters` -> `GPSRunPoint.altitudeMeters` |
| **Band HR Archive (`BandLink` + `HistoryDatabase`)** | 1 Hz V18 HR archived in SQLite | No read-only HR window helper wired to `AppStore` for GPS runs | Added `BandLink.readHeartRateSamples(from:through:completion:)` |

All new fields on `WatchRun`, `GPSRunPoint`, `GPSRunRecord.WatchMetrics`, and `GPSRunRecord` are optional with `nil` defaults, preserving 100% backward compatibility with existing checkpoints and `gps-runs-v2.json` archives.

## 4. Retained Diagnostic Archive Replay Audit

Audited both retained diagnostic archives (`STRAP-diagnostics-6A13A522-505D-4CE3-A315-18B4A51DCFCB.zip` and `STRAP-diagnostics-7284D758-DE44-40BE-ABAA-C64B63B01685.zip`):

- **Saved STRAP GPS runs (`gps-runs-v2.json`):** `0` files present in either archive.
- **Imported WHOOP workouts (`strap.whoop.import.workouts.v1`):** `227` total workouts, including `62` `"Running"` workouts; **`0` of `62`** have `"GPS enabled": "true"`, and WHOOP CSV exports contain no distance, pace, GPS route, or elevation. **0 qualify** (correctly rejected; no pace/distance fabrication).
- **Apple Health imported samples (`strap.appleHealth.import.samples.v1`):** `13` `HKWorkoutTypeIdentifier` records (8 walking `activityType=52`, 5 other `activityType=3000`), `0` `HKQuantityTypeIdentifierVO2Max` or running-route samples.
- **Band-detected activities (`strap.detected.activities.v1`):** `3` sessions, all walking (`runTicks=0`, mean HR 94–108 bpm), no GPS route.

**Replay result:** `0` fabricated GPS VO₂max estimates on retained data; `runningVO2Trend` cleanly remains `nil` until `>= 3` real qualifying GPS+HR runs are recorded, while passive Uth 2004 continues uninterrupted when overnight RHR and max HR are available.

## 5. Production Wiring & UI

- **Persistence:** Qualified `RunningVO2Observation` (with `runID`, `unix`, `value`, `method`, `hrSource`, speed, mean HR, resting/max HR, HRR fraction, duration, distance, net/mean-absolute grade, HR sample count/coverage, split CV, evaluation timestamp) is persisted atomically on `GPSRunRecord` in `GPSRunHistory`.
- **`AppStore`:** Subscribes to `GPSRunRecorder.shared.$savedRuns`, `band.$days`, and `$settings`; evaluates unassessed recent runs asynchronously against `HistoryDatabase` band HR (or Watch summary HR), persists qualified observations, and exposes `runningVO2Trend` and `qualifiedRunningVO2Observations`. `vo2Estimate` and `vo2Basis` surface the 30-day GPS+HR trend (`"ACSM + HRR · N GPS runs (30d)"`) when qualified and fall back to Uth 2004 otherwise.
- **Healthspan & Existing UI:** `MetricTimeline.make` and `HealthspanInsights` consume `qualifiedRunningVO2Observations` and label GPS+HR provenance accurately. `DashboardRows.swift` and `HealthView.swift` automatically render `store.vo2Estimate` and `store.vo2Basis` with **zero Golden UI layout changes**.

## 6. Verification Status

- **Simulated / Deterministic Unit Tests:** `ios/StrapTests/RunningVO2IntegrationTests.swift` verifies ACSM+HRR numerical parity with `Hrv.runningVO2Estimate`, band warm-up exclusion, Watch mean-HR vs rejected single `lastHeartRate`, elevation/grade/hilly/interval/pause/GPS/HR rejection gates, 30-day 3-distinct-day trend gating, backward-compatible persistence, and `MetricTimeline` + `HealthspanInsights` wiring.
- **macOS `xcodebuild` CI:** Runs automatically on PR creation via GitHub Actions (not executable locally on Windows).
- **Physical Device Verification Needed:** Record `>= 3` outdoor steady-state runs (`>= 6 min`, `>= 1 km`, flat/near-flat `|grade| <= 2%`, steady pace) on iPhone GPS or Apple Watch Elite while wearing the WHOOP band, verify persisted `vo2Observation` provenance in `gps-runs-v2.json`, and confirm `DashboardRows` / `HealthView` / `HealthspanView` switch from Uth 2004 to `"ACSM + HRR · N GPS runs (30d)"`.
