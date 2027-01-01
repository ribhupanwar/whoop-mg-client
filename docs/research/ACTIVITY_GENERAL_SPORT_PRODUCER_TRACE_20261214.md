# WHOOP general sport detection versus exercise-model path — producer trace

## Scope

Follow the original general activity classification and boundary producer, not the independent public-data classifier. This pass makes no production changes, imports no vendor model or weights, and performs no band or firmware writes.

## Pinned 5.83.0 executable metadata

Read bounded windows of owner-generated ipa-sport-results.log (127706 bytes; report format STRAP_IPA_SPORT_RESULT_OWNERS_V1) and ipa-activity-owners.log through STRAP-PC. The reports identify executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e, UUID 7d27f95d22943589ad243d802639e394. These are retained metadata reports, not a fresh complete executable scan.

| Qualified owner | Descriptor VA | Selected fields |
| --- | --- | --- |
| Whoop.NewWorkoutDTO | 0x10a92205c | sportId, during, autoDetected, source, state |
| WhoopActivities.CoreDetailsActivityBody | 0x10aa13ae8 | sportId, startTime, endTime, gpsEnabled |
| WhoopActivities.PostActivityData | 0x10aa13b20 | during, timezoneOffset, sportId, source, gpsEnabled |
| WhoopDesignModels.PillarActivityModel | 0x10a9b67ec | startTime, endTime, sportId, detectedActivityMetadata |
| WhoopActivityDetectionSettings.ActivityDetectionPreferences | 0x10aa42144 | user_id, auto_detect_sleep, auto_detect_workout, auto_classify_workout |
| WhoopActivityDetectionSettings.ActivityDetectionPreferencesUpdateRequest | 0x10aa41f7c | activityDetectionPreferencesUpdate |
| WhoopActivityDetectionSettings.ActivityDetectionSettingsService | 0x10aa41fd0 | no reflected fields |
| WhoopActivityDetectionSettings.ActivityDetectionSettingsFeatureFlag | 0x10aa42014 | use10MinutesActivityDetectionGraph |
| WhoopDataSyncing.ProcessNowFeature | 0x10a985814 | saveWADActivity (one case among other process triggers) |

The two preference names are distinct. The result DTOs and process/save case identify relevant consumers/transport leads, not the classifier implementation or execution location. The settings flag is a graph/UI lead, not a verified 10-minute runtime threshold. The owner report explicitly marks call_chain_verified and general_classifier_location_verified false. A live xref query on preference accessor 0x1077f9564 failed; no negative conclusion follows.

## Fresh firmware pointer-path verification

Reference image 50.41.1.0 SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Retained firmware-gait-writers.log lists literal pool offsets 0x4754c and 0x479bc as 0x1009213c, two PC-relative loads, zero direct class-store candidates in its bounded scan. The following were independently checked via fresh Thumb reads:

- File 0x47482 loads the literal at 0x4754c. At 0x47484..0x47486, the word at r5+4 is stored through that pointer. Thus this path assigns the slot used by the later processing call.
- File 0x476d8 loads the second literal at 0x479bc, dereferences it, and passes context+0x1c to 0x1ea0 at 0x476de.
- File 0x476e4..0x476ee loads the context again and copies a byte from r4+0x21b to context+0x1a40. When r4+0x219 is nonzero, 0x476fa calls 0x58dd8 with the context and a literal-derived second argument. This independently corroborates the processing-call route in the R22 reference report.
- No class-byte writer was found by these reads. Context+0x1a40 is not context+0x1a15. No semantic identification of either input state byte follows from the store. No evidence equates the limited R18 inner[55] code to a multi-sport ID.

Base-zero Ghidra function reads at 0x47482 and 0x58dd8 returned no indexed function. Rebased static mapping and runtime pointer validity on installed 50.44.1.0 remain separate questions. No new labelled physical capture or runtime verification.

## Public corroboration (not executable evidence)

WHOOP's [May 4, 2026 support guide](https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection) describes detection using HR, movement and strain, post-workout logging, 45 supported classification types and top-three suggestions for uncertain labels. Its [May 20, 2026 technical overview](https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/) distinguishes detection from classification, describes history/context/personal HR as additional inputs, and explains complete-session processing. These are behavioral descriptions, not a recovered model, exact threshold or deployment architecture. Its [December 1, 2026 MotionTrace announcement](https://www.whoop.com/us/en/press-center/whoop-unveils-the-future-of-strength-training-with-whoop-motiontrace-automatic-exercise-detection/) separately describes planned strength-exercise/rep/set recognition. Do not assume bundled MotionTracking exercise artifacts implement the 45-type general classifier.

## Next evidence gate

Trace actual callers of the source/during/sportId result-construction paths and the WAD process route; reconstruct the firmware context initializer and writes reachable through the context pointer, including pointer-adjusted/indirect stores. Resolve whether general classification is performed on band, on phone, or remotely before implementing an original-mechanism claim. Do not make further public-data threshold changes under this investigation. No recovered start/stop rules or sport IDs, no new measured accuracy, and no justification for promoting the PR or changing existing production behavior.
