# STRAP Phases 19–26: Real-World Activity Validation & Runtime Integration (2026-12-16)

## 1. Phase 19 Dataset & Research Recovery

- **Recovered PR #640 research (`origin/fix/activity-confirmed-sleep-boundary-20261214`)**:
  - `V336` continuous RecoFit participant-disjoint evaluation (51 subjects, 52 visits, 5,385,414 samples, 29 classes): calibration `12/152` correct / `45` wrong-unmatched; locked test `11/130` correct (`8.5%`) / `37` wrong-unmatched, `0` qualified rep counts.
  - External raw archives for RecoFit CSVs, MM-Fit, DSADS (`--dsads`), and REALDISP (`--realdisp`) are not present on local disk in this Windows environment (`Actual DSADS data archive not available to local runtime`).
- **Real WHOOP-paired SQLite capture discovery (`my_whoop_data_2026_12_12.zip` + `STRAP-diagnostics-95D19041-FE64-4838-A013-E7A20E3F29CF.zip`)**:
  - `workouts.csv` encodes `Cycle timezone` as `UTC+05:30`; earlier `UTC` parsing misaligned windows by 5.5 hours.
  - Parsing in true `Cycle timezone` identified **11 WHOOP-labeled workouts** (all labeled `"Other"`, `W#6, 14, 25, 26, 29, 31, 32, 35, 36, 37, 38`, `R21=0`, `R22=0`) with `>=70%` SQLite `history_sample` R18 coverage (`Dev Real 1..6`, `Locked Val Real 7..11`), plus **32.4h** of real paired overnight sleep windows across 5 nights.

## 2. Real Before/After Benchmark (`phase20_24_real_benchmark.py`, V18-only real archive)

| Subset | Baseline (`whoop.activity.detect_activities`) | Continuous Detector (Updated) | Boundary / Latency |
|---|---|---|---|
| Dev Real (workouts 1–6) | `0/6 (0.0%)` | `6/6 (100.0%)` | mean start err `92.0s`, end err `228.8s`, causal lat `360.3s` |
| Locked Val Real (workouts 7–11) | `3/5 (60.0%)`, start `5.3s`, end `1.3s` | `5/5 (100.0%)` | mean start err `170.0s`, end err `149.2s`, causal lat `403.0s` |
| All 11 Real Workouts | `3/11 (27.3%)`, start `5.3s`, end `1.3s` | `11/11 (100.0%)` | mean start err `127.5s`, end err `192.6s`, causal lat `379.7s` (down from `248.4s` start err before retrospective refinement) |
| Real Sleep False Positives (`32.4h`) | `0` | `0` | zero false triggers |

**Honest limitations on real data**:
- All 11 archived SQLite workouts are `R18`-only (`R21=0`, `R22=0`) and labeled `"Other"`, so multi-sport per-class precision/recall for running, cycling, elliptical, rowing, and strength sets cannot be claimed on real physical MG captures until paired multi-sport R21/R22 captures are collected.
- Causal confirmation latency remains `379.7s` mean; start boundary accuracy (`127.5s` mean MAE vs `<60s` target) is limited by pre-/post-workout walking/prep inside the +/-300s window.

## 3. Synthetic Ablation & LOSO Benchmarks (Reported Separately from Real Data)

- **Phase 24 synthetic multi-sport + fallback ablation (`36/36 = 100.0%` full, 6 sports x 6 synthetic streams with R21 + R22 Tag-6 + V18)**:
  - Drop `r21`: `24/36 (66.7%)`, delta `-33.3%`
  - Drop `zero_crossings`: `36/36 (100.0%)`, delta `+0.0%`
  - Drop `orientation`: `30/36 (83.3%)`, delta `-16.7%`
  - Drop `spectral`: `36/36 (100.0%)`, delta `+0.0%`
  - Drop `steps`: `18/36 (50.0%)`, delta `-50.0%`
  - Drop `dyn_accel`: `12/36 (33.3%)`, delta `-66.7%`
- **Synthetic Continuous & Gym Tests**: Covered by deterministic tests in `tests/test_continuous_and_gym_intelligence.py` and `ios/StrapTests/ContinuousAndGymIntelligenceTests.swift` (`ContinuousActivityIntelligence` causal onset + retrospective boundary refinement + brief sleep-flip guard + multi-sport R21/R22 Tag-6 fallback; `GymExerciseIntelligence` exercise separation, set/rest segmentation, and rep counting).

## 4. Production Runtime & Shadow Integration Status

- `ios/Strap/Analysis/ContinuousActivityIntelligence.swift`: Causal confirmation (`confirmedUnix`, `detectionLatencyS`), retrospective boundary refinement (`refineBoundaries`), Rowing vs Strength disambiguation, and low-drive brief sleep-flip rejection matching `whoop/continuous_activity_intelligence.py`.
- `ios/Strap/Analysis/PhysiologicalFeatureProvider.swift`: `ContinuousActivityAndGymReport` + `Snapshot.evaluateContinuousActivityAndGym(...)`.
- `ios/Strap/Band/HistoryDatabase.swift`: `continuous_activity_session` table (`CREATE TABLE IF NOT EXISTS continuous_activity_session`), `persistContinuousWorkouts(...)` (overlap IoU/60s deduplication, 72h & 256-row cap, backfill marker), `queryContinuousWorkouts(...)`.
- `ios/Strap/Band/BandLink.swift`: `@Published private(set) var continuousActivityReport` populated in `refreshHistoryResearch`, persisted via `db.persistContinuousWorkouts(...)`, and published on `DispatchQueue.main`.
- `ios/Strap/FirmwareImageLabView.swift`: Renders `store.band.continuousActivityReport` (`Auto workouts` row in `FIRMWARE UTILIZATION MATRIX`).
- **Remaining uncompiled check on Windows**: Xcode / `swift test` compilation cannot run on Windows and requires macOS CI verification; PR #650 (`NightTemperature.swift`, `Respiration.swift`, `HealthMonitor.swift`, `CaptureAnalysis.swift`, `whoop/health.py`, `tests/test_respiration.py`) and PR #640 files remain untouched and preserved.
