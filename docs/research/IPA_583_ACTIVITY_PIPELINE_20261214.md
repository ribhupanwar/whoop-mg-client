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


## Owner-run pinned IPA index and executable inference evidence

The complete 84,692-byte diagnostic ipa-activity-index.log was read through
the bridge. It reports the pinned executable SHA-256 above, 31,519 direct
Swift type records examined, 0 unresolved records under its implemented
checks, 61 name-matched types (no truncation), and 137 direct ADR or adjacent
ADRP+ADD address references. These are scanner counts, not exhaustive
semantic call-graph coverage.

Selected Swift reflection descriptors (5.83.0 virtual addresses):

| Type | Descriptor VA | Verified field identifiers |
| --- | --- | --- |
| ActivityClassifierCoreML | 0x10aa27b54 | classes, modelVersion, embeddingDimension, model, centroids, centroidClass, nCentroids, perClassCentroidIdxs |
| RepDetectorCoreML | 0x10aa27b90 | featureMode, kernel, modelVersion |
| RepDetectorKernel | 0x10aa27bcc | cellEdgeMargin, nCells, windowSamples, nChannels, model, zscore |
| MotionTrackingOrchestrator | 0x10aa2426c | engineDriver, strengthWorkoutEventHandler, engineEventRouter, exerciseHistory, activitySessionID, activeWorkoutID |
| MotionTrackingSessionRequest | 0x10aa2411c | activitySessionID, template, strapPlacement |
| ActivityDetectionPreferences | 0x10aa42144 | user_id, auto_detect_sleep, auto_detect_workout, auto_classify_workout |
| ActivityDetectionSettingsService | 0x10aa41fd0 | type present; no stored fields |

### Local motion/exercise model execution is now established

Ghidra containing-function read at 0x106ac088c resolved FUN_106ac0640
(11,230 decompiled characters, complete/not truncated). It constructs
an MLMultiArray with dimensions [1,100,9] and the Float32 type constant
0x10020. The direct copy is 0xe10 = 3,600 bytes = 900 Float32 values.
It creates a dictionary feature provider with the key "features",
calls 0x109725380, reads the "embedding" output, and uses the
embedding dimension and centroid arrays. The decompiler shows a
vDSP_mmul call followed by per-class maximum reduction over grouped
centroid indices, with negative infinity initialization and an additional
prefix exclusion. These operations are verified executable evidence,
not just class or bundle names. The exact input channel order, preprocessing,
sample rate, embedding dimensionality, centroid encoding, extra scalar
output name and final acceptance/aggregation logic remain unverified.

The independently decompiled function 0x109725380 is an Objective-C
dispatch stub for predictionFromFeatures:error:. Ghidra xrefs show calls
from 0x106ac08c0 in FUN_106ac0640 and 0x106ac23ac in FUN_106ac1f2c.

FUN_106ac1f2c (9,975 decompiled characters, complete/not truncated)
constructs a [1,300,11] Float32 array, applies feature-wise
(value - mean) / scale, and supplies an additional class_id tensor.
It calls the same prediction stub with "signal" and "class_id" keys.
The independently decompiled output helpers 0x106ac24f4 and 0x106ac2ddc
read "det" and "phase", respectively. The former extracts 90 values;
the latter has shape-dependent extraction (300 and 4 appear as fallback
dimensions), so a universal output shape is not asserted. Exact physical
channel identities and input time duration are unknown. Do not import
vendor weights or assert that 100 or 300 samples correspond to any
fixed number of seconds.

The verified model inference, the motion tracking session template and
strength-workout handler, and exercise/rep assets strongly support a
local exercise/set-recognition subsystem. They do not yet connect the
general automatic 45-sport workout classifier to the same model.
Ghidra's two indexed call-site instructions into FUN_106ac0640 at
0x106ac0564 and 0x106ac0614 lack indexed containing functions. Several
other candidate address reads failed or were unindexed. This is an
analysis coverage limitation, not absence of a caller.

### Separate general recommendation metadata from executable methods

The three exact autoActivityRecs reflection strings at 0x10aaf3950,
0x10ab52e50 and 0x10aba16c0 have data references at 0x10acb92dc,
0x10ad1c840 and 0x10ad84714, respectively. The saveWADActivity string at
0x10ab3335f has a data reference at 0x10acf848c. These are Swift reflection
identifiers, not recovered executable functions or server endpoints.
ActivityDetectionPreferences has distinct automatic detection and
classification fields. Server-side classification remains a hypothesis.

The scanner now resolves exact target field ownership across *all*
direct Swift type descriptors, including owners with unrelated names.
It retains field-record and field-name-reference VAs and tracks incomplete
field descriptor scans. A --field-owners-only mode avoids redoing the
31-million-instruction census. Two extra synthetic regression tests cover
unrelated owner names and invalid record spans. The focused owner scan
and updated test suite have not yet been executed on the PC. Existing
V1 PR algorithm-freeze passed; tests were queued. No production model,
metrics or historical storage changed.


### Follow-up: owner provenance and remaining source boundary

The owner-run V1 index and complete decompilation of 0x106ac0640 were
independently reread. The Ghidra cross-reference result returned two
UNCONDITIONAL_CALL instructions, 0x106ac0564 and 0x106ac0614, plus one
imported data reference. Neither caller has an indexed containing function
in the returned xrefs. Subsequent caller lookup failed because the PC
tunnel did not poll. No new executable general-sport classifier claim
is supported.

As a sizing hypothesis only, 9,800 bytes of centroid class data could
hold 2,450 four-byte labels, and 2,508,800 centroid bytes would then
hold 2,450 rows of 256 Float32 values. The exact dimensions and encoding
must be validated from the loader; file-size arithmetic is not model
metadata.

The field-owner index now includes the validated direct Swift parent
context chain and a qualified type name only when that chain terminates
at a module. Unmapped, unsupported, cyclic or indirect parents are
explicitly unresolved. This helps distinguish generated API response
types from exercise model types without interpreting reflection field
names as callable methods. Two additional synthetic regression methods
were added. The new report format is STRAP_IPA_ACTIVITY_FIELD_OWNERS_V2
(focused scan) or STRAP_IPA_ACTIVITY_INDEX_V3 (full scan). Updated tests
and focused PC scan remain pending. No model files or production scoring
changes.


### 2026-12-14 follow-up: recover caller entry candidates without Ghidra

GitHub checks for 2b33bf5a2296495a19944cbc7dd741e98e7efc7e:
tests and algorithm-freeze both completed successfully. The PC tunnel
reported that its client had not been seen for 300 seconds. The latest
focused IPA field-owner report could not be retrieved; no new vendor
binary data was acquired during this follow-up.

The existing scanner now reads the Mach-O LC_FUNCTION_STARTS linkedit
table, decoding bounded ULEB128 deltas from __TEXT.vmaddr. For each
previously observed call-site/model address and relevant Swift owner
accessor, it reports the preceding aligned __text function-start
candidate and the next-start/section-end upper bound. Within a maximum
32 KiB candidate span it enumerates direct ARM64 BL and external B
encoding candidates to __text. It explicitly reports absent or invalid
linker metadata, oversized spans and capped branch lists. This does
not establish exact function bodies, control-flow reachability, or
indirect Swift/Objective-C dispatch. No source binary bytes are exported
and the Ghidra project is not modified.

The focused --field-owners-only scan now produces both qualified Swift
field-owner metadata and these linker candidates without repeating the
full instruction census (format STRAP_IPA_ACTIVITY_FIELD_OWNERS_V3).
Three synthetic regression methods were added for delta decoding,
address-to-start association, signed direct branches and missing or
malformed metadata. Latest commit tests and actual IPA execution
remain unverified. The previous passed checks do not apply to these
new changes.

Next evidence target: resolve call sites 0x106ac0564 and 0x106ac0614,
then identify the qualified owners of autoActivityRecs/saveWADActivity.
Determine whether the general recommendation data is received,
computed locally, or both. Do not equate exercise inference with
general sport classification. No production algorithm changes.
