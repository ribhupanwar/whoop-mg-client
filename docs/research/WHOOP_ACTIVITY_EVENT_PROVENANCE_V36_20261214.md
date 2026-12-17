# V36 — event body and acquisition-command provenance

Continuation of the V32/V33 general WHOOP activity producer investigation; V35 firmware event-dispatch work remains separate. Research only.

## Retained physical evidence, independently executed in JavaScript

- Complete 159501-byte MG 50.44.1.0 capture `r22-activation-20261214-010317_20261214_012227.log`: 596 JSONL rows, 230 CRC-valid inbound AA01 frames on framed characteristics, exact ordered raw/log mirror match. All logged outgoing commands also passed direction, header CRC16, body CRC32 and opcode/sequence checks. No new BLE session. This is the same retained capture used in WAD V32, not an additional physical session.
- 32 hardware-event occurrences: IDs 10 (2), 11 (2), 12 (2), 14 (14), 120 (4), 123 (8). Zero 124 in this capture. All eight 123 records arrived on historical data characteristic FD4B0005, inner length 20, declared body length 8, no trailing padding. Using existing whoop/packets.py event layout, the first body byte is 1 and the u16 internal ID is 1 (4), 4 (2), or 18 (2). Four appeared 47.5, 48.8, 49.6 and 215.6 ms after logged command 22 (0x16); four were not within a 250 ms nearest-command window. Transport association does not imply production time of historical events or a sport ID.
- Independent WHOOP 5.0 / 50.44.1.0 capture `firmware-imu-research.log`: read bounded ranges [0,144000) and [432000,573199), discarding partial boundary lines. 285199 bytes requested out of 573199; **not** a full capture replay. Four complete event-channel frames at the start and two at the end; all header and payload CRCs valid, exact event-channel raw/log mirror match, no fragmented/invalid event-channel chunks in those ranges. All six are event 124, inner length 24, declared body length 12. Four follow command 81 (START_RAW_DATA) in 30.8–33.0 ms; two follow 82 (STOP_RAW_DATA) in 22.4–24.0 ms. Matched command opcode and origin sequence and verified successful ACK within 250 ms of TX. Prefix groups: 01010103 (1), 01010104 (1), 01030105 (2) following 81; 01020105 (2) following 82. These six overlap the earlier V32 partial observations; do not add them as independent events. This run extends byte coverage and adds verified outgoing command and successful ACK evidence, not new workout labels.
- Command/event namespace is distinct: event ID 124 must not be equated with command opcode 124. Neither event 123 nor event 124 is established as a general sports classifier or auto-workout boundary signal. No full event-body meaning or current firmware writer was established.

## Original IPA metadata corroboration

Read the entire 6657-byte owner-generated `wad-ipa-schema-v34.log` (window SHA256 2cce6a11670d5d8f1917e18d710d774e42d50a0223265ae5273bb157224003c2). Pinned WHOOP 5.83.0 executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Nine named descriptors, six fixed request-key candidates, eleven resolved classic import stubs. This is a newly read retained schema report, not fresh decompilation.

- StrapSensorDataEnvelopePacket (0x10a976d78): packetType, revisionRaw, flags, sequenceNumber, epoch, payload, expectedInterval.
- UploadSipDataRequest (0x10a985024): named upload request and firmware/format metadata; URLRequest constructor, header setter and HTTP-method setter identities corroborate request-building helpers in V34, not an executed network request.
- NewWorkoutDTO (0x10a92205c): sportId, autoDetected, during, source among fields. ActivityDetectedModel (0x10aa578b0): during, timezoneOffset, sportId, gpsEnabled, source. These are result schemas, not demonstrated producers.
- ActivityDetectionPreferences (0x10aa42144): separate auto_detect_workout and auto_classify_workout. ProcessNowFeature includes saveWADActivity. Neither preference nor save context proves inference location.
- No observed executable edge from the above event IDs, R18 class byte or SIP upload to sport-ID assignment. No network calls, vendor model extraction or new Ghidra producer verification in this pass.

## Reproducible audit

`node tools/research/activity_event_provenance_v36.cjs --self-test`
`node tools/research/activity_event_provenance_v36.cjs PRIVATE_CAPTURE.jsonl`

Ten synthetic fixture groups ran against the same JavaScript function definitions used to generate the committed source. They cover event 124 shape, successful correlated ACK before event, fragmentation, bad CRC, mirror mismatch, incomplete tail, invalid declared event size, stale command, ACK after event, event 123 prefix and mismatched command log identity (several assertions share a fixture). No Node CLI or full repo/native CI run in this pass; the retained replay above was executed with independent equivalent bounded JavaScript routines, not the final module. The new module deliberately requires successful ACK before an event rather than accepting ACK within the entire association window, so that output field is not asserted for the retained six events until exact module replay. This is an observational audit, not an event decoder upgrade.

Public community protocol corroborates 81/82 as raw-collection controls: https://github.com/wwsqhf/Whoop/blob/main/docs/PROTOCOL.md ; community evidence, not vendor ground truth.

Production BLE, sleep, recovery, strain, HRV, workout thresholds and storage unchanged. Keep PR draft. Next gate: actual Event 123/124 producer and consumer call graph plus owner-authorized labelled exercise/idle capture with independently observed original activity result timing. Do not claim parity or exclusive server inference until verified.
