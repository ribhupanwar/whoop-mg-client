# What the iOS app sends when saving a detected workout

15 December 2026 · PR #641 · Static verification of the 5.80.2 and 5.83.0 main executables

## Finding

The detected-workout request starts with an integer `sportId` in memory. Its JSON body uses the literal string `activity` for `type` and contains no sport ID field. The Swift success value is the empty tuple `()`. This particular callback therefore supplies no typed key for matching a subsequent cycle workout. A different save path starts with a supplied ID, looks up a name and expects an activity record back.

| Evidence | Detected-workout path | User-source path examined |
| --- | --- | --- |
| Request | `PostActivityDetectedRequest` | `ActivityRequest.Post` |
| POST route | `/activities-service/v1/user-state/workout` | `/activities-service/v2/activities` |
| Body | `ActivityDetectedV2Body` | `ActivityParametersDTO` |
| Encoded fields | `during`, `type`, `source`, `gpsEnabled` | Six optional fields use `encodeIfPresent`. They are `during`, `timezone`, `source`, `type`, `sourceId`, `scoreState`. |
| Type | Constant `activity` | String returned from `sportIdentifierWithID:` on success |
| Source | Passed through from the input model | Enum case 1, serialized as `user` |
| Source ID | No such body field | This caller supplies nil, so the encoder skips this key |
| Swift success type | `()` | `ActivityV2DTO` |

The scope is two request implementations and a specific user-source caller. The code does not establish that every automatic detection runs either request, the actual HTTP response bytes, or which other uploads a session might involve.

## Home action and the save callback

Both builds contain the same concrete example of the detected path. The home processor constructs a model with **sportId −1, GPS disabled and source `auto+user`**. The negative ID is already present before the request. The earlier [Android action trace](WHOOP_ANDROID_WAD_ACTION_TO_SYNC_AND_EXERCISE_BRIDGE_20261215.md) found the same initial values. The two encoders have different shapes. The iOS body adds the literal `type` field described above.

| Stage | 5.80.2 | 5.83.0 |
| --- | --- | --- |
| Home processor model stores | `0x1072e0458` | `0x107f43178` |
| ActivitiesService async wrapper | `0x10728c56c` | `0x107ee9dbc` |
| Detected request dispatch | `0x10728c23c` | `0x107ee9a8c` |
| Successful continuation | `0x1072e074c` | `0x107f4346c` |
| ProcessNow trigger helper | `0x100aad3f4` | `0x101c64b18` |
| Feature description routine | `0x100aa68d4` | `0x101c5df50` |

1. The `HomeProcessorInteractorProtocol` witness forwards a branch argument. The value 1 takes a date parsing route and skips the nearby `SleepProcessCard` block. The workout path is conditional on further checks. The UI event supplying this argument remains unverified.
2. At async frame +96 the code assembles the 80-byte model. It writes −1 at +144, a zero byte at +152 and a nine-byte Swift string at +160. The verifier decodes that string and checks the copy to +16 for the call.
3. The interactor's `activitiesService` property at object offset +16 has type `ActivitiesServiceProtocol`. The call selects witness slot +16. In the concrete `ActivitiesService` conformance this resolves to the async wrapper above. The wrapper passes the model to the detected request dispatch verified below. Dependency injection at runtime remains unobserved.
4. On the no-error continuation the interactor uses its `processNowService` property at +120. It passes 9 to a helper that forwards the value into the trigger protocol call. In both binaries case 9 of `ProcessNowFeature` is `saveWADActivity`. The corresponding description jump table selects `WAD Activity Save`. This connects the save callback to a processing trigger. It does not demonstrate upload completion, a sport decision, or the routine that first detected the interval.

## From the input model to the request body

The dispatch passes an `APIRequest` witness and `PostActivityDetectedRequest` metadata. Its first member is an 80-byte `ActivityDetectedModel`. The body builder copies this model into the converter. These are byte offsets in the pinned Swift layouts.

| Input | Body | Evidence |
| --- | --- | --- |
| `during` +0 | `during` +0 | The converter reads the two interval components and builds a string. |
| `timezoneOffset` +32 | No separate key | No matching body member or coding key |
| `sportId` +48, Swift Int | No separate key | The converter constructs the eight ASCII bytes of `activity` in registers and stores them at `type` +16. |
| `gpsEnabled` +56 | `gpsEnabled` +48 | Boolean load, mask and store |
| `source` +64 | `source` +32 | String pair copied through the converter |

The verifier follows the Encodable witness to its four ordered keys and the three String and one Bool encoding calls. It also checks the JSON encoder, request body and HTTP method setters. The success signature is Swift `yt`, and the associated success witness immediately returns. A void success contract does not imply a particular status code or an empty network response.

## Where an actual name enters the other path

The user-source caller saves its incoming argument, reloads it for `sportIdentifierWithID:`, and checks the optional result. The selector has a matching method record whose implementation queries `activity_type_internal_name` using `stringAtPath:`. The returned string goes into `ActivityParameters.type`. The caller writes a nil pair into `sourceId`. The trace verifies the method record and call site statically. Objective-C dispatch was not observed at runtime.

The typed response decoder reads `type` and `sourceId` as optional strings at offsets 144 and 160 of a 176-byte `ActivityV2DTO`. The conversion to `ActivityV2` checks that `type` is present and copies the optional `sourceId`. Other checks can also reject the record.

The [cycle read](WHOOP_IOS_CYCLE_WORKOUT_SPORT_ID_20261215.md) contains two distinct collections. The new checks link the named `Cycle.cycleResult` property to the 512-byte `CycleResult` layout, then follow `activities` at +504 through the same DTO converter used for the user POST and into `Cycle.activities`. The sibling `workouts` collection carries numeric `sportId` and `activityId` through a separate mapper. A shared conversion function establishes type compatibility. It does not establish that two records describe the same workout.

## Reproduction

Run locally with both complete owner-provided archives. The verifier checks the main executable SHA-256, size, UUID and encryption flag before checking instructions and metadata. It reads no personal records and sends no requests.

```sh
python -m unittest discover -s tests -p 'test_ipa_activity_submission_trace.py'
python -m tools.ipa_activity_submission_trace "$IPA_5802" "$IPA_5830"
python -m tools.ipa_activity_cycle_trace "$IPA_5802" "$IPA_5830"
```

| Main executable address | 5.80.2 | 5.83.0 |
| --- | --- | --- |
| Detected request builder | `0x1072905d0` | `0x107eede20` |
| Detected model conversion | `0x10728e1b8` | `0x107eeba08` |
| Detected body encoder | `0x10728dfa4` | `0x107eeb7f4` |
| Internal-name lookup | `0x1001f6d6c` | `0x1000bcf10` |
| User parameter conversion | `0x1002624d8` | `0x1000d5574` |
| User body encoder | `0x100262768` | `0x1000d5804` |
| Activity response decoder | `0x10032f9dc` | `0x1000ed344` |
| Shared activity converter | `0x1002bed54` | `0x1000ebf64` |
| Cycle activity loop | `0x100157f4c` | `0x1001da7c4` |

Fresh ZIP CRC checks passed for all 6,734 entries in 5.80.2, all 6,753 entries in 5.83.0 and all 10 outer entries in the Android 5.483.0 APKM. Both full-IPA runs of the new verifier produced identical output on repeat. The 5.83.0 [prediction selection](IPA_583_PREDICTION_SELECTION_PROVENANCE_20261215.md) and [historical reader](IPA_583_HISTORICAL_DB_READER_PROVENANCE_20261215.md) verifiers also passed from the complete archive, resolving the earlier truncated-input limitation for these checks.

## Remaining question

The evidence is consistent with classification arriving through later processing. It does not locate the first producer of a non-generic sport, establish an exclusive server implementation, or show that a suggested activity was automatically applied. No classifier, model weights or matching threshold were recovered.

The next discriminating evidence would be an owner-authorized, time-ordered record of one unedited automatic workout with a stable identity before and after processing. Track its numeric activity ID, sport ID, source, detection marker and any later user edit separately. Time overlap or a matching display label alone cannot establish identity. Keep the [suggestion flow](IPA_583_PREDICTION_SELECTION_PROVENANCE_20261215.md) and [sensor upload readiness](IPA_583_WAD_SAVE_SENSOR_REVISION_REQUIREMENTS_20261215.md) separate from the first assignment of a sport.
