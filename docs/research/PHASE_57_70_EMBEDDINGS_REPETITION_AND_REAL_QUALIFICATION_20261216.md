# STRAP Phases 57–70: CoreML Reflection Contract, 14D vs 32D vs 64D Real Benchmarks, Causal Velocity Repetition Engine & Memory Audit (2026-12-16)

## 1. Completed WHOOP 5.83.0 CoreML Mathematical Contract (`Whoop` Mach-O `__swift5_fieldmd` + Disassembly)

Recovered directly from `WHOOP_5.83.0_extracted/Payload/Whoop.app/Whoop` (`c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e`, without bypassing FairPlay `encryptionInfo/coremldata.bin`):

- **`centroid_class.bin` Ordering**: Verified exact contiguous `10`-per-class block layout (`[0]*10 + [1]*10 + ... + [244]*10 == list(unpack('<2450i'))` -> `True`). `ActivityClassifierCoreML.predict` (`0x106ac0b84`) invokes `vDSP_mmul` directly on the extracted `MLMultiArray` `"embedding"` with **no post-model normalization call in Swift**, proving the model outputs pre-normalized `256`-D unit vectors and `vDSP_mmul` computes exact cosine similarity against `1.0`-norm `centroids.bin` rows.
- **Verified Swift Config Reflection Structs (`__swift5_fieldmd` + `__swift5_reflstr`)**:
  - `PreprocConfig` (`16` fields): `repHz` (`50.0` Double at `0x106a5b004`, `50` Int at `0x106a5b00c`), `repWindowSamples` (`300`), `repStrideSamples`, `clsWindowSamples` (`100`), `clsHopSamples`, `catchUpSamples`, `resumeReplaySamples`, `motionSegmentGapSeconds`, `inputChannels` (`9`/`11`), `frameNative`, `repAttitudeSource`, `sensorFramePreset`, `accelAxisSigns`, `gyroAxisSigns`, `accelAxisMap`, `gyroAxisMap`.
  - `FsmConfig` (`38` fields): `embEmaAlpha`, `openThreshold`, `candidateMismatchesBeforeFailure`, `mergeThreshold`, `emaNoiseGate`, `scoreNoiseGate`, `noiseRescueSimThreshold`, `candidateWarmupMs`, `candidatePromotionMs`, `repeatExercisePromotionMs`, `minimumCandidateObservations`, `warmupNoiseGate`, `coldStartWarmupNoiseGate`, `warmupMaxMeanNoise`, `maxSetMeanNoiseProb`, `activeNoiseCooldownMs`, `candidateNoiseCooldownMs`, `idleTimeoutMs`, `setInactivityTimeoutMs`, `idleResumeThreshold`, `minSetDurationMs`, `minSetDurationLowMotionMs`, `minimumCommittedRepetitions`, `sameClassResumeWindowMs`, `postRepSetEndBufferMs`, `relabelMargin`, `relabelRecencyWindowMs`, `relabelMinEvidenceMs`, `minimumRelabelObservations`, `relabelMarginDecayMs`, `relabelMarginFloor`, `finalLabelRepWindowBufferMs`, `finalLabelTrimWindows`, `minimumFinalLabelObservations`, `minCandidateMeanScore`, `classOpenThresholds`, `customOpenThreshold`, `noiseClass`.
  - `RepConfig` (`16` fields): `repThreshold`, `yoloNmsIou`, `cellEdgeMargin`, `countMode`, `phaseConfidenceThreshold`, `phaseEdgeMarginSamples`, `liveCountSettleMs`, `liveCountSameRepOverlap`, `liveCountMinPresenceMs`, `liveCountLoweringMs`, `liveCountSameStartToleranceMs`, `liveCountMinRepMs`, `commitLiveRepCount`, `repExemptClasses`, `wristQuietClasses`, `cardioClasses`.
  - `ClassifierConfig` (`1` field): `noiseProbThreshold`.

## 2. Real Participant-Separated Multi-Centroid Embedding Evaluation (`14D` vs `32D` vs `64D`)

Evaluated independently with zero external weights on two real public datasets (strictly separated from synthetic tests):

### A. Real `DSADS` (`188` right-arm `25 Hz` `5s` segments, `p1–p4` train `64`, `p5–p6` calib `56`, `p7–p8` held-out `68` [`32` known + `36` unknown])
| Candidate | Forced Known | Gated Precision (Coverage) | Unknown Rejected | Calib Gate |
|---|---:|---:|---:|---|
| `14D` subset (multi-centroid cos) | `31/32 (96.9%)` | `28/28 (100.0%)` (`cov 28/32`) | `18/36 (50.0%)` | `(0.70, 0.02)` |
| **`32D` full (multi-centroid cos)** | **`31/32 (96.9%)`** | **`24/24 (100.0%)`** (`cov 24/32`) | **`36/36 (100.0%)`** | `(0.75, 0.02)` |

### B. Real `RecoFit` (`94` clean 50 Hz sets across `43` subjects, SHA-verified stream `recordings.csv` `bc7179...`, `samples.csv` `68ef6b...`: `58` train [`27` subj] / `20` calib [`8` subj] / `16` test [`8` subj])
| Candidate | Calib (`0` wrong) | Held-Out Forced | Held-Out Gated (Coverage) | Notes |
|---|---:|---:|---:|---|
| `14D` zero-shot STRAP | — | `4/16 (25.0%)` | — | Wrist mount orientation mismatch |
| `14D-4cent` | `11/20` | `12/16 (75.0%)` | `5/7 (71.4%)` (`cov 7/16`) | `gate=(0.75, 0.10)` |
| `32D-4cent` | `8/20` | `13/16 (81.2%)` | `4/4 (100.0%)` (`cov 4/16`) | `gate=(0.70, 0.00)` |
| **`64D-4cent`** | **`16/20`** | **`13/16 (81.2%)`** | **`12/15 (80.0%)` (`cov 15/16`)** | `gate=(0.50, 0.00)`, conf: `Chest 2/2`, `LatRaise 7/8 (+1 unk)`, `Shoulder 3/6 (+3 Chest)` |

- **Decision**: Implemented clean-room **`64D` temporal+kinematic L2 embedding (`embed_motion_window_64d` / `embedMotionWindow64D`)** and causal **`11`-channel `[N, 11]` rep feature builder (`build_temporal_rep_window_11ch` / `buildTemporalRepWindow11Ch`)** in Python & Swift alongside existing `14D` zero-shot prototypes (kept shadow-only). `MM-Fit`, `MHEALTH`, `REALDISP`, and `uLift` raw downloads were absent on local disk.

## 3. Repetition Intelligence Fix (Real `RecoFit MAE 8.12 -> 1.44`)

- **Root Cause**: Concentric+eccentric linear presses exhibit two positive acceleration peaks per repetition (`2x` bounce), and fixed non-overlapping `2.0s` mean subtraction attenuated slow reps (`2.5–4s`).
- **Fix** ([gym_exercise_intelligence.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/whoop/gym_exercise_intelligence.py), [GymExerciseIntelligence.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/GymExerciseIntelligence.swift)): Replaced raw mean subtraction with `2.5s` causal EMA gravity separation, leaky velocity integration (`tau = 0.65s`) on linear movements, and strict octave-guarded (`> 1.05x`) `10 Hz` ACF fundamental period refractory gating.
- **Held-Out Real `RecoFit` Test (`n=16` sets, 8 unseen subjects)**: **`MAE = 1.44`** (down from `8.12`, **5.64× reduction**), **`exact = 8/16 (50.0%)`** (vs `5/16`), **`within ±1 = 13/16 (81.2%)`** (vs `5/16`).
- **Separate Synthetic 12-Exercise Suite (`36` trials)**: **`36/36 (100.0%)`**, **`rep MAE = 0.67`**, **`within ±1 = 36/36 (100.0%)`**.

## 4. Production >2h Chunking, Verified Memory Complexity & Persistence

- **Memory & >2h Streaming ([PhysiologicalFeatureProvider.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/PhysiologicalFeatureProvider.swift))**: Eliminated `Array(deepFrames.suffix(7200))` slice copy and 2-hour truncation (`frameStart = max(0, deepFrames.count - 28_800)` = up to `8h`), wrapping each `300`-frame (`stride 240`) decode/analyze pass in `autoreleasepool` + explicit `removeAll(keepingCapacity: false)`. Verified complexity is `O(min(frames, 28_800))` caller input references + `O(300)` per-chunk decode working buffer (`~1.5 MB` peak, released each chunk) + `O(sets)` summary output.
- **Shadow Gym Persistence ([HistoryDatabase.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Band/HistoryDatabase.swift), [BandLink.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Band/BandLink.swift), [FirmwareImageLabView.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/FirmwareImageLabView.swift))**: Added `shadow_gym_set` SQLite table with `[minStart-60, maxEnd+60]` overlap deduplication (`persistShadowGymSets`) and keyset pagination (`queryShadowGymSets`, `limit <= 256`), wired to `BandLink.persistedShadowGymSets` (shadow-only).
