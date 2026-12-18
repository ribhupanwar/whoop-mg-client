# Android original inference boundary and positive strength prediction upload evidence

2026-12-15 IST. Scope: find the original general sport-ID producer, rather than repeat WAD scheduling traces. Fresh actual read of owner-supplied WHOOP Android 5.483.0 APKM, 101826972 bytes, SHA256 7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0, matching prior #641. All four APK archives inspected (base and three configuration splits, 5267 ZIP member occurrences). Actual 12 DEX class/method tables: 88757 class definitions, 661363 method IDs, 521441 method code entries, 517178 string IDs (sum of per-DEX counts, not unique global IDs). Selected aligned candidate reference search with instruction-width/payload-aware decoding of containing methods, actual register/argument checks and direct interface declarations. No complete control-flow or runtime reachability proof; obfuscated field names, reflection, invoke-custom, native code and dynamically obtained resources can escape these selected direct-reference scans. File offsets below are DEX-local. No execution, protected asset decryption, credential access, service request or band operation. Container shell failed with ClientError; Python mounted-file analysis succeeded.

## 1. Actual numeric sport-ID field access census

Exact field-name set sportId/sport_id/sportName/sport_name resolves five DEX field records. 31 qualified direct field accesses, 22 reads and 9 writes. Exact write sites:
- classes2.dex StartActivitySportModel constructors 0x216c64, 0x216c6a, 0x388026 (nullable boxed integer from serialization/default or supplied constructor input).
- classes8.dex PostWorkoutDtoBuilder.sportId at 0x2bbf08 and PostWorkoutDto constructor 0x2bc006.
- classes8.dex Workout constructor 0x2be22e (actual Parcel.readInt at 0x2be226), 0x2be2a4 and 0x2be2dc (incoming numeric argument).
- classes8.dex WorkoutRollup constructor 0x2bf25e.
Only three exact getSportId method owner names across the DEX method tables: Workout, WorkoutRollup, StartActivitySportModel. Two direct invocation sites found: classes2.dex 0x4a7a78 navigation, classes8.dex 0x2be712 CombinedRollups constructor. These are not a complete census of obfuscated sport-ID equivalents.

Fresh positive data-provenance check: SportsRepository coroutine classes.dex 0x2c779a gets user country (fallback US), 0x2c77be calls ActivityServiceApi.getSports, then iterates supplied SportDto at 0x2c782c/30. SportDto.toSport at 0x3f0298 reads DTO id, 0x3f029c name, 0x3f02c0 activityTypeInternalName, forwards to constructor at 0x3f02c4. This is catalog mapping, not classification. CreateActivityResponse mapper Lxa0/c;.g 0x558984..0x5589da reads during/state/timezone and passes original incoming numeric and boolean arguments (moves at 0x5589ce/d0) to Workout constructor at 0x5589d2. Other no-arg Workout constructors occur in explicit Sport-based StrainCoach posting flows. No verified sensor-to-general-sport computation at these named write sites.

## 2. Actual Android inference path, not model filenames alone

Exact selected TensorFlow native/interpreter entry point and wrapper call scan yields 14 calls: eight library-internal and six classes8.dex sites. Four constructor factories (0x4ab50a, 0x4ab59e, 0x4ab632, 0x4bd452), one output-name accessor 0x50cf06, one direct signature-inference invocation 0x50d05a. No direct calls to selected LiteRT CompiledModel.nativeRun* or nativeCreateFrom* methods found in the scoped scan (not proof of no dynamic invocation). Lz42/b;.f rewinds input buffers, clears outputs and invokes Lorg/tensorflow/lite/b;.N(signature,inputs,outputs) at 0x50d05a; library N calls NativeInterpreterWrapper.u at classes11.dex 0x92a34, which contains native run at 0x92f60.

Direct interface-declaration census: Lz42/b; is the only direct declared implementation of Lz42/e;. Two exact direct calls to Lz42/e;.f (including selected concrete f calls) across 12 DEX, both classes8.dex:
- 0x190230, Lc52/f;.d. Constructor takes RepDecodeConfig. Writes motion floats and supplied integer to buffers; reads OBJ_PROB at 0x19023e..0x19024a, OFFSET 0x190256..262, WIDTH 0x19026e..27a, PHASE_PROBS 0x190286..292, constructs result at 0x19029a. Rep detector context, no general sport ID output.
- 0x47f10c, Lt42/h;.d. Reads EMBEDDING 0x47f11a..126, NOISE_PROBABILITY 0x47f132..13e, CLASS_LOGIT 0x47f164..170; constructs Lt42/d result at 0x47f178. Actual exercise classifier output contract, corroborated by prior class_bridge whoopExerciseId/index mapping and separate model loader report.

Additional false-lead qualification: classes7.dex 0x472d9e "Classifier evidence must end at or after it starts" is in Loj1/k; with explicit com/whoop/exercisedetection/config/SetTrackerConfig input. classes8.dex Lb62/a;.f contains "Motion-tracking state", "Top 5 exercises", "Final classification", and enclosing "Exercise detection" section at 0x182288. Google ActivityRecognition selected direct external callers are in Mapbox common movement classes, not a verified WHOOP general classifier. Full four-APK filename census for common model extensions (tflite/onnx/mlmodel/mlpackage/pb/pt/pth/safetensors/gguf/ncnn/mnn/task/lite/enc) and assets/model/ yields only base assets/model/bundle-release.enc (4310463 bytes). 18 native .so members in each architecture split, including LiteRT; library filenames alone do not qualify native semantics. No asset decryption or weight inspection.

## 3. Positive result: real exercise-prediction signal transmitted in strength-save request

This is the distinct local prediction upload mechanism the previous research had not closed, not general WAD.

classes9.dex Lpq2/y0;.g actually builds set-level JSON:
- 0x475680/684 setID (UUID).
- 0x4756ba/be detectedReps (integer, optional branch).
- 0x4756ec/f0 detectionStartedAt (Instant string, optional branch).
- 0x47571e/22 detectionEndedAt (Instant string, optional branch).
- 0x475744 calls list mapper h, 0x475752/56 inserts topPredictions.
List mapper h at 0x475bb2..0x475bd6 iterates Li52/h; objects, invokes i for each and appends JSON objects. Exact mapper i loads exercise key at 0x475b3e, maps through Lj52/b;.a 0x475b46, inserts exercise at 0x475b56/5a. Reads double confidence 0x475b60, inserts confidence 0x475b78/7c. Neither value is a general sportId; confidence calibration/range not established.

Actual body handoff:
- Lpq2/y0;.k invokes g at 0x4755e6 and constructs StrengthWorkoutSaveSet at 0x4755f4.
- StrengthWorkoutSaveSet serializer 0x1d5e72..76 declares autoDetectionMetadata; actual writeSelf at 0x1d657c loads field and 0x1d6584 invokes encodeNullableSerializableElement index 8.
- Lpq2/y0;.j calls set mapper k at 0x47547e, constructs StrengthWorkoutSaveExercise at 0x475492. Catalog matching failure is explicitly logged at 0x475428.
- Lpq2/y0;.e calls j at 0x4758e2, builds groups, constructs StrengthWorkoutSaveBody at 0x475a60.
- Lpq2/b1;.c invokes that body mapper at 0x4761e2, casts returned value to StrengthWorkoutSaveBody at 0x4761f0, invokes StrengthWorkoutApi.saveWorkout at 0x476210. This is a verified static call chain to a network API method; no actual request made.
Thus per-set local exercise prediction evidence, confidence and times can be serialized for upload by the official client. This is a real positive distinction from previously verified generic WAD interval body (during/source/gpsEnabled, no numeric sportId), not a new recovery of whole-workout classification.

## 4. Evidence-constrained original classifier conclusion

The strongest supported explanation is that the original general WAD result is produced by a distinct processing stage, plausibly backend-side, rather than by the two known local exercise/rep inference calls or a known gait byte. Official WHOOP 2026-05-20 technical article describes trained models using HR, movement and personal context; official 2026-05-04 support lists 45 activity types and uncertain top-three suggestions. Official update log describes more advanced/new models and larger training set in May 2026, separately from March exercise linking. Sources:
https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/
https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection
https://www.whoop.com/us/en/thelocker/2026-whats-new/
https://jobs.ashbyhq.com/whoop/5502fb12-e948-4f62-8db6-b725fb3dc8e5 describes Core Algorithms ML backend/cloud production services across sleep/recovery/exercise; https://www.anaconda.com/resources/case-study/whoop-speeds-ai-model-development-on-the-anaconda-platform corroborates broader ML infrastructure, not WAD deployment in particular. US10548513B2 and US10912495B2 disclose earlier workout recognition architecture and candidate probability aggregation; not proof of current deployed May 2026 model. No exact current algorithm or weights publicly disclosed in reviewed sources.

Stop repeating sync/UI, named-field and same interpreter scans absent a distinct lead. Original general model computation, exact feature vector, exact start/end thresholds, dynamic/native alternatives and installed-device parity remain unresolved. APK/IPA contain clients and some model artifacts, not evidence of a copy of remote server code. A truly new owner-authorized paired raw sensor/official automatic label capture and offline/online freshness comparison would test the remaining hypotheses; the known prior archives do not qualify sufficient target-class overlap. No production code, #640, BLE, physiological metrics, thresholds, or persistence changes; no native CI. Documentation only, keep #641 draft.
