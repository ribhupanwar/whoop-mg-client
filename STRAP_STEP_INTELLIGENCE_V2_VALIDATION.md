# STRAP Step & Activity Intelligence V2 — Validation Report

**Branch:** `feat/step-activity-intelligence-v2`  
**Merged `main` Base:** `08b718e9` (includes PR #494 Sleep Intelligence and PR #495 hardware wear reliability)  
**Initial PR #496 Commit:** `6bfe6864`  
**Hardening & Production Integration:** See current PR #496 HEAD (`git log -n 1` on `feat/step-activity-intelligence-v2`)  
**Policy Compliance:** Controlled Algorithm Evolution (`docs/ALGORITHM_FREEZE.md`), shadow-only activity classification, zero protected physiological algorithm edits (`StepCounter` V18, `Activities` 1 Hz, `Hrv`, `Recovery`, `Respiration`), zero hardware commands transmitted, zero private sensor captures committed to Git.

---

## 1. Executive Summary & Confirmed Defects Resolved

| Defect Area | Priority | Root Cause in Baseline / Initial PR #496 | Fix Delivered & Verified |
|---|---|---|---|
| **Slow/asymmetric walking undercount** | P0 | `origin/main` `LiveGaitPedometer` forced `lag/fs >= 0.9` stride-halving (`-40.5%` to `-48.5%` on real 200-step walk) and dropped 99-sample startup blocks / `subsec` shifts | Positive half-lag stride disambiguation (`half`, `chosen_lag - half`), `95..100` sample startup handling, `-2000 dps` gyro rail exclusion |
| **Cadence quantization bias** | P0 | `LiveWorkoutStepAccumulator` binned integer 1s step credits (`steps * 60 / 1 -> 60/120/180/240 SPM`), and `Result.cadenceSPM` used whole-buffer step count / duration | Sub-sample 3-point parabolic peak interpolation + separated continuous IPI accumulator (`robustCadenceSPM`, `[0.65*m0, 1.45*m0]` outlier trim + interquartile mean) |
| **Short walking bouts (3–6 steps) undercounted** | P0 | Minimum `6` steps and `3.5s` bout gate rejected genuine 3–5 step transitions and trailing stop-and-go pauses | Adaptive morphology-weighted qualification (`3–5` steps standalone with tight IPI/amplitude CV + purity; `2–3` step resume in `<= 8s` gait context) + retrospective credit + `LiveWorkoutStepAccumulator.finalize()` trailing flush |
| **Restricted-arm walking rejected** | P0 | Hard `gMean >= 12.0 dps` gate rejected low-swing walking (shopping trolley, phone, bags, pockets, treadmill rails, bottle) | Confidence-adaptive 6-axis fusion using spectral gait-band purity (`E_sig / E_broad >= 0.38..0.45`) when gyro is absent, railed, or `< 12 dps`, while rejecting high-frequency vehicle buzz & keyboard typing |
| **Erratic shake false positives** | P0 | Initial PR #496 accepted non-periodic erratic hand shaking in `whoop5_imu_5043.jsonl` (`16` false steps) when `cv_ipi <= 0.30` alone matched | Gait-band spectral purity floor (`>= 0.30` free swing / `>= 0.45` restricted arm) + periodicity/IPI consistency eliminated all `16` false steps |
| **Fixed `140 SPM` walk/run cut-point** | P1 | `cad >= 140` misclassified brisk walking (`140–180 SPM`) as running and slow running (`120–139 SPM`) as walking | Shadow-mode multi-feature classifier (dynamic RMS, zero-lag gravity-projected vertical RMS, 3-axis jerk RMS, `p95` impact, flight unload `< 0.72g`, IPI cadence, optional non-fabricated HR tie-breaker) with 3-window transition hysteresis & `.uncertain` state |
| **Rolling 11s CPU cost** | Engineering | `50 Hz` ACF across all sliding windows cost `149.1 ms/tick` in Python (active) | Downsampled `25 Hz` ACF + parabolic lag refinement + `O(1)` prefix-energy stationary skip reduced active latency by ~4x (`37.6 ms` Python, `18.5 ms` stationary, `~286 KB` peak allocation) |

---

## 2. Methodology & Clean-Room Research Provenance

- **WHOOP 5.0 / MG Hardware Captures (local only, never uploaded):** Replayed `13` distinct Type-43 (`0x2B` / `v21`) 100 Hz 6-axis IMU JSONL captures (`1,472` unique cumulative seconds after deduplication/monotonic ordering), plus `15,610` Type-47 V18 seconds (`session_capture.jsonl`, `capture_51_52.jsonl`). Frame integrity verified independently with CRC16-MODBUS header + CRC32 inner checks; invalid `-2000.0 dps` startup rail samples excluded via `abs >= 1999.9 dps`.
- **OpenStrap Edge / Analytics (`AGPL-3.0`) & NOOP (`PolyForm Noncommercial`):** Inspected upstream step/activity architecture docs and code (`live_step_runs.dart`, `step_cadence.dart`, `StepsCounter.kt`, `StepsEstimateEngine.kt`) for failure-mode comparison only. All STRAP Swift and Python modules are clean-room implementations; zero upstream source code or weights were copied.
- **Published Wrist Accelerometry Literature:**
  - *Brajdic & Harle (UbiComp '13)* — Windowed peak detection + SD gait gating across unconstrained placements.
  - *Verisense v2 / GGIR (`verisense_count_steps` revised parameters, Gu et al. 2017 / Rowlands et al.)* — Vector magnitude thresholding, variance gating, periodicity bounds, and continuity windowing benchmarked alongside STRAP baselines.
  - *OxWearables `stepcount` / OxWalk* — Multi-stage ambulation vs upper-limb gesture separation motivation.
- **Synthetic vs Hardware Reporting Discipline:** Synthetic test suites verify exact mathematical targets (`<= 2%` step error, `<= 2 SPM` cadence MAE, overlapping walk/run F1, restricted-arm/artifact separation, cross-language parity). Synthetic results are never generalized to claim `98–99%` real-world accuracy.

---

## 3. Real Hardware Ground-Truth & Multi-Capture Comparison

> *Important limitation:* Only `dec05_200steps_20261205_154250.jsonl` carries an explicit manual step count ground truth (`200` walking steps, IMU-only without simultaneous HR). All other hardware captures provide empirical activity/rest consistency, false-step rates, and cross-algorithm comparisons (`HR = unavailable` unless simultaneous `type40` HR covers `>= 25%` of seconds).

| Real Capture (`50.43.1.0`) | Duration (s) | Capture Context | STRAP `main` | Verisense v2 (ref) | Initial PR #496 | Hardened V2 (Batch) | Hardened V2 (Stream + Finalize) | Cadence (SPM) | Shadow Class (Conf) |
|---|---:|---|---:|---:|---:|---:|---:|---:|---|
| `dec05_200steps_20261205_154250.jsonl` | 180 | Manual count = **200 steps** | 119 (`-40.5%`) | 176 (`-12.0%`) | 203 (`+1.5%`) | **203 (`+1.5%`)** | **204 (`+2.0%`)** | 69.37 | `walking` (0.98) |
| `dec05_baseline.jsonl` | 121 | Quiet + walk bout (`t=55..121s`) | 70 | 94 | 99 | 102 | 98 | 83.27 | `walking` (0.81) |
| `whoop5_activity_test.jsonl` | 104 | Quiet + test walk (`t=40..104s`) | 25 | 66 | 70 | 73 | 70 | 83.75 | `walking` (0.89) |
| `whoop5_imu_5043.jsonl` | 30 | Non-gait shakes (`255 dps`, low purity `0.11–0.19`) | 0 | 15 *(FP)* | 16 *(FP)* | **0** | **0** | 0.00 | `non_gait_hand_motion` (0.85) |
| `whoop5_live_capture.jsonl` | 31 | Brief 4-step onset + desk motion | 0 | 0 | 9 | 4 *(active window)* | **4** | 71.83 | `walking` (0.98) |
| `whoop5_breathing_6min.jsonl` | 361 | Stationary paced breathing | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `whoop5_hr_rr_5min.jsonl` | 300 | Stationary rest + minor shifts | 0 | 4 *(FP)* | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `live5.jsonl` | 301 | Stationary + light posture shifts | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `whoop5_hrv_probe.jsonl` | 121 | Stationary HRV probe | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `session_capture.jsonl` (`v21`) | 61 | Stationary IMU window | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `live_hr.jsonl` | 62 | Stationary | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `live_hr2.jsonl` | 61 | Stationary | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |
| `whoop5_bridge_live_debug_*.jsonl` | 16 | Stationary bridge check | 0 | 0 | 0 | **0** | **0** | 0.00 | `stationary` (0.95) |

- **Stationary + Non-Gait False Steps Rate (over `21.9 min` / `1,313 s` across 9 non-walking captures):**
  - Verisense v2 reference: `19` false steps (**`52.1` false steps/hr**)
  - Initial PR #496: `16` false steps (**`43.9` false steps/hr**)
  - Hardened V2: **`0` false steps (`0.0` false steps/hr)**

---

## 4. Synthetic & Biomechanical Hardening Benchmarks

| Suite | Scope Tested | Measured Outcome | Acceptance Target |
|---|---|---|---|
| **Cadence Sweep (Batch)** | 14 cadences `[40, 50, 67, 83, 97, 113, 137, 153, 167, 173, 185, 197, 210, 220]` SPM (`60s` each) | Max step error **`1.02%`**, mean **`0.21%`**; cadence MAE **`0.045 SPM`**, max error **`0.206 SPM`** | `<= 2%` step error, `<= 2 SPM` MAE |
| **Streaming Quantization-Free Cadence** | 10 prime/non-bin cadences `[67, 83, 97, 113, 137, 153, 167, 173, 185, 197]` SPM (`35s` + `finalize()`) | Cadence MAE **`0.038 SPM`**, max error **`0.132 SPM`** | Zero `60/120/180/240` bin lock |
| **Short Bouts (`1..6` steps)** | Standalone `1..6` steps in `20s` + post-gait resume (`8 + k` steps) | Standalone: `1->0`, `2->0`, `3->3`, `4->4`, `5->5`, `6->6`; Post-gait resume (`8+2..6`): `10/10`..`14/14` (`0` double-credits) | Adaptive gate + retrospective credit |
| **Restricted-Arm Walking (7 Modes + Missing Gyro)** | Shopping trolley, smartphone, bags, hands in pockets, treadmill rails, minimal swing, water bottle, all-rail gyro (`30s @ 105 SPM`) | Before (PR #496): `0/52` (`-100%`) on all 7 low-gyro walks; After (V2): **`<= 1.9%`** (`52..53 / 52`) on all 8 scenarios | `<= 2%` without rigid gyro gate |
| **Non-Gait Artifact Traps** | Vehicle travel (`8.3+14.1 Hz` + bumps), keyboard typing, pure rotation, isolated hand shakes, stationary | **`0`** false steps on every fixture | Zero false steps |
| **Overlapping Walk vs Run (`120..180 SPM`)** | Biomechanical walk vs running (`120..180 SPM` step 10) + ambiguous overlap + single-spike walk | `F1(walking) = 1.000` (`7/7`), `F1(running) = 1.000` (`7/7`); ambiguous `148 SPM` -> `.uncertain`; single spike in walk stays `.walking` (conf `0.95`) | Multi-feature + hysteresis + `.uncertain` |
| **Stop-and-Go & Stair-Like Gait** | `3 x 5` step bouts with 4s stops; vertical bounce `30s @ 95 SPM` | Stop-and-go `15/15` (`0` missed); vertical bounce `47/47.5` (`95.00 SPM`) | Accurate recovery across pauses |
| **Fault Injection & Integrity** | `95/99`-sample startup blocks, `-2000 dps` rail, 2s packet loss gap, reconnect replay, repeated `finalize()` | `dup_credit = 0` on replay/reconnect/double-finalize; `WorkoutLiveActivityCoordinatorTests` simulation exact (`14, 16, 30, gaitObservedSeconds=17`) | No duplicate credit, no tail loss |
| **Swift / Python Parity** | Shared fixtures (`67, 97, 137, 173 SPM` + `walk/run/ambig` classifier) | Python & Swift reference outputs match (`steps` exact, cadence `<= 0.05 SPM`, identical `MovementClass`) | Cross-language parity |
| **Performance & Memory (Python 11s Tick)** | `100` iterations x 1100 samples | Active **`37.64 ms`** (`285.8 KB` peak), stationary **`18.46 ms`** (`302.8 KB` peak); bounded `512`-entry IPI & run rings | Bounded CPU and memory |

---

## 5. Failure Cases & Remaining Hardware Validation Requirements

1. **Lack of Multi-Condition Hardware Ground Truth:** Only one real WHOOP 5.0 capture (`dec05_200steps`) includes a manually counted step total (`200`), and none include paired smartwatch/chest-strap HR during active running (`120–180 SPM`), treadmill rails, pushing carts, stair flights, or driving vibration. Real-world free-living step MAPE can differ substantially from clean fixtures (as documented in OpenStrap's OxWalk analysis).
2. **Paired Live HR + 100 Hz IMU Required Before Shadow Exit:** `StepActivityIntelligenceV2` stays strictly in **shadow mode**. Enabling automatic workout classification or HR-assisted walk/run transitions requires paired multi-user hardware captures containing simultaneous `0x2B` IMU and valid `0x28` HR across rest, brisk walking, slow jogging, running, and non-gait arm work.
3. **Public Dataset Replay Pending External Download:** Networked download of external multi-subject free-living datasets (OxWalk / Capture-24 / Clemson) was not performed into the repository; empirical hardware validation remains bounded to the 13 locally captured WHOOP 5.0 JSONL files plus published parameter comparison against Verisense v2 / GGIR and OpenStrap.

---

## 6. Production Lifecycle Integration Summary

- **`BandLink.swift` (`finalizeWorkoutSteps`, `ingestLiveWorkoutIMU`, `reconcileWorkoutStepStream`, `resetLink`):** Wired `LiveWorkoutStepAccumulator.finalize(at:)` into workout pause, off-wrist interruption, link reset retention, discard, and idempotent save (`finalizedWorkoutStepsBySession` cache + monotonic `highWaterUnix` & `lastCreditedEnd` guards preventing double-credit on pause/resume/reconnect/replay/repeated stop).
- **`WorkoutRecorder.swift`, `WorkoutSession.swift`, `WorkoutActivityAttributes.swift`, `WorkoutLiveActivityController.swift`, `WorkoutLiveActivityCoordinator.swift`:** Synchronously flushes final walking/running `steps`, `cadenceSPM`, and `stepsAreEstimated` into saved `WorkoutSession.metrics` before persistence and delivers final `steps` & `cadenceSPM` into `WorkoutActivityAttributes.ContentState` upon Live Activity completion (`finish`), while keeping daily `DailyStepLedger` (`StepCounter` V18) strictly separate (non-additive exclusive fallback).
- **Leading-Edge Short-Bout Streaming Parity:** First 11s rolling window of each contiguous run credits verified leading peaks (`< 2.0s`) monotonically against `lastCreditedEnd`, resolving the `whoop5_live_capture.jsonl` streaming discrepancy (`1 -> 4` steps, `71.83 SPM`).
