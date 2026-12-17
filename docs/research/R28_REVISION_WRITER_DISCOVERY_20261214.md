# R28 / unresolved revision writer discovery — 2026-12-14

## Blocker and scope

STRAP-PC tunnel returned "Tunnel-client has not been seen for 300
seconds" on both IPA analysis reuse and a connection test. No new
Ghidra results, real firmware scan, live capture or R28 serializer
qualification in this pass. Prior reference is the expanded Maverick
50.41.1.0 image, size 1734960 bytes, SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
No assertion about installed 50.44.1.0 equivalence.

Existing evidence: R18 writer 0x4f294, R26 writer 0x4f79e and R22
writer 0x4f7e0 write revision to complete frame byte 9. The
generic Format-1 envelope writer is 0x4a4ec. The 184-byte spectral
result at 0x6b074 and motion-spectrum path 0x60314/0x628e0 are
internal structures, not qualified R28 packet bodies. Prior WHOOP
5.83.0 IPA queries of Spectrum Information Packet and SIP upload
strings found no indexed references. No inference of absence.

Additional public cross-check: LeonardSEO/wearable5.0 FINDINGS.md,
wwsqhf/Whoop docs/PROTOCOL.md, and Asherlc/dofek's
docs/whoop-ble-protocol.md document Gen5 framing and known
sensor layouts. The retrieved public material does not qualify
an R28 field map. Do not promote their unrelated revisions
to an R28 decoder.

## Implementation

Add tools/firmware_revision_writer_scan.py to search the pinned
expanded image for halfword-aligned candidate instruction encodings.
The scanner independently groups each of revisions 16,17,18,19,20,
21,22,24,25,26,28 by frame-relative and inner-relative store shape.
It recognizes nearby immediate definitions (MOVS, MOV.W imm8,
MOVW) and byte stores at +9/+1 or packed little-endian type/revision
halfword stores at +8/+0. Counts and bounded candidate offsets are
retained separately. The most recent recognized constant for the
same register within 64 bytes is required. Other clobbers,
branches, indirect pointers, table dispatch and literal-based
writers can evade or confuse the search.

Separately enumerate direct BL/B.W candidates to the known
frame envelope, R18/R22/R26 writers and the three spectral
processing entries. Positive-control candidate windows for
the three known revision writers provide a check that the
search sees the expected pattern on the actual image. A missed
control or truncated candidate group requires further investigation.
Even a hit is not a qualified executable instruction or producer.
The scanner never claims absence of R28.

Run locally from the repo root with the existing expanded image:

    python -m tools.firmware_revision_writer_scan --image PATH_TO_EXPANDED_IMAGE

Output is JSON on stdout, containing static candidate offsets and
small instruction encodings only. Inspect r28_frame, r28_inner and
the branch groups with direct Thumb and Ghidra xrefs; confirm
function boundaries, register flow, envelope length, checksum
path and actual storage/transmit caller before specifying offsets.
Physical CRC-validated emission remains necessary.

## Tests

Six isolated Python unittest methods passed on synthetic inputs:
immediate/store shapes; frame/inner and packed route/revision
separation; wrong register, recognized overwrite, distance and
short input negatives; two previously observed branch encodings;
synthetic positive-control placement; candidate truncation and
wrong-image rejection. The positive-control placements are
synthetic, not a real firmware scan. Exact tested blobs:
fbb85da0c3f5d35c3971d494088000ada2fe0c95 (source),
c864885354b086c2f1a9a09e630a498ae3bcb74c (tests).

This is a research tool, not a production decoder or change to
physiological algorithms. No firmware binary, raw capture,
configuration writes, installation operation or security change.
Full repository CI and actual pinned image execution pending.
