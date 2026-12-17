# V71 — native boost reason and actual workout-detection POST body

2026-12-15 IST. New static analysis on the owner's locally materialized reference files, without PC bridge or band connection. Reverified expanded 50.41.1.0 image 1,734,960 bytes, SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Both type-5/type-1 envelope CRCs and gzip end/trailer matched. Direct Library size listing recovered WHOOP_5.83.0_decrypted.ipa (297,278,044 bytes). Actual ZIP has 6,753 members; main Mach-O 218,610,240 bytes SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e, matching earlier pinned analysis. No signature validation or execution.

## Firmware APEX reason-mask producer

All firmware addresses are file offsets. LLVM Thumb instruction analysis independently shows 0x4a820..0x4a8aa loads byte context+0x86, forms (1 << reasonIndex) truncated to 8 bits, sets it if enable is nonzero or clears it otherwise, compares old vs new nonzero state, and sets pending byte +0x85 only on the zero/nonzero transition. Literal 0x4a8ac resolves under the static +0x49000 mapping to "IMU boost reasons=...". The full-image aligned BL/B.W candidate census found two direct BL sites at 0x4e040 and 0x4e1c4, verified by continuous disassembly.

- Handler 0x4cfc4 reads the internal halfword signal number. Its low jump table at 0x4d0a4 maps 8 to 0x4e134 (On Body log) and 9 to 0x4e180 (Off Body log). The On Body path disarms the timer at context+0xc4 and clears reason index 1 at 0x4e17a..0x4e040. Off Body sets reason index 1 at 0x4e1be..0x4e1c4, then calls the timer helper with 3000 ticks and repeat argument zero at 0x4e1d2. Signal 0x1a7 takes the explicit reason-1 clear path at 0x4d180..0x4d18e. Do not assign time units to 3000 or prove timer-to-signal association from these sites alone.
- High jump table at 0x4d04c, indexed by signal minus 0x11c, maps 0x12a to 0x4e03a. It reads message bytes +4/+5 as reason and enabled, then calls 0x4a820. Debug publisher at 0x40016..0x40032 allocates six bytes with internal header 0x12a, reason index 2, boolean derived from input==1; log literal 0x402f8 identifies IMU APEX boost (debug). Its message handoff is through the object dispatcher at 0x3ff7e..0x3ff8c. This is an internal signal, not a BLE opcode.
- At 0x4c21c..0x4c230 the pending byte gates a call to 0x4f266 with boolean reasonMask!=0; the existing V70 path requests 100/400 Hz baseline/boost. 0x4c29c..0x4c29e clears pending after the inspected update handling. No evidence that boost is a sport classification result. Effective pedometer clock and physical calibration remain unresolved.

## Actual IPA network route references

Parsed the Mach-O segments, 671,160 LC_FUNCTION_STARTS entries, and 5,209 classic import stubs. Scanned aligned __text ARM64 ADRP followed by ADD within 12 instructions; below exact references are adjacent and assigned to linker-defined owners. Direct BL import resolution confirms Foundation URL/URLComponents construction and Swift String.append; these are route builders, not prediction functions.

| Exact route | String VA | Function entry |
|---|---|---|
| /activities-service/v1/user-state | 0x109ea4e40 | 0x1035bf280, 0x1068789dc, 0x106acf814 |
| /activities-service/v1/user-state/workout | 0x109fb31c0 | 0x107eedd70 |
| /activities-service/v2/activities | 0x109dfe4b0 | 0x1000d6b94 |
| /activities-service/v1/sports/history | 0x109e0c280 | 0x10022bb94 |
| /activities-service/v2/activity-types | 0x109f62320 | 0x10647f944 |
| /metrics-service/v1/metrics/sensor | 0x109e83cc0 | 0x101c2efac |
| /metrics-service/v1/metrics | 0x109e83cf0 | 0x101c2fc7c |
| /metrics-service/v1/metrics/user/ | 0x109fb3150 | 0x107eecf08 |
| /pip-metrics-service/v1/sip/upload | 0x109e84190 | 0x101c381e0 |

The sports/history string is not a confirmed bare sports route. The metrics/sensor, metrics, and SIP builders have resolved String.append and URL.init(string:) calls. Request payload bodies and WAD-specific link for these sensor endpoints remain unqualified.

## Crucial workout POST body: specific sport ID is not sent by this builder

Actual nominal reflection identifies WhoopHome.PostActivityDetectedRequest (descriptor 0x10aa56880) with activityDetected and validServerCodes. The activityDetected field's indirect symbolic reference at 0x10bacd898 has a nonbind chained pointer with target offset 0xaa578b0, matching WhoopHome.ActivityDetectedModel (descriptor 0x10aa578b0). The latter's during type contains lower and upper Strings, timezoneOffset String, sportId Int, gpsEnabled Bool, source String. Its exact encoder 0x107f48388 loads +0x30 at 0x107f484e0 and calls keyed Int encode at 0x107f484fc; GPS byte is +0x38 and source String pair +0x40. This qualifies layout, not an inference source.

PostActivityDetectedRequest's APIRequest conformance 0x109cbf6dc resolves local protocol 0x10a96f2e4 and witness pattern 0x10bfc4820. Pattern slot 0 points to this conformance; slot 3 resolves 0x107eee024 (BL 0x107eedd70), and slot 7 resolves 0x107eee038 (BL 0x107eede20). The actual URL builder at 0x107eedd70 references /activities-service/v1/user-state/workout and URL.init(string:). The request builder 0x107eede20 creates URLRequest, copies the existing activity model, invokes 0x107eeba08 at 0x107eedf20, and uses JSONEncoder.encode at 0x107eedf88. The success path sets httpBody at 0x107eedfe0 and httpMethod at 0x107eee000; helper 0x1016c55d4 returns static Swift String storage containing POST at 0x1098b8930.

WhoopHome.ActivityDetectedV2Body (descriptor 0x10aa56768) contains four fields: during SS, type SS, source SS, gpsEnabled Sb. Its encode conformance 0x109cbf1f0 is passed to swift_getWitnessTable at 0x107eee0a8, yielding the witness supplied to JSONEncoder. Actual converter 0x107eeba08:
- 0x107eeba2c..0x107eeba9c constructs interval text from the two input String pairs +0 and +0x10, with literal opening bracket, comma-space, closing parenthesis.
- 0x107eebac4..0x107eebad8 constructs immediate little-endian 0x7974697669746361 (ASCII "activity") and writes it as the second String in the output.
- 0x107eebaa4..0x107eebadc copies the input source String pair from +0x40 to output +0x20.
- 0x107eebab0 and 0x107eebae0..0x107eebae4 copy and mask the input GPS Bool from +0x38.
- The inspected converter does not load +0x30 (sportId) or +0x20 (timezoneOffset). The body schema has no numeric sportId field. Thus this specific request builder submits generic activity interval, type, source and GPS flag, not the existing numeric sport ID.

This is static evidence of one client submission contract, not proof of live transactions or server behavior. It does not show who originally created the interval or who assigned the model's sportId, and does not exclude other routes carrying sport IDs.

Other user-state owners were corroborated using nominal descriptors and conformance pattern slot 3: WhoopAuth.GetUserStateRequest (0x10a9bdbe0, conformance 0x109a450d4, pattern 0x10be4b568 -> 0x1035bf330 -> 0x1035bf280); WhoopStrengthWorkout.StrengthWorkoutUserStateRequest (0x10aa20928, conformance 0x109bea660, pattern 0x10bf43c20 -> 0x106878dd8 -> 0x1068789dc); WhoopTrackActivity.TrackActivityUserStateRequest (0x10aa28134, conformance 0x109c09350, pattern 0x10bf57938 -> 0x106acfc10 -> 0x106acf814). The latter two have body and serverURL fields, nested state-only body descriptors. They must not be conflated with automatic multi-sport inference.

## Disposition

Both original binaries now accessible locally. Independent new firmware and IPA disassembly performed, including direct validation of metadata, linked witness patterns and JSON request construction. No live request sent, no proprietary binary or model weights committed, no software or firmware security gates changed. No new R24/R28 writer, 45-sport predictor, exact session-boundary algorithm, or installed firmware parity established. Next discriminating target: callers that populate ActivityDetectedModel.sportId and interval, and the actual sensor metrics body contract, not another catalog scan. Research documentation only; no production BLE/physiology/classifier changes, no native CI claim. Keep PR #640 draft.
