# WHOOP activity labels and Add Activity candidates

15 December 2026 · Research PR #641 · Android 5.483.0 build 709799 and iOS 5.80.2 / 5.83.0

## What the client evidence establishes

Android can obtain a workout's internal name from the activity details response. The app can display this value during a refresh. On iOS a feature flag and an available cycle ID gate a prediction request used in Add Activity. The client counts the returned candidates and has a handler for selecting one. These findings narrow the role of the [previous prediction GET trace](IPA_583_GENERAL_SPORT_PREDICTION_RESPONSE_20261215.md). That trace cannot by itself establish how the original automatic workout gets its sport.

| Value | Observed role | Remaining question |
| --- | --- | --- |
| Android `sportId = -1` | Literal in a detected tile action | Where an automatically assigned sport first originates |
| Android `activityIdV2` | Identifies the activity opened in details | Whether a particular detected interval later becomes that record |
| Android `activityTypeInternalName` | A string supplied to the details view and edit routing | Whether a specific name came from prediction, manual choice, an integration or a prior edit |
| iOS `ios-add-wac-activities` | Feature flag in the candidate service | Which accounts have it enabled |
| iOS `fromPrediction` | Boolean in edit and creation state | Whether any particular saved activity was accepted without user input |

No automatic completion, live API call, account setting, server-side computation or model inference was observed in this work. The exact signal-to-sport function remains unresolved.

## Android result provenance

Offsets are DEX-local byte addresses. D1 means classes.dex and D2 means classes2.dex, etc. A fresh instruction-width and payload-aware walk covered all 12 base DEX files, 88,757 class definitions, 661,363 method IDs and 521,441 code-bearing entries. Counts include per-file duplicates. The checked-in verifier re-resolves selected references in D1, D2 and D6. The wider navigation and register analysis below was performed separately.

### Home and activity identity

1. D2 `HomeGetRequest` implements `GetApiRequest` and stores `home-service/v1/home` at 0x1cfe36. Lbq1/r.m builds the request at 0x1cf1aa. Its coroutine Lbq1/r$c uses HomeBffFeedResponse at 0x1cf602 and typed dispatch at 0x1cf626. Generic signatures at 0x7f3de2, 0x7f4ac1 and 0x7bf990 give the nested lists Pillars → ComponentItems → DesignSystemModel.
2. The design registries pair ACTIVITY with ActivityModel at D2 0x18607e–0x186092 and 0x188bc6–0x188bda. ACTIVITY_TILE_SELECTION uses a separate model at 0x186098–0x18609c. Lqc1/a.c reads type and content at 0x18b560/594, tries direct and uppercase map keys at 0x18b5ac/5d2, invokes the mapped function at 0x18b5e2 and has an unknown-model fallback. The ActivityModel serializer names activityV2Id at 0x18df08 and detectedActivityMetadata at 0x18df1e, then its decoder constructs the model at 0x18e484. This is a supported response shape. No particular daily response is assumed.
3. Lbf1/b5 registers ActivityModel at D2 0x1a6742–0x1a6758. The activity branch in Lbf1/a5.invoke at 0x272f32/36 calls W, which calls E1 at 0x1a5a7c. E1 reads getActivityV2Id at 0x1a6504 with an empty-string fallback. The separate detected state gets startAt, −1 and false at 0x1a6526–0x1a6532. Its process-now path was traced in [the earlier WAD handoff](WHOOP_ANDROID_WAD_ACTION_TO_SYNC_AND_EXERCISE_BRIDGE_20261215.md).
4. On the detail-navigation branch Lbr1/h0.c reads V1, V2 and ActivityDetailType at D2 0x2b5a8e/96/9e. It also lowercases a title at 0x2b5b14 and passes it in v6 as the sixth argument at 0x2b5b72. D7 0x18a974–0x18a9ae identifies the action as ActivityDetailNavigation. Only its first five getters are used by Lbr1/q.c at D2 0x2b4a80–0x2b4ab2. The title-derived string therefore does not supply the internal name in the details response.
5. D7 Lwq1/a$a.a at 0x53dec4 returns the second field, V2. D2 Lwq1/b.I reads this ID at 0x4c3bfc and builds ActivityDetailsNavigationScreen at 0x4c3c46. Its getter c reads the first field at D7 0x496d4c. ActivityDetailType has CARDIO, RECOVERY, SLEEP and WEIGHTLIFTING_MSK at D2 0x20b850–0x20b88c. D9 0x1aa7bc–0x1aa7ca maps CARDIO to switch value 2. D2 0x2be3cc takes that case to 0x2be472, reads V2 at 0x2be488 and forwards it at 0x2be490. D5 arguments use activityIdV2 at 0x3d72c8 and 0x5286aa. These are screen categories and record identifiers, distinct from sport labels.

### Cardio details supply the internal name

- D6 CoreDetailsFragment.onViewCreated reads V2 via Lvy0/b.a at 0x1ebec0, constructs the event at 0x1ebf0a and forwards it at 0x1ebf10. The flow emits at 0x509736 and maps via 0x509b8a → D1 0x4caa98 → 0x4caaf0. D6 0x4b9ee4 names FetchCoreDetailsData. Lky0/d$h and $i read the ID and call Lky0/d.d at 0x4bb212/252 and 0x4bb38e/3ce. The wrapper invokes j at D1 0x485d00.
- D1 0x485e42 and 0x485e76 call Lky0/e.n. Its CardioDetailsGetRequest construction at 0x487316 uses the path `core-details-bff/v1/cardio-details` and non-empty ID parameter `activityId` at D6 0x1d376a/782. Lky0/e$k supplies CoreDetailsModel at 0x4bc8a6 before the typed call at 0x4bc8ca. A parallel interface path has the same route and response in D1 annotations 0x7f976a/788 with D6 invocation sites 0x4bc274 and 0x4bc2fc. These are alternative call sites.
- D6 CoreDetailsModel serializer element 17 is `detailsEditComponents` at 0x1d6bae. Both decoder branches use DetailsEditComponent's serializer at 0x1d5724 and 0x1d5f50. Its first key is `activityTypeInternalName` at 0x1d9b38. The sequential string decode at 0x1d981c and constructor at 0x1d9a8c support the string field. The getters read their actual fields at 0x1d7f08 and 0x1da118.
- D1 Loy0/b.l unwraps CoreDetails at 0x4c9e50 and calls r at 0x4c9e58. At 0x4c9fc6/ce r obtains the nested name. Register v13 → v18 → v12 at 0x4ca042/4c places it in argument 10 of the range constructor starting at v2 at 0x4ca050. D6 0x50a5f0, 0x50a388 and 0x50a496 tie the value to field k and CoreDetailsView.activityName. Across 12 DEX, 12 direct calls to DetailsEditComponent.getActivityTypeInternalName and one to Sport.getActivityTypeInternalName were found. No conversion to a numeric sport ID was established on this route.
- A separate branch at D1 0x4c9fbe calls B. Its comparison against literal `activity` at 0x4ca2c0–0x4ca2d6, reset-state check at 0x4ca2da and nonempty-ID check at 0x4ca2de–0x4ca2ea gate NavigateToEditActivityScreen construction at 0x4ca338. It uses the two initial times, internal name, ID and activity type. The UI consumes that state at D6 0x1ed048–0x1ed090. Generic `activity` alone cannot identify a sport or demonstrate a classifier confidence threshold.

### Why an offline screenshot is ambiguous

D6 0x4bca00/3a loads data from Success and Updating respectively, confirmed by D1 0x4c5de4/5e8c. Both branches cast to CoreDetailsModel and pass 0 or 1 as the final Boolean at D6 0x4bca1e/20 and 0x4bca58/5a. D1 0x4873f8 → 0x487454–0x487464 wraps that model with `isUpdating` (D6 0x4bdc64). D6 0x4bb828–0x4bb838 forwards the model and flag. D1 0x486a50 → 0x486ac8 preserves the supplied final Boolean in the state copy, with default mask 0x7cc leaving bit 0x800 clear. D6 0x4ba6b8/0x4ba8dc and D1 0x4c9ecc/0x4ca050 connect it to `isStaleFromCache` in the view. Thus the UI can already have a name while data is refreshing. This says nothing about a fresh offline classification.

## iOS candidate service and selection

Both fresh IPA copies passed full ZIP member CRC checks. The cause of the earlier failed mounts is unknown. Both main executables have cryptid 0 and match the prior pinned hashes. Addresses are unslid ARM64 virtual addresses. The verifier follows a small, build-specific subset of Swift metadata, Objective-C ivars, branch targets and instruction patterns. It does not simulate the program.

| Anchor | 5.80.2 | 5.83.0 |
| --- | --- | --- |
| ZIP members | 6,734 | 6,753 |
| Service factory | 0x1063b5ef8 | 0x10734ae34 |
| Feature key accessor | 0x106376354 | 0x10730ae20 |
| Async service witness entry | 0x10630bc8c | 0x1072a031c |
| Guarded request body | 0x10630b834 | 0x10729fec4 |
| Request witness | 0x10b789f30 | 0x10bf823a8 |
| Service dispatch | 0x10639a270 | 0x10732ee00 |
| Result handler | 0x10639a350 | 0x10732eee0 |
| WAC Candidate Surfaced event | 0x1063ac178 | 0x107340f84 |
| Selected activity handler | 0x106315f14 | 0x1072aa5a0 |

Detailed 5.83.0 checks follow. The older build independently passes the corresponding structural tests.

1. The factory at 0x10734ae34 places RuntimePredicatedActivitiesService metadata and its PredicatedActivitiesService witness into the result at 0x10734ae54–0x10734ae64. It stores EditActivityFeatureFlags metadata and its FeatureFlag witness at 0x10734ae80–0x10734ae90 and supplies case 4 at 0x10734ae94/aea8. The enum field at that index is `addWacActivities`. Witness 0x10b8e8858 slot 1 maps case 4 to `ios-add-wac-activities` via 0x10730ae74–0x10730aed8. This is separate from the account preference. No causal connection to `auto_classify_workout` was established.
2. Witness 0x10b8e7050 slot 1 points to async descriptor 0x109c54078 → 0x1072a031c → 0x10729feac → 0x10729fec4. The flag check at 0x10729ff04/08 and optional cycle tag at 0x10729ff10–0x10729ff18 can take an empty return at 0x10729ff1c. Otherwise 0x10729ff48 loads the cycle ID, 0x10729ff7c stores it in the request, and 0x10729ffb4–0x10729fff0 passes PredicatedActivitiesByCycleRequest metadata and the previously verified GET witness into an indirect call.
3. CreateActivityInteractor (0x10aa3a390) has predicatedActivitiesService, predicatedActivities and predicatedActivitiesFlag. Objective-C ivar records 0x10bbf7b50/70/90 map the names to offset slots 0x10bf84a20/28/30. The first slot is used at 0x10732ee1c to dispatch via the first service requirement. The continuation 0x10732ee84 saves the return, then 0x10732eee0 stores the model via the second slot. PredicatedActivitiesModel contains items, dividerTitle and showTimeRange. The items type resolves to an array of AnyDesignSystemModel. At 0x10732ef40 a null array skips the event. On the other path 0x10732ef58 reads the array count at +16, passes it in x0 at 0x10732ef80/98 and reaches 0x107340f84 via 0x107340f6c. The event builder uses `WAC Candidate Surfaced`, source `add_activity` and the count as value. A present empty array can yield zero. The count is neither a sport ID nor confidence.
4. A separate selection closure at 0x1072c41fc branches into 0x1072aa5a0. Its cast targets ActivityTileViewState (metadata 0x10b5b4a40) and the optional EditActivity type, resolved via 0x10bac2798 to 0x10aa39d5c. The success path references `EditDetailsView - Predicted activity selected` at 0x1072aa85c. Both EditActivity and ActivityObject have Swift Bool `fromPrediction`. We did not establish an unconditional write of true, a wire field of the same name, or that every candidate takes this path.
5. ActivityDetectionPreferences includes optional Booleans for detection and classification. ActivityDetectionPreferencesUpdate carries just `autoDetectWorkout` as Bool in both versions. This corroborates [the Android toggle finding](WHOOP_ANDROID_54830_AUTODETECT_AUTOCLASSIFY_PREFERENCE_BOUNDARY_20261215.md) at the schema level. It does not establish any account default.

## Two previously unresolved iOS decoders

The [earlier pipeline report](IPA_583_ACTIVITY_PIPELINE_20261214.md) identified two decoder candidates missing from its function index. The pinned executables now establish both through Swift Decodable conformances and executable calls. The two structures can carry a sport value, but the decoding operations only read a value supplied to them. The origin of the decoder's input remains open.

| Swift type and field | CodingKeys case | Swift read | 5.80.2 call | 5.83.0 call |
| --- | ---: | --- | --- | --- |
| NewWorkoutDTO.sportId | 3 | Int? | 0x100334e1c | 0x10038b248 |
| NewWorkoutDTO.activityId | 7 | UInt? | 0x100334e88 | 0x10038b2b4 |
| NewWorkoutDTO.autoDetected | 19 | Bool? | 0x10033507c | 0x10038b4a8 |
| NewWorkoutDTO.source | 23 | String? | 0x100335118 | 0x10038b544 |
| PostActivityData.sportId | 2 | Int | 0x103067a24 | 0x1064891ac |
| PostActivityData.source | 3 | String | 0x103067a4c | 0x1064891d4 |
| PostActivityData.gpsEnabled | 4 | Bool | 0x103067ac8 | 0x106489250 |

The verifier resolves the protocol and `init(from:)` requirement via the chained import table. It follows the witness's direct call, identifies the coding enum by its enclosing type, checks case ordinals against reflection and verifies each ARM64 key argument setup and imported overload. Case numbers are internal enum positions. No claim is made about literal JSON key spelling. The checks are restricted to these two SHA-pinned executables and selected call sites.

- NewWorkoutDTO on 5.83.0 has conformance 0x1097b8d48, witness 0x10038bb30 and decoder 0x10038b07c. The 5.80.2 equivalents are 0x1091410b8, 0x100335704 and 0x100334c50. These four calls resolve to `decodeIfPresent`. For example on 5.83.0 the sport payload and optional tag are stored at 0x10038b254/258 and the detection value at 0x10038b4b4. Missing sport, a present value of −1 and a missing detection marker must remain distinguishable. A true detection marker alone gives no evidence of how the sport was chosen.
- PostActivityData on 5.83.0 has conformance 0x109bc4b0c, witness 0x106488de0 and decoder 0x106488ff8. The 5.80.2 equivalents are 0x1093d063c, 0x103067658 and 0x103067870. All three selected calls resolve to required `decode` overloads. The 5.83.0 sport result at 0x1064891b8 is moved through 0x10648929c/2a0 and 0x1064892d8/2dc to offset 64 of the result. A required integer can still be a placeholder. The existence of this decoder does not establish its use in WAD submission or a conversion from NewWorkoutDTO.

The distinction matters for replay. A matching activity record ID, an automatic interval, a suggested type and the final sport are separate facts. Preserve absent fields when comparing them. No paired observation was found in the checked historical summaries. The existing V51 raw-overlap report counted 21,556 R21 occurrences outside all 59 reference workout intervals. Its stored-row comparison likewise had 0 of 197 R21 rows inside the selected intervals. These numbers describe those snapshots only. They are from earlier aggregate logs, with no new raw replay or assumption about other exports.

## Reproduction and limits

Run from the repository root with Python 3.11 or later and the owner's local files. The scripts pin the Android archive or the iOS main executable. The full ZIP CRC sweeps and 12-DEX census were separate checks.

```sh
python -m tools.ipa_activity_candidate_trace "$IPA_5802" "$IPA_5830"
python -m tools.android_activity_result_trace "$APKM_54830"
python -m unittest discover -s tests -p 'test*activity*.py'
```

All three inputs passed. The two new test modules add 17 synthetic tests. Alongside the 19 existing IPA index tests, all 36 targeted tests passed. The existing 5.83.0 deep batch also completed. No binary files, personal results, model weights or app changes are included.

For a discriminating normal-use comparison, start with a new, unedited workout and no prior synced label for that interval. Record detection, first visible label before opening Add/Edit, network state, sync completion, any change on refresh and whether a suggestion was selected. Keep auto results separate from user acceptance and integrations. An already populated screen or candidate event alone cannot resolve inference location. Even a fresh post-sync label would demonstrate timing, not the exact model.
