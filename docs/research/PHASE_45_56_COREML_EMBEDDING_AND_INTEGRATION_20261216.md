# STRAP Phases 45–56: CoreML Centroid Math, Independent 14-D Multi-Centroid Embeddings & Bounded Production Integration (2026-12-16)

## 1. Original WHOOP iOS 5.83.0 CoreML Architecture (Verified ARM64 Mach-O Evidence)

Inspected `Whoop` (`v5.83.0`, build `805928`, SHA-256 `c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e`) and `MotionTracking_V2DetectionCoreML.bundle` (without bypassing FairPlay `encryptionInfo/coremldata.bin`):

- **Signal Standardization (`V2DetectionCore/Signal.swift`, `0x106aa0cc0`)**: `decimateTo50Hz` resamples incoming IMU streams to **50 Hz**, while wrist orientation calibration (`0x106a4ea00..0x106a4f600`) maps `whoop_{left,right}_{top,bottom}_{w,m}` frames into CoreMotion/TrainFit axes.
- **`ActivityClassifierCoreML.swift` (`0x106ac0640..0x106ac0d9c`)**:
  - Packs `Float32[1, 100, 9]` (`3,600` bytes = `0xe10` at `0x106ac0714..0x106ac077c`) at **50 Hz** (`2.0 s` window) under CoreML input key `"features"`.
  - Extracts `256`-D `"embedding"` (converting `Float16 -> Float32` via `fcvt` when needed at `0x106ac0a44`) and scalar `"noise_probability"` (`0x106ac0978`, stored at `0x106ac0d58`).
  - Evaluates all `2,450` centroids (`ActivityClassifier.centroids.bin`: `2,450 × 256` Float32, every row verified exact unit L2 norm `1.0`, `0` zero vectors) via **`vDSP_mmul`** (`0x106ac0b84 -> #0x109700c70`, `M = 2450, N = 1, P = 256`).
  - Skips any of the `36` `__unsupported_activity_class_*` placeholders (`0x106ac0c58 -> #0x106a798ac`, leaving `-inf` = `0xFF800000`) and aggregates each class via **`max`** dot product (exact **cosine similarity** on unit-norm centroids) across its `10` sub-centroids in `centroid_class.bin` (`0x106ac0cb8..0x106ac0cbc: fcmp s9, s0; fcsel s9, s0, s9, mi`).
- **`RepDetectorKernel.swift` (`0x106ac2200..0x106ac28fc`)**: Consumes `[1, 300, 11]` (`6.0 s` at `50 Hz`) normalized by `RepDetector.zscore.json` (`usrAcc[3]` in `g`, `rotRate[3]` in `rad/s`, `gravity[3]`, `|usrAcc|`, `|rotRate|`, `zscore_baked_in = false`) across `206` classes (`23` unsupported placeholders), applying clipped sigmoid `1 / (1 + exp(-clip(logit, -5, 5)))` (`0x106ac28dc..0x106ac28fc`).
- **Original Sport-ID Producer (`sportId = -1`)**: `V2DetectionCoreML` / `MemoryPersonalizingClassifier` handles **Strength Trainer exercise & rep detection**. General passive `Whoop.CycleResult.WorkoutResult.sportId` and `NewWorkoutDTO.sportId` (`wad-ipa-detected-metadata-v47.log`, `ipa-sport-results.log`) rely on backend/DTO attribution (`general_classifier_location_verified: false`), while MG firmware `50.41.1.0` exposes R18 gait (`0/1/2`). Android `base.apk` (`com.whoop.android 5.483.0`) bundles an encrypted `assets/model/bundle-release.enc` (`classes8.dex` references `centroids.bin`).

## 2. Clean-Room Independent 14-D Multi-Centroid STRAP Embedding Classifier

Implemented in [gym_exercise_intelligence.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/whoop/gym_exercise_intelligence.py) and [GymExerciseIntelligence.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/GymExerciseIntelligence.swift) (using zero external/WHOOP model weights):

- `embed_motion_window` / `embedMotionWindow` computes a **14-D L2 unit-norm kinematic embedding** (`|gx|, |gy|, |gz|, vx/vtot, vy/vtot, vz/vtot, gnorm, grot[3], vert_score, lat_ratio, max_crest, coherence`) scored by `max` cosine similarity across `3` unit-norm sub-centroids per exercise across all **12 classes**, plus sparse impulsive/chaotic crest-factor (`>= 0.65` with mixed axes) rejection to `unknown`.

### Separate Real External vs. Synthetic Benchmarks (Post-Final Edit)

| Benchmark | Split / Denominator | Result |
|---|---|---|
| **Real External DSADS (Multi-Centroid Cosine, `p1–p4` train → `p5–p6` calib → `p7–p8` held-out)** | `32` known + `36` unknown across `p7–p8` (`pilot + expanded`) | **`31/32 (96.9%)` forced**, **`24/24` gated**, **`36/36 (100.0%)` unknown rejected**, `gate=(0.75, 0.02)` *(vs. `v1` L2 `10/16` gated on fresh `expanded`)* |
| **Synthetic 12-Exercise Perturbed Gym Suite (separate from real)** | `36` trials (`12` exercises × `3` tilt/tempo variants) | **`36/36 (100.0%)`**, `rep MAE = 0.61`, `within ±1 rep = 36/36 (100.0%)` |

*(Dataset availability note: DSADS 188-segment right-arm `25 Hz` `5s` features are locally present and evaluated directly; `uLift`, `RecoFit`, `MM-Fit`, `MHEALTH`, and `REALDISP` raw waveform downloads are absent on Windows disk.)*

## 3. Continuous Detector Specificity Refinement (`3 → 1` Daytime FPs)

Added physiological low-strain + low-power daily-fidget rejection for non-IMU V18 windows (`not has_imu and sport == strength_training and mean_hr < 103.0 and mean_dyn < 0.135`) identically in [continuous_activity_intelligence.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/whoop/continuous_activity_intelligence.py) and [ContinuousActivityIntelligence.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/ContinuousActivityIntelligence.swift):

| Metric | Phase 44 (`36a7d313`) | Current (Phases 45–56) |
|---|---|---|
| `All 11 Real` Workouts (`Dev 6/6`, `Prior-Seen 5/5`) | `11/11 (100.0%)`, `lat=91.1s` | **`11/11 (100.0%)`**, **`lat=91.1s`**, `start=166.8s`, `end=190.5s` |
| `Real Sleep FP (32.4h)` | `0` | **`0`** |
| `Dec 11 12h Daytime FP` | `3` | **`1`** (**`-66.7%`**, `-95.8%` vs Phase 26's `24`) |
| `Previously-Evaluated Dec 12–13 27h` | `11` | **`11`** *(not treated as fresh unseen holdout)* |
| `Phase 24 Synthetic Ablation` | `36/36 (100.0%)` | **`36/36 (100.0%)`** |

## 4. Production Readiness & Bounded Runtime Wiring

- **Bounded R21 Chunked Gym Processing**: Replaced the `15 min` (`suffix(900)`) cap in [PhysiologicalFeatureProvider.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/PhysiologicalFeatureProvider.swift) with overlapping `<= 300`-frame (`stride = 240`) chunked decoding across up to `7,200` frames (`2 h`), deduplicating sets across chunk overlaps while keeping decoded memory bounded to `O(300)` frames (`gymSummary` remains shadow-only).
- **Workout History Pagination UI & Label Persistence**: Added `hasMoreContinuousWorkouts` and `loadOlderContinuousWorkoutsPage(limit: 64)` in [BandLink.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Band/BandLink.swift) + [FirmwareImageLabView.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/FirmwareImageLabView.swift), and added `<= 60 s` boundary-shift tolerant override matching in [AppStore.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/AppStore.swift) + [HomeView.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/HomeView.swift).
