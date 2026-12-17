# Where WHOOP copies a sport ID and how a missing value becomes zero

15 December 2026 · PR #641 · iOS 5.80.2 and 5.83.0

## Findings

The numeric assignment in the iOS cycle model is now localized. On the path checked in both images, a supplied integer passes through unchanged. An absent optional sport becomes **0** in the outer workout. The original optional survives in the nested result. An explicit 0 denotes Running in both bundled sports catalogs. This makes the outer value ambiguous. It does not establish that anyone saw a false Running label.

The Add Activity save event has a different ambiguity. Its analytics field `activity_autodetected` comes from `ActivityObject.fromPrediction`. A selected suggestion can carry this flag. Seeing it cannot establish automatic assignment without user action.

These findings trace two client behaviors. The first component that selects a general sport from sensor data remains unidentified. Neither a firmware-only nor a server-only implementation follows from these checks.

## ID provenance

The [cycle response trace](WHOOP_IOS_CYCLE_WORKOUT_SPORT_ID_20261215.md) follows the optional integer from NewWorkoutDTO to WorkoutResult. The [detected save trace](WHOOP_IOS_DETECTED_AND_USER_ACTIVITY_SUBMISSIONS_20261215.md) shows a placeholder of −1 and a generic request type on a particular Home action. They do not identify one shared workout. A workout can have a distinct activity record ID, sport ID, source and detection marker.

| Observed input | Outer Workout.sportId | What can be concluded |
| --- | ---: | --- |
| Absent WorkoutResult.sportId in a present result | 0 | No sport supplied on this path |
| Explicit −1 | −1 | Generic Activity in the legacy catalog |
| Explicit 0 | 0 | Running in the catalog. The source of that choice needs separate evidence |
| Explicit 1, 45 or 63 | Same integer | Cycling, Weightlifting or Walking respectively |
| Only the flattened 0 survives | 0 | Cannot distinguish missing from explicit 0 |

The record ID also defaults to zero. Never join observations on that fallback. The source string has its own empty fallback. The nested WorkoutResult retains the optional ID, sport and source. The raw detection marker belongs to NewWorkoutDTO and is absent from this WorkoutResult layout. Preserve it independently at decode time. Gait codes in [R18](WHOOP_FIRMWARE_GAIT_AND_CADENCE_UNITS_20261215.md) describe steps and have separate meanings.

## Static evidence

All addresses are unslid ARM64 virtual addresses. The verifier pins the main executable by size, SHA-256, UUID and encryption flag, checks selected Swift reflection and value-witness metadata, then verifies call targets, arguments, memory accesses and conditional selection. It never executes the vendor application.

| Site | 5.80.2 | 5.83.0 |
| --- | --- | --- |
| Optional result mapper | 0x100331a10 | 0x100387e3c |
| Workout array loop | 0x10015a028 | 0x1001dc89c |
| Workout assignment | 0x10015b11c | 0x1001dd9c0 |
| Final sport store | 0x10015b324 | 0x1001ddbc8 |
| Update writes fromPrediction | 0x1063991c0 | 0x10732dd50 |
| Save case | 0x106398c3c | 0x10732d7bc |
| Add Activity analytics builder | 0x1063abab0 | 0x1073408bc |

1. CycleResult.strain at +400 carries an optional 104-byte CycleStrainResult. Its workouts array at +96 supplies 256-byte WorkoutResult values. Cycle.strain.workouts contains 416-byte Workout elements. The loop places one result at +160 in each element before calling the assignment function.
2. The following offsets are relative to the assignment function. With a present nested result, +0xa8 and +0xac read the sport payload and optional tag at result offsets 184 and 192. The tag is spilled at SP+100 and the payload at SP+104. At +0x1f8 to +0x208 the function compares the tag with 1, selects the zero register on equality and the supplied payload otherwise, then stores to Workout+96. The earlier +0x174 to +0x184 sequence writes the record ID at +32 from a separate pair. The guard at +0xe0 skips assignments when the enclosing result is absent.
3. The independent [candidate mapper](IPA_583_PREDICTION_SELECTION_PROVENANCE_20261215.md) sets EditActivity.fromPrediction for a 5.83.0 suggestion. In both builds the update event reads this fifth field through the offset vector, saves it at async context +73 and copies it into the fifth ActivityObject field. The assignment helper uses ActivityObject metadata and the interactor's activityObject offset slot.
4. The save branch reads that same Boolean, passes it in w2, stores it at async context +240, and loads it into w26. The analytics builder stores the field name and that byte in the Add Activity save event. Update and save are separate events. The trace cannot establish that a given suggestion reached save, that it was unchanged, or that the server received this flag.

## Cross-check with published sport names

[WHOOP's guide](https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/) gives 45 examples of automatic labels and describes session-level analysis using movement, heart rate, prior activities and time context. Matching those examples against the [developer sport table](https://developer.whoop.com/docs/developing/user-data/workout/) by lowercased name gave 42 exact matches. The other three need interpretation. Track and field maps by punctuation to 35. Ultimate frisbee likely corresponds to Ultimate (82). Hiking may correspond to the broader Hiking/Rucking category (52). Keep those three distinct from exact matches. These numbers describe terminology, not classification accuracy, a measured class order, or an exhaustive output vocabulary.

The public developer schema marks sport_id as legacy and uses sport_name. Its example pairs a running name with 1, contrary to its table. Both inspected IPAs contain the same eight-entry sports.json with Running at 0. The table and both bundles agree on that ID. The bundle is a partial catalog. Do not translate the app's optional integer into a required public API field or treat a sequence of class indices as these IDs.

## Reproduction and limits

Run from the repository root with local owner-provided files.

```sh
python -m tools.ipa_workout_sport_trace "$IPA_5802" "$IPA_5830"
python -m tools.ipa_activity_submission_trace "$IPA_5802" "$IPA_5830"
python -m tools.android_activity_result_trace "$APKM_54830"
python -m unittest discover -s tests -p 'test_ipa_workout_sport_trace.py'
python -m tools.research.workout_sport_evidence "$EARLIER_JSON" "$LATER_JSON"
```

The final command is optional. It accepts two chronological private JSON arrays of normalized NewWorkoutDTO observations from the same account. Keep only the optional fields `activityId`, `sportId`, `source` and `autoDetected`. Do not feed it the public API schema, flattened IDs or device step codes. Protect the originals locally. The program reports counts only, rejects duplicate positive IDs per snapshot and excludes zero or missing join keys. It distinguishes optional presence changes from a transition from −1 to a nonnegative ID. The subgroup with unchanged `auto` and true markers is a literal filter, not a guarantee of provenance. Edits or integrations between snapshots remain possible.

The archives passed full ZIP CRC checks across 6,734 and 6,753 IPA members and 10 outer APKM members. The new verifier produced identical output twice. An independent local check changed one bit at each of eight selected sites per in-memory image after identity validation. All 16 changes were rejected. The original archives were left intact. The existing Android verifier again found the −1 tile and the separate details-name path. Local comparison tests used synthetic inputs only.

There was no matched, unedited real workout before and after processing. No inference weights, vendor execution, service requests, firmware writes or production changes were involved. A paired observation can establish when an explicit value first became visible. It cannot recover the classifier's internal decision function.
