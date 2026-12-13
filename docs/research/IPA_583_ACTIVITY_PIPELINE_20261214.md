# WHOOP 5.83.0 activity-pipeline investigation — 2026-12-14

## Independently observed inputs

Owner-shared IPA WHOOP_5.83.0_decrypted.ipa; app build 805928.
Pinned ARM64 executable 218,610,240 bytes; cryptid 0; UUID
7d27f95d22943589ad243d802639e394. Existing hash-verified read-only
Ghidra project reports executable SHA-256
c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e,
210,741 functions and 31,559,295 instructions.

All 6,753 IPA member names/sizes were inventoried through the read-only
archive interface. The following four compiled CoreML bundles were
observed under MotionTracking_V2DetectionCoreML.bundle:

| Asset | Weight file size |
| --- | ---: |
| ActivityClassifier.mlmodelc | 2,465,792 |
| ActivityClassifierEnterprise.mlmodelc | 2,465,792 |
| RepDetector.mlmodelc | 1,310,720 |
| RepDetectorEnterprise.mlmodelc | 1,310,720 |

ActivityClassifier.class_names.json (7,782 bytes),
ActivityClassifier.centroids.bin (2,508,800 bytes),
ActivityClassifier.centroid_class.bin (9,800 bytes),
RepDetector.class_names.json (5,747 bytes), and
RepDetector.zscore.json (857 bytes) are also present. All four compiled
model bundles contain an encryptionInfo/coremldata.bin member.
That member's existence is not proof that the model is encrypted or
usable. No weights, model contents, class-name JSON or proprietary
model binary were extracted. The source is unchanged. Inventory is
not proof of inference execution, class mapping, model input shape
or location of the general activity classifier.

## Public architecture evidence, not recovered implementation

WHOOP's May 4, 2026 support article states that the general auto-classifier
supports 45 activities without prior workout history and offers up to three
predictions when confidence is low:
https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection

Its May 20, 2026 guide describes sustained HR and motion evidence,
personalized context, post-session analysis, and typical detection after
about 15 minutes of elevated HR:
https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/

Separate automatic workout segmentation, specific sport assignment and
Strength Trainer exercise/rep inference. The hardware pedometer class
established in PR #627 is only a coarse unknown/walk/run signal.

## Current Ghidra lookup boundary

Exact name lookups for saveWADActivity, autoActivityRecs, startGhostActivity,
ActivityClassifier, ActivityClassifierEnterprise, RepDetector,
AutoActivityRecommendation and WorkoutClassifier returned not_found /
name_not_indexed in this 5.83.0 project. This is a symbol-index limitation,
not evidence that the feature does not exist. The earlier 5.80.2
forensics and its reported strings or offsets are not a 5.83.0
executable call chain. Earlier STRAP cadence/duration heuristics must not
be represented as recovered WHOOP binary thresholds.

## Targeted next step

tools/ipa_activity_index.py reads only the pinned IPA. It validates
executable size, SHA-256, UUID, architecture and cryptid, maps actual
Mach-O section VAs, indexes bounded named activity strings, parses
direct Swift type records and field-name metadata, and finds direct
ADR and adjacent ADRP+ADD references in __text. The output contains
candidate addresses/identifiers and asset names/sizes, not model
weights, complete strings, URLs, tokens or app code. Counts and
truncation are explicit. The scanner does not handle all indirect
Swift references, symbolic strings, GOT loads, nonadjacent address
materialization or dynamic dispatch. Each candidate must be confirmed
in its containing Ghidra function before architectural claims.

Four synthetic regression methods added; native/full CI and whole-IPA
execution are not yet verified. The current bridge cannot execute this
Python scanner against the pinned executable or return arbitrary IPA
member bytes. Owner can run it locally with the existing Python and
share the resulting diagnostic log via the configured directory. No
band connection, Bluetooth change or firmware setting change is needed.

No production activity thresholds, physiological algorithms, data
storage or firmware security changes. Keep this research PR separate
from the R22 firmware integration. Do not copy vendor model files
into STRAP or label an independent heuristic as recovered proprietary
model behavior.
