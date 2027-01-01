# How iOS reads a workout’s sport ID from a cycle record

15 December 2026 · PR #641 · Offline analysis of the pinned 5.80.2 and 5.83.0 iOS executables

## Finding

The cycle range request has a typed JSON response that can deliver a numeric sport ID for a workout. On the mapped path the app copies that optional integer, including the marker for a missing value, to the workout result. It copies the record ID and source separately. The sport value already exists at the input to this conversion. This resolves one input to the [previously verified NewWorkoutDTO decoder](WHOOP_ACTIVITY_DETAILS_AND_WAC_CANDIDATES_20261215.md).

The request is `GET /activities-service/v1/cycles/aggregate/range`. The builder appends a user ID, start and end times and a limit of 50 with initial offset 0. This is a cycle read. The [Add Activity prediction request](IPA_583_GENERAL_SPORT_PREDICTION_RESPONSE_20261215.md) has a different response and a separate consumer. No request was sent.

| Input in a cycle record | Output in CycleResult | Evidence |
| --- | --- | --- |
| workouts[].sportId | strain.workouts[].sportId | Optional signed integer and its presence marker are copied |
| workouts[].activityId | strain.workouts[].id | Separate optional unsigned integer and its presence marker are copied |
| workouts[].source | strain.workouts[].source | Optional Swift string pair is forwarded |
| workouts[].autoDetected | No field of this name in WorkoutResult | Optional Bool on the input. This loop gives no basis to use it as a sport label |
| activities[] | activities[] | Separate optional ActivityV2DTO array. Its id, source, type and sourceId are optional strings. No sportId member was found on that type |

A missing sport stays distinguishable from a supplied integer such as −1 through this copy. There is no observed instance of −1 in this response. Android's detected tile uses that literal in a separate action. The static trace cannot link that action to an iOS record.

## Cross-version checkpoints

All addresses are unslid ARM64 virtual addresses. The verifier follows a fixed entry per pinned executable and checks the intermediate metadata, imports, calls and field layouts.

| Checkpoint | 5.80.2 | 5.83.0 |
| --- | --- | --- |
| Entry installing the cycle callback | 0x10026ff0c | 0x10038f920 |
| Concrete request dispatch wrapper | 0x10026fd88 | 0x10038f79c |
| GetNewCyclesAPIRequest witness table | 0x10b56bdc8 | 0x10bd17010 |
| URL builder | 0x100440a0c | 0x100229628 |
| Response witness | 0x100440c34 | 0x100229850 |
| Foundation JSONDecoder.decode call | 0x1009a5374 | 0x1016ba4a8 |
| PaginatedDTO decoder | 0x1006329c4 | 0x10115c1b0 |
| NewCycleRecordDTO decoder | 0x1003325bc | 0x1003889e8 |
| NewWorkoutDTO decoder | 0x100334c50 | 0x10038b07c |
| Record handler | 0x10026ff98 | 0x10038f9ac |
| Cycle conversion | 0x1002fd624 | 0x10038ff28 |
| Strain and workout conversion | 0x100331a10 | 0x100387e3c |

### How the result type was identified

1. In 5.83.0 the dispatch wrapper supplies the concrete request metadata in x5 and the APIRequest witness table in x7 at 0x10038f824–830. The table resolves to conformance 0x1097ada58. Slot 3 leads to the URL builder. Slot 7 leads to the GET method setter. The literal segments and manually reconstructed Swift small strings give the query fields above.
2. Slot 1 contains a tagged type reference to `PaginatedDTO<NewCycleRecordDTO>`. Slot 8 calls the witness factory at 0x1001df8b8. Its type reference resolves to the same specialization at 0x10a1ccf34. The factory uses the page's Decodable conformance, and the generic response decoder passes that witness to Foundation. The page decoder reads case 2, records, using an optional array decoder and stores it at +32. The transform at 0x10038f85c loads +32 and selects empty array storage on nil.
3. The cycle decoder's keys and field types resolve case 3 to optional [NewWorkoutDTO] and case 4 to optional [ActivityV2DTO]. The array witness helpers call separate element witnesses. The workout element resolves to the same Decodable initializer at 0x10038bb30 used by the earlier field trace. The two arrays occupy +480 and +488 in a 496-byte record.
4. The entry installs callback 0x10038fe70, which leads to the record handler. The handler uses a 496-byte input stride, calls the cycle converter at 0x10038fa70, then passes its 512-byte CycleResult to JSONEncoder at 0x10038fab8. The observed encode is part of local result conversion. It does not establish an upload.

### How the copy was checked

The record handler's cycle conversion calls the 104-byte strain conversion at 0x1003901c0 and places its result at +400. It separately reads activities at +488 for output +504. The workout loop loads the array at +480, checks for nil and zero count, then advances by 328 bytes per input and 256 bytes per output. The verifier checks those sizes against Swift value witnesses and member offsets against field offset vectors in both binaries.

- The input cursor x28 is 144 bytes into each element. The sport load at 0x100387f24 uses −96 for the payload and −88 for the tag, giving offsets 48 and 56. They pass through separate stack slots +304 and +300. At 0x100388104–110 the stores use output array offsets 216 and 224. Subtracting the 32-byte header gives WorkoutResult offsets 184 and 192.
- The record ID uses input offsets 104 and 112, stack slots +224 and +220, then output offsets 88 and 96. The source pair travels from +312 to +168. The loop returns its array at CycleStrainResult +96. These are memory offsets for the specified builds, never sensor packet offsets or wire key numbers.

## Reproduction and limits

Run from the repository root with Python 3.11 or later. The trace reads the pinned main executables and emits structural results only.

```sh
python -m tools.ipa_activity_cycle_trace "$IPA_5802" "$IPA_5830"
python -m tools.ipa_activity_candidate_trace "$IPA_5802" "$IPA_5830"
python -m tools.ipa_activity_index --ipa "$IPA_5830" --deep-batch
python -m tools.android_activity_result_trace "$APKM_54830"
python -m unittest discover -s tests -p 'test*activity*.py'
```

Both cycle traces passed. The earlier candidate and 5.83.0 deep-batch JSON outputs matched their previous results byte for byte. The Android result check passed. All 42 targeted tests passed locally, including six new synthetic tests. They cover references, layout, optional payload and tag moves, invalid bounds, and tail branches. These are structural checks on specific builds. They do not execute the app, prove callback scheduling or exhaust all paths.

**Remaining gap.** The earliest confirmed numeric input on this route is the optional workout field at decoding. An API can return a sport supplied earlier by the user, an integration, a device or a classifier. This does not determine which component first assigned it. An unedited workout matched by interval and record ID, observed before any suggestion is accepted and after sync, would distinguish when a label appeared. The computation that chose it would still require separate evidence.
