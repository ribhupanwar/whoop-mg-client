# V18 serializer zero-fill archive cross-check

Scope: pinned expanded firmware 50.41.1.0, SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Static mapped base 0x49000. Physical archives may be from other firmware
versions; this is reference-layout consistency, not provenance.

The raw reference-probe report identifies file 0x4f44c. Direct Thumb
inspection recovers the V18 writer starting at file 0x4f294. Frame AA01
header, frame length 0x74, and revision byte 0x12 at frame[9] establish
the eight-byte frame-prefix translation. At file 0x4f42c..0x4f442,
the writer explicitly zeros frame[0x53..0x66], plus frame[0x67] from
r6 (zeroed at 0x4f37c). At 0x4f468..0x4f47c, it writes that same
zero register to frame[0x6e..0x70] and frame[0x75..0x77].
The corresponding 27 inner offsets are 75..95, 102..104 and 109..111.
This is an observed writer behavior, not a universal reserved-byte
acceptance rule.

Read-only raw chunk validation of the archive
STRAP-diagnostics-95D19041-FE64-4838-A013-E7A20E3F29CF.zip:

| Member suffix (capture timestamp) | Bytes from start | CRC-valid frames | Exact V18 |
|---|---:|---:|---:|
| 20261211-052815 | 60000 | 94 | 66 |
| 20261211-013800 | 60000 | 94 | 67 |
| 20261211-033808 | 60000 | 100 | 42 |
| 20261210-051643 | 96000 | 149 | 112 |
| Total | 276000 | 437 | 287 |

Used only raw FD4B0005 chunks, not derived frame summaries. Verified
header CRC16 and payload CRC32 independently. No rejects, skipped
or trailing wire bytes in the inspected windows. All 287 V18
occurrences match the state mirror, contact-bit relation and explicit
zero-fill offsets. All have packed sleepflag code 2 and oxygen byte
0. This does not quantify the occurrence of oxygen fallback 98 or
confirm oxygen calibration. 277/287 have both pSNR bytes different
from the -128 sentinel. Two windows overlap the previous archive
spot-check; do not add those counts as independent evidence.

Added the opt-in writer_zero_fill_conflicts property to the existing
V18 research view. Unknown nonzero bytes remain unchanged and are
reported, never rejected. Three isolated tests passed locally. The
pushed module blob cf402b0ff2a00fab154f84ceb2e1b22abbbfbd29 and test
blob 22457bb9a447929def297510257e6e2a2b7f5171 match the executed copies.

Existing STRAP pSNR B/A wire ordering is already correct. The
separately integrated SpO2 reference analysis documents the possible
zero-baseline 98 fallback; no new production metric gate, decoder
acceptance, or score change is made here. The latest archive full
strict replay remains blocked by the earlier census job
b8803f09ad5d4188aba63e4cf0cfce91, still reported as running.
