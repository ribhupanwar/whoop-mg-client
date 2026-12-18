# Android 5.483.0: independent detection/classification preference and offline UI boundary

2026-12-15. New read-only analysis of the mounted owner-provided APKM: 101,826,972 bytes, SHA256 7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0, independently recomputed. Parsed all 12 DEX string/type/proto/field/method/class tables, class-data code items, selected instruction-width-aware direct references and encoded API annotations. Offsets are DEX-local. No vendor code executed, network request, protected-asset access, firmware operation or band capture. Container shell unavailable; Python local APK read succeeded. Scope is new preference and offline-result provenance, not another native export census.

## 1. Detection and classification are separate named fields in a real request contract

classes2.dex UserPreferenceDto has exactly two nullable Boolean instance fields: autoDetectWorkout and autoClassifyWorkout. Ordinary constructor code item 0x398bb4 stores first argument at 0x398bca into autoDetectWorkout, second at 0x398bce into autoClassifyWorkout. Serialization constructor 0x398b74 defaults missing values to null; both fields have optional serializer elements. classes8.dex UserPreferenceDto serializer descriptor actually declares autoDetectWorkout at 0x2b9e3a..0x2b9e40 and autoClassifyWorkout at 0x2b9e46..0x2b9e4a. Both are flags, not output labels.

UsersPreferenceApi getUserPreferences and setUserPreferences both have decoded route annotations users-service/v0/users/preference (classes2.dex annotation offsets 0x82edb9 and 0x82ede2). Both generic result signatures carry UserPreferences. Actual returned model definition in classes8.dex has only userId, autoDetectWorkout, sleepCoachV2. No autoClassifyWorkout instance member in that returned type.

ActivityDetectionViewModel Lkt2/c;:
- H obtains repository Lth1/y;.j at 0x41b050.
- Lth1/y;.j invokes Lqg2/l;.a at 0x48a194, which invokes UsersPreferenceApi.getUserPreferences at 0x459918.
- Success mapper I casts received object to UserPreferences at 0x41adf6 and reads getAutoDetectWorkout at 0x41adfa before updating view state.
- Toggle L passes Boolean to Lth1/y;.w at 0x41b104. That invokes Lqg2/l;.b at 0x48a1b4.
- Lqg2/l;.b boxes supplied Boolean at 0x459940, loads null into register v1 at 0x459948, constructs UserPreferenceDto at 0x45994a (register order v0 receiver, v3 detect, v1 classify) and calls UsersPreferenceApi.setUserPreferences at 0x459954.
- ViewModel D uses feature flag activity_detection_graph_10 at 0x41ad2c..0x41ad30 only to choose between two resource-ID pairs, not to calculate motion labels.

Selected exact-name method/field reference census across all 12 DEX: no direct invocation of getAutoClassifyWorkout; autoClassifyWorkout direct field accesses 12 total (9 reads, 3 writes), all within DTO implementation (equals, copy/default, hash, component/getter, toString, constructors and serialization). Selected direct constructor references: five (four within DTO/serializer infrastructure, one in Lqg2/l;.b described above). No qualified local general classifier gating consumer of autoClassifyWorkout found by this census. Does not exclude dynamic/reflection paths, obfuscated alternatives, server logic, a legacy field, or another release. A null request value does not establish server-side preference defaults or effects. No preference changed.

## 2. Offline save is not evidence of offline general sport inference

Exact string save_activity_offline has one qualified direct const-string reference, classes9.dex Lms2/a;.g at 0x416a52. The method takes supplied String, int and Boolean. It calls map builder a at 0x416a46; the actual map contains activity_id at 0x416878, pause_count at 0x416898, gps_enabled at 0x4168b6 and goal_enabled at 0x4168d0 (false). It passes event name and map into wrapper i at 0x416a5c. The same class's h constructs AnalyticEventModel with Track Activity at 0x416ac0 and sends via analytics Ljj0/b;.a at 0x416ada. This is a telemetry/event builder, not a verified offline classifier. No offline runtime test performed; no conclusion that offline saving itself is impossible or only telemetry.

## 3. Final activity presentation reuses supplied title and interval

The earlier inspected ActivityModel mapper Lbf1/b5;.E1 (classes2.dex code item 0x1a6484) does more than set sportId=-1 for detected metadata. At 0x1a64b0 it reads model getTitle; at 0x1a64c8 gets type and passes it to navigation ActivityDetailType converter at 0x1a64d0; at 0x1a64d8 it reads during, then lower/upper endpoint at 0x1a64ea/0x1a64f2 and builds Period at 0x1a64fa. At 0x1a6504 reads activityV2Id. At 0x1a6532 it constructs detected metadata state with incoming startAt, literal -1 and false. It constructs Ly61/t presentation state at 0x1a6596 with model-supplied title and period. No raw sensor input or computation in this mapper. ActivityTileSelectionModel additionally has supplied internalName, during, title, iconUrl, isGpsEnabled and activityV2Id fields. No exact service-to-final-label mapping or complete original producer is established by this pass.

## Disposition

The concrete new distinction is an independently serialized detection preference and classification preference, with the reviewed Android toggle sent to a server API and not a local motion algorithm. Together with the previous generic interval upload and received-state evidence, this strengthens the separate-processing-stage hypothesis; it does not prove exclusive backend inference. The actual classifier model, raw feature selection, automatic boundaries and numeric final sport ID producer remain unresolved. A fresh IPA cross-check was attempted but both currently mounted IPA files failed ZIP validation; no new iOS result claimed. Further work should target exact received activity-result provenance and a version-qualified paired real workout/official automatic result, not repeat preference or raw acquisition work. Only research documentation added; production BLE, algorithms, persistence, band settings and previous research unchanged. No native CI executed. Keep #641 draft.
