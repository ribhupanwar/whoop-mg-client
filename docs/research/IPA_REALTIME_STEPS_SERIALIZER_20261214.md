# RealtimeStepsPacket (Type41) serializer-derived candidate

2026-12-14. Owner report ipa-sensor-revision-registry-5830.log,
287061 bytes, SHA256 294307879d1c67553c120bae0aa8811763a678b06c7ad0eb6cb0677bb90ead9c.
Pinned executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
Reflection descriptor 10a978f74 with nine fields. Conformance
1098e2d04 links witness +32 to 101965d34 and +40 to 1019655a4.
LLVM disassembly of the actual exported ARM64 words, not vendor
function execution. Complete writer window 1019655a4..1019657d4
hash 0e931a592ce214897d875fb16cbc5d0bc4877617b42f403e7a9228762aed692d;
reader prefix 101965d34..101965e70 hash
e952c277fe5ad065aa1cf6d179ce788e232ea4a73e5e926f1903fd7fdca1fbaf.

The writer takes the first type through a byte lookup at 1019655e0,
then produces 1-byte Data at 1019655f4, 1-byte at 10196560c,
4-byte at 101965624, the 6-byte epoch helper at 101965690
(1018836e8), 2-byte stepCount at 1019656a8, 1-byte onOffBodyStatus
at 1019656c0, two 4-byte reserved pieces at 1019656dc/6f8,
then padding Data at 101965708. Nine Data pieces joined at
101965770 by 1018449f4. Reader calls field ordinals 0..8 at
101965db0..101965e70. Reader exact offset tables and padding
semantics are not exported in this trace.

| Field | Serializer-derived inner offset | Width |
| --- | ---: | ---: |
| packetType / rev | 0 / 1 | 1 each |
| sequenceNumber | 2 | 4 |
| timestampEpoch | 6 | 6 |
| stepCount | 12 | 2 |
| onOffBodyStatus | 14 | 1 |
| reserved1 | 15 | 4 |
| reserved2 | 19 | 4 |
| padding | 23 | variable |

The packed fixed prefix is 23 bytes. A 24-byte aligned inner is a
bounded diagnostic candidate, not an established physical frame
length or reader acceptance rule. Unknown other shapes remain
counted. R24 is a separate revision, not Type41. Preserve all raw
field values and padding; no step-delta/cumulative inference,
on-body conversion, timestamp unit inference, or score changes.
Neither real device emission nor a daily steps improvement is proven.

Offline CRC audit counts Type41 observations, writer-shape matches
and other shapes. No production decoder or settings changes.
Five isolated Python tests passed, including 512 raw count/status
combinations, route and shape rejection, and metadata gates.
Actual report verifies both pinned windows; three altered,
incomplete or conflicting reports rejected. Tested Git blobs:
c11b8ae48b3b5f4ec596dd5a8c9db518b93538fc
424d58ea69007636c4bbae48301d64d9907aa593.
Full integrated CI pending.
