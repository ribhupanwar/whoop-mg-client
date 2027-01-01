# R22/R26 policy refresh and diagnostic event 0x3d

2026-12-14. Reference image expanded 50.41.1.0 SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All executable offsets are base-zero file offsets, not asserted runtime
addresses. This complements R22_R26_NAMED_POLICY_EMISSION_AND_BODY_20261214.md.

## Internal refresh dispatch

Direct Thumb reads of 0x4ca6c show a handler which loads the internal
event halfword from [r1]. Event 1 branches to 0x4cba8, eventually
evaluating the R22 and R26 emission policies at 0x4cc48..0x4cc5c and
registering interest in event 0x1a at 0x4cc84 via 0x983d4.
Event 2 goes through 0x4cc8c and unregisters 0x1a at 0x4ccae.
Event 0x1a branches from 0x4ca8a to 0x4ccec, refreshes R22 at
0x4ccf8 and R26 at 0x4cd66, then continues at 0x4cdc2.
0x983d4's implementation sets the listener bit associated with the
event and the context's registered identifier; it is not a BLE write.

Independent handler 0x47c3c also reads an internal event halfword.
Event 1 subscribes to 0x1a at 0x47c96; event 0x7f unsubscribes
at 0x47ca0; event 0x1a calls 0x47c1c from 0x47cba.
0x47c1c calls 0x5b2c8 at 0x47c26. The latter re-evaluates
the separate body policy state using 0x6870e, with additional
reconfiguration at 0x5b304 and 0x5b308 conditional on the change byte.
Do not equate that change byte to all possible policy changes:
0x6870e compares selected other fields (offsets 7, 12 and 15).
The body flags themselves are refreshed unconditionally within the
successful non-null call path.

A further body initialization path at 0x58e62..0x58e6c calls 0x5844c
when a state flag is nonzero. 0x5844c calls 0x6870e at 0x58502,
then 0x58340, 0x65ef0, 0x66bac and 0x69530.
No verified linkage yet from a particular stored-setting write or BLE
acknowledgment to dispatch of 0x1a. No refresh latency is known.
The internal event number is not a BLE command or an instruction
to send any undocumented command.

## Existing configuration summary, not R22 activation evidence

The separate caller 0x9288..0x9424 constructs a 40-byte body
initialized to zero at sp+0x38, with first byte 2.
0x9318 invokes 0x47c1c; 0x931c..0x9330 copies the three output
bytes to body offsets 33..35. 0x9418..0x941e submits event 0x3d
with this body to 0x347c0. Ghidra function read confirms that
0x347c0 invokes the known event writer 0x344e8 with final selector 0.
0x3460e..0x34616 chooses type 0x30 for event numbers other than 2.
The event envelope has a little-endian event number at inner+2,
payload length at inner+10 and body at inner+12. Thus the candidate
is type 0x30, event 0x003d, inner length 52, payload length 40,
payload version 2, triplet at inner offsets 45..47.
0x47c2c..0x47c36 copies the low 24 bits of the word returned
by 0x5b2c8 in big-endian order. 0x5b2e2..0x5b2fc creates
the pair (11,1) when flag +0xef8 is zero, or (12,0) when nonzero.
The third byte comes from 0x686d8: source flag offsets 8,15,9,10,
14,11,13 map to bits 0,1,2,3,5,6,7. Bit 4 is not written.
These are not the master or version-selector flags at offsets 0..6.
A matching summary cannot prove R22 enabled, let alone acquired.
The exact reference shape is not a production accept/reject gate.

## Real retained data: independently reassembled raw notifications

Read all bytes of four existing private JSONL logs through the
STRAP-PC bridge, reconstructing each protocol UUID separately.
Only actual chunk rows on FD4B0003/4/5 and frames with both CRC16
and CRC32 matching enter this census. No raw private data committed.

| Capture | Bytes | 0003 frames | 0004 frames | 0005 frames | Event 0x3d |
|---|---:|---:|---:|---:|---:|
|r22-activation-20261214-010317_20261214_012227.log|159501|22|0|208|0|
|post-firmware-research.log|92187|9|0|124|0|
|missing-r22_20261212_001347.log|60359|15|1|64|0|
|missing-r22_20261212_003550.log|53609|15|0|57|0|
|Total|365656|61|1|453|0|

515 complete CRC-valid frame occurrences, zero CRC errors, trailing
bytes or JSON parse errors in this replay. Repeated frames remain
occurrences, not distinct records. No event 0x3d, matching or
otherwise, on the inspected channels. This is not proof of absence
from all captures or from the installed firmware. Previously reported
installed firmware 50.44.1.0 is not equated with the static reference.

## Integration

Read-only aggregate census in whoop/reference_config_summary.py,
called from the existing CRC-validated archive audit. Separate
candidate counts, shape discrepancies and triplet discrepancies.
Bounded bit counters, no raw payload or device identifier stored.
Four isolated Python unittest methods passed, including all 512
pair/mask combinations (256 match, 256 differ), short and unexpected
shapes, unrelated frames and metadata limitations.
Verified local tested Git blob hashes:
e364c169cd02334a328b6dcd97e441cbcf252314
c0d11e21776e964f9ad6f2fe3310dc74bf30fe57.
A ZIP regression test additionally covers fragmented frames, mismatches,
decoded mirrors and bad CRC; full archive integration and repository CI
are pending. No band configuration, production decoder eligibility,
BLE or physiological algorithms modified. R19/R24/R25/R28 and R22 tag 8
remain unresolved. Physical R22 acquisition still requires fresh
CRC-validated records after normal durable history progress.
