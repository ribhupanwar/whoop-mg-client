# WHOOP 5.80.2 versus 5.83.0 — original general sport prediction boundary

2026-12-15 IST. New read-only cross-version comparison of the two owner-provided IPA archives materialized from Library. Scope is original WHOOP investigation #641, not independent classifier #640. No private endpoint access, vendor execution, device operation, credential use, security modifications, or extraction of proprietary model parameters into Git.

## Inputs and coverage

| Item | 5.80.2 | 5.83.0 |
|---|---:|---:|
| IPA bytes | 327665517 | 297278044 |
| ZIP entries | 6734 | 6753 |
| Info.plist build | 787135 | 805928 |
| Main executable bytes | 209853712 | 218610240 |
| LC_FUNCTION_STARTS entries | 640326 | 671160 |
| Aligned __text 32-bit words scanned | 37869706 | 39560958 |
| Swift associated-type records parsed to section end | 13890 | 14276 |

Main executable SHA-256: 5.80.2 a82e252bdf11d1ab45c106f26702d1292e301b3fb6ae82d37e15e9f7ce7871b9; 5.83.0 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. The second matches prior pinned evidence. Parsed actual Mach-O load commands, classic import stubs, relative Swift metadata, selected chained rebase/bind pointers, aligned B/BL and adjacent ADRP/ADD candidates. Checked selected 5.80.2 bodies with LLVM ARM64 disassembly at original VAs. Archive metadata is not signature validation.

## 1. General prediction retrieval already existed in 5.80.2

Both main binaries contain the identical prediction path prefix and a concrete adjacent ADRP/ADD reference:
- 5.80.2 string 0x1098e29e0, reference 0x10630b69c/0x10630b6a0, linker owner 0x10630b654.
- 5.83.0 string 0x109f8bb40, reference 0x10729fd2c/0x10729fd30, linker owner 0x10729fce4 (prior verified report).

Actual old body appends the prefix at 0x10630b6c0 via resolved String.append import, obtains supplied cycle identifier description at 0x10630b6dc via CustomStringConvertible.description, appends it at 0x10630b6e8, appends literal /activity at 0x10630b710, then calls URL.init(string:) at 0x10630b720. Thus old and new versions have the same cycle-scoped activity prediction retrieval structure, not just a similar string.

5.80.2 request nominal descriptor 0x10a2ffa98 (PredicatedActivitiesByCycleRequest, serverURL/cycleId) maps to APIRequest conformance 0x10958c504 and pattern 0x10b789f30. Slot 3 -> 0x10630b744 URL wrapper -> 0x10630b654; slot 7 -> 0x10046da48 shared request builder; slot 8 -> 0x10630b750 response wrapper. Old request builder uses timeout 10 and cache policy 1 at 0x10046daac..0x10046dabc. Method helper 0x1009b08e0 returns static Swift String at 0x109198cf0 (words 0x544547 and 0xe300000000000000, GET). At 0x10046dadc calls veneer 0x107c0d1a0 -> Foundation.URLRequest.httpMethod setter import 0x10907e3fc. GET verified for both versions. No live service call or runtime behavior inferred solely from this static contract.

Associated-type records independently resolve the response nominal:
- 5.80.2 record 0x10a76c674, ResponseDataType indirect symbolic type ref 0x109fd93c4 -> rebased 0x10a300598, PredicatedActivitiesModel.
- 5.83.0 record 0x10aeb6680 -> 0x10aa3a10c, same nominal name.
Both reflected responses have exactly items/dividerTitle/showTimeRange; both RuntimePredicatedActivitiesService types have apiInteractor/cycleId/featureFlag. Both ActivityDetectedModel types have during/timezoneOffset/sportId/gpsEnabled/source. These are client data contracts, not the classifier itself.

## 2. Old numeric sport-ID decoder independently located

5.80.2 PillarActivityModel descriptor 0x10a28e9c8 has the same 19 reflected fields in order as 5.83.0 including sportId at index 10. Adjacent CodingKeys descriptor 0x10a28e9ec has the matching ordered keys including sportId at index 10; actual owner conformance independently established below.

Old direct Decodable conformance 0x1093a237c resolves indirect protocol bind ordinal 66 in the actual LC_DYLD_CHAINED_FIXUPS import table to _$sSeMp. Its resilient witness entry targets wrapper 0x102c5e648, which BLs at 0x102c5e650 to 0x102c5ddf0. At 0x102c5e310 that actual decoder sets key index 10 and at 0x102c5e328 calls resolved KeyedDecodingContainer.decodeIfPresent(Int64) import 0x109088524. The old optional integer decode is consistent with prior 5.83.0 decoder 0x1031ea3d8, which was independently connected to the general prediction response item dispatcher. This old analysis does not establish every intervening old design-item dispatch edge. Neither decoder computes an original sensor-to-sport inference rule.

## 3. Local CoreML comparison

| Selected direct call scope | 5.80.2 | 5.83.0 |
|---|---:|---:|
| compileModel / load exact Swift CoreML stubs | 12 | 6 |
| predictionFromFeatures:error: exact ObjC stub | 2 | 2 |
| compiled .mlmodelc directories in ZIP | 4 | 4 |

Old compile/load call sites: 0x105ce26c4, 0x105ce2780, 0x105ce28fc, 0x105ce48e8, 0x105ce4974, 0x105ce4c64, 0x105ce4e10, 0x105ce4e9c, 0x105ce4f9c, 0x105ce8d8c, 0x105ce8de8, 0x105ce94a0. All occur in one narrow code region. The exact ObjC selector string at 0x109aacf77 maps to rebase slot 0x10b4cc018 and stub 0x1090b2f60 via adjacent ADRP/LDR. Exactly two direct B/BL hits: 0x105ce3ae8 (owner 0x105ce3868) and 0x105ce58f4 (owner 0x105ce5474). The first owner references V2DetectionCoreML/ActivityClassifierCoreML.swift at 0x105ce4008, 0x105ce4028, 0x105ce4068; second references V2DetectionCoreML/RepDetectorKernel.swift at 0x105ce599c, 0x105ce59bc, 0x105ce59dc, 0x105ce5a1c. The same source context association exists in 5.83.0 (previous report). The Motra-named identifier com.motra.detection.v2 has three adjacent executable references in each version. The number of compile/load calls changes but no additional general predictor is established. Static direct-call census does not cover all dynamic/inlined/custom inference.

Both IPAs have the same four directory names under MotionTracking_V2DetectionCoreML.bundle (ActivityClassifier, ActivityClassifierEnterprise, RepDetector, RepDetectorEnterprise). Bundle relative file-name inventories: 26 non-directory members each, 26 shared, 25 matching ZIP uncompressed size and CRC32; only Info.plist differs. This is ZIP metadata agreement, not a cryptographic equality proof. The two plain class-name JSON lists each contain 245 and 206 entries respectively in both versions. No class-name list, model parameters, or binary bytes exported. Filename inventory contains no other .mlmodelc directory or .mlmodel/.mlpackage/.tflite/.onnx file; this cannot exclude other formats or runtime downloads.

## Disposition

Cross-version independent positive result: network prediction retrieval via GET and the optional numeric sportId decoding contract already existed in 5.80.2 and persist in 5.83.0. Separate local exercise and rep prediction direct call contexts also persist. Stronger case for a distinct general prediction service boundary, not proof of server-exclusive inference or recovered original model. Actual general 45-sport generation, model inputs, exact interval thresholds, indirect/local alternate routes and current runtime behavior remain unqualified. Next: authorized normal-use offline/online freshness experiment and selected alternate local inference resource provenance; avoid repeating metadata-only scans. No change to #640 or production BLE, physiology, firmware, persistence or thresholds. No native CI run; documentation only, keep draft.
