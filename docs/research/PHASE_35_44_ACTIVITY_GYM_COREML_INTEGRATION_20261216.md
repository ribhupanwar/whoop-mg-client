# STRAP Phases 35–44: Activity Recovery, 12-Exercise Gym Intelligence, CoreML Audit & Bounded Production Integration (2026-12-16)

## 1. Phase 35–37: Missed Workout Recovery, Specificity, Start-Boundary Explanation & Cycling Subtypes

- **Baseline compared**: Commit `a4a36de0ab4991d34df525a4d63218be3a5d4a8f` (`PR #651`).
- **Recovered `#07` (`2026-11-21 06:58:49`) & `36/36` Synthetic Set Cycle**:
  - Allowing `step_spm < 68` + `walk_frac < 0.45` for vigorous (`dyn >= 0.14g`) mixed conditioning and tolerating `1` transient `15s` rest step inside `onset_buf` (`onset_miss <= 1`, requiring `>= 2` active windows) recovered `W#07` (`10/11 -> 11/11 = 100.0%`) and restored intermittent `STRENGTH_TRAINING` synthetic ablation (`30/36 -> 36/36 = 100.0%`).
- **Indoor vs. Outdoor Cycling (`SportKind.INDOOR_CYCLING` / `SportKind.OUTDOOR_CYCLING`)**:
  - Sub-classified steady-grip cycling by road-vibration burstiness / yaw turns / gyro (`orient_changes >= 1 or burst_ratio >= 0.025 or mean_gyro >= 28.0` -> `outdoor_cycling`; steady fixed posture -> `indoor_cycling`), preserving `.is_cycling` / `isCycling`.
- **Daytime Specificity**:
  - Added non-IMU ambulatory sanity checks (`not (mhr < 96.5 and sd < 120)`, `not (net_act < 270 and (mhr - bhr) < 36.0)`, `paused <= 0.30 * rdur`), reducing `Dec 11 12h` false positives from `8` (`a4a36de0`) to **`3`** (`-62.5%` vs `a4a36de0`, `-87.5%` vs Phase 26's `24`) while preserving `0` Sleep FPs across `32.4h`.
- **Start-Boundary Investigation (`127.5s` Phase 26 → `166.8s` Current vs. Latency `379.7s` → `91.1s`)**:
  - The boundary delta was caused by `W#01` (`2026-11-17 11:21:07`), whose first 5 minutes after manual WHOOP Start remain near `0.04g`. In Phase 26, walking `180s` backward into `0.04g` pulled `W#01` start to `-26s` (`start 127.5s`), which simultaneously inflated causal `detection_latency_s` (`confirmed_unix - refined_start`) to `379.7s`. Keeping onset anchored near sustained physical movement keeps causal latency at **`91.1s` (`<120s`)** without fitting manual WHOOP `"Other"` taps.

| Benchmark (`task-2193`, Post-Final Edit) | Baseline (`whoop.activity`) | `a4a36de0` | Current (Phases 35–44) |
|---|---|---|---|
| `Dev Real (1..6)` | `0/6 (0.0%)` | `6/6`, `lat=76.0s` | **`6/6 (100.0%)`**, `lat=82.8s`, `start=165.8s`, `end=201.7s` |
| `Prior-Seen Real (7..11)` | `3/5 (60.0%)` | `4/5`, `lat=92.8s` | **`5/5 (100.0%)`**, `lat=101.0s`, `start=168.0s`, `end=177.0s` |
| **`All 11 Real`** | `3/11 (27.3%)` | `10/11`, `lat=82.7s`, `start=157.6s` | **`11/11 (100.0%)`**, **`lat=91.1s`**, `start=166.8s`, `end=190.5s` |
| `Real Sleep FP (32.4h)` | `0` | `0` | **`0`** |
| `Dec 11 12h Daytime FP` | `0` | `8` | **`3`** |
| `Previously-Evaluated Dec 12–13 27h` | `0` | `11` | **`11`** *(not treated as fresh holdout)* |

## 2. Phases 38–39: 12-Exercise Gym Engine, Partial-Rep Rejection & Superset Transitions

- Expanded [gym_exercise_intelligence.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/whoop/gym_exercise_intelligence.py) and [GymExerciseIntelligence.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/GymExerciseIntelligence.swift) to **all 12 exercises** (`bench_press`, `chest_press`, `shoulder_press`, `bicep_curl`, `tricep_extension`, `squat`, `deadlift`, `lunge`, `dumbbell_row`, `lateral_raise`, `push_up`, `pull_up`) + `unknown` rejection.
- Implemented **2s-local dominant-axis projection**, **adaptive ROM partial-rep rejection** (`rom >= max(min_prominence, 0.48 * upper_half_median_rom)`), and **superset exercise-transition splitting** (`analyze_gym_session` splits multi-exercise clusters when local 3-rep kinematic classification shifts cleanly).

## 3. Phase 40: Original WHOOP iOS 5.83.0 CoreML Architecture (Verified Local IPA Bundle)

Inspected `MotionTracking_V2DetectionCoreML.bundle` in local `WHOOP_5.83.0_extracted`:
- `ActivityClassifier.class_names.json`: `245` classes (`BACKSQUAT_BARBELL`, `BENCHPRESS_BARBELL`, `BENTOVERROW_BARBELL`, ..., `__unsupported_activity_class_*`, `FARMERSWALK_DUMBBELL`).
- `ActivityClassifier.centroids.bin` (`2,508,800 B` = `627,200 float32`) & `centroid_class.bin` (`2,450 int32`): **`2,450` × `256`-D float32 embedding prototypes** (`10` sub-centroids per class across `245` classes).
- `RepDetector.zscore.json` (`rep_11ch_baseline`, `zscore_baked_in: false`): `11` channels (`usrAcc_x/y/z`, `rotRate_x/y/z`, `gravity_x/y/z`, `|usrAcc|`, `|rotRate|`); `206` rep-detected exercise classes in `RepDetector.class_names.json`.
- `.mlmodelc` weights are FairPlay-encrypted (`encryptionInfo/coremldata.bin`), executed on-device via `V2DetectionCore.MotionNormalizer`, `ActivityClassifierCoreML`, and `RepDetectorCoreML` for strength exercise & rep detection, while general passive workout `Whoop.Workout.sportId` / `NewWorkoutDTO` remains backend/DTO-resolved (`general_classifier_location_verified: false`).

## 4. Phase 41: Real External Dataset vs. Synthetic Benchmarks (Kept Strictly Separate)

- **Real DSADS 188-Segment Replay (`tools/activity_dsads_cardio_expanded.cjs`)**: Calibration `32/32` known (`elliptical 8/8, cycling 16/16, rowing 8/8`) + `24/24` unknown rejected; Fresh held-out test (`p7–p8`, `selected` `k=1`): `15/16 (93.8%)` forced / `13/16` gated-correct + `23/24 (95.8%)` unknown rejected (vs `v1` `10/16` gated-correct).
- **Historical PR #640 Real Replays**: `RecoFit V336` continuous test `11/130 (8.5%)`, `0` counts; `uLift V25` 6 development segments (`10,546` samples, `3` qualified finals across squat/push press/military press); `MM-Fit`, `MHEALTH`, and `REALDISP` raw external downloads are absent on local Windows disk.
- **Synthetic Phase 24 Ablation (`task-2193`, separate from real data)**: **`Full = 36/36 (100.0%)`** (`Without r21: 24/36 (-33.3%)`, `Without orientation: 30/36 (-16.7%)`, `Without steps: 18/36 (-50.0%)`, `Without dyn_accel: 12/36 (-66.7%)`).

## 5. Phase 42–43: Bounded Incremental Persistence, Pagination, User Correction & Shadow Gym Wiring

- [HistoryDatabase.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Band/HistoryDatabase.swift): Updated `persistContinuousWorkouts` to load/deduplicate **only the overlapping window `[minStart-600, maxEnd+600]`** (`O(new)` memory) and added keyset pagination (`beforeStartUnix`, capped `limit <= 256`) in `queryContinuousWorkouts`, preserving full multi-week user workout history without unbounded RAM growth.
- [PhysiologicalFeatureProvider.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/PhysiologicalFeatureProvider.swift), [BandLink.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Band/BandLink.swift), [FirmwareImageLabView.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/FirmwareImageLabView.swift): Connected bounded recent R21 100 Hz frames (`suffix(900)`) through `evaluateContinuousActivityAndGym(..., deepFrames:)` → `ContinuousActivityAndGymReport.gymSummary` (shadow-only) → Firmware Lab UI, and bounded startup hydration (`limit: 128`).
- [AppStore.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/AppStore.swift): Mapped `indoorCycling`/`outdoorCycling` cleanly to `"workout"` in user-facing feed (unvalidated sport/exercise labels stay shadow-only) and added `setUserCorrectedActivity(_:kind:)` / `userCorrectedActivityKind(for:)` unified with `HomeView.swift` (`strap.detected.activity.labels.v1`).
