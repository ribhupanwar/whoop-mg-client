# Native gait producer investigation — 2026-12-14

## Scope

Expanded reference Maverick 50.41.1.0, 1,734,960 bytes,
SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
File offsets below are distinct from the optional rebased static address
(file offset + 0x49000) and are not asserted to be runtime addresses.
No image modification, device configuration change, or installed 50.44.1.0
equivalence is claimed.

## Verified serialization and upstream context anchor

Direct Thumb reads establish the exact tuple source in the R18 writer:

| File offset | Instruction meaning |
| --- | --- |
| 0x4f342 | add.w r2,r7,#0x1000 |
| 0x4f354 | ldrh.w r1,[r2,#0xa12] (hardware-counter candidate) |
| 0x4f35c | ldrb.w r1,[r2,#0xa14] (cadence-like raw byte) |
| 0x4f36e | ldrb.w r6,[r2,#0xa15] |
| 0x4f372–0x4f378 | compare class with 2, branch if greater, otherwise store at frame +0x3f |
| 0x4f4fa–0x4f4fc | write 0xff for out-of-domain class |

The reference tag-6 body writer independently reads the same tuple:
0x68b4c adds 0x1000 to its saved input context; 0x68b54 reads +0xa12,
0x68b5a reads +0xa16, 0x68b62 reads +0xa15, 0x68b68 reads +0xa14.
It stores the class without the R18 range filter at body +4 (inner 17).
R18 frame +0x3f is inner 55. R22 tag 6 has not yet been physically acquired.

The previously completed rebased report identifies 0x58dd8 as the tag-6
writer's enclosing caller. Direct disassembly and the existing rebased
decompilation agree on the earlier caller path:

- 0x476d8: PC-relative load of a pointer-slot literal at 0x479bc.
- 0x479bc–0x479bf: exact little-endian bytes 3c 21 09 10
  (literal value 0x1009213c).
- 0x476da: load the context pointer from that slot.
- 0x476e4–0x476ee: reload the context and store another field at +0x1a40.
- 0x476fa: call file-offset 0x58dd8 with the context pointer and second
  buffer. Its R22 tag-6 path calls 0x68a74 at 0x5a3de.
- The saved decompilation of 0x58dd8 has a branch which copies 0x1a44
  bytes from the input context to a second buffer before further
  processing. The pointer identity can therefore change across the path.

This is a useful context anchor, not an identified class writer. The
base-zero Ghidra project cannot answer a structure-relative store query
by passing the RAM slot to an ordinary executable xref API. A whole-file
candidate census is required, including packed halfword/word stores,
register-offset paths and aliases. The current bridge has read-only
bounded disassembly but no arbitrary local command execution.

## Targeted tool

tools/firmware_gait_writer_scan.py checks image length and the pinned
SHA-256 before scanning. It enumerates halfword-aligned Thumb-2
immediate-12 loads/stores intersecting the tuple +0xa12..+0xa16,
including stores overlapping the class byte +0xa15; nearby exact
ADD.W #0x1000 alias hints; MOVW/ADDW offset candidates; and PC-relative
literal loads of the identified pointer-slot value. It reports
bounded candidates, uncapped counts, truncation, file offsets,
encodings and provenance. Candidate matches may be data, unrelated
structures, or overlapping instructions. The scanner does not cover
every possible compiler encoding or prove control flow, alias lifetime,
or reaching definitions. Validate each candidate in its function and
trace the value's reaching definition. No raw firmware is committed.

Five isolated synthetic Python tests passed with source and test blob
SHA-1 matching the repository files:
5f978525e008598750145b1ebf98b3eacafe27fe and
b7ae55615e5e4c2638f61d44964763fafb2e8f4e.
Whole-image execution on the owner PC and full PR CI are pending.

## Classification boundary

NOOP's public protocol documents coarse still/walk/run gait and an
unqualified cadence-like byte. Its independent app-level heuristic
classifies coarse sports, not the manufacturer's exact classifier.
Neither the R18 serializer nor the R22 tag-6 raw copy proves that the
underlying firmware generates cycling/elliptical/strength sport IDs.
The actual upstream producer, sensor origin and decision thresholds
remain open; do not promote any new class or SPM interpretation.

No production physiological algorithms or history persistence changed.


## Follow-up: context copy versus actual gait production

The subsequent bounded Thumb inspection resolves one earlier caller:
0x1ea0 checks a mode byte against 4 and tail-branches to 0x7782c
only in that mode. 0x7782c copies 0x1bc bytes from a referenced buffer
through helper 0x400, returning zero on its non-null path. The caller
at 0x476dc passes context+0x1c as the destination. This specific copy
ends at context+0x1d8 (exclusive), well before +0x1a15, so it is not
the direct producer of that class byte.

The alternative-context branch at 0x71490 selects a table row after
state checks and calls 0x70f84. The latter saves the context+0x1c
region, calls a candidate memory-fill helper 0xa59b8 with arguments
(context, 0, 0x1a44), and rewrites fields. This warrants distinguishing
normal sensor acquisition from transformed/reconstructed contexts.
The complete downstream class-byte value flow is not yet resolved.
Do not interpret these mode checks as walking/running decision thresholds.

Five synthetic tests were independently executed on the exact GitHub
blob contents in a local Python environment; all passed. Neither the
whole reference image candidate scan nor the full CI has run in that
environment. The firmware function-read bridge returned busy for
0x71490, 0x714d4 and 0x713a8; the bounded disassembly calls succeeded.
The PC source-image path was independently confirmed in the saved
rebased import log as C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin.
No physical band interaction is required for the read-only candidate scan.


## Physical PC scan and hardware-source resolution

The owner ran the pinned-image scanner and the read-only bridge retrieved
firmware-gait-writers.log (7,447 bytes, image SHA-256 above). The report
contains 0 direct class-overlap store candidates, 1 neighboring tuple-store
candidate, 11 tuple loads, 2 pointer literals and 2 pointer loads, with no
reported truncation. The lone raw store encoding at 0x5a29c overlaps the
second halfword of the BL instruction starting at 0x5a29a. It is not an
instruction-level writer. The lack of direct +0xa15 writes was explained
by the alternate substructure base below, not by absence of a producer.

Direct Thumb evidence resolves the normal hardware tuple acquisition:

| File offset | Verified operation |
| --- | --- |
| 0x4c05c–0x4c066 | load acquisition context, add 0x1540 and 0x14, call 0x4ec24 |
| 0x4ec3c | call 0x1bf3c with a local destination |
| 0x1bf3c | branch to 0x1c59c |
| 0x1c5b4/0x1c5be/0x1c60c | repeated step-count reads via 0x79b0c |
| 0x1c5e0 | call cadence read 0x79b44 |
| 0x1c5ea | call activity read 0x79b4c |
| 0x1c5f4/0x1c5fa/0x1c600 | pack count at +0, cadence at +2, class at +3 |
| 0x4ec48/0x4ec4e | copy the packed 32-bit word into substructure +0x4be = context +0x1a12 |
| 0x79b16/0x79b2a | select indirect registers 0x9d and 0x9c; assemble 16-bit count |
| 0x79b46 | select indirect register 0x9f |
| 0x79b4e | select indirect register 0xa0 |
| 0x1c1ee–0x1c212 | write 16-bit indirect address via register 0x7c, then read one byte from 0x7e |
| 0x47482–0x47486 | store incoming message's +4 pointer into the acquisition context slot |

The full packed copy places the activity byte at 0x1554 + 0x4be + 3 =
0x1a15. This is the same offset read by the R18 and R22 tag-6 serializers.
The branch checks and repeated count reads are acquisition/coherency
logic, not sport classification thresholds.

## Manufacturer register corroboration

TDK InvenSense AN-000478, sections 4.1, 4.2.4 (p. 23), and 4.3.1
(https://invensense.tdk.com/wp-content/uploads/2024/07/AN-000478_ICM-45605-ICM-45686-User-Guide.pdf)
describes ICM-45605/ICM-45686 on-chip APEX algorithms in the embedded eDMP ROM:
0x9c/0x9d = second hardware step-count buffer, 0x9f = cadence register,
0xa0 = POWER_ACTIVITY_CLASS. The documented vocabulary is 0 unknown,
1 walking, 2 running, remaining codes reserved. Correct the earlier
interpretation of 0 as definitely still. The reference firmware's
WHO_AM_I read at 0x1c27c selects 0x72; 0x1c2ac/0x1c2b0 accepts IDs 0xe9
and 0xee. The exact SKU on the installed device is not established.

These independent register-address and vocabulary matches establish the
reference normal hardware gait acquisition route. They do NOT recover the
internal proprietary eDMP ROM implementation or prove all alternate context
paths, current 50.44.1.0 behavior, cycling/elliptical classification, or
daily step-total accuracy. General workout/sport recognition is a separate
pipeline.

The manufacturer Arduino driver at pinned commit
9abfe2e112f0d219c293e8960e76ece882bbaebf,
https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/ICM45686.cpp
uses step_cadence = 200 / raw for a nonzero raw cadence, i.e. the reciprocal
period conversion at 50 Hz. AN-000478's prose describes four times the
number of samples between steps; its printed rate expression is
dimensionally a duration. Do not directly label raw codes as SPM. The
active WHOOP pedometer ODR, timing/state validity and matched real cadence
remain unverified, so no rate conversion is promoted.

## Native integration

Tag-6 firmware-reference diagnostics now expose raw hardware step count,
class byte and zero-extended cadence register, explicitly label unknown,
walk, run and reserved, and preserve mismatching high-byte words rather
than masking them. The native Health diagnostic line no longer displays
the legacy raw cadence field as SPM. The existing freshness/quality gate
and historical record remain unchanged. One new native regression method
covers all four label categories, reserved byte retention, and malformed
zero extension. This is not a new measurement or workout algorithm.
Full native CI pending. The legacy cadence property and other possible
SPM consumers require a dedicated audited migration after ODR validation.
