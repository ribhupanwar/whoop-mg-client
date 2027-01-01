# V72 — actual historical packet batch, upload and API response contracts

2026-12-15 IST. Fresh read-only analysis in ChatGPT's local Python/LLVM environment, no PC or band. The local copy of the 5.83.0 IPA was truncated (292,929,536 bytes; missing ZIP central directory). Recovered the main executable from the complete local entry starting at file offset 6,701,303, using raw DEFLATE and checked the data descriptor: compressed 91,269,246 bytes, expanded 218,610,240 bytes, CRC32 0ffb026f and SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Thus executable is independently matched, but no claim of complete IPA resource coverage in this copy. Expanded reference firmware SHA256 independently matches 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. No manufacturer signature verification. No execution of vendor code. Parsed 671,160 linker function starts and 5,209 classic stubs; LLVM disassembly of selected aligned instruction ranges with original virtual addresses.

## Actual sensor HTTP request owners

APIRequest conformance descriptors use an indirect local protocol reference resolving 0x10a96f2e4. Nonbind pointer values in the following witness patterns identify the exact URL and request-builder slots. Their wrappers directly call the listed bodies. URL strings are confirmed by ADRP/ADD and String.append/URL.init imports, not inferred from proximity.

| Nominal type | Conformance / pattern | URL owner / literal | Request body owner |
|---|---|---|---|
| PostWhoopRawDataWithRevRequest | 0x109923f60 / 0x10bdd9f40 | 0x101c2efac / 0x109e83cc0, /metrics-service/v1/metrics/sensor | 0x101c2f010 -> 0x101c2ecd4 |
| PostWhoopStrapDataRequest | 0x109923fd8 / 0x10bdda050 | 0x101c2fc7c / 0x109e83cf0, /metrics-service/v1/metrics | 0x101c2fce0 -> 0x101c2fa14 |
| UploadIMUDataRequest | 0x1099246c0 / 0x10bdda8c8 | 0x101c369b4 / 0x109e840b0, /research-metrics-service/v1/imu/upload | 0x101c36a18 -> 0x101c3674c |
| UploadRawLabradorMetricsRequest | 0x109924828 / 0x10bddabf0 | 0x101c37d7c / 0x109e84160, /ecg-service/v1/ecg/metric/mobile | 0x101c37de0 -> 0x101c37a7c |
| UploadSipDataRequest | 0x1099248a0 / 0x10bddad00 | 0x101c381e0 / 0x109e84190, /pip-metrics-service/v1/sip/upload | 0x101c38244 -> 0x101c37fc4 |

The request constructors use Foundation URLRequest and fixed metadata header names, including HW/FW/DSP/Binary-Version, Binary-Flags and Strap-Id. Raw-with-revision adds X-WHOOP-Raw-Binary-Version at 0x101c2ef28. The inspected body builders call common helper 0x101c2f844 (0x101c2ef44, 0x101c2fc14, 0x101c3694c, 0x101c37d10, 0x101c3817c respectively). Shared method helper 0x1016c55d4 returns static String at 0x1098b8930 ("POST"); the constructors set httpMethod on successful request creation.

## Exact byte-to-HTTP-body helper

0x101c2f844 has a 460-byte linker span. At 0x101c2f86c calls Foundation.Data.init(contentsOf:options:) through stub 0x1096f2e40. Nonzero error branches away. At 0x101c2f888, compressed flag determines whether the builder sets gzip Content-Encoding and Content-Type (verified fixed header literal 0x109e16dc0, Content-Type static String via 0x1016c535c, inline gzip constant). The original loaded Data pair x22/x23 is passed to URLRequest.httpBody setter at 0x101c2f900. The helper subsequently sets Content-Type application/octet-stream (literal 0x109e16d20) and Content-Length derived from the Data size. It does not compute sport IDs or compress the file here; it consumes existing prepared bytes. Local helper call at 0x101c2f8f0 is not independently interpreted beyond preserved original Data arguments. This establishes the body/file relationship, not runtime routing of every revision, exact BLE-envelope equivalence, or whether WAD consumes a particular upload.

## Actual historical batch producer

StrapHistoricalDataPacket descriptor 0x10a984e04, accessor 0x101c32308, fields id/timestamp/data. StrapHistoricalDataRetriever descriptor 0x10a984e2c, fields reader, uploadStateSender, temporaryDirectory, compressData, taskCreator. WhoopDataBatch descriptor 0x10a9850a4, accessor 0x101c38610, fields dataType, uncompressedDataSize, dataFileURL, dataFileSize, isDataFileCompressed, dataIdentifiers, deviceSerial, binaryVersion, hwVersion, fwVersion, dspVersion, binaryFlagsVersion, lastTimestamp, watermarksByRevision.

Executable async continuation 0x101c33ae0..0x101c344e0:
- Direct call at 0x101c33b10 to 0x101c352ac. That helper loads array count and calls the exact StrapHistoricalDataPacket accessor at 0x101c352dc. It walks entries by the type's stride, obtains Data length via field-offset metadata, and adds packets to a prefix bounded by cumulative bytes; the first element is permitted even when it exceeds the max (0x101c3530c skips bound on empty result). At 0x101c35368 stops when new cumulative length exceeds the limit. No byte truncation of the individual packet on inspected path.
- 0x101c33b68..0x101c33ba4 initializes empty Data and loops over selected packet array: reads the field at the metadata-derived third-field offset and invokes Foundation.Data.append(Data) at 0x101c33b98, advancing by type stride. Copy helper 0x101c3546c also calls the exact packet accessor. This proves concatenation of stored packet Data, not reconstruction of sport labels from individual samples.
- 0x101c33ba8..0x101c33bc4 calls indirect closure from the retriever context. The subsequent optional Data branch selects extension "gzip" at 0x101c33c34..0x101c33c48, else falls back to uncompressed Data and "dat" at 0x101c33ea4..0x101c33eec. Literal references at 0x101c33cf4/0x101c33d04/0x101c33d50 identify source file StrapHistoricalDataRetriever.swift, method loadDataBatch(ofType:maxSizeInBytes:latestTimestamp:), and log prefix "[StrapHistoricalDataRetriever] Compressing ". Exact compression implementation and packet origin are not fully traced here.
- 0x101c33f1c/20 creates UUID and obtains uuidString, appends dot plus selected extension, appends it to a URL at 0x101c33f7c and writes selected Data at 0x101c33fa0 (Foundation.Data.write(to:options:), option 1). On success obtains exact WhoopDataBatch metadata at 0x101c34370 and populates batch fields including lengths, file URL, compressed flag and data identifiers. At 0x101c34454 zeroes final field in the inspected constructed batch. This links historical packet Data to prepared file; no whole runtime upload dispatch or wire-layout qualification claimed.

## API response types and sport-ID producer boundary

Parsed the full 371,448-byte __swift5_assocty section. Associated-type records directly associate concrete request types with WhoopNetworking.APIRequest.ResponseDataType:
- 0x10ae89610 PostWhoopRawDataWithRevRequest: Swift mangled yt (empty tuple/Void).
- 0x10ae89630 PostWhoopStrapDataRequest: WhoopCore.DynamicJson.
- 0x10ae896b0 UploadIMUDataRequest: Void.
- 0x10ae89730 UploadSipDataRequest: Void.
- 0x10ae98c88 GetUserStateRequest: WhoopCore.DynamicJson, descriptor 0x10a956f50, cases object/array/string/integer/double/bool/null.
- 0x10aebf810 PostActivityDetectedRequest: Void. Thus no typed sport prediction result in that request's declared success response. V71's body excludes numeric sportId. DynamicJson is generic and does not prove where inference runs or what keys actual server returns.

Actual full aligned __text direct B/BL census to ActivityDetectedModel accessor 0x107f48e10, codec entries and V71 request-builder targets: only the five already qualified call sites 0x107eedf20, 0x107eee02c, 0x107eee040, 0x107f4861c, 0x107f48654. Nominal field-type reference census among the primary Swift type descriptors, with direct/indirect symbolic context references, located PostActivityDetectedRequest.activityDetected as a field referring to ActivityDetectedModel. No new direct producer of sportId. These selected searches are not exhaustive for indirect/dynamic dispatch, specialized/inlined initialization, downloaded models or Swift metadata omitted from the primary table. No runtime server calls made.

## Disposition

This is new binary-derived evidence, not a repeat of V71 metadata alone: actual packet batch concatenation, byte-to-body code, exact IMU upload request and associated response types. Raw stored packet contents before batching, revision dispatch, server prediction producer and original automatic interval decision remain unverified. No claim to have recovered 45-sport model, exact original workout boundaries or current installed firmware parity. No private binary, sensor data, or proprietary weights committed. Documentation-only PR #640, no production BLE, sleep, HRV, recovery, strain, calories or activity algorithm changes. No native CI performed. Keep draft.
