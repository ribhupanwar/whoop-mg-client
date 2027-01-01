# Sensor revision registry and dedicated IMU fixed-header confirmation

2026-12-14. Owner report ipa-sensor-revision-registry-5830.log,
287061 bytes, SHA256 294307879d1c67553c120bae0aa8811763a678b06c7ad0eb6cb0677bb90ead9c.
Pinned IPA SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
202 primary words, 9809 child words, 41 child windows; 0 read failures,
no reported caps. Raw instruction reconstruction and local LLVM
disassembly, not execution of vendor functions.

## Static dedicated IMU layout

The reader accessors at 10192ed60 and 10192ed80 index the offset
and width tables and corresponding modes with the low ordinal byte.
All 19 entries of each of the four arrays were exported.
1098e0678 offsets: 0,1,2,3,4,10,14,16,17,18,20,22,24,12,13,14,15,16,17.
1098e0710 modes: thirteen zeros then six threes.
1098e0728 widths: 1,1,1,1,6,4,2,1,1,2,2,2 followed by seven zeros.
1098e07c0 modes: twelve zeros then seven ones.
The twelve fixed fields cover exactly bytes 0..23, and first array
offset is 24. In dynamic modes the remaining numeric entries are
references/parameters, not literal wire byte offsets. This confirms
fixed reader/serializer agreement independently of the previous
serializer-derived hypothesis. Existing native primary/alternate
diagnostic shape comparison and raw decoder admission remain unchanged.
No genuine Type51/52 device frame, scale, signedness, acquisition
time units or all dynamic-mode/padding behavior are established.

## Specific nested sensor registry

The complete initializer 1018a0b74..1018a0d0c has SHA256
669e993b98b075658f9d2cb5402bee71ab9e55e778451b4ad334271f3fa90abf.
12 stack triples at SP+0x30, stride24, reconstructed from the actual
instructions; allocation argument 12 at 1018a0c6c, loop limit 0x120
at 1018a0ce4, global 10c0a5b40 published at 1018a0cf0. The
combined-key table 1098d25c0 matches each observed packet type
shifted eight bits. The 43/47 wrapper combines that with revision
at 1018a1c14 and calls 10185110c. Static entries:
R10 RawDataPacketRev10, R11 RawDataPacketRev11,
R16 RawLabradorPacket, R17 FilteredLabradorPacket,
R20 RawDataPacketRev20, R21 RawDataPacketRev21.
Each has both 0x2b and 0x2f keys. R9/12/18/19/22/24/25/26/28
are not present in this particular initializer, despite the named
15-case StrapSensorDataType enum. This is not a complete IPA
decoder census, absence proof, or an admission rule. Do not
repeat a search of this same registry to infer their body layouts.

Type41 has a distinct RealtimeStepsPacket descriptor with stepCount,
onOffBodyStatus and sequence/timestamp fields; no R24 mapping inferred.
The reflected R21 fields include gyroBiasX/Y/Z, but Swift field
metadata is not proof of physical wire offsets or calibration.
Prioritize actual retained hardware and the separate processing paths.

## Integration and validation

Add offline CRC-qualified numeric registry counters. Mark the earlier
IMU fixed-header reader tables as verified; retain all physical gates.
Six new isolated Python tests passed including 65,536 possible
type/revision pairs. Actual report verification independently matched
five tables and all 12 triples, and rejected three damaged initializer
reports. Locally tested new source/test blob hashes:
1219d56e3bb3d2996f2c77852bd515f501079724 and
2ccd93d0249cdc147541f7a9b9771244a5d16215.
The full integrated audit and adjusted existing tests were not run
locally; CI required. No production physiology, BLE configuration,
native decoder selection, or firmware change.
