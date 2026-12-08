# WHOOP iOS 5.83.0 binary evidence — 2026-12-08

Owner-supplied decrypted IPA, com.whoop.iphone, build 805928. ARM64 main executable, 218610240 bytes, cryptid=0. SHA-256 (main executable): c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.

## Direct static evidence
Addresses are unslid main-image virtual addresses, base 0x100000000; no binary or vendor model assets are checked in.

- StrapSensorDataType descriptor 0x10a976db0. DataWriteable witness 0x10184fd6c indexes byte table 0x1098ccbe5. Values: 9,10,11,12,16,17,18,19,20,21,22,24,25,26,28.
- R28 readable label at 0x109e6f3a0, enum label function branch 0x1018a336c. Spectrum Information Packet. Payload, hardware applicability, cadence and physiological meaning unresolved. No claim that R28 first appeared in this release; old binary not compared here.
- PacketType DataWriteable witness 0x10184fcac, byte table 0x1098ccbd4: realtimeStream=43, historicalData=47, realtimeIMU=51, historicalIMU=52.
- IMUPacket descriptor 0x10a978bb8, ValueBlueprint descriptor 0x10a978bf0; parser entry 0x10192ede4. Revision guard at 0x10192f5a0..0x10192f5a8 compares revision to 1; unsupported revision branch 0x10192f70c.
- ValueBlueprint offset getter at 0x10192ed60 and size getter at 0x10192ed80; static tables at 0x1098e0678 and 0x1098e0728. Fixed header positions/widths (inner-relative):
  - packet type 0/1, revision 1/1, flags 2/1, reserved 3/1
  - epoch 4/6 (UInt32 seconds, UInt16 fractional raw word)
  - metric sequence 10/4 (UInt32), subsequence 14/2
  - accel range 16/1, gyro range 17/1, sample rate 18/2
  - accel count 20/2, gyro count 22/2, arrays start 24
- Signed Int16 accelerometer and gyro array element type established by Swift reflection symbolic references and chained-fixup imports. Raw range words, sample-rate word and epoch components exposed without physiological conversion. CRC verified inner bytes required; strict length and zero padding checks.
- Existing STRAP 20-byte legacy candidate remains isolated. Revision-one archive reports use the new 24-byte decoder and do not fall back to incompatible geometry.
- Activity classification and rep detector compiled Core ML model assets exist; this does not prove that all activity, sleep or recovery computation is local.

## Release gates
Retained packet capture replay, range units and scaling, subsecond denominator, axis ordering validation, sampling frequency versus observed timing, revision/model mapping and native CI remain pending. R28 automatically remains opaque through the future-revision archive path. Do not treat static parser geometry as proof the owner's device emits the format. Do not change scores or protected algorithms. No independent old 5.81.0 binary diff completed. Ghidra follow-up: inspect the above parser and range consumers; trace R28 dispatch and payload access, obtain CRC-valid examples.

## Canonical ingestion integration

Revision-one Type 51/52 no longer requires a separate research entry point. The existing `DedicatedIMURawRecord.decodeVerifiedInner` used by `BandLink.handleFrame` selects the 24-byte header when revision is 1; invalid revision-one frames cannot fall back to the legacy geometry. Existing raw-word accessors are preserved, with signed arrays and raw header metadata exposed on the same record. Supplemental replay uses that same entry point; Python mirrors it, and the existing Health sensor display consumes its metadata. Synthetic regression tests cover both routes, signedness, CRC and wrong-layout rejection. Non-revision-one legacy candidates retain their existing behavior. Physical-unit conversion and sensor clock mapping are not promoted to sleep/activity scoring without retained hardware validation. Changes are in PR #525, not merged. Current turn cannot reopen the original IPA because the execution environment failed; these integration changes are based on the previously committed evidence above, not newly verified disassembly.
