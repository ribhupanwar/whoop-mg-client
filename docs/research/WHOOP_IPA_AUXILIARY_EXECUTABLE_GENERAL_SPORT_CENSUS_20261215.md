# General sport producer — remaining iOS executable scope

2026-12-15 IST, research-only PR #641. Goal strictly original general sport classification, not sensor-quality, sleep, sync or independent classifier development. New actual local read-only inspection of owner-supplied WHOOP 5.83.0 IPA (297,278,044 bytes). Prior #640 V54 identified but did not scan the auxiliary executables. No new main-program disassembly, vendor execution, service calls, decryption, firmware modifications or physical trial.

## Actual scope

Enumerated Mach-O magic across ZIP members: 22 executable members including the previously investigated main executable. Inspected the remaining 21 distinct members (151,692,192 member bytes) and their 22 ARM64-family slices. One compatibility dylib is universal with two slices (CPU subtypes ARM64 and ARM64e), so member and slice counts differ. Parsed load commands, text sections, classic indirect import names where present, uncompressed chained import names, five selected string/reflection sections, LC_FUNCTION_STARTS ULEB termination records and extension Swift field descriptors. Total 151,665,216 ARM64-family slice bytes, 25,579,873 aligned text words, 486,369 function-start entries, 20,373 chained import entries. Counts are inventory, not full instruction disassembly or runtime call-graph coverage. Some small binary members contain no __TEXT,__text section. Initial container shell unavailable, and first parser failed on universal header; corrected ARM64 slice parsing and reran.

Selected import-name search (CoreML, MLModel, MLMultiArray, CMMotionActivity, CMPedometer, tensorflow, tflite, onnx, BNNS, MPSGraph, MLPrediction): zero matches across these auxiliary slices. Selected string patterns include exact inference selectors, known Motra identifier, WAD prediction endpoint prefix, sportId/sport_id, detection and classification terms. 18 candidate string occurrences: two transportId false substring matches in WebRTC libraries, four push-extension references, twelve widget-extension references. No known CoreML prediction selector, Motra identifier, or exact iOS prediction endpoint prefix matched in these selected string sections. This is scoped negative evidence; not a complete absence proof for custom, dynamically linked, indirect or obfuscated computation.

## Actual auxiliary sport-ID field owners

PushInterceptorWhoop (12,382,624 bytes; SHA256 c89574f60456c59b2ea4280ea8aa91f2c28b6af392171174b68bf653411d2437): 2,184 parsed field-bearing nominal descriptor entries. sportId owners LegacyTeam (0x1007fb508), LegacyTeamDTO (0x1007fb764) and their CodingKeys; MUXFeatureFlags has strainCoachSportId. No new general predictor type identified by selected name/field search.

WhoopWidgetExtension (87,082,432 bytes; SHA256 99555c91891cc0d2c73f7807d26f6f53328d0769b9665f77ce265f8990f02207): 13,296 parsed field-bearing nominal descriptor entries. Relevant exact names/fields:
- CoreDetailsActivityBody 0x103fadd40: sportId,startTime,endTime,gpsEnabled.
- PostActivityData 0x103fadd78: during,timezoneOffset,sportId,source,gpsEnabled.
- StrainCoachV2Screen 0x103ff6598: id,sportId,autoStartActivity.
- ProcessNowFeature 0x103ffe474 contains saveWADActivity; WAD Activity Save string at 0x104175aa0.
- PillarActivityDetectedMetadataModel 0x104029e6c: startAt only.
- PillarActivityMetadataModel 0x104029eac: id,averageHeartRate,gpsEnabled,kilojoules,maxHeartRate,responded,surveyResponseId,score,sportId.
- PillarActivityModel 0x104029f2c contains sportId, during, internalName and detectedActivityMetadata, among other display fields.
- Separate legacy-team and feature-flag types as above.
These are actual field descriptor observations, not verified value assignments or model execution. No new sport-ID producer established in widget. IPA ZIP recheck still shows four compiled CoreML model roots under MotionTracking_V2DetectionCoreML.bundle (ActivityClassifier, ActivityClassifierEnterprise, RepDetector, RepDetectorEnterprise), previously qualified as exercise/repetition paths, not general sport predictor.

## Public cross-check and stop gate

Reviewed WHOOP's technical guide and support docs, NOOP public documentation and March 2026 dofek BLE protocol research. WHOOP explicitly describes session HR/motion plus history/context/person-specific physiology for classification, and low-confidence top-three candidates; these are direct disclosures, not exact deployed features or model weights. No recovered original general producer located in the reviewed public reverse-engineering sources.
https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/
https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection
https://github.com/brassdillo/NOOP
https://github.com/Asherlc/dofek/blob/main/docs/whoop-ble-protocol.md

Prior retained WAD raw-overlap V51 result includes 21,556 R21 occurrences and zero temporal overlap with 59 vendor workout intervals. Those labels also lack confirmed automatic-vs-manual provenance. No new physical capture or labeled classifier training in this batch. The next discriminating evidence is a genuinely new, ordinary owner-authorized workout with independent start/end/type, source-attributed fresh band motion evidence and official first automatic result (no manual label edit). Compare ordinary connected/online and network-disabled Bluetooth-retained trials if practicable. A named result offline supports an offline-capable path; online-only result alone does not prove server-exclusive inference. No credentials, private endpoint queries, protected resources or firmware changes required. Do not repeat known unrelated static paths absent a genuinely new producer lead.

Original general sport-ID calculation remains unrecovered. No #640 changes, production algorithms, BLE, storage, scoring, binaries, model weights or personal records changed/committed. Documentation only; native CI and physical validation not run. Keep #641 draft.
