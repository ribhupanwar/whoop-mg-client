# V24 — executable WHOOP 5.83.0 motion-model inference evidence

## Provenance

STRAP-PC 1.4.1 is connected. Ghidra 12.2 reused the hash-verified read-only ARM64 project for WHOOP 5.83.0 build 805928; main executable 218,610,240 bytes, SHA-256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e, UUID 7d27f95d22943589ad243d802639e394. Job 95754227e5b446b58961e3202f3594c1, 210,741 indexed functions. No new analysis, extraction, executable changes or device commands.

Existing local reports ipa-activity-index.log (84,692 bytes), ipa-activity-owners.log (62,369), ipa-activity-deep-batch.log (56,326), and ipa-sport-results.log (127,706) were read in full via bounded windows and parsed. All carry the same executable hash. These are previously generated static reports, not new independent binary scans. This turn additionally obtained live Ghidra decompilations and cross-references from the pinned project. No raw weights, proprietary decompiled source or device identifiers committed.

## Taxonomy and independent paths

Deep batch taxonomy census: ActivityClassifier.class_names.json 245 distinct string labels; RepDetector.class_names.json 206 distinct string labels. Cycling token hits 2/1; elliptical 1/0; strength 7/7; running, walking, swimming and rowing 0/0. None of those seven keywords were exact labels. Keyword absence is not proof that a concept is absent under other names, and exercise label count is not a count of auto-detected sports.

Swift metadata index: ActivityClassifierCoreML descriptor 0x10aa27b54; fields classes, modelVersion, embeddingDimension, model, centroids, centroidClass, nCentroids, perClassCentroidIdxs. RepDetectorCoreML descriptor 0x10aa27b90; fields featureMode, kernel, modelVersion. RepDetectorKernel descriptor 0x10aa27bcc; fields cellEdgeMargin, nCells, windowSamples, nChannels, model, zscore. MotionTrackingOrchestrator descriptor 0x10aa2426c includes engineDriver, engineEventHandler, strengthWorkoutEventHandler and engineEventRouter. ActivityDetectionPreferences descriptor 0x10aa42144 separately names auto_detect_workout and auto_classify_workout. Sport-result structures include sportId and source, but are not producer evidence. No verified link from these models to general sport identification yet.

## New executable evidence

| Function / entry | Direct evidence |
|---|---|
| 0x106ac0640 (body through 0x106ac0e5f) | Three explicit shape elements 1,100,9; MLMultiArray constructor; input copy 0xe10 bytes (900 Float32 positions); feature key features; prediction call; embedding output access; vDSP_mmul and maximum over per-class centroid-index groups |
| 0x106ac1f2c (through 0x106ac24f3) | Shape 1,300,11, per-channel subtract/divide normalization, 300 rows of 11 Float32 values (row stride 44 bytes); separate one-element class_idx input with Int32 type code; signal key; prediction call; two output helper calls |
| 0x106ac24f4 (through 0x106ac2a9f) | det output, 90 scalar values, 30 three-value cells, edge exclusion and nonlinear detection/location/extent transforms |
| 0x106ac2ddc (through 0x106ac365f) | phase output; reads shape dynamically (fallback 300 positions and 4 classes); max-shifted exponentiation and normalization |
| 0x106ac2c10 / 0x109718a20 | CoreML shape bridge and Objective-C initWithShape:dataType:error: selector |
| 0x109725380 | Objective-C predictionFromFeatures:error: selector |
| 0x109711320 / 0x109720ee0 | featureValueForName: and multiArrayValue selectors |

CoreML type codes at the input constructors are consistent with Float32 (0x10020) and Int32 (0x20020). Prediction call confirmation is direct executable evidence, not just model asset/string presence. Classifier embedding scoring is not a probability interpretation; vector normalization, rejection logic, feature-mode selection and final label assignment remain to be traced. Detection helper emits intermediate candidates, not a completed repetition count; output field units and phase-to-rep state transitions not established. No assumption of 100 Hz model input based on raw sensor rate: the actual preprocessing/resampling and nine/eleven channel meanings are unresolved. The existing file-size ratio is consistent with 2,450 Int32 centroid labels and 2,450 x 256 Float32 values, but element type/count/embedding dimension need direct initialization or asset metadata verification; not promoted as a fact.

Incoming executable call sites for 0x106ac0640: 0x106ac0564 and 0x106ac0614 (Ghidra references verify calls, but neither site belongs to an indexed function). Incoming call sites for 0x106ac1f2c: 0x106ac1e90 and 0x106ac1f04. Additional retained static candidates 0x106ac2b54/0x106ac2bc8 could not be read as indexed instructions/functions. Model-loading seed addresses 0x106ac4e50 and 0x106ac558c are mapped executable addresses without indexed instructions or functions; no caller reconstruction attempted by the bridge. The complete local-model call chain, nine/eleven-channel feature construction, general sport classifier location, and production model parity remain unresolved.

## Integration decision

Do not pass six raw MG IMU channels into the nine- or eleven-channel contracts or fabricate extra features. Do not bundle WHOOP model weights or reuse unverified class IDs. No production code, sensor/physiology algorithms, thresholds, persistence or user settings changed. Next evidence gate: trace the preprocessing and session producer paths with a read-only function-start/address reconstruction workflow on the correct binary; identify channel order, units, orientation, resampling and window hop, and separate strength-exercise inference from general activity detection. Reproduce only independently validated behavior. The independent STRAP V22 shadow model interface is unchanged. This is static analysis, not a runtime WHOOP model execution or native iOS build.
