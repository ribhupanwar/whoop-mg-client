# WAD V37 — original result codec roles and full-image event scan

## Actual 5.83.0 executable evidence

The owner-run wad-ipa-result-v35.log (65322 bytes) identifies the pinned executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e and 671160 linker starts. Read bounded windows at offsets 0, 16000, 32000 and 50000. The report is static analysis of the actual executable, not a runtime observation or a complete independent decompilation.

| Original candidate | Verified static import evidence |
| --- | --- |
| WhoopHome.ActivityDetectedModel body 0x107f4899c | Decoder.container(keyedBy:), KeyedDecodingContainer.decode generic/String/Int/Bool |
| WhoopHome.ActivityDetectedModel body 0x107f48388 | Encoder.container(keyedBy:), KeyedEncodingContainer.encode generic/String/Int/Bool |
| PillarActivityModel body 0x1031ea3d8 | Decoder.container(keyedBy:), decode and decodeIfPresent |
| PillarActivityModel body 0x1031e9f9c | Encoder.container(keyedBy:), encode and encodeIfPresent |
| ActivityDetectionPreferences body 0x1077f9340 | Decoder.container(keyedBy:), optional Int and Bool decoding |

The direct references from corresponding witness candidates to these bodies and the imported Swift Codable operations establish serialization/deserialization roles. Metadata names identify during/sportId/source and optional result fields; no claim that every individual imported operation has been mapped to a specific key. The NewWorkoutDTO candidate body calls unresolved intermediates around 0x107c17520/0x107c1753c; do not label those calls as codec or producer until the branch veneers/imports are resolved. The inspected detected result codec is not evidence of sport inference location, HTTP provenance, exact thresholds, or timestamp calculation.

Ghidra readiness/reuse reconfirmed on the same executable and completed job, but the scoped bridge does not execute arbitrary local scripts.

## Firmware scan implementation

Added tools/research/firmware_event_publisher_scan_v37.cjs at 5ef4152dc8139dafe18f5d547e1d02263b5d8013. It accepts only the exact 1734960-byte expanded reference image SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. It searches all halfword-aligned positions for direct BL/B.W encoding candidates to allocation, publish, registration, processing and copy targets; nearby signal argument candidates; aligned static event headers with zero pool/ref bytes and literal references; context pointer-slot loads; stores overlapping subobject offset +0xa15; selected pointer-arithmetic immediates and nearby whole-context-sized copy candidates. Seven fixed known call-site controls and uncapped total counts with bounded candidate arrays. This is an encoding census, not control flow or proof of any particular writer; raw matches may be data or second halfwords, nearby immediates can be overwritten, indirect stores and alternate encodings remain possible. Static base 0x49000 is a mapping hypothesis only.

Nine synthetic fixture groups executed in JavaScript from the exact functions serialized into the committed module, including positive/negative branches, wide branch versus conditional, immediate expansion, literal addressing, static header and context pointer, class store and cap counts. An earlier fixture used the wrong modified-immediate value; corrected before commit. Standalone Node CLI and full pinned-image scan not yet executed. Source image is private to the owner PC and scoped bridge returns only bounded disassembly, not the binary or an arbitrary execution capability.

Run locally (no band connection):
    node tools/research/firmware_event_publisher_scan_v37.cjs --self-test
    node tools/research/firmware_event_publisher_scan_v37.cjs EXPANDED_REFERENCE_IMAGE

Retain the output as firmware-event-publisher-v37.log in the shared diagnostics folder. Next inspect candidates against executable boundaries and trace actual register/struct dataflow. No new production decoder, model, BLE write, firmware installation or vendor API call. General sport classifier, exact start/stop decision logic and context +0x1a15 writer remain unresolved. Research draft; full CI/physical validation separate.
