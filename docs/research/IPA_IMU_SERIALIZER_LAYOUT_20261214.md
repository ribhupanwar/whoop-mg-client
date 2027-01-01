# Dedicated IMU serializer-derived layout and sensor dispatch boundary

2026-12-14. Owner report ipa-sensor-handler-body-batch-5830.log,
654029 bytes, SHA256
4ba22e9fd24005cadd9cea4cceecc38d914c779769f1521376df23a5eed3d223.
Pinned program SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
12330 primary words and 14209 child words, 73 child windows,
no read failures or caps. Independent local LLVM ARM64 disassembly
of exported instruction words (not execution of vendor code).

## Named packet identities

Conformance 1098e04ec links both types 51/52 to Swift struct
IMUPacket (descriptor 10a978bb8), 20 reflected fields. Type 41 is
RealtimeStepsPacket. Types 43/47 are StrapSensorDataEnvelopePacket.
Type 40 is RealtimeHRPacketRevRouter. Type 49 is
HistoricalMetadataEventEnvelopePacket. All 17 registered type names
are recorded, including battery-pack-specific types 53..56.

## Dedicated IMU writer and reader

Static witness slot +32 branches to reader 10192ede4;
slot +40 branches to serializer 10192ddc4. The serializer
constructs 19 byte-data pieces in field order, then joins them
at 10192e098 via 1018449f4. Four initial byte pieces, six-byte
epoch (1018836e8 writes low 32 bits and next 16 bits separately),
four-byte sequence, two-byte subsequence, two one-byte ranges,
three two-byte quantities, six axis arrays and padding.
Six axis array conversions 10192df84..10192dfc8 share 1018a6dd8.
Reader calls field ordinal 0..11 at 10192ee64..10192f18c;
1019305e4 and 1019305e8 load the two u16 counts. At
101930628..101930674 it constructs six per-axis widths, 2*A for
ordinals 12/13/14 and 2*G for 15/16/17. Array reader 101925798
uses two-byte slices. Writer-derived candidate inner offsets:

| Field | Offset | Bytes |
| --- | ---: | ---: |
| packetType / rev / flags / reserved | 0..3 | 1 each |
| timestampEpoch raw low/high words | 4,8 | 4,2 |
| metricPacketSequence | 10 | 4 |
| subSequence | 14 | 2 |
| accelRange / gyroRange | 16,17 | 1 each |
| imuSampleRate | 18 | 2 |
| numOfAccelReadings | 20 | 2 |
| numOfGyroReadings | 22 | 2 |
| accelX/Y/Z, gyroX/Y/Z | 24 onward | 2 bytes per position |
| padding | following arrays | raw |

This is independent serializer evidence favoring the existing alternate
24-byte-header hypothesis over the 20-byte hypothesis, NOT confirmation
of current MG output or automatic parser selection. The reader uses
ordinal-based offset/mode and size/mode tables at 1098e0678/1098e0710
and 1098e0728/1098e07c0; their bytes still need direct export.
The metadata expectedInterval is not counted as a separate serialized
piece. No signedness, scale, acquisition timestamp unit or rev semantics
inferred. Existing native reader and receipt provenance unchanged.

## Sensor revision payload boundary

The 43/47 reader 1018a1414 parses six field ordinals. At
1018a1bf8..1018a1c24 it looks up a type-dependent key component
in 1098d25c0, ORs it with the parsed revision byte, then calls
10185110c with the payload Data representation. That adapter
references initializer 1018a0b74 (global 10c0a5b40). This is the
next targeted revision-registry boundary. The initializer itself
is not in the current export, so no handler/revision map inferred.
Type 41 is not R24; no R19/R24/R25/R28 or R22-v8 body layout yet.

## CRC and integration

Full 512-byte table at 10b53c6b0 matches all 256 little-endian
CRC16 Modbus entries generated with reflected polynomial 0xa001.
The previous helper uses init 0xffff. Existing STRAP header CRC
implementation is corroborated, not changed.

New offline inspect_imu_writer_candidate exposes raw header words,
six unsigned word arrays and retained padding only for a bounded
count-consistent candidate. Existing CRC audit compares both shapes
and distinguishes both/older_only/writer_only/neither. Does not
admit packets or assign physical meaning. Five isolated unittest
methods passed with synthetic fixtures, including asymmetric counts,
zero counts, invalid lengths, both types and competing shapes.
Locally tested Git source/test hashes:
349264b6c11863576d59f143094e889a78d1a9c5
9946cdbf0d2a8da6108cbdcb5be16eef4a01d284.
No actual Type51/52 device capture provided. No production decoder,
BLE configuration, physiology or firmware modification.
Integration CI pending.
