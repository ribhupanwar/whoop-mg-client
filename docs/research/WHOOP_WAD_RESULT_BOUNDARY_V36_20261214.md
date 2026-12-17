# WAD result-boundary V36 — actual decoding and file-body construction

Owner executed V35: five synthetic fixture groups passed and RESULT TRACE COMPLETE. Read all 65322 bytes of wad-ipa-result-v35.log through STRAP-PC. SHA c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e; 671160 linker starts. 18 fixed + 23 local follow-up function spans, all complete within the configured span cap. No follow-up cap reached. Scope: static direct branches/imports, not runtime reachability.

## Qualified result-side functions

- ActivityDetectedModel wrapper 0x107f48604 calls body 0x107f4899c (692 bytes), which directly invokes Decoder.container(keyedBy:) at 0x107f48a44; one generic decode at 0x107f48a88, two String decode calls at 0x107f48afc/0x107f48b94, Int at 0x107f48b40, Bool at 0x107f48b68. This is verified keyed decoding, consistent with five declared fields (during, timezoneOffset, sportId, gpsEnabled, source). Exact key-to-call mapping not yet decoded.
- Wrapper 0x107f4864c calls 0x107f48388 (508 bytes). Encoder.container(keyedBy:) at 0x107f48424; one generic, two String, one Int, one Bool encoding call. Verified result encoding, not general activity classification.
- PillarActivityModel decoder 0x1031ea3d8 (2136 bytes) uses Decoder.container, seven optional String, two String, two generic, one optional Int64, six optional generic and one optional Bool decode calls. Encoder 0x1031e9f9c (1084 bytes) has corresponding keyed encoding imports. 0x1031eb1d4 instead has 12 direct String comparison calls; exact equality/comparison purpose not established.
- ActivityDetectionPreferences decoder 0x1077f9340 (432 bytes) uses one optional Int and three optional Bool decoding calls. The corresponding declared names separately identify auto_detect_workout and auto_classify_workout.
- NewWorkoutDTO bodies 0x10038b07c/0x10038acfc use unresolved internal helpers rather than direct classic import stubs (88/62 unresolved external direct branches respectively; 64-site list capped for first). Their exact serialization roles remain unqualified. Do not infer absence from missing direct imports.
- Direct calls to primary detected-result bodies originate only from the corresponding witnesses in this census. No direct incoming branch to those witnesses; dynamic Swift witness dispatch remains untraced. Fourteen nearby follow-up spans resolve swift_getWitnessTable (ten pillar, one preferences, three detected).

## Confirmed file body construction

V35 0x101c2f844 (464 bytes): direct Foundation Data(contentsOf:options:) at 0x101c2f86c, URLRequest.httpBody setter at 0x101c2f900, four setValue(forHTTPHeaderField:) calls, retain/release helpers. Twelve static incoming reference sites to this reusable helper. V33/V34 SIP-specific request builder 0x101c37fc4 directly calls it at 0x101c3817c; V35 independently includes that builder in follow-up rows. Thus file-to-request-body construction is verified for the SIP request path. Actual file bytes, live HTTP execution, server processing and connection to WAD are not established.

## Next evidence gate

Added wad_ipa_result_owners_v36.cjs: pinned executable size/SHA, strict mapped Mach-O/field/type section bounds, scans nominal Swift type records and symbolic mangled field type references for six exact result/settings descriptors. Accepts only direct symbolic context reference opcode 0x01 as exact nominal ownership evidence. Treats indirect symbolic reference opcode 0x02 as unresolved; lexical-only candidates are counted but never promoted. Reports aggregate coverage, capped owner/field/address matches, no raw binary code or user records. Six synthetic fixture groups exercised in JavaScript (standalone Node and real V36 execution pending). The goal is to identify outer response/container models for the already-confirmed decoder, not to rerun the same witness-body scans. Generic/indirect references and unsupported symbolic encodings may be missed. Do not claim absence or server location from a zero result.

No band connection, vendor API calls, proprietary weights, BLE or production scoring changes. General sport inference producer and exact session boundary algorithm still unresolved.
