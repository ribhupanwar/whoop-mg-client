# Gen5 format-2 envelope static evidence (2026-12-13)

Pinned Maverick 50.41.1.0 expanded image SHA-256:
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
STRAP-PC V1.4.1 function read for base-zero file address 0x4a558
returned a complete function. Rebased static address is 0x93558.
Direct Thumb instructions corroborate the output.

- 0x4a580/582 write SOF 0xaa; 0x4a584/586 write version 2.
- 0x4a560 aligns the payload length; 0x4a588/58a store aligned length + 4.
- 0x4a590..594 set inbound direction [1,0].
- 0x4a598..5a2 call the same header checksum routine (0x126f0)
  over six header bytes and write its halfword result.
- 0x4a5a4..5b4 call the same payload checksum routine (0x12694)
  as format 1 over the aligned body and append its word.
- 0x4a5b8 returns aligned payload + 12 bytes.
- Caller at file 0x4a5c4 constructs format-1 response prefix 0x24 in
  branch 1 and a format-2 inner beginning 0x40,0x01 in branch 2.
  No command, auth or historical semantics assigned to the latter.

The exact checksum polynomial is inherited from format-1 captured-vector
evidence and the shared firmware call targets, not inferred independently
from the format-2 function.

## Capture limitations

Read-only aggregation of explicitly shared logs from 50.44.1.0:
- post-firmware-research.log: 46 R18, no R22; 133 notification chunks
  starting AA01, none starting AA02. This is a chunk-prefix census, not
  complete independent frame reassembly.
- missing-r22_20261212_003550.log: 14 R18 and no R22 in the recorded frames.
  Both logs had zero JSON parse failures.

These sessions do not establish that format 2 is absent from the band.
A genuine captured format-2 frame and matching IPA reader are still needed.

## Implementation

The opt-in offline inspector requires an explicit pinned source-image
digest and validates a single complete inbound format-2 envelope with
existing CRC16 and CRC32 algorithms, a conservative 65535-byte frame cap,
length, alignment and direction. It returns opaque padded payload, not
parsed events, firmware messages or physiological metrics. A caller
digest is not independent capture provenance. No live parser changes,
BLE writes, firmware install authorization, authentication changes or
production routing. Existing format-1 parser remains strict.

Six isolated Python tests passed with synthetic frames, including
checksum corruption, invalid length, unsupported versions, wrong
digest/direction and embedded format-1 frame retention.

## Native integration follow-up

Complete inbound AA02 envelopes with both CRCs valid are now quarantined atomically
in the native reassembler. The existing dropped/bad/unsupported counts keep history
fail-closed; no format-2 body reaches any production decoder. See the integration report.
