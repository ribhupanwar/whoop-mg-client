# WHOOP Automatic Sport Classifier — Deep Reverse Engineering Report

**Document ID:** `docs/research/WHOOP_AUTO_SPORT_CLASSIFIER_DEEP_RE_20261216.md`  
**Target Repository:** `ribhupanwar/whoop-mg-client` (STRAP)  
**Date:** December 16, 2026  
**Analyzed Artifacts:** WHOOP iOS 5.83.0 (SHA256: c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e), Firmware 50.41.1.0 (SHA256: 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80), Android APK (local artifacts)

---

## 1. Executive Summary

**The original WHOOP general automatic sport classifier has not been recovered in the inspected local paths.** WHOOP publicly documents 45 recognized automatic activity types; the legacy ID catalog is a separate vocabulary, not a verified deployed model output list (see [V59](WHOOP_WAD_PUBLIC_TAXONOMY_V59_20261214.md)).

The strongest supported hypothesis is a distinct backend-associated processing stage. The inspected firmware supplies motion features and limited gait, and the iOS app has confirmed exercise/rep models and result consumers. The available negative local evidence and positive server-visible results do not establish that general classification is exclusively remote or reveal its exact producer. This evidence-scope correction was added in the CP17–19 research batch.

---

## 2. Evidence by Component

### 2.1 Firmware 50.41.1.0 — Hardware Gait Only

| Finding | Evidence | Confidence |
|---------|----------|------------|
| **POWER_ACTIVITY_CLASS register (0xa0)** | TDK ICM-45686 AN-000478 §4.2.4; firmware reads at 0x1c5ea via 0x79b4c | HIGH |
| **Gait vocabulary** | 0=unknown, 1=walk, 2=run, others reserved → R18 inner[55] maps >2 to 255 | HIGH |
| **No qualified multi-sport ID writer in inspected path** | Bounded Ghidra scan: 0 direct class-store candidates at +0x1a15; only tuple loads | HIGH for scoped observation |
| **Raw motion features (R21)** | 100 Hz accel/gyro → shared RAM 0x1009c2a0/0x1009c430/0x1009c5c0/0x1009c750 (100 floats each) | HIGH |
| **Downstream ML consumers** | (1) 51-input step counter → R18 inner[56]; (2) 45-input HR scalar (45→15→10→10→1) | HIGH |
| **R22 tag-6 copy** | Reads same class byte at context+0x1a15 for tag-6 inner[17] | HIGH |

**Conclusion:** The inspected firmware path produces hardware gait and motion features. No writer of general cycling, elliptical, rowing or strength sport IDs was qualified in the scoped analysis; this is not an exhaustive absence proof.

### 2.2 iOS App 5.83.0 — Result Consumers, Exercise/Rep Models

| Finding | Evidence | Confidence |
|---------|----------|------------|
| **ActivityClassifier.mlmodelc** | 245 classes, 2,465,792-byte weights, 2450×256 Float32 centroids, input 100×9 | HIGH |
| **RepDetector.mlmodelc** | 206 classes, 1,310,720-byte weights, input 300×11 | HIGH |
| **Model purpose** | Exercise embedding classification & repetition detection (gym/resistance) | HIGH |
| **sports.json** | 8-entry catalog subset (id, name, category, has_gps, icon_url, etc.) | HIGH |
| **workout-rawhr.csv** | 3036 rows HR data (x,y), no sport labels | HIGH |
| **Result DTOs (consumers)** | `NewWorkoutDTO.sportId` (Int64?) decoded at 0x1031ea910; `PillarActivityModel.sportId` at +0x88 | HIGH |
| **Preferences** | `auto_detect_workout` and `auto_classify_workout` are distinct flags (0x10aa42144) | HIGH |
| **Server suggestion API** | `PredicatedActivitiesModel.items` → design-model decoder 0x102cd6d70; UI suggestions only | HIGH |
| **No qualified local multi-sport inference in selected direct-call scan** | `predictionFromFeatures:error:` had 2 direct owners (exercise and rep); other indirect/custom/dynamic paths are not excluded | HIGH for scoped observation |
| **ActivityTypeResponse** | String codec (activityType), not sport enum; from network response | HIGH |

**Conclusion:** iOS app bundles **exercise/rep CoreML models** (245/206 classes), consumes sportId from DTOs, and receives server-driven suggestions. No local 45-sport classifier found.

### 2.3 Android APK — Not Investigated

No local Android artifacts were analyzed in this December 16 investigation. Separate earlier pinned Android work did analyze the APK, with positive evidence for exercise/rep inference and set-prediction saving, not general sport inference; see [Android original inference boundary](WHOOP_ANDROID_ORIGINAL_INFERENCE_AND_STRENGTH_PREDICTION_BOUNDARY_20261215.md).

### 2.4 Backend/Cloud — Indicated by Public Documentation & API

| Finding | Evidence | Confidence |
|---------|----------|------------|
| **Post-workout processing** | WHOOP support: "Automatic and Manual Activity Detection" describes post-workout logging | MEDIUM |
| **Complete-session processing** | WHOOP technical: "How WHOOP detects and labels your workouts" distinguishes detection from classification, cites history/context/personal HR | MEDIUM |
| **Server suggestion API** | `PredicatedActivitiesModel` returned from network; design-model decoder, not local inference | HIGH |
| **GetSportsListRequest** | Takes countryCode parameter (0x10022bb94 constructs "countryCode"/"US" pair) | HIGH |
| **No additional known compiled model root in filename census** | IPA member-name inventory: four CoreML roots (ActivityClassifier×2, RepDetector×2); embedded, unnamed or runtime assets are not excluded | HIGH for scoped inventory |

**Conclusion:** Behavioral descriptions and API contracts support the backend-associated hypothesis. They do not establish actual execution placement or exact label production.

---

## 3. Sport Taxonomy Reference (WHOOP Legacy)

| Sport ID | Name | STRAP ActivityKind |
|----------|------|-------------------|
| 0 | Running | run |
| 1 | Cycling | cycling |
| 18 | Rowing | rowing |
| 45 | Weightlifting | weightlifting |
| 48 | Functional Fitness | functionalFitness |
| 63 | Walking | walk |
| 65 | Elliptical | elliptical |
| 66 | Stairmaster | stairClimber |
| 96 | HIIT | hiit |
| 97 | Spin | spin |
| 123 | Strength Trainer | strengthTraining |
| 126 | Assault Bike | assaultBike |

*Source: https://developer.whoop.com/docs/developing/user-data/workout/ (legacy), verified in `ActivityIconRegistry.importedSports` (121 entries)*

---

## 4. Automatic Activity Detection Pathways

### 4.1 Firmware → App Data Flow
```
ICM-45686 POWER_ACTIVITY_CLASS (0xa0)
    → Firmware context+0x1a15 (packed: count@+0, cadence@+2, class@+3)
    → R18 inner[55] (0/1/2/255) & R22 tag-6 inner[17] (raw)
    → R21 100 Hz accel/gyro → shared RAM (X/Y/Z/mag 100×Float32)
    → Firmware ML: (a) 51-input step counter; (b) 45-input HR scalar (45→15→10→10→1)
    → BLE: V18/V19/V21 packets → iOS app
```

### 4.2 iOS App Consumption
```
V18/V21 samples → ActivityDetect.detect() [STRAP heuristic: cadence + HR gates]
    → ActivitySession {kind: "run"/"walk"/"workout"/"cardio", sportID: nil}
    → mergeDetected() → UserDefaults "strap.detected.activities.v1"
    → Separate from WhoopWorkout (API-imported, has sportID)
```

### 4.3 Server-Driven Suggestion Path
```
Network → PredicatedActivitiesModel.items [AnyDesignSystemModel]
    → Decoder 0x102cd6d70 (registry lookup → generic KeyedDecodingContainer.decode)
    → PillarActivityModel {sportId: Int64?, internalName, during, ...}
    → UI suggestion list (PredicatedActivitiesItemReducer 0x107314b2c)
    → Edit flow uses internalName + during, NOT sportId (0x107315328)
```

---

## 5. Key Negative Findings (What Was NOT Found)

| Claim | Evidence Against |
|-------|------------------|
| Firmware produces cycling/elliptical/strength sport IDs | 0 class-store candidates; gait vocabulary only 0/1/2 |
| iOS ActivityClassifier.mlmodelc = 45-sport WAD | 245 classes = gym exercises; input 100×9 ≠ general sport |
| iOS RepDetector.mlmodelc = general classifier | 206 classes = repetitions; input 300×11 |
| Local multi-sport inference in suggestion API | Only 2 `predictionFromFeatures:error:` owners (exercise + rep) |
| ActivityTypeResponse = sport enum | String field `activityType`; Decodable witness at 0x1071483d0 |
| sports.json = classifier label map | 8 entries only; catalog subset, no confidence/probability fields |
| workout-rawhr.csv = training data | 3036 rows HR only (x,y); no sport labels |

---

## 6. Confidence Assessment

| Question | Answer | Confidence |
|----------|--------|------------|
| Does firmware produce general sport IDs? | No general writer qualified in inspected paths | Unresolved beyond scope |
| Does iOS app run general 45-type classifier locally? | No such inference qualified in selected direct-call/resource scans | Unresolved beyond scope |
| Does Android app run general classifier locally? | Unknown; prior separate scoped scan found exercise/rep inference, not general producer | Unresolved |
| Does backend run general classifier? | **Indicated** — public docs + server suggestion API | MEDIUM |
| Where is sportId assigned for auto-detected workouts? | Actual producer unresolved; backend-associated processing is a supported hypothesis | MEDIUM hypothesis |
| Can STRAP provide independent local activity classification? | Yes in principle, subject to independent training and held-out physical validation; exact vendor parity unproven | Research |

---

## 7. Implications for STRAP

1. **Do not assume execution placement** — the backend-associated hypothesis is currently strongest, but the original producer remains unresolved.
2. **STRAP's current heuristic** (cadence ≥140→run, ≥100→walk, HR+motion gates, 10-min walk floor) is a reasonable approximation but **not** the original algorithm.
3. **Firmware provides raw features** (R21 100 Hz IMU, R22 tag-6) that could feed a local classifier if implemented with appropriate model.
4. **Exercise/rep models are separate** from general sport classification — they classify 245 gym exercises and 206 rep types.
5. **Auto-detection preferences are distinct** — `auto_detect_workout` (detection) vs `auto_classify_workout` (classification) are separate user settings.
6. **No model weights or training data** were recovered; any local replication would require independent model development.

---

## 8. Evidence References

| Diagnostic Log | Key Findings |
|----------------|--------------|
| `firmware-gait-writers.log` | 0 class-store candidates; gait tuple loads at +0xa12..+0xa15; pointer slot 0x1009213c |
| `firmware-ghidra-index-5830.log` | Firmware symbols (FirmwareUpdatesInteractor, etc.); no sport classifier symbols |
| `ipa-sport-results.log` | 17 sport_prediction_metadata types; NewWorkoutDTO, PillarActivityModel, ActivityDetectionPreferences |
| `ipa-activity-owners.log` | `autoActivityRecs`, `saveWADActivity`, `startGhostActivity`, `MotionTrackingOrchestrator` |
| `ipa-packet-index-5830.log` | SIP/Research packet structures |
| `wad-ipa-sport-contract-v56.log` | WHPSportId (Int), ActivityTypeResponse (String), GetSportsListRequest (URL) |
| `wad-ipa-sport-upstream-v57.log` | ActivityTypeResponse Decodable witness 0x1071483d0; sportsListRequest with countryCode |
| `wad-ipa-resource-schema-v62.log` | sports.json (8 entries), workout-rawhr.csv (3036 rows) |
| `wad-ipa-alternate-inference-v62.log` | Only 2 `predictionFromFeatures:error:` owners (exercise centroid 0x106ac0640, rep 0x106ac1f2c) |
| `WHOOP_5802_ACTIVITY_FORENSICS.md` | Running/walking auto-detection: cadence + HR gates; duplicate suppression |
| `ACTIVITY_GENERAL_SPORT_PRODUCER_TRACE_20261214.md` | Owner report: call_chain_verified=false, general_classifier_location_verified=false |
| `FIRMWARE_GAIT_PRODUCER_TRACE_20261214.md` | Hardware gait producer resolved; general WAD boundary separate |

---

## 9. Conclusion

**The original general automatic sport-ID producer remains unrecovered.** The inspected firmware gait path, iOS exercise/rep prediction routes and result DTOs establish separate components; backend-visible outcomes do not prove server-exclusive inference. The prior [auxiliary executable census](WHOOP_IPA_AUXILIARY_EXECUTABLE_GENERAL_SPORT_CENSUS_20261215.md) and [producer trace](ACTIVITY_GENERAL_SPORT_PRODUCER_TRACE_20261214.md) preserve these limitations.

**Recommendation:** Develop and validate STRAP's independent local classifier with properly licensed data and independently annotated physical workouts. Treat imported WHOOP labels as agreement references unless their first automatic, unedited provenance is separately verified. Do not claim vendor parity, import proprietary models or infer exact original thresholds from public descriptions.

---

*End of Report*