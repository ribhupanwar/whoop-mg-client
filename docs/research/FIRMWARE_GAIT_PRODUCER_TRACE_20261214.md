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
