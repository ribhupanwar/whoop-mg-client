# Reference packet-builder family and ECG wire verification

2026-12-14. STRAP-PC reconnected and the expanded firmware inventory
returned saved_image_matches=true, inner length 1734960, SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All firmware addresses below are base-zero file offsets. IPA analysis
reused the complete 210741-function project, input SHA-256
c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
This does not establish manufacturer authenticity or runtime mapping.

## Direct calls versus incomplete xref index

Common metadata initializer 0x4fbfc stores its r1 argument at
destination +0x3c through STRD at 0x4fc28. Seven adjacent reference
wrapper routines independently set r1 to the packet revision and
BL to that initializer, then call the relevant frame serializer
and payload checksum helper at 0x12694. The wrappers store full
frame length at destination +0x40. This is a bounded family, not
an exhaustive firmware-wide producer inventory.

| Revision | Wrapper | Metadata BL | Serializer | Checksum BL | Full frame | Declared | Inner/checksum input |
|---|---|---|---|---|---|---|---|
| 16 | 0x501ec | 0x50208 | 0x4f9c8 | 0x50240 | 1584 | 1576 | 1572 |
| 17 | 0x50308 | 0x50322 | 0x4f83a | 0x5034e | 240 | 232 | 228 |
| 18 | 0x4fc48 | 0x4fc62 | 0x4f294 | 0x4fc92 | 124 | 116 | 112 |
| 20 | 0x4fd60 | 0x4fd7c | 0x4f56c | 0x4fdac | 2140 | 2132 | 2128 |
| 21 | 0x4fe80 | 0x4fe9c | 0x4f694 | 0x4fecc | 1244 | 1236 | 1232 |
| 22 | 0x4ffa0 | 0x4ffbc | 0x4f7e0 | 0x4ffe8 | 188 | 180 | 176 |
| 26 | 0x500cc | 0x500e2 | 0x4f79e | 0x5010a | 88 | 80 | 76 |

Each serializer directly writes its revision to complete-frame
byte 9 and the declared length to bytes 2..3. The wrapper's
checksum byte count equals inner length. This corroborates the
known decoder layouts but is not a new acceptance restriction.

Ghidra's complete, non-truncated xref query for 0x4fbfc returned
only 0x4fd7c and 0x4ffbc. Direct Thumb disassembly establishes
five additional calls, a minimum five-call coverage gap in that
specific index query. Empty xrefs to wrapper entries 0x4fc48,
0x4ffa0, 0x501ec therefore cannot rule out their invocation.
The scanner now checks all seven direct-call controls and searches
for candidate revision arguments near calls to the initializer,
in addition to its previous store-shape search. These are raw
encoding candidates, not instruction-boundary or data-flow proof.

R28 / R19 / R24 / R25 have no qualified writer in this inspected
family. Exact IPA name lookups SpectrumInformationPacket,
SpectrumInformationPacket.init and SIPPacket returned name_not_indexed.
A lookup at 0x109e6f3a0 confirms the known string address is in a
non-executable block. Neither stripped symbols nor empty references
establish absence of a parser. No guessed body, route, or offsets.
The full 1.7 MB image scan cannot be executed through the available
read-only bridge tools; only bounded disassembly is exposed.

## Retained ECG wire check

Complete read of missing-ecg-r16-r17_20261211_235120.log:
212071 bytes, session marker 50.44.1.0. Concatenate fd4b0005 raw
notification chunks separately per characteristic, verify the
Format-1 header CRC16 and payload CRC32 independently; ignore
decoded mirrors. All 44 frames valid, no invalid JSON, CRC errors
or trailing bytes in that route.

| Route | Revision | Observed aligned inner size | Occurrences |
|---|---|---|---|
| 0x2b | 16 | 1572 | 22 |
| 0x2b | 17 | 228 | 22 |

44/44 match the reference writer sizes, zero mismatches.
No R28 observations in this capture. Counts are wire occurrences,
not independently unique samples. Session marker is not proof of
per-record firmware provenance. This is actual ECG wire layout
evidence, not ECG signal calibration, rhythm diagnosis, or
proof of clinical accuracy. No new capture or device writes.

## Integration and testing

Expand tools/firmware_revision_writer_scan.py to include all seven
known revision stores and metadata-call controls, direct branch
candidate groups for all seven serializers and checksum routine,
and R28/R19/R24/R25 argument candidates. Add an offline
reference_record_layout helper to the existing CRC-validated ZIP
audit, keeping matching/different lengths per revision and route.
Unknown revisions are unaffected; CRC-valid mismatches are counted,
not silently rejected or treated as reference firmware data.
Reference metadata explicitly denies completeness and capture
provenance. No production decode, scoring or firmware changes.

Ten isolated Python tests passed (7 scanner, 3 size-audit helper).
The metadata call fixture uses seven exact short direct Thumb
instruction fragments, with one synthetic R28 mutation to check
negative-control behavior. It is not a full firmware scan.
Tested source/test blob hashes:
04c8bb84821b4bcc7e7df5d51c16e324147d85e3,
123620ccdbbc899f3c6d5649336bffe3eba7df9b,
40017a22092fe6d7c63f882ce52e12f1ba0e6cd3,
66c8b8115ba8119325685ae97f9f4ed695493669.
One new ZIP/CRC integration regression has not run locally.
Full native/repository CI remains pending. No private capture
bytes or firmware binaries committed.
