# WHOOP 5.83.0 — local inference and alternate workout-type source census

2026-12-15 IST. Follow-up to #641 commit 8015e8ba. Read-only local analysis of the owner-provided executable, 218,610,240 bytes, SHA-256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. IPA ZIP 297,278,044 bytes, 6,753 entries. Parsed Mach-O sections, LC_FUNCTION_STARTS (671,160 entries), classic symbol/indirect-symbol tables, selected Objective-C selector references, and aligned direct B/BL encodings across all 39,560,958 __text instruction-sized words. Independently disassembled bounded candidate ranges with LLVM at original virtual addresses. No vendor execution, network request, credential use, model weight inspection, or security changes.

## 1. CoreML compile/load calls — exhaustive within the selected direct-branch scope

Resolved exact classic import stubs 0x1096faf40 (MLModel.compileModel(at:), async) and 0x1096faf4c (MLModel.load(contentsOf:configuration:), async). Six direct B/BL matches, independently inspected as ARM64 tail branches:

| Operation | Call site | Linker owner |
|---|---|---|
| compile | 0x106abf49c | 0x106abf3b4 |
| load | 0x106abf558 | 0x106abf3b4 |
| load | 0x106abf6d4 | 0x106abf600 |
| compile | 0x106ac1780 | 0x106ac16cc |
| load | 0x106ac180c | 0x106ac16cc |
| load | 0x106ac190c | 0x106ac187c |

The two compile/load owner families explicitly invoke Foundation.URL.pathExtension at 0x106abf3f0 and 0x106ac1700 via stub 0x1096f2c3c. Each compares against Swift small String representation words 0x636c65646f6d6c6d and 0xe800000000000000 (eight ASCII characters mlmodelc). The branch for an already compiled path avoids compilation and goes to model loading; otherwise the inspected flow invokes compileModel and installs a continuation. This is generic URL-based model loading, not proof of a model download or any specific runtime URL. Adjacent ADRP/LDR references to the associated async import descriptors were confirmed. One nonadjacent heuristic candidate near 0x1095b63d4 was rejected on actual disassembly (base register replaced by a different ADRP; not a reference to the compile import). No inference of all indirect calls.

## 2. Exact inference selector and resource evidence

The predictionFromFeatures:error: Objective-C selector reference at 0x10bc7c360 maps to stub 0x109725380. Full aligned B/BL scan to that exact stub returns two hits: 0x106ac08c0 (owner 0x106ac0640) and 0x106ac23ac (owner 0x106ac1f2c), reproducing the earlier qualified local exercise and repetition inference locations.

Fresh executable source-string references independently qualify their context:
- 0x106ac0de0/0x106ac0e00/0x106ac0e40 -> V2DetectionCoreML/ActivityClassifierCoreML.swift (0x109f76e10), all within owner 0x106ac0640.
- 0x106ac2454/0x106ac2474/0x106ac2494/0x106ac24d4 -> V2DetectionCoreML/RepDetectorKernel.swift (0x109f76eb0), all within owner 0x106ac1f2c.
- 0x106ac4e04 contains references to ActivityClassifier (0x109f76fa0), ActivityClassifier.centroids (0x109f76fc0), and ActivityClassifier.centroid_class (0x109f76fe0).
- 0x106ac5288 references RepDetector.zscore (0x109f77010).
- Primary Swift nominal descriptors resolve V2DetectionCoreML.ActivityClassifierCoreML (0x10aa27b54, accessor 0x106ac14fc), RepDetectorCoreML (0x10aa27b90, accessor 0x106ac1d44), RepDetectorKernel (0x10aa27bcc, accessor 0x106ac2bf0) and V2BundledModels (0x10aa27c08, accessor 0x106ac5c78).
- The V2DetectionCore code contains com.motra.detection.v2 (0x109f76b60), with direct address-construction references at 0x106a5a4b0, 0x106a99dc0 and 0x106aa7334. This establishes presence of the Motra-named subsystem, not ownership of all models, exercise accuracy, or a link to general sports prediction.
- Full IPA member-name inventory finds the four compiled directories already reported (ActivityClassifier, ActivityClassifierEnterprise, RepDetector, RepDetectorEnterprise); no other .mlmodelc directory or .tflite/.onnx/.mlpackage file in the filename census. Does not exclude unnamed/embedded/custom model formats or runtime resources.

The compile/load family cluster and local inference cluster are tightly co-located. No independent general 45-sport inference call recovered by these selected scans. Do not equate the generic loader with a downloaded general model or infer absence of all local models.

## 3. Alternate local workout-type input

Selected classic imports contain HKWorkout, HKWorkoutEvent, HKWorkoutRoute and HKWorkoutRouteQuery. The exact workoutActivityType selector reference 0x10bc84170 maps to stub 0x109744bc0, reached from veneer 0x107c0f8b8. Two direct calls to this veneer: 0x1002663e8 and 0x100292180. Actual disassembly shows the first reads an existing object and stores returned type at context+0x78, near literal "Error adding associated sample for workoutType - " (0x109e0dd50) and " with workoutSyncID - " (0x109e0dd90). The second reads the passed object and stores its returned enum value into the output structure at +0, with adjacent property reads. This is evidence for existing workout-object type consumption, not calculation from WHOOP sensor data. The selected CoreMotion CMMotionActivityManager/CMPedometer exact import-name and common activity-update selector checks yielded no hits; scoped negative evidence only. No claim about dynamically resolved APIs or other native paths.

## Disposition

The prior network prediction retrieval and typed sportId decoding boundary remains the strongest positive general activity evidence. This pass independently narrows the direct local CoreML compile/load and inference paths, rejects treating a workout type property reader as the original classifier, and finds a named Motra subsystem. Original inference weights, algorithm, decision features, deployment location and exact start/end generation remain unresolved. Neither a complete call graph nor physical offline/online validation has been performed. No private route queried, no model content copied, no code integrated. #640 and production BLE, physiology, scoring, activity thresholds and persistence untouched. Documentation only; keep #641 draft.
