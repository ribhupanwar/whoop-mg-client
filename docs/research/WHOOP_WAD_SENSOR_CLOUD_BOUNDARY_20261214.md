# WHOOP WAD: sensor-to-result boundary investigation — 2026-12-14

Scope: automatic detection of whole workouts (running, cycling, elliptical, strength, etc.), not the V2DetectionCore exercise/repetition models. No new public-dataset classifier.

## Fresh evidence and limits

The retained `ipa-activity-owners.log` and `ipa-sport-results.log` identify the pinned WHOOP 5.83.0 executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. The previous static reports were re-inspected; no new full IPA scan or runtime network trace is claimed.

- `WhoopDataSyncing.ProcessNowFeature` descriptor 0x10a985814, accessor candidate 0x101c5e7dc, contains `saveWADActivity` alongside add/edit activity and sleep processing cases. This is a processing-trigger enum, not proof of the classification function.
- `autoActivityRecs` occurs in WhoopAI.WhoopAiFeatureFlags, WhoopDesign.DesignSystemFeatureFlag and WhoopAIInsights.AIInsightsFeatureFlags. `startGhostActivity` occurs in analytics event enums. These names do not identify the general WAD model or a sensor upload route.
- `Whoop.NewWorkoutDTO` descriptor 0x10a92205c includes `sportId`, `during`, `autoDetected`, `source`, `state`, `createdAt`, `updatedAt`. `WhoopDesignModels.PillarActivityModel` includes explicit `startTime`, `endTime`, `sportId`, `detectedActivityMetadata`. `WhoopHome.ActivityDetectedModel` includes `during`, `sportId`, `source`. These are result/storage/presentation type fields, not proved producers.
- `WhoopActivityDetectionSettings.ActivityDetectionPreferences` distinguishes `auto_detect_workout` from `auto_classify_workout`.
- Prior 5.83.0 raw-upload evidence in ADAPTIVE_BYTE_EVIDENCE.md and SENSOR_DECODING_5830_PHASE1.md identifies `ProcessedMetricData` and the R28 category, with SIP upload path string at 0x109e84190. This is a sensor-transport lead. No proven connection to WAD and no new R28 payload, request body, or endpoint execution.
- Fresh Ghidra calls for the request, processing enum, detected-model accessors and SIP string xrefs failed intermittently. No callable general sport producer or internal network route was established.

## Fresh firmware verification

Reference 50.41.1.0 expanded SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. New direct Thumb reads at file 0x4f342..0x4f37e and 0x4f4fa..0x4f500 corroborate prior R18 serializer: context +0x1a15 is loaded, compared unsigned with 2, and emitted at inner[55] if <=2; otherwise 255 is emitted. Consequently the field has at most four transmitted values and cannot directly encode the full sport taxonomy. R22 tag 6 copies the source byte without the inspected R18 clamp; that does not establish its semantics. No evidence of a complete sports label or start/stop record from this field. Installed 50.44.1.0 equivalence is not verified.

## Public WHOOP evidence (not current executable implementation)

- [Activity recognition patent US10912495B2](https://patents.google.com/patent/US10912495B2/en), Fig. 5: workout boundary detection from combined heart-rate and accelerometry evidence; device-placement determination; conditional type recognition; segment-level CNN results can be aggregated and low-confidence labels withheld. Describes on-device and remote processing possibilities. No claim to possess current weights, thresholds or server code.
- [May 20, 2026 WHOOP technical explanation](https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/) and [May 4 support page](https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection): 45 auto-classifiable activity types, contextual personalization, delayed session completion and uncertain suggestions. Public duration guidance varies; do not hardcode an inferred production threshold.
- [Public workout API](https://developer.whoop.com/docs/developing/user-data/workout/) and [API reference](https://developer.whoop.com/api/) expose the completed workout's start/end, sport_name, created_at, updated_at and score state. Legacy sport ID table includes Running 0, Cycling 1, Rowing 18, Swimming 33, Weightlifting 45, Walking 63, Elliptical 65, Stairmaster 66, HIIT 96, Spin 97. Prefer sport_name for current public API records; legacy numeric identifiers are not BLE gait codes. This authorized API exposes the result, not the classifier or its raw input.
- [WHOOP webhooks](https://developer.whoop.com/docs/developing/webhooks/) describe workout.updated after processing. That confirms a server-visible processed record, not that every decision runs on the server.

## No-new-band validation route

The existing Dec 12 same-user export ZIP was inventoried: workouts.csv exists (8308 bytes). The scoped archive-member read failed. WHOOP_REFERENCE_BENCHMARK_V6_20261212.md previously documented 59 workouts, 11 overlapping retained V18 HR for at least two minutes; no fresh row-level replay in this investigation. Preserve the private archive. Obtain accessible owner-authorized workout labels and timestamps, identify auto-detected vs manually edited where provenance exists, join only same-device acquisition time with retained R18/R21 and any actual R22/R24/R28, measure coverage and transition timing, retain unlabelled data as unknown. Do not use official workout boundaries as input to the detector being tested. Distinguish actual onset/end from created/updated or notification times. The next binary target is the raw sensor upload producer and workout result decoding/processing callers, with candidate routes independently verified before assigning semantics.

No band connection, BLE writes, network calls to vendor accounts, firmware modifications, model import, production classifier changes, or physiology algorithm changes. This is a research record, not a claim that current WHOOP WAD is cracked.
