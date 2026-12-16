# R22 static serializer evidence — Maverick 50.41.1.0

## Provenance and limits

Expanded firmware SHA-256: 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Rebased static map 0x49000; Ghidra program metadata image base remains zero.
Owner-generated report firmware-sensor-result-v3-20261213-204352-799462.log
contains 19 complete function decompilations. Direct Thumb disassembly
corroborates tag 3 loop bounds. No runtime map, current firmware compatibility,
manufacturer authenticity, or IPA decoder match is asserted.

The R22 subrecord candidates below align with the existing capture-backed
R22 body starting at inner byte 13. The call chain from these internal
writers to the final historical R22 envelope still requires explicit
verification. Do not apply the static layout to unknown firmware.

## Tag 3

File offset 0x688dc (rebased 0xb18dc) selects tag 3/sub0. Two separate
signed 16-bit difference loops use cmp #0x17 at file offsets 0x6893e
and 0x6896e; halfword stores are at 0x68940 and 0x68970. Signed delta
clamps are -32768 (literal 0xffff8000) and 32767.

| Field | Body offsets | Inner offsets |
|---|---|---|
| First anchor bits | 2–5 | 15–18 |
| First 23 signed deltas | 6–51 | 19–64 |
| Unassigned by this writer | 52–53 | 65–66 |
| Second anchor bits | 54–57 | 67–70 |
| Second 23 signed deltas | 58–103 | 71–116 |
| Unassigned by this writer | 104–105 | 117–118 |

The existing generic decoder includes the two unassigned words as
additional deltas (24 deltas per window). The static view separates
these words, retains all raw bits, and emits no reconstructed waveform
or physiological quantity. "Unassigned" means not written by the
identified tag-3 routine, not necessarily zero or unused elsewhere.

## Tag 6

File offset 0x68a74 (rebased 0xb1a74) writes 25 signed halfwords per
axis, with three arrays starting at body 5, 55, 105. The first two
prefix fields and seven remaining metadata bytes are exposed raw:

- inner 15–16 prefix word, 17 prefix byte.
- inner 18–67, 68–117, 118–167 raw axis arrays.
- inner 168–170 counter bytes (computed from sign changes in the
  firmware routine; no qualified unit or interpretation).
- inner 171 suffix byte, 172–173 suffix word.
- inner 174–175 opaque tail.

The existing 4096-count/g scale is not established by this serializer.
No new scale, classification or validity rule is promoted.

## Other observed subrecord writers

File offsets 0x687ec, 0x6887c, 0x689c8, 0x689fa, 0x68b78
correspond to tags 1, 2, 4, 5, 9 respectively. Tag 9's writer
emits an anchor at body 10, 49 signed deltas starting at 14, numeric
metadata and a channel byte at 120. These structurally agree with
the current R22 decoder. No new tag-9 semantics are inferred.

## Implementation and validation

Opt-in Python and Swift raw evidence decoders require the exact pinned
image digest and a 176-byte 0x2f/22 subversion-0 record. The caller
supplies the digest; it is NOT independent proof of capture provenance.
These are research APIs with no production call sites. Existing
Gen5V22Record, V22ResearchRecord, feature providers, archive storage,
scoring and UI are unchanged.

Five Python tests and three Swift XCTests passed in an isolated local
Linux build of the new files using synthetic fixtures. Full native iOS
CI, capture replay and matching IPA reader verification remain pending.
No firmware binary or private capture is included.

## Native integration follow-up

The exact-shape comparison is now consumed by NativeDeepTelemetry for the
latest decoded R22 record, with a separate raw summary in the existing
native diagnostics section. This compares any exact tag-3/tag-6 subversion-0
record against the pinned reference writer without pretending that the
record came from that firmware. The original generic windows and physical
scales are unchanged. Unsupported subversions clear the comparison on a
newer observation; older observations cannot overwrite the latest record.
Two new native ingestion regressions exercise these boundaries. The newer
integration still requires native CI and an actual captured R22 specimen.

The main-branch native integration report is retained in
[FIRMWARE_NATIVE_INTEGRATION_20261213.md](FIRMWARE_NATIVE_INTEGRATION_20261213.md).
The reconciled native API exposes both names for the same latest comparison;
there is no duplicate evidence state. Tags 1/2/4/5 are covered by the
separate reference wire-fields comparison; production metrics are unchanged.
