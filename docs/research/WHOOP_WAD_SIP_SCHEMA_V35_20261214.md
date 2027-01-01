# WAD V35 — actual SIP HTTP request and workout-result boundary

Owner executed V34 successfully (6/6 self-test groups; SCHEMA COMPLETE). Entire 6657-byte wad-ipa-schema-v34.log read through STRAP-PC; executable SHA c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. All nine target descriptors, all six fixed header strings and all eleven classic import stubs resolved.

## Confirmed SIP request construction

UploadSipDataRequest declares serverURL, fileURL, compressed, strapNumber, hwVersion, fwVersion, dspVersion, binaryVersion, binaryFlags. V33 disassembly of 0x101c37fc4 and V34 import identities establish Foundation URLRequest(url:cachePolicy:timeoutInterval:) at 0x1096f1e5c, with double 60.0 and cache policy value 0. The six conditional calls to 0x1096f1eb0 resolve to URLRequest.setValue(_:forHTTPHeaderField:). Their fixed string addresses map in order to X-WHOOP-Strap-Id, X-WHOOP-HW-Version, X-WHOOP-FW-Version, X-WHOOP-DSP-Version, X-WHOOP-Binary-Version and X-WHOOP-Binary-Flags. At 0x101c381c0 the resolved import is URLRequest.httpMethod setter; method value unresolved. At 0x101c381e0 the resolved imports include String.append, URL(string:), bridge retain/release. The 0x101c37efc accessor resolves swift_getSingletonMetadata. Additional helper imports: URLRequest metadata accessor, swift_task_alloc, swift_task_switch.

This establishes request construction, not a live network transaction. No sport type or workout interval fields are declared by this request. Its file content, WAD association and server-side algorithm remain unresolved. No private endpoint exercised.

## Sensor and workout-result schemas

StrapSensorDataEnvelopePacket: packetType, revisionRaw, flags, sequenceNumber, epoch, payload, expectedInterval. StrapHistoricalDataPacketEntry: table, id, versionEntityId, packetType, frameRevision, timestampSeconds, timestampSubseconds, payloadCRC, data. StrapSensorDataType declares 15 revisions: 9,10,11,12,16,17,18,19,20,21,22,24,25,26,28; not evidence of all revisions' wire emission or decoding.

NewWorkoutDTO declares 24 fields including sportId, during, autoDetected, source, state, createdAt, updatedAt. PillarActivityModel declares 19 including startTime,endTime,sportId,detectedActivityMetadata. ActivityDetectedModel declares during,timezoneOffset,sportId,gpsEnabled,source. ActivityDetectionPreferences separately names auto_detect_workout and auto_classify_workout. ProcessNowFeature includes saveWADActivity. No sport inference or threshold derived from these schemas.

## Next evidence gate

Retained ipa-activity-deep-batch.log examined 77642 conformance records and found 14 matching nominal conformances in its prior scope; indirect protocol identity unresolved. NewWorkoutDTO witness candidates 0x10038bb30/0x10038bb80 call 0x10038b07c/0x10038acfc respectively. ActivityDetectedModel witness candidates 0x107f48604/0x107f4864c call 0x107f4899c/0x107f48388. Pillar and preferences have additional static witness targets. Fresh Ghidra reads of the four primary body candidates failed; roles must be verified, not presumed encode/decode.

Added standalone wad_ipa_result_trace_v35.cjs. Retains the V31 Mach-O/reference and V34 import resolver functions, previously exercised on the real image. Traces 18 fixed candidate entries and up to 24 nearby exact linker-start follow-ups; complete spans bounded to 32768 bytes, named direct classic import calls, unresolved external and indirect branch counts, capped site lists, and exact reference census. No raw executable code or personal data in output. Five new synthetic fixture groups executed in JavaScript. Native CLI and actual V35 execution pending. Indirect Swift witness dispatch and chained imports unresolved. No vendor API calls, band connection, BLE or production physiology changes.
