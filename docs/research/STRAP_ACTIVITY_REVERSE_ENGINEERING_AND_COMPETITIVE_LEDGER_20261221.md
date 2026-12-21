# STRAP Autonomous Activity Intelligence — Reverse Engineering Ledger, Competitive Matrix & Dataset Manifests

**Date:** 2026-12-21  
**Target Repository:** `ribhupanwar/whoop-mg-client`  
**Baseline Commit:** `6711c6b2`  
**Scope:** Authorized clean-room research ledger, competitive requirements matrix, and dataset integrity manifests. No proprietary weights, private captures, or personal raw records are included.

---

## 1. Reverse Engineering Evidence Ledger (Separated by Epistemic Status)

### 1.1 Confirmed Producers (Observed Direct Hardware/Firmware/App Writes)
- **ICM-45686 Hardware Step & Gait Producer (`50.41.1.0`):** Firmware reads TDK ICM-45686 `POWER_ACTIVITY_CLASS` (`0xA0`) and cadence quarter-sample period (`0x9F`) via `0x79b44..0x79b50` (`0x1c5e0`, `0x1c5ea`), packing into `context+0x1a14..0x1a15` (`0x4c060`, `0x4ec3c`). Vocab: `0=unknown, 1=walk, 2=run`; R18 `inner[55]` maps values `>2` to `255` (`0x4f35c..0x4f4fa`). Cadence conversion: `12,000 / raw_byte` spm (50 Hz eDMP pedometer under both 100 Hz and 400 Hz IMU profiles).
- **R18 Step Counter & Provenance (`50.41.1.0`):** Firmware runs an embedded 51-input step selector (`51->32->32->1` MLP at `0x162010`, threshold `0.24`, alpha `0.70`) and writes `inner[56]` (`0x00` = hardware eDMP, `0x10` = software MLP override).
- **R21 100 Hz 6-DOF IMU Producer (`50.41.1.0` & live `50.44.1.0`):** Direct serializer at `0x4f694` emits 1,232-byte payload (`0x2F` history / `0x2B` live, rev 21): up to 100 int16 accel samples (`1/4096 g/LSB`) at `inner[20..619]` and up to 100 int16 gyro samples (`2000/32768 dps/LSB`) at `inner[632..1231]`. Live `50.44.1.0` captures (`mg-activity-motion-20261215-153303.log`, `firmware-imu-research.log`) verify 100/100 full frames and startup 100/0 or 99/99 frames with identical header metadata (`4, 100, 3, 0, 100, 5, 2`).
- **R22 Tag-6 25 Hz Fallback Producer (`50.41.1.0`):** Writer `0x68a74` downsamples/subsamples 25 values/axis from the same raw 3-axis arrays (`+0x155a/+0x1622/+0x16ea`) and copies class byte (`+4`) and cadence period (`+159`).
- **R18 Spectral Harmonic & Orientation Producer (`50.41.1.0`):** Function `0x000b4074` computes 25 Hz optical motion-harmonic peak bin at `inner[97]` (`bin * 25/2048 * 60 = 0.732421875 cpm/bin`, clamped via `0x0a8b24`). Function `0x000b2574` computes 5s orientation shifts (`0.20g`, `0.12g` thresholds) and stationary flatness (`0.10g`).
- **iOS 5.83.0 & Android 5.483.0 Strength Exercise & Rep Producers:**
  - iOS `WHOOP 5.83.0` (`sha256: c2c49c27...`): `MotionTracking_V2DetectionCoreML.bundle` contains `ActivityClassifier.mlmodelc` (245 gym exercise classes, input `100x9`, `2450x256` centroids) and `RepDetector.mlmodelc` (206 classes, input `300x11`). Only 2 direct `predictionFromFeatures:error:` call owners (`0x106ac0640` exercise, `0x106ac1f2c` rep). Motion fusion (`0x106a8c05c`) supports Madgwick and Mahony quaternion modes + 4th-order Butterworth (`min(0.45*fs, 20) Hz`) resampling to 50 Hz.
  - Android `5.483.0` (`sha256: 7c2bc7d1...`): TFLite (`Lz42/b;.f`) has exactly 2 direct callers: `Lt42/h;.d` (`EMBEDDING`, `NOISE_PROBABILITY`, `CLASS_LOGIT` -> exercise classifier) and `Lc52/f;.d` (`OBJ_PROB`, `OFFSET`, `WIDTH`, `PHASE_PROBS` -> rep detector), feeding `StrengthWorkoutSaveSet.autoDetectionMetadata` (`topPredictions`, `detectedReps`, `detectionStartedAt`, `detectionEndedAt`) in `Lpq2/y0;.g`.

### 1.2 Confirmed Consumers (DTOs, Storage, UI, Network)
- **iOS 5.83.0 WAD DTOs & Preferences:** `NewWorkoutDTO.sportId` (`0x10a92205c`), `PillarActivityModel.sportId` (`0x10a9b67ec`), `PredicatedActivitiesModel.items` (server-driven suggestions decoded via `0x102cd6d70`), `ProcessNowFeature.saveWADActivity` (`0x10a985814`), and distinct preference flags `auto_detect_workout` vs `auto_classify_workout` (`0x10aa42144`).
- **Android 5.483.0 Consumers:** `Workout`, `WorkoutRollup`, `StartActivitySportModel`, `PostWorkoutDto` consume `sportId` from server/parcel/UI selection (`SportDto.toSport`, `CreateActivityResponse`).
- **STRAP App Consumers:** `PhysiologicalFeatureProvider.evaluateContinuousActivityAndGym` -> `ContinuousActivityIntelligence.detect` + `GymExerciseIntelligence.analyzeSession` -> `HistoryDatabase.persistContinuousWorkouts` / `persistShadowGymSets` -> `AppStore.userFacingActivitySession` (shadow-gated `"workout"` for multi-sport, `"walk"`/`"run"` for locomotion).

### 1.3 Confirmed Enumerations & Mappings
- WHOOP legacy public sport catalog: 121 entries in `ActivityIconRegistry.importedSports`, of which 45 are publicly documented auto-detected activity types (`whoop_auto_sport_taxonomy_v59.json`). Generic manual/auto placeholder uses `sport_id = -1`.
- Firmware `PCONF` A/B table (`0x166fc0`): 31 entries including `enable_r22_packets`, `enable_pdaf_walk_det`, `enable_maverick_model`, `enable_passive_strap_fit_gen5`.

### 1.4 Correlated Signals
- `R18 inner[97]` (`spectral_peak_cpm`): correlates with dominant rhythmic motion frequency (`0.7324 cpm/bin`), useful when R21 is absent, though subject to optical-motion interference.
- `R18 inner[55]` (`activity_class`): hardware walk/run gait indicator, but remains `0` (`unknown`) during stationary strength training, cycling, rowing, and elliptical, and cadence byte `inner[51]` can hold stale nonzero values while stationary.
- `R26` (76 bytes, 25 Hz optical + 100 Hz/25 Hz accel summary): primary optical waveform quality context; never used to fabricate missing 6-axis gyro.

### 1.5 Hypotheses & Rejected Hypotheses
- **Supported Hypothesis (General Sport Classifier Placement):** General 45-sport classification in WHOOP is plausibly backend-associated (using HR, movement, strain, and personal context over complete sessions), while client CoreML/TFLite models handle strength exercise & repetition tracking. STRAP must NOT rely on any external server and therefore builds an **independent, 100% local multi-stage ML + physics engine** on R21/R22/R18.
- **Rejected Hypotheses:**
  - *Rejected:* `R18 inner[55]` encodes multi-sport IDs (`cycling`, `elliptical`, `strength`). (Refuted: ICM-45686 register `0xA0` only emits 0/1/2).
  - *Rejected:* `ActivityClassifier.mlmodelc` / `RepDetector.mlmodelc` is the 45-sport general WAD classifier. (Refuted: 245/206 resistance exercise classes & `100x9`/`300x11` strength-set contracts).
  - *Rejected:* Firmware `50.41.1.0` produces R19/R24/R25/R28 general sport packets. (Refuted: exact 7-wrapper census at `0x00098bfc` covers only R16, R17, R18, R20, R21, R22, R26).
  - *Rejected:* `R22` is actively emitted in all live `50.44.1.0` sessions. (Observed 0 R22 frames in retained `50.44.1.0` captures `firmware-imu-research.log`, `mg-activity-motion-20261215-153303.log`, and `95D19041` `revision_evidence`, which had R20/R21/R26 only).

---

## 2. Competitive Research Evidence Matrix (Verified Public Sources Only)

| Platform / System | Sensors Used | Onset / Offset & Min Duration | Contextual / Personalization | Unknown Rejection & Top-k | Strength & Rep Counting | Processing Location |
|---|---|---|---|---|---|---|
| **WHOOP 5.0 / MG** ([Support](https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection), [Locker](https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/)) | 100 Hz IMU (accel+gyro) + PPG HR + Strain | Post-workout logging; ~15+ min historical auto-detect / complete-session bounds; MotionTrace Dec 2026 | Uses personal HR zones, history, and activity context | 45 documented auto types; presents **top-3 suggestions** when uncertain | Strength Trainer / MotionTrace: local CoreML `ActivityClassifier` (245) + `RepDetector` (206) | Hybrid: client exercise/rep models + cloud-associated general WAD |
| **Garmin Move IQ / FIT** ([Move IQ](https://support.garmin.com/en-ZA/?faq=zgFpy8MShkArqAxCug5wC6), [FIT SDK](https://developer.garmin.com/fit/)) | Wrist accel + gyro + optical HR (+ GPS on Auto-Start) | **10 min continuous movement** minimum for Move IQ event; Auto-Start/Stop for running/walking | User-configurable Auto-Start thresholds; FIT `sport` + `sub_sport` hierarchy | Non-qualifying bursts stay steps/Intensity Minutes, not workout events | Manual Strength profile on watches counts reps/sets via wrist IMU & auto-detects some exercises | On-device (watch) + Garmin Connect timeline |
| **Apple Watch (watchOS)** ([Support](https://support.apple.com/en-in/guide/watch/apde0be691be/watchos), [CoreMotion](https://developer.apple.com/documentation/coremotion)) | Wrist accel+gyro, HR, barometric altimeter, GPS | **Start / Resume / End Workout Reminders** after several min of brisk sustained motion with **retroactive credit** from onset | `CMMotionActivity` + personalized stride/HR calibration; HealthKit `HKWorkoutActivityType` | Prompt-and-confirm prevents silent false workouts from daily chores | Third-party / CoreMotion APIs; native Workout app uses manual Strength without auto-exercise naming | On-device (Apple Watch + CoreMotion) |
| **Fitbit / Google Health** ([Google Support](https://support.google.com/googlehealth/answer/14237206)) | Wrist 3-axis/6-axis IMU + continuous HR | SmartTrack: user-adjustable **10–15+ min** min duration per sport | Per-sport enable/disable & duration customization in app | Rejects brief chores below duration floor; logs generic "Aerobic Workout" when ambiguous | No native per-exercise auto-naming / rep counting | On-device + Google Health/Fitbit sync |
| **Oura Ring** ([Oura Support](https://support.ouraring.com/hc/en-us/articles/360063022993-Automatic-Activity-Detection)) | Ring 3D accel + PPG HR + NTC temp | **>= 10 min** sustained activity threshold | Learns from user-confirmed / edited activity tags over time | Logs unconfirmed/uncertain bouts as confirmable/editable suggestions (40+ tags) | Manual tagging for strength; no automated rep counting | Hybrid (ring buffering + app/cloud AAD) |
| **Samsung Galaxy Watch** ([Samsung Support](https://www.samsung.com/us/support/answer/ANS00083601/)) | Wrist accel+gyro + PPG HR + GPS | **10 min continuous** rule with **retroactive onset credit** + auto-pause/end | Per-activity toggles in Samsung Health | Silent logging or prompt depending on sport | Auto-detects "Dynamic Workout" / rowing / elliptical; manual set/rep tracking | On-device |
| **Amazfit / Zepp** ([Zepp ExerSense](https://www.zepp.com/)) | Wrist IMU + BioTracker HR | Adjustable **Sensitivity** (Standard/High) rather than fixed 10-min timer | Sensitivity + silent vs alert mode | Restricts auto-detect to 8 high-confidence sports (walk, run, treadmill, cycling, elliptical, rower, swim) | Separate Strength Training mode counts reps/muscle groups | On-device |
| **Huawei Watch (TruSport)** | Wrist IMU + TruSeen HR | Sustained intensity & posture matching (~few min brisk) | Prompt confirmation before full session recording | Rejects incidental motion via posture+HR gate | Limited to basic cardio prompts; manual strength | On-device |
| **Polar** | Wrist IMU + Precision Prime HR | Primarily manual start/stop; passive 24/7 activity intensity zones | Training Load Pro / FitSpark | Avoids aggressive auto-workout logging to preserve training load accuracy | Manual strength timer/HR only | On-device + Polar Flow |

**Key Engineering Takeaways for STRAP:**
1. **Prompt / Retroactive Credit + Causal Confirmation:** Confirm quickly (60–75s causal confirmation with retroactive onset backscan to true physical start, never waiting 10 min to start tracking, while gating user-facing auto-save on minimum duration + false-positive defenses!).
2. **Confidence-Calibrated Unknown Rejection + Top-3 Candidates:** Never force a sport label when wrist IMU cannot separate two modes (e.g., cycling vs stationary handlebar elliptical, or shoulder press vs push press); provide calibrated `top_candidates[:3]` + Level-1 family fallback (`cyclic_cardio`, `locomotion`, `strength_training`).
3. **100% Local Privacy & Deterministic Replay:** All inference, open-set calibration, unknown-cluster discovery, and bounded user personalization stay strictly on-device with deterministic replay across live and historical backfill.

---

## 3. Dataset Manifests & Verified Integrity Hashes

| Dataset | Local Path | Role | Sensor Placement & Verified Units / Rate | Archive Size & SHA-256 | Subjects / Splits |
|---|---|---|---|---|---|
| **UCI DSADS** | `C:\STRAP-MCP\datasets\dsads\dsads.zip` | Primary Cardio + Daily + OOD | Right lower arm (`cols 9:15`), 25 Hz; accel `m/s^2 -> /9.80665 g`, gyro `rad/s -> *180/pi dps` | `170,800,010` B, `f42ad7744ecf14151c9fa3a86dfb5b24de9d7cb7ffe956ef5de242983459c77e` | 8 subjects; 4-fold subject-disjoint CV (4 train / 2 cal / 2 test) |
| **UCI MHEALTH** | `C:\STRAP-MCP\datasets\mhealth\mhealth.zip` | Cross-Dataset Transfer + Transitions | Right wrist (`cols 14:20`), 50 Hz; accel `m/s^2 -> g`, gyro `rad/s -> dps` (verified max `8.34 rad/s`, overriding README typo) | `75,567,983` B, `16ad0ce709f3f00df18f348610d15bce0884b79e2143f57f446493673f02b8e0` | 10 subjects; zero-shot cross-dataset evaluation |
| **MM-Fit** | `C:\STRAP-MCP\datasets\mmfit\` | Primary Gym + Stage E Reps + `@outside` | Right smartwatch (`sw_r_acc/gyr`), 100->50 Hz; accel `m/s^2 -> g`, gyro `rad/s -> dps` | 58 SHA-256-pinned files in `tools/mmfit_right_wrist.sha256` | 6 dev subjects (16 sessions, 477 sets): `TRAIN={0,1,5,6}`, `CAL={7,8}` |
| **Microsoft RecoFit** | `C:\STRAP-MCP\datasets\recofit\` | Multi-Subject Gym + Varied Rep Counting (5–22) | Forearm/wrist 6-DOF IMU, 50 Hz, already `g` & `dps` | `recordings.csv` (`8399904a...`), `samples.csv` (`83d686b2...`) | 43 subjects, 99 recordings (94 qualified), modulo-5 person-disjoint |
| **uLift** | `C:\STRAP-MCP\datasets\ulift\` | Accel-Only Fallback Gym & Reps | Wrist 3-axis accel, ~100->50 Hz, `m/s^2 -> g` | 20 subjects (`Subject105..571`), 15 annotated `.info/.csv` sets | 15 sets (`SQUAT`, `PUSH_PRESS`, `BB_MILITARY_PRESS`) |
| **GeoTec sp-sw-har** | `C:\STRAP-MCP\datasets\geotec_tug.zip` | Free-Living Wrist Hard Negatives | Smartwatch wrist (`_sw.csv`), ~100->25 Hz, `m/s^2 -> g`, `rad/s -> dps` | `29,414,305` B, `5aa130f1d2563dceff980f7ddea1c1145eecb09d910afa60b8442eb355d8bb4b` | 223 wrist streams (sitting, standing, walking, turning) |
| **Retained MG Hardware** | Local private captures (`diag-dec10`, `95D19041`, `50.44.1.0` logs) | Native MG Replay & Free-Living FP Audit | WHOOP MG band (R21 100 Hz 6-DOF, R18 1 Hz, R26 25 Hz) | Never committed (private) | 20,163s R21 continuous (Dec 3) + 1.75M R18 rows (28 days) |
