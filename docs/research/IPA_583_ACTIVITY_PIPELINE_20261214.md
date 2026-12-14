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


## General sport recognition: public patent evidence and reconnected bridge

Sources (public architecture disclosures, not the recovered 5.83.0 model):
- WHOOP, Activity recognition, US10912495B2:
  https://patents.google.com/patent/US10912495B2/en
  Description of Fig. 5, particularly steps 506–516.
- Related European publication EP4740845A2, published 2026-05-13:
  https://patents.google.com/patent/EP4740845A2/en
  Same patent family; publication date is not proof of a newly deployed model.
- WHOOP product guide, 2026-05-20:
  https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/

The patent describes a staged workflow rather than a direct sport ID
in a pedometer byte. HR and accelerometer evidence identify a workout
interval; the disclosed example transforms these signals to support
workout/non-workout discrimination and optionally applies a second
confirmation classifier. Wear-position classification is used to choose
a suitable sport model. The example sport CNN uses segmented directional
acceleration, motion and continuity qualification, four convolution
blocks with nonlinear activation, normalization and average pooling.
Per-window class scores are aggregated over the session; a posterior
comparison and unknown/abstention option are described. Running, cycling
and weightlifting are example classes. The five-minute chunks mentioned
in the patent are an illustration, not a verified shipping threshold.
User history may personalize results. The patent explicitly allows
on-device or remote processing, so it cannot decide the present-day
execution location.

The 2026 product guide separately names cycling and elliptical among
automatically classifiable activities and describes motion, HR and
personalization. This establishes feature availability, not the exact
model topology, training weights, sample rates or current runtime path.

The owner reconnected STRAP-PC. The read-only bridge reported Ghidra
12.2 ready, WHOOP 5.83.0 build 805928, the same verified executable SHA,
and the completed 210,741-function project. New direct xref reads of
ActivityDetectionPreferences descriptor 0x10aa42144 and
ActivityDetectionSettingsService descriptor 0x10aa41fd0 returned four
and three data-only references respectively. The three autoActivityRecs
name addresses and saveWADActivity name address again returned their
previously documented field-data references, no enclosing executable
functions. The attempted read at 0x106ac0564 failed; the mapped executable
activityDetection reference 0x103c21d84 is not an indexed instruction or
function. This is a lookup coverage issue. No general sport inference
routine or confirmed server endpoint was recovered in this follow-up.

Cross-check the independent temporal CNN implementation in PR #640 at
6dc30545d7160a3b24e944bc50d5232d860a50de,
docs/research/ACTIVITY_TEMPORAL_REFERENCE_20261214.md. Its four causal
convolution layers and pooled window embedding are compatible in broad
design direction with the public architecture, but its channel count,
dilations, window lengths, rejection mechanism and training are independent
STRAP choices. Real-data temporal benchmarks remain pending in that
report. Do not treat this as the recovered WHOOP classifier or import
vendor model weights. No production code or physiological thresholds
changed in this research follow-up.

Remaining next step: run the existing focused scanner from #641
(`--field-owners-only`) on the pinned local IPA to generate qualified
Swift owner and LC_FUNCTION_STARTS caller entry candidates. The connected
bridge is functional but its allowlisted interface cannot execute that
script; the existing shared diagnostic is the older V1 full-index report.
A single offline PC invocation is required, without BLE or band changes.


## Completed focused scan: earlier sport-classifier anchors corrected

Owner-generated ipa-activity-owners.log was read in full (62,369 bytes).
Format STRAP_IPA_ACTIVITY_FIELD_OWNERS_V3; executable SHA-256 and UUID
match the pinned 5.83.0 image. The scan reports 31,519 type records,
126,018 field records, 0 unresolved type records and 0 incomplete field
descriptors under its implemented checks, 16 matched field owners with
no owner-list truncation, and 671,160 aligned __text linker starts.
The linker count is not a count of independently analyzed functions.

Three former general-classifier leads are now specifically resolved:

| Identifier | Qualified Swift owner | Descriptor VA | Evidence |
| --- | --- | --- | --- |
| autoActivityRecs | WhoopAI.WhoopAiFeatureFlags | 0x10a94f99c | feature flag |
| autoActivityRecs | WhoopDesign.DesignSystemFeatureFlag | 0x10a9a22f8 | feature flag |
| autoActivityRecs | WhoopAIInsights.AIInsightsFeatureFlags | 0x10a9e8438 | feature flag |
| saveWADActivity | WhoopDataSyncing.ProcessNowFeature | 0x10a985814 | enum case for processing/sync |
| startGhostActivity | WhoopAI.AIConversationViewAnalyticsEvent | 0x10a94f024 | analytics enum case |
| startGhostActivity | AIChatDomain.AIChatAnalyticsAction | 0x10a9dec40 | analytics enum case |
| auto_classify_workout | WhoopActivityDetectionSettings.ActivityDetectionPreferences | 0x10aa42144 | preference field |

The field-name reference addresses for the first three autoActivityRecs
rows are 0x10acb92dc, 0x10ad1c840 and 0x10ad84714, matching earlier
Ghidra xrefs exactly. The saveWADActivity name reference 0x10acf848c
also matches. These are verified field/enum ownership results, not
recovered classifier routines. The associated recommendation review
models belong to WhoopAI, not an established sport inference engine.
The earlier 5.80.2 research claim that these names establish a server
sport-classification pipeline is not supported by this 5.83.0 evidence.
Server/local execution location remains unresolved. Correct future
research and implementation decisions accordingly.

Linker recovery independently identifies candidate containing spans:
- 0x106ac03bc..0x106ac05d0: BL at 0x106ac0564 to 0x106ac0640.
- 0x106ac05d0..0x106ac0640: BL at 0x106ac0614 to 0x106ac0640.
- 0x106ac4e04..0x106ac5228: both model/centroid resource string
  references, five BL calls to 0x106ac4088, one BL to 0x106ac14fc,
  and external B to 0x106abf30c.

The two direct inference call sites agree with Ghidra xrefs. The first
caller entry lookup returns instruction_without_indexed_function,
and the resource loader candidate returns no_indexed_instruction_or_function.
Xrefs to both caller entries and the resource-loader entry are imported
linker data only. The linker spans are not complete recovered bodies.
No nine-channel mapping, model loader semantics or general sport
inference routine was newly verified.

WHOOP's public Workout API model documents a sport_name result
(https://developer.whoop.com/docs/developing/user-data/workout/).
This is evidence of an exposed result schema, not evidence of where
classification is computed. The public activity detection guide
(https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/)
describes post-session classification and member-history context, but
does not resolve the computation location.

CI on d1014e48bac4b57693c8a9f18b144e7411082c4f independently reported
tests and algorithm-freeze success. No physiological algorithm,
band setting, user data, proprietary model or production code changed.


## Sport-result provenance: separate metadata from actual prediction

Independent Ghidra reads of remaining prior activityDetection string
references resolved three more non-inference leads:

- 0x1000dbd08 -> FUN_1000dbcec: returns ActivitySettingsItem-related
  string identifiers conditional on an enum-like input.
- 0x1077f6260 -> FUN_1077f6004: Foundation URL and NSBundle resource
  resolution, including a fatal-error path if no candidate loads.
  This is a settings-resource loading lead, not a sport model.
- 0x102a2dd6c -> FUN_102a2dc54: inserts named registry/gallery-like
  items alongside Activity, Add and AdvancedLabs entries. The returned
  decompilation was bounded; no classifier computation was observed.
- 0x10050294c: executable instruction without an indexed containing
  function. This lookup cannot establish semantics.

The current public Workout API schema documents sport_name and score_state
and marks the older sport_id as deprecated after 2025-09-01:
https://developer.whoop.com/docs/developing/user-data/workout/
The 2026 support article identifies up to three predicted labels when
classification confidence is insufficient, and the May 20, 2026
product guide describes post-session classification separately from
continuous HR/strain capture:
https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection
https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/

These are public result/behavior descriptions, not internal IPA schema
or proof that inference occurs on a server. No API calls were made.

The new --sport-results-only focused scanner searches actual Swift
metadata for sport/activity label identifiers, session fields and explicit
prediction/classification fields. It normalizes underscore/case variants,
retains field/name-reference VAs and qualified owner provenance, and
separates prediction, session, label and named-type-only search leads.
Generic confidence/status alone is not evidence of a sport model.
Each group reports uncapped counts and capped candidate rows; unresolved
field names are counted. Only the first eight retained owners per group
supply bounded linker accessor candidates. Output format:
STRAP_IPA_SPORT_RESULT_OWNERS_V1. This is not an exhaustive call graph.
Three synthetic regression methods cover contextual matching, field
address/owner recovery and default census compatibility.

The prior owner scan is sufficient to rule out the three misleading
AI/sync identifiers. New field families are not present in that report,
so the focused sport-result scan has not yet been run on the actual IPA.
The connected bridge cannot execute the Python scanner. Fresh CI and
the new local report are still required. No band interaction, production
thresholds, physiology, model weights or device settings changed.


## Completed sport-result census: actual detected-workout models

Owner-generated ipa-sport-results.log (127,706 bytes) was read in full.
Format STRAP_IPA_SPORT_RESULT_OWNERS_V1; pinned executable SHA-256 and
UUID match the prior reports. The scanner examined 31,519 type records
and 126,018 field records, reported zero unresolved type records, zero
incomplete field descriptors and one unresolved field name under its
implemented checks. It retained 79 candidate rows across the four
original groups (17 prediction-labeled, 19 session, 31 label, 12 named
type), with no group truncation. These are metadata search leads,
not 79 classifier models. The 671,160 aligned linker starts agree with
the prior report.

The strongest new structurally verified owners are:

| Qualified type | Descriptor VA | Relevant stored fields |
| --- | --- | --- |
| Whoop.NewWorkoutDTO | 0x10a92205c | sportId, activityId, autoDetected, source, during, state, cycleId, score-related fields |
| WhoopHome.ActivityDetectedModel | 0x10aa578b0 | during, timezoneOffset, sportId, gpsEnabled, source |
| WhoopDesignModels.PillarActivityModel | 0x10a9b67ec | sportId, startTime, endTime, during, status, detectedActivityMetadata, destination |
| WhoopActivities.PostActivityData | 0x10aa13b20 | during, timezoneOffset, sportId, source, gpsEnabled |
| Whoop.Workout | 0x10a91cea4 | sportId, during, source, score, workoutResult |
| WhoopActivities.CoreDetailsActivityBody | 0x10aa13ae8 | sportId, startTime, endTime, gpsEnabled |

The stored autoDetected and sportId fields are distinct. A detected
workout is represented with a sport identifier, interval and provenance.
The metadata cannot establish who writes the sport identifier or the
execution location of its calculation. The presence of CodingKeys
for DTOs is serialization evidence, not proof of a received response
or the transport direction. No explicit prediction-array/label field
from the scanner's exact sport prediction vocabulary was present in
the 79 retained rows. This narrow negative result is not an exhaustive
absence claim about the binary (one unresolved name, ObjC metadata,
indirect references, other spellings and opaque implementation remain).

The V1 prediction-labeled group was too broad: ordinary workout score
and status, autoDetected flags, settings preferences and two UI
iconography types were false positives for classifier prediction.
The scanner now separates explicit prediction metadata, classification
state, detection state, preferences, sessions, labels, and named-only
leads (STRAP_IPA_SPORT_RESULT_OWNERS_V2). It does not interpret strain
score as sport confidence. A new regression method uses the observed
DTO/UI field combinations; the previous classification-confidence
fixture now expects the narrower state group. The new code has not
yet been executed against the IPA; the V1 evidence above is unchanged.

Live Ghidra data-reference verification:
- NewWorkoutDTO sportId type-reference field 0x10ac923b4 ->
  0x10a1c78de; autoDetected type-reference field 0x10ac92474 ->
  0x10a1cb0b2.
- Home ActivityDetectedModel sportId type-reference field
  0x10ae1cc78 -> 0x10a7b82ec.
- PillarActivityModel field records use a 12-byte stride, consistent
  with observed start/end and sportId field addresses. Its
  detectedActivityMetadata field record candidate at 0x10ad40b80
  has a type-reference xref 0x10ad40b84 -> 0x10a425dae and a name
  reference 0x10ad40b88 -> 0x10ab6a150. The symbolic type identity
  remains unresolved; no raw metadata bytes were returned.
- All five queried metadata accessor addresses (0x107f48e10,
  0x107f48e30, 0x10038df64, 0x10038ed98, 0x1031ecd90) were mapped
  executable but returned no_indexed_instruction_or_function.
  Accessor and descriptor xrefs were data-only. This does not
  establish an executable consumer or producer.

The next evidence target is the actual decoding/assignment path of
these specific records, especially the nested detectedActivityMetadata
type. Use verified symbolic field types, protocol conformance and
witness-table references, and a separately authorized analysis copy
if Ghidra needs additional function discovery. Do not re-run another
broad name census or assert server inference merely from a DTO name.
No production changes, vendor model files, data rows, BLE commands
or new PC configuration changes were made.


## Completed sport-result scan and consolidated deep batch

The owner-generated ipa-sport-results.log (127,706 bytes) was read in full
through STRAP-PC; format STRAP_IPA_SPORT_RESULT_OWNERS_V1, matching the
pinned executable SHA-256 and UUID. It reports 31,519 direct type records,
126,018 field records, one unresolved field identifier, and 79 retained
candidate rows across four groups (17 broad prediction, 19 session,
31 label, 12 name-only). No group truncation. These are structural
search leads including CodingKeys and UI types, not distinct classifiers.

Actual relevant owner fields and provenance:

| Owner | Descriptor | Selected evidence |
| --- | --- | --- |
| Whoop.NewWorkoutDTO | 0x10a92205c | sportId, autoDetected, activityId, source, during |
| WhoopHome.ActivityDetectedModel | 0x10aa578b0 | sportId, during, gpsEnabled, source |
| WhoopDesignModels.PillarActivityModel | 0x10a9b67ec | sportId, startTime, endTime, detectedActivityMetadata |
| WhoopActivities.PostActivityData | 0x10aa13b20 | sportId, source, during, gpsEnabled |

The NewWorkoutDTO sportId name-reference is 0x10ac923b8 and autoDetected
name-reference is 0x10ac92478. ActivityDetectedModel sportId name-reference
is 0x10ae1cc7c. These establish separate stored result fields, not their
producer or the source value. No explicit predicted-sport or predicted-
activity list identifier from the scanner's exact prediction-field set
appeared in the 79 untruncated candidate rows. One field identifier and
other possible names/representations remain unresolved; this is not
evidence that the general classifier is absent.

The broad V1 grouping incorrectly promoted ordinary score/status or
autoDetected fields and UI icon names into the prediction candidate
group. Corrected grouping in V2 separates explicit predictions,
classification state, detection metadata, preferences, session models
and label metadata; a generic score is not model confidence.
New regression test covers the actual observed DTO/flag distinction.
No claims about new V2 counts until that mode runs on the real binary.

Bridge cross-references to ActivityDetectedModel descriptor
0x10aa578b0 returned six data references, and its accessor 0x107f48e10
returned only imported linker and descriptor-data references. Reads of
0x107f48e10, 0x107f48e30, 0x10038df64, 0x10038ed98, and 0x1031ecd90
returned no indexed instruction/function. Additional neighbor probes
at 0x107f48d00/0x107f48e40/0x107f49000 returned tool errors;
0x107f49500 and 0x1031ed000 are instructions without indexed containing
functions. The successful nearby FUN_10038dfa8 (probe 0x10038e000)
copies a large value's fields and retains bridge objects; its owner
is not independently proved, and it does not establish sport inference.

### Consolidated read-only research batch

Added --deep-batch to the existing pinned-image scanner. It:

- Validates all eight known type-descriptor anchor names, including
  workout result, detected-workout, post-activity, preference and
  local exercise model types.
- Reads direct nominal Swift conformance records from __swift5_proto
  and reports their protocol-reference and witness-pattern addresses.
  For supported resilient trailing records it retains relative
  requirement/executable witness candidates. Indirect types, unknown
  flags, pack/global-actor layouts and undecoded witness patterns
  are explicitly unresolved.
- Resolves only four exact standard-library serialization imports
  (Swift.Decodable, Swift.Encodable and their init(from:)/encode(to:)
  requirement symbols) if validated classic Mach-O symbol/indirect-
  symbol metadata maps the actual pointer slot. Chained-only fixups
  and unidentified import names are not guessed or interpreted.
- Performs one aligned ARM64 encoding census for direct BL/B, ADR,
  adjacent ADRP+ADD and adjacent ADRP+LDR64 slot references to the
  fixed metadata/code and witness anchors. Retains explicit capped
  candidate lists, counts, and up to 64 prioritized linker entry
  candidates. Linker boundaries and encoding matches do not prove
  reachability, indirect dispatch or exact function bodies.
- Reads only the two bounded plain class_names.json assets, recognizes
  explicit supported JSON schemas, and reports taxonomy counts and
  exact/token match counts for fixed activity families. A token
  match such as bicycle in bicycle crunch is not a verified cycling
  class. No complete class list, model weights, encrypted model
  content, executable bytes, network credentials or account data
  exported. Unsupported schemas are reported rather than guessed.

Swift ABI reference:
https://github.com/swiftlang/swift/blob/main/include/swift/ABI/Metadata.h
and
https://github.com/swiftlang/swift/blob/main/include/swift/ABI/MetadataValues.h
The four standard-library symbol spellings were also checked against
the installed local Swift runtime's exported symbols. That is a
reference-symbol check, not a validation of the IPA's actual bindings.

Four additional synthetic regression methods cover resilient witness
candidate offsets, unsupported flags, exact imported-symbol slot
mapping, aligned branch/slot references and taxonomy schema/term
boundaries. Updated tests and real-IPA deep-batch execution are pending.
Bridge does not expose arbitrary execution or unindexed IPA bytes.
No firmware security, band settings, physiology or production
classifier code changed. Keep this research PR separate from
independent activity-model training in #640.

Remaining acceptance criteria: verified executable sport-ID producer
or an explicit verified source-result decoding boundary; exact
local exercise-model channel/placement provenance; independent
labelled activity replay for STRAP. Do not claim recovery of the
45-sport model from its public architecture or local exercise assets.


## Completed consolidated deep batch: actual sport-result serialization

Owner-run ipa-activity-deep-batch.log was retrieved in full (56,326
bytes, STRAP_IPA_ACTIVITY_DEEP_BATCH_V1). Executable SHA-256 and UUID
match the pinned 5.83.0 main binary. The actual plain class-name JSON
assets both parse as lists of distinct strings:

| Asset | Label strings | Cycling token matches | Elliptical token matches |
| --- | ---: | ---: | ---: |
| ActivityClassifier.class_names.json | 245 | 2 | 1 |
| RepDetector.class_names.json | 206 | 1 | 0 |

For both assets, running/walking/swimming/rowing token matches were
zero, strength token matches seven, and exact matches against the
scanner's fixed family alias sets zero. These counts do not establish
network output dimensions, exact exercise labels, or general automatic
sport coverage. In particular, a cycling token can occur in an
unrelated strength-exercise name. No weights or complete taxonomy were
exported.

The batch examined 77,642 Swift conformance records, with zero
unmapped records, 3,897 unsupported (non-direct) type references,
14 matching direct conformances and ten executable relative-witness
candidates. No match list truncation. Classic indirect-symbol
resolution checked zero matching slots, so no imported protocol name
was assigned from that parser. This is a metadata coverage limit,
not a negative result about Codable conformances. Forty selected
linker addresses were recovered without address-list truncation.

### Verified detected-workout coding boundary

Fresh Ghidra decompilation of the witness targets, rather than the
previous unsuccessful metadata accessor lookups, establishes the
following actual functions:

| Type | Witness call site | Target | Observed operation |
| --- | --- | --- | --- |
| WhoopHome.ActivityDetectedModel | 0x107f4861c | 0x107f4899c | Swift keyed decoding |
| WhoopHome.ActivityDetectedModel | 0x107f48654 | 0x107f48388 | Swift keyed encoding |
| Whoop.NewWorkoutDTO | 0x10038bb88 | 0x10038acfc | Swift keyed encoding |
| WhoopDesignModels.PillarActivityModel | 0x1031eac38 | 0x1031ea3d8 | Swift keyed decoding |
| WhoopDesignModels.PillarActivityModel | 0x1031eac4c | 0x1031e9f9c | Swift keyed encoding |
| WhoopActivities.PostActivityData | 0x106488e38 | 0x106488aa4 | Swift keyed encoding |

The Home model and NewWorkoutDTO/Pillar decode or encode call sites
noted above are corroborated by the fresh Ghidra xrefs where queried;
the other edges are aligned BL candidates in the real linker spans
and the target decompilations independently establish encoding.
NewWorkoutDTO decoder candidate 0x10038b07c and PostActivityData
decoder candidate 0x106488ff8 remain unindexed.

The actual Home CodingKeys string-to-case routine at 0x107f487e8
(probes 0x107f48840/0x107f48900) independently resolves the Swift
small-string constants and returned case ordinals:

| Case | Coding key |
| ---: | --- |
| 0 | during |
| 1 | timezoneOffset |
| 2 | sportId |
| 3 | gpsEnabled |
| 4 | source |

Its direct caller at 0x107f48324 is corroborated by Ghidra. The
key mapping agrees with the earlier qualified model/CodingKeys
reflection records. FUN_107f4899c reads case 0 via generic decode,
case 1 as String, case 2 via the standard Swift Int decode overload,
case 3 as Bool, and case 4 as String. The case-2 value is retained
in a local and then stored into output word 6 (offset +0x30).
FUN_107f48388 encodes the stored word at +0x30 with case 2, using the
standard Swift Int encode overload. This is a verified serialization
boundary: sportId is supplied by a decoder, preserved and encoded;
the observed routine is not the classifier assigning that value.
Do not infer other memory layouts, transport endpoint, server-only
inference, or sport taxonomy from these five keys.

PillarActivityModel's decompiled decoder/encoder also use typed
keyed containers, including an optional Int64 at case 10; the key
mapping was not independently recovered for that case. No claim
that it is a classifier output rather than an ordinary data field.

The local inference BL edges 0x106ac0564/0x106ac0614 -> 0x106ac0640
are again corroborated. No new verified path from that exercise
model to the Home sportId producer. The helper 0x106a798ac returns
a static metadata address; model loader helper 0x106ac4088 remains
unindexed. The next missing evidence is the origin of the Decoder
passed through the Home witness, including any network response
boundary or local intermediate representation, and the actual
45-sport inference producer. Current read-only bridge exposes no
general project reconstruction or indirect call graph; absence of
direct xrefs is not absence of a producer.

No band connection was used, no BLE or firmware operations performed,
and no production code or physiological algorithms changed during
this follow-up. These findings are limited to the pinned app binary.


## Extended public research and independent sport-classifier validation — 2026-12-14

### Evidence boundary

No fresh binary reads in this follow-up: STRAP-PC reported that the
tunnel client had not been seen for 300 seconds. The existing 5.83.0
binary evidence establishes a local exercise inference path and a
separate Home detected-workout Codable boundary, not the complete
general sport producer. Public sources below are additional evidence,
not substitutes for a recovered implementation.

### New September 2026 patent publications

1. WHOOP, Movement score, US20260256381A1 (published 2026-09-03;
   priority 2025-03-03), description of method 600 and activity
   classification alternatives:
   https://patents.google.com/patent/US20260256381A1/en
   Describes combining accelerometer/gyroscope and cardiac measurements,
   temporal convolution/recurrent/attention models, probability smoothing,
   and adaptation to user/device context. It explicitly permits wearable,
   companion-device, remote and distributed execution. These are
   disclosed alternatives for activity/movement scoring, not proof that
   any particular alternative is deployed for the 45-sport feature.
2. WHOOP, Edge processing of physiological data, WO2026193065A1
   (published 2026-09-17; priority 2025-03-10), Fig. 6 and paragraphs
   0100–0101 and subsequent filter/inferencing description:
   https://patents.google.com/patent/WO2026193065A1/en
   Describes a remote foundation model with downstream tasks including
   activity classification and a local student/filter for selecting
   useful sensor windows. This is new evidence of a disclosed hybrid
   design, not a verified MG 50.44.1.0 deployment or confirmation of
   where today's particular workout classifier executes.

WHOOP's current Core Algorithms hiring description explicitly covers
exercise-related ML services and backend/cloud deployment:
https://jobs.ashbyhq.com/whoop/5502fb12-e948-4f62-8db6-b725fb3dc8e5
Its separate edge algorithm research role describes embedded ML:
https://jobs.ashbyhq.com/whoop/23264cb1-d3cf-43e6-b05a-ec5f0fca56c6
These descriptions support the existence of both processing environments,
not an inference path for a specific product version. The AWS sensor/app
data processing disclosure corroborates cloud infrastructure:
https://www.whoop.com/us/en/full-privacy-policy/

### Current product behavior and historical training evidence

The May 4, 2026 support article describes 45 auto-classifiable activities,
top-three suggestions when confidence is low, and possible post-exercise
delay. Its FAQ names 12 minutes and strain 0.1 among missed-workout
conditions. The May 20 guide describes a typical 15 minutes of sustained
elevated HR, whole-session classification, and personal context.
The troubleshooting article instead describes 10 minutes. Do not combine
these public descriptions into an exact shipping gate or copy their
numbers into STRAP without real validation.
https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection
https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/
https://support.whoop.com/s/article/WHOOP-Troubleshooting-101

The original 2017 WHOOP-authored Activity Auto-Detection announcement
describes supervised learning from both logged workouts and similarly
large sets of activity periods users did not log as workouts:
https://medium.com/@whoop/activity-auto-detection-your-whoop-knows-when-you-work-out-a3ef227230d
This supports a separate workout-versus-nonworkout training objective.
It does not provide modern training labels or parameters.

The public Strength Trainer R&D article traces the strength system to
PUSH technology and reports initial validation on more than 10,000
repetitions:
https://www.whoop.com/us/en/thelocker/the-research-and-development-behind-strength-trainer/
WO2024031079A1 describes accelerometer/gyro fusion to reduce gravity
artifacts, exercise recognition and repetition detection:
https://patents.google.com/patent/WO2024031079A1/en
The 5.83.0 exercise inference and rep detection evidence is compatible
with that research family, but neither source proves the exact nine
and eleven input channel mappings. Do not use the local exercise
class-count inventory as the general sport model.

### Independent open-source cross-check

Re-read the current default-branch NOOP WorkoutTypeClassifier.swift
(blob 3a44c34789b18e017451399ff35f4385726bda79):
https://github.com/ryanbr/noop/blob/main/Packages/StrandAnalytics/Sources/StrandAnalytics/WorkoutTypeClassifier.swift
It explicitly implements an advisory coarse heuristic for walking,
running, strength, cycling, skiing and other, using HR summaries,
gait-tick composition, low-rate motion variation, duration and energy
estimates. The file describes synthetic-only validation; it excludes
high-rate raw IMU fine-grained classification. Its comment calls gait
class zero still, whereas STRAP's reference-firmware investigation
has established the manufacturer-defined unknown class. Do not treat
unknown as evidence of inactivity or direct raw cadence as SPM.
The current NOOP WorkoutDetector.swift (blob
97aee8e826c54bfadf45f874617a2fd9dc44a555) is a separate retrospective
HR/motion detector:
https://github.com/ryanbr/noop/blob/main/Packages/StrandAnalytics/Sources/StrandAnalytics/WorkoutDetector.swift

OpenStrap/edge search and repository source excerpts show detected
workout suggestions and user-confirmed session persistence, rather
than evidence of a recovered 45-sport vendor classifier. Relevant files:
https://github.com/OpenStrap/edge/blob/main/lib/data/local_repository_impl.dart
https://github.com/OpenStrap/edge/blob/main/lib/ui2/screens/log_workout.dart
The search was not an exhaustive audit of every branch or file.

### Newly identified independent elliptical/cycling validation source

REALDISP (Banos, Toth, Amft; UCI dataset 305; DOI 10.24432/C5GP6D;
CC BY 4.0) is especially useful for this project:
https://archive.ics.uci.edu/dataset/305/realdisp+activity+recognition+dataset
It contains 17 participants, 33 activities and nine body-mounted IMUs
with three attachment scenarios. A31 rowing, A32 elliptical bike and
A33 cycling are distinct annotated classes. S6 and S8 are left/right
lower-arm sensors; accelerometer and gyro signals from one placement
should be evaluated separately to match a single wrist/forearm band.
The official column list has an apparent formatting inconsistency
around S7; confirm the 120-column structure against the original
dataset documentation and real files before slicing. Do not infer
channel offsets from that typo. The UCI download is 2.5 GB and the
listed license permits sharing/adaptation with attribution.

Complementary independent datasets:
- PAMAP2 (UCI 231): nine participants, 18 activities, 100 Hz wrist
  IMU plus HR, including cycling. Select only wrist channels for
  comparable evaluation and verify actual label coverage per subject.
  https://archive.ics.uci.edu/dataset/231/pamap2+physical+activity+monitoring
- RecGym (UCI 1128): ten participants, 50 gym sessions, wrist IMU
  at 20 Hz, with a Null class between exercises. Use the accel/gyro
  inputs only; do not assume its additional capacitive input exists
  on MG. Cycling/riding and strength recognition are useful targets;
  elliptical is not a documented class.
  https://archive.ics.uci.edu/dataset/1128/recgym+gym+workouts+recognition+dataset+with+imu+and+capacitive+sensor
- CAPTURE-24: 151 participants, 3,883 recorded hours, 2,562 annotated
  hours of free-living wrist acceleration (CC BY 4.0); useful for
  ordinary movement and false-workout validation, not a six-axis
  exercise/rep dataset.
  https://www.nature.com/articles/s41597-024-03960-3

Suggested independent evaluation (not performed here): reserve
participants before windowing, compare identical single-placement
inputs, report per-class precision/recall, confusion matrices for
cycling vs elliptical vs rowing, open-set rejection/coverage,
false detections per wear-day, and start/end timing errors. Separate
the general sport classifier from exercise/rep inference. Calibrate
and lock the rejection rule on development subjects before testing.
Do not claim exact WHOOP parity from benchmark performance.

Current repo search did not find REALDISP on main. A PAMAP2/RecoFit
reference in SIXTEEN_BIOMETRIC_FORMULA_AUDIT.md concerns the third-party
Sixteen app, not already trained STRAP models. PR #640 currently
reports a confirmed-sleep-boundary activity fix, not the full
temporal model branch; use the actual current branch state before
assigning further implementation. No data downloaded or model trained
in this follow-up.

The most informative next binary investigation remains the actual
source that invokes the decoded Home workout result, and a controlled
normal-use offline/online result availability comparison on an
authorized device. Such a comparison may constrain dependencies,
but by itself cannot prove exact model execution location. Do not
intercept credentials, bypass service protections, or use restricted
API materials to reverse engineer the service. WHOOP's API terms
explicitly restrict reverse engineering, circumvention, and competitive
use (subject to applicable law):
https://developer.whoop.com/api-terms-of-use/
No production code, BLE, firmware, raw data or physiological scoring
changed. The prior head 9752ef910b0b65d983fce264d32726dabf396a54
passed both tests and algorithm-freeze at fresh verification.


## Firmware-to-cloud input provenance and STRAP consumer audit

The remaining investigation must distinguish the input signal pipeline from
the model that produces the final sport label. WHOOP's May 20 2026 product
guide describes combined HR/motion, personal workout history, and complete-
session classification. The September 17 2026 patent WO2026193065A1,
paragraphs 0041–0042 and 0100–0101, explicitly describes a wearable, a phone
communication bridge and optional remote activity-type inference. This is
a disclosed architecture, not proof of the deployed 5.83.0 runtime graph.

Current repository evidence independently reread:

- docs/research/FIRMWARE_GAIT_PRODUCER_TRACE_20261214.md, PR #627 head
  fd82edaa47451b89c8b8b29906dfb2776d8b0c06: reference firmware 50.41.1.0
  reads the hardware pedometer activity register 0xa0 through 0x79b4c,
  copies the packed tuple at 0x4ec4e to context+0x1a12, and serializes
  the class at context+0x1a15 into R18 inner byte 55 and reference R22
  tag-6 inner byte 17. Manufacturer vocabulary is unknown/walk/run,
  not a general sport ID. Actual current firmware 50.44.1.0 and R22
  physical emission still need separate validation.
- docs/SENSOR_DECODING_5830_PHASE1.md (blob be12ac1d689bdcc82c9319681e2772989daa54e5):
  observed Gen5 R21 accel and gyro ODR 100 Hz, separate count/range/flags
  and bias metadata. This is an available high-rate motion input,
  unlike a low-rate cadence-only heuristic. Independent counts and
  sensor validity must be preserved.
- docs/research/ADAPTIVE_BYTE_EVIDENCE.md (blob
  cb3aa89afab6e1fb87fed26ebaae6da3dd150bb1): 5.83.0 reflection identifies
  StrapSensorDataEnvelopePacket (0x10a976d78), StrapHistoricalDataPacketEntry
  (0x10a985540), UploadSipDataRequest (0x10a985024), and R28 Spectrum
  Information Packet category. These are existing raw-payload retention
  and upload architecture leads, not a verified sport-specific upload
  call chain. R28 body, actual emission, units and sport-model consumption
  remain unresolved. No service request was sent.
- Current main ios/Strap/Analysis/Activities.swift (blob
  7c2757f6badd27bbecff7f513d211ef56703e2cb): ActivityMotionIntelligence
  queries qualified session aggregates and reports V21 intensity/angular
  velocity, V22 motion and coverage. It retains the existing session kind
  rather than independently assigning a precise sport. Its motion-profile
  categories are not a trained 45-sport classifier. ActivityDetect still
  contains coarse cadence/HR/motion thresholds and a legacy gaitStill
  constant. Audit the manufacturer unknown-class semantics and actual
  cadence units before changing any consumer; no production change here.

Priority is now input sufficiency and provenance, not trying to recover
remote model weights from a result DTO. Establish exact R21 acquisition
and coverage per labelled workout; investigate R22 motion and R28 spectral
producer/retention without asserting sport-specific consumption; compare
local feature windows against independently annotated activities. An
independent single-placement temporal classifier must retain an unknown
outcome when the evidence cannot distinguish sport. Use REALDISP for
cycling/elliptical/rowing and separately qualify the actual MG acquisition
domain. Do not infer model weights, exact feature set, or cloud execution
location from packet names or a patent.

The STRAP-PC tunnel again reported no client seen for 300 seconds. No
new firmware/IPA decompilation, actual dataset download/training, native
test execution, BLE operation, or algorithm change occurred in this
follow-up. The existing public patent and already established binary
evidence support the input-pipeline research direction, not an assertion
that the original server classifier has been recovered.
