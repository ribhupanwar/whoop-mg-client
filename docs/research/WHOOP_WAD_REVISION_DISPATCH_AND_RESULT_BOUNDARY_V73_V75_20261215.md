# V73–V75 — actual upload dispatcher, revision groups and activity response boundary

2026-12-15 IST. Fresh local read-only ARM64 analysis of the recovered WHOOP 5.83.0 executable (218,610,240 bytes). Independently rehashed SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e and reference firmware SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Parsed 31,519 nominal Swift type entries, 671,160 LC_FUNCTION_STARTS, 14,276 associated-type records, aligned direct branch candidates and selected ADRP/ADD pairs. Inspected target blocks with LLVM ARM64 disassembly. No execution of vendor code, PC/band connection, vendor network requests, or new firmware disassembly in this batch. The local main executable is verified; complete archive resource coverage remains unclaimed.

## V73 — actual upload dispatch

Async entry 0x101c49698 allocates request metadata/temporary storage for concrete request types. At 0x101c496b0 incoming x0/x1 are stored to task context +0x30/+0x38; 0x101c496ac stores x2/x20 to +0x40/+0x48. At 0x101c49894..0x101c498b0 schedules continuation 0x101c498b4. That continuation loads +0x38 at 0x101c498d8, checks unsigned <=19, then at 0x101c498e4..0x101c498f8 reads signed offsets from the 20-word table at 0x101c4b840 and branches relative to 0x101c498ec. The default uses metadata 0x10b59bf10, also returned by WhoopDataServiceType accessor 0x101c4f5f0. WhoopDataBatch.dataType's indirect symbolic field reference 0x10a268d0d -> slot 0x10babf9d0 -> nominal descriptor 0x10a98534c establishes this internal service-type vocabulary. These are not sport IDs or wire revision numbers.

Each request type below is established by the allocated metadata and/or the exact nonbind conformance pattern passed at the tail dispatch. The first word of the pattern points to its conformance descriptor, whose relative nominal reference identifies the concrete request. Representative transfer at 0x101c4b6b4..0x101c4b6e8 passes metadata/witness/request storage to an indirect async call. General/ECG specialized branches use a separate common call at 0x101c4af20..0x101c4af60. This is the static routing contract, not proof that the categories were physically emitted or uploaded in any particular session.

| Internal service selector | Dispatch target | Selected request | Witness pattern |
| --- | --- | --- | --- |
| 0, 9 | 0x101c498fc | PostWhoopStrapDataRequest | 0x10bdda050 |
| 1 | 0x101c4a81c | PostWhoopRawDataWithRevRequest | 0x10bdd9f40 |
| 2, 3 | 0x101c49e74 | PostWhoopRawDataWithRevRequest | 0x10bdd9f40 |
| 4 | 0x101c4aa04 | UploadRawLabradorMetricsRequest | 0x10bddabf0 |
| 5, 8 | 0x101c49ae4 | UploadBinaryDataRequest | 0x10bdda598 |
| 6 | 0x101c4b12c | UploadOpticalDataRequest | 0x10bdda9d8 |
| 7 | 0x101c4ab78 | UploadIMUDataRequest | 0x10bdda8c8 |
| 10, 11 | 0x101c49cac | UploadPipDataRequest | 0x10bddaae8 |
| 12, 17 | 0x101c4b4bc / 0x101c4a41c | PostFirmwareEventsRequest | 0x10bdd9e30 |
| 13, 18 | 0x101c4a260 / 0x101c4a644 | PostConsoleDataRequest | 0x10bdd9d18 |
| 14 | 0x101c4ad40 | PostWhoopStrapDataRequest | 0x10bdda050 |
| 15 | 0x101c4a098 | UploadCastleRawDataRequest | 0x10bdda7b8 |
| 16 | 0x101c4b2f4 | UploadCastleDataSettingsRequest | 0x10bdda6a8 |
| 19 | 0x101c4af64 | UploadSipDataRequest | 0x10bddad00 |

No meaning assigned to undocumented selector names. The general request's success continuation 0x101c4b890 checks error state, goes through request cleanup helper with the PostWhoopStrapDataRequest accessor, and 0x101c4b8fc..0x101c4b9fc releases task allocations and returns through the saved continuation with x20=0. This inspected completion does not exhibit sport assignment; do not infer that every DynamicJson response is ignored globally.

## V74 — revision groups and network routes

Independent helper 0x101c43220 switches on the same bounded service-selector domain. Its 20-byte jump table at 0x109924e48 supplies word-scaled target offsets relative to 0x101c43260. Actual selected blocks construct numeric collections: resolved stub 0x1096fafc4 is NSNumber.init(integerLiteral:); 0x1096ff4a0 is objc_allocWithZone; objc stub 0x109717a80 resolves selector-reference 0x10bc78d20 -> string initWithInteger:. ContiguousArray reserve/append/endMutation imports confirm collection construction. The shared raw-request dispatcher for selectors 2/3 explicitly calls this helper at 0x101c49e74, checks its nonempty array, and selects a revision for request construction. Other revision groups corroborate category-to-request linkage but are not a full upstream packet admission proof.

| Service selector | Revision-list values | Request category |
| --- | --- | --- |
| 0 | 12,18, optionally 9 (branch at 0x101c43284) | general biometric |
| 2 | 10 (0x101c433d0) | raw with revision |
| 3 | 11 (0x101c432ec) | raw with revision |
| 4 | 16,17 (0x101c43404/0x101c4344c) | ECG |
| 5 | 19 (0x101c434dc) | research binary |
| 6 | 20 (0x101c43334) | optical |
| 7 | 21 (0x101c43470) | IMU |
| 8 | 22 (0x101c43310) | research binary |
| 9 | 24 (0x101c434b8) | general biometric |
| 10 | 25 (0x101c43358) | PIP |
| 11 | 26 (0x101c4337c) | PIP |
| 19 | 28 (0x101c43494) | SIP |

Selectors 1 and 12–18 return the initialized collection without an appended revision in this helper; no guessed revision assignment. R9 inclusion condition not semantically interpreted. The binary research request URL builder 0x101c35b7c contains exact ADRP/ADD at 0x101c35b98/0x101c35b9c to literal 0x109e84010 (/research-metrics-service/v1/research/upload), followed by String.append and URL construction. Independent V72 exact IMU/SIP request owners and V73 conformance patterns close the static R21 -> IMU upload and R28 -> SIP upload linkage. R24 shares the general metrics request; R19/R22 share research upload. This does not decode R24 or R28 body fields, prove a particular payload is a classifier input, prove R28 motion-spectrum semantics, or establish runtime emission by the installed band. In particular, high-rate IMU has a research upload endpoint; actual routine WAD use of the high-rate stream remains unproved.

## V75 — activity result field types and false leads

Fresh nominal/field-symbolic metadata read shows two different UserState types:
- Whoop.UserState descriptor 0x10a9268e8: activity, source, startAt, state all exact Swift SSSg (optional String) at field typeref 0x10a1c85ea; latestMetricsProcessed separate indirect external optional reference. No numeric sportId field in this type. Whoop.UserStateManager.userState is optional reference to this type.
- WhoopHome.UserState descriptor 0x10aa58080: state refers via indirect slot 0x10bacd7a0 to WhoopHome.UserStateType descriptor 0x10aa57330 (idle/sleep/workout); startAt is optional String. No activity or numeric sportId.
- WhoopHome.ActivityDetectedModel descriptor 0x10aa578b0: sportId exact Si (Int), distinct from both UserState models.
- WhoopHome.PillarViewState.activityDetectedEvent at typeref 0x10a7b87ec indirectly resolves via slot 0x10bacd750 to optional WhoopHome.HomeViewEvent, descriptor 0x10aa58828. Its processActivity associated value typeref 0x10a7ba846 is SSSg4date_t (optional String date tuple). This is an event contract, not a model containing original sport probabilities or numeric ID.
- Associated-type census independently confirms GetUserStateRequest (0x10ae98c88) and PostWhoopStrapDataRequest (0x10ae89630) ResponseDataType = WhoopCore.DynamicJson; PostActivityDetectedRequest (0x10aebf810) and UpdateUserStateRequest (0x10aebf868) ResponseDataType = yt (Void). UpdateUserStateRequest has state/processDate fields; the wrapper at 0x107eef418 calls the shared user-state URL builder 0x1035bf280. No proven sport output via this update request.
- Exact auto_classify_workout string reference 0x1077f90b4/0x1077f90b8 is in a keyed-string switch 0x1077f9084 that selects settings coding keys. It is not the inference routine. AutoDetectedActivity literal at 0x109e8e180 has one selected ADRP+ADD candidate, 0x102a2e3a0/0x102a2e3a4 in 0x102a2dc54; the inspected block inserts a string-bearing array entry (48-byte stride). No qualified classifier semantics. The 21 selected AUTO_DETECTED_ACTIVITY string candidates are not 21 predictors. No new verified ActivityDetectedModel producer.

## Result and next gate

V73–V75 closes a previously missing static revision-to-request route relationship and rules out confusing internal service selectors, UI state and settings coding keys with automatic sport prediction. No recovered original 45-sport model, exact sportId producer or workout start/end rule. DynamicJson consumer and original prediction provenance remain open. Do not confuse public route contracts with live server behavior, raw sensor uploads with WAD's exact inputs, or static reference with installed-firmware parity. No new source-code implementation, private binary or raw samples in repo, production BLE, sleep, recovery, strain, HRV, calorie or classifier changes. No native tests run. Keep #640 draft. Continue targeted original result provenance and WAD-specific input routing only when distinct executable evidence supports it.
