# V38 — Independent `RecoFit` Replication & Consolidated IPA/APK Master Ledger (`2027-01-01`)

> **Scope & Safety:** Independent second-dataset replication (`RecoFit`, `99` recordings, `43` subjects, `3` classes) of `AutoDetectionMode.restricted` (implemented in V37 PR `#807`), plus consolidated **`IPA_APK_MASTER_COVERAGE`**, **`CROSS_PLATFORM_CAPABILITY_MATRIX`**, **`NOVEL_DISCOVERY_LEDGER`**, and **`STRAP_IMPLEMENTATION_GAP_MATRIX`** across V35–V38. Zero proprietary weights, SDK code, auth/DRM/payment internals, or personal sensor data exported. Protected algorithms (`docs/ALGORITHM_FREEZE.md`) untouched.

## 1. Independent `RecoFit` Replication (`99` Recordings, `43` Subjects, `3` Classes)

Leave-one-subject-out (LOSO) evaluation of STRAP's existing `64D` and `70D` embeddings comparing unrestricted `ON` (`3` classes) vs template-constrained `RESTRICTED` (`2`-class workout pairs):

| Workout Pair | `n_in` | `64D` `ON` → `RESTRICTED` (`Δ`) | `70D` `ON` → `RESTRICTED` (`Δ`) |
| --- | ---: | --- | --- |
| `Chest Press (rack) \| Lateral Raise` | `66` | `66.7% → 83.3%` (**`+16.7 pp`**) | `65.2% → 81.8%` (**`+16.7 pp`**) |
| `Chest Press (rack) \| Squat Rack Shoulder Press` | `64` | `50.0% → 57.8%` (**`+7.8 pp`**) | `53.1% → 57.8%` (**`+4.7 pp`**) |
| `Lateral Raise \| Squat Rack Shoulder Press` | `68` | `73.5% → 86.8%` (**`+13.2 pp`**) | `63.2% → 79.4%` (**`+16.2 pp`**) |

- Baseline `ON` (`3` classes): `64D = 63.64% (63/99)`, `70D = 60.61% (60/99)`.
- **Cross-dataset summary (`MM-Fit` `#807` + `RecoFit` `#808` = `480` real wrist-IMU sets, `49` subjects):** These tables measure **offline LOSO nearest-centroid prototypes** on `64D`/`70D` embeddings (`+3.3 pp` to `+30.5 pp` on `MM-Fit`; `+4.7 pp` to `+16.7 pp` on `RecoFit`). They do **NOT** measure the shipped zero-shot production functions (`14D` `classify_exercise_window`, `70D` `classify_shadow_70d`, `56D`, `65D`); see the V39 P0 production-path audit in PR `#807` for shipped classifier accuracy and out-of-template false acceptance (`56.6%–100.0%` on heuristic `70D`).

## 2. `IPA_APK_MASTER_COVERAGE`

| Artifact | Status | SHA-256 | Analysis Coverage |
| --- | --- | --- | --- |
| iOS `WHOOP 5.78.0` (`772673`) | Present locally | `B920845500F53EA54F79F55C7A630AF384DCA1FE4A3634F5765FC08F77AD96FC` | Diffed vs `5.83.0` (`0` non-media changes; `4` CoreML models & `18` frameworks identical) |
| iOS `WHOOP 5.83.0` (`805928`) | Present locally + Ghidra | `A75FBE2FFAAB652472780369522724D3E5EBF04732675EBF7ED4ABE6F1EBA1B7` | Baseline for `5.84.0` full binary/strings/bundle diff + prior Ghidra docs on `origin/main` |
| iOS `WHOOP 5.84.0` (`817582`) | Present locally | `7384D1D0D72C641DFD4DDE4D4D6330A7D883FD4F8E96364A37C2893228F11151` | Complete `+6.52 MB` delta audited: `590` new physio idents, `96` new EN `.strings`, `11` new Swift classes across `6` physio modules; `WhoopHealth`/`WhoopSleepCoach`/`WhoopStrain`/`WhoopBloodPressure`/`WhoopECG`/`WhoopHealthspan`/`WhoopVO2` EN `.strings` **100% identical** to `5.83.0` |
| Android `5.483.0` (`709799`) | **ABSENT locally** | — | Prior DEX docs retained on `origin/main` (`ANDROID_54830_*`, `WHOOP_ANDROID_*`); no fresh APK available for diff |

## 3. `CROSS_PLATFORM_CAPABILITY_MATRIX` (iOS `5.84.0` vs Prior Android `5.483.0` Docs vs STRAP)

| Capability | iOS `5.84.0` | Android `5.483.0` (Prior Docs) | Computation Boundary | STRAP Status |
| --- | --- | --- | --- | --- |
| Strength exercise classifier + rep detector | CoreML `4` models (`MotionTracking_V2DetectionCoreML.bundle`) | TFLite (`Lt42/h;.d`, `Lc52/f;.d`) + encrypted bundle | On-device | Original clean-room (`whoop/gym_exercise_intelligence.py`, `GymExerciseIntelligence.swift`) |
| `HandStillExercises` / `ProxyExercises` | Added in `5.84.0` (`346` / `281`, lengths `1:34, 2:61, 3:186`) | Not reported in prior `5.483.0` docs | On-device metadata | Audited (V2, V3, V35 `#806`) |
| `MinimumRepThreshold` (default `3`) | New in `5.84.0` | Not reported in prior `5.483.0` docs | On-device gate | **`ALREADY_IMPLEMENTED`** (`minRepsPerSet = 3`); validated on `MM-Fit` (`100%` recall, `1.5%` rest FP) |
| `AutoDetectionMode.restricted` | New in `5.84.0` | Not reported in prior `5.483.0` docs | On-device gate | **IMPLEMENTED (Python + Swift parity spec in V37/V39 `#807`, uncompiled on Windows)** — opt-in only; see `#807` V39 P0 audit for shipped zero-shot vs LOSO prototype accuracy |
| `StrengthWorkout.RPE` (`1–10` RIR) / `PerSide` / `SetDetectedAlerter` | New in `5.84.0` | Not reported in prior `5.483.0` docs | On-device UX/metadata | **Model/hook implemented in V39 `#807`** (`SetEffortRPE`, `compute_manual_set_volume_kg`, `RestCountdownTimer`, `WorkSet.rpe`/`perSide`, `onSetDetected`) |
| `LiveStepsSessionGate` / `LiveStepsDisplaySampler` | New in `5.84.0` | Not reported in prior `5.483.0` docs | On-device BLE gate | **Session gate `ALREADY_IMPLEMENTED`** (`WorkoutLiveActivityCoordinator.swift`, `WorkoutRecorder.swift`); in-app `WorkoutLivePages.swift` row added in V39 `#807` (historical steps remain protected) |
| `GPSLocationFilter` | New class in `5.84.0` | — | On-device filter | Concept `ALREADY_IMPLEMENTED` (`GPSRunRecorder.swift`, `WorkoutRecorder.swift`) |
| `ActivityOptimalStrainStore` / `StartActivityStrainResponse` | New in `5.84.0` | Server DTO | **Server DTO cache** | Out of scope (no server backend) |
| `SleepStageAnnotationCard` / `nap_hr_metrics` | New in `5.84.0` (`SleepDetailsStateMapper`) | Server DTO | **Server / UI rendering** | Informational only |
| `R18` / `R20` / `R21` / `R22` / `R26` / `R16` / `R17` parsers | Decoded | Decoded (prior DEX docs) | On-device BLE | Implemented + verified across `origin/main` + `#774`–`#805` |

## 4. `NOVEL_DISCOVERY_LEDGER` & `STRAP_IMPLEMENTATION_GAP_MATRIX` (V35–V38)
- **PR `#806` (V35):** `5.78 → 5.83 → 5.84` IPA delta (`0beb767749bec62b175858d17a4af9df3f652f40`).
- **PR `#807` (V36–V37):** `11` new `5.84.0` Swift classes + `allowed_exercises` opt-in implementation + `MM-Fit` LOSO (`6/6` subjects, `+3.3..+30.5 pp`) + `min_reps = 3` validation (`8311bee55b268978b47f600bfaa97a0ec1a267a6`, `60/60 OK`).
- **PR `#808` (V38):** Independent `RecoFit` replication (`43` subjects, `+4.7..+16.7 pp`) + consolidated IPA/APK master coverage & cross-platform matrices.
- **Note on `DeferredHeartRateSampleStream`:** Checked and confirmed `ALREADY_IN_5.83` (not claimed as new).

## 5. Remaining Externally Blocked Questions
- Android `5.483.0` APK binary absent locally (no fresh diff possible).
- `50.43.1.0`/`50.44.1.0` firmware binaries absent locally.
- Server-side `OptimalStrain`, `Healthspan`, `VO2 Max`, `SleepStageAnnotation`, and `nap_hr_metrics` scoring models reside off-device.
- HeartKey `R17 inner[21..22]` units/scale (all `44` local `50.44.1.0` frames carry `0xFFFF`).
- Physical Red/IR LED slot mux (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`) & clinical ECG/PSG ground truth.
- Local macOS `xcodebuild`/`XCTest` runner for compiling/testing Swift parity edits (`GymExerciseIntelligence.swift` `allowedExercises`, `#792`/`#793` UI wiring).
