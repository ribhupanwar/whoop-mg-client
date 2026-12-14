# Pinned checksum-caller census and combined dispatch batch

2026-12-14. Expanded 50.41.1.0 image: 1734960 bytes,
SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Addresses are base-zero file offsets, not a proven runtime mapping.

## Alternate checksum callers

A fresh complete, non-truncated base-zero Ghidra reference query for
0x12694 returned seven calls: 0x30a2e, 0x33fb6, 0x345cc, 0x4a540,
0x4a5ac, 0x4fdac and 0x4ffe8. Direct Thumb independently verifies
all twelve known calls in the new census, including the five
additional reference-wrapper calls missing from that index.

The additional indexed candidates are not qualified R19/R24/R25/R28
serializers:

* 0x344e8 constructs an event-family format-1 frame, choosing inner
  type 0x36 for argument 5 equal to 2, else 0x32 for event number 2,
  else 0x30. Decompilation shows payload bounded to 52 bytes before
  padding, event number at frame+10, timestamp fields at +12/+16,
  aligned payload length at +18 and payload at +20. Direct Thumb at
  0x345ae..0x345cc confirms aligned payload plus 16 declared length,
  header checksum and trailing payload checksum. These are not
  0x2b/0x2f revision-family writers.
* 0x33ef0 clears a 64-byte non-wire storage header, writes magic
  bytes 05 43 6d 38 at 0x33f1a..0x33f28, copies two halfwords to
  header+0x14/+0x16, then checksums the first 60 bytes (0x33fb2..0x33fb6)
  and writes the CRC at +0x3c (0x33ffe).
* 0x309ec verifies either little-endian magic 0x386d4304 or
  0x386d4305 (literal bytes 04 43 6d 38 / 05 43 6d 38 at
  0x30aa4/0x30aa8). It requires the two unsigned lengths plus 64
  to be <=4096, matching CRC and successful checksum call
  (0x30a0e..0x30a4c). 0x34030 calls this validator before
  extracting header fields. 0x90e6c calls the header writer before
  a loop involving the storage transfer routine 0x8fafc. No
  physical flash dump or complete record-to-page linkage verified.
* 0x4a540/0x4a5ac are the previously documented generic envelope
  paths. Seven remaining verified call sites are the known R16,
  R17, R18, R20, R21, R22 and R26 wrappers.

The five missing indexed calls show why an empty reference result
cannot establish that the other packet producers are absent.

## Single local batch

From the root of the PR checkout:

    python -m tools.firmware_dispatch_batch --image "C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin" --limit 32

The file path was corroborated by the owner-shared Ghidra import log
firmware-rebased-20261213-182243-639179.log. The batch verifies the
exact SHA256 and size before invoking the existing revision and
dispatch scans, and performs a complete halfword-aligned BL/B.W
encoding census for the checksum helper. Twelve exact direct-call
positive controls are checked regardless of candidate retention cap.
Known paths are separated from unclassified candidates. Nonpriority
revision groups retain counts and truncation flags but omit candidate
rows; the four unresolved revisions, unknown metadata arguments and
dispatch groups retain bounded rows. Output is JSON; save it in the
configured diagnostics folder for bridge readback. No firmware binary,
raw capture, installation, BLE operation or production decoder change.

Five isolated Python unit tests passed on the exact twelve short
direct Thumb fragments at their original offsets and synthetic
forward/backward calls, tail branches, changed-control negatives,
candidate caps and wrong-image rejection. These tests exercise the
census and hash gate, not the full three-scanner batch on a real image.
Tested Git blobs:
942cbc33a7eb3be0e8cc6741dc9eaf2d3382a8cd (source)
eede35160398bd92ffa6cc2833389b3e99b0e159 (test).

STRAP-PC V1.4.1 is connected, but its exposed operations do not execute
this local Python batch (python_tests_enabled=false; fixed audit
workers are not arbitrary execution). Its local repository is on
another branch, so do not switch or overwrite that checkout.
No full-image batch output yet. R19/R24/R25/R28 serializers and R22
tag 8 remain unqualified; absence is not proven.


## Completed full-image census and direct candidate review

The owner-generated firmware-dispatch-full.log was retrieved in full
(23,203 bytes). It reports the pinned expanded 50.41.1.0 image SHA256
and 1,734,960-byte length above. All seven writer controls, seven
metadata call controls, seven wrapper-to-writer controls, and twelve
original checksum controls matched. Nineteen checksum branch candidates
were found in total, including seven not in the original control set.
No relevant candidate list was truncated. The static scan reports
runtime_mapping_verified=false, serializer_verified=false and
absence_proven=false; these flags are preserved.

Independent direct Thumb reads of the three retained unknown revision
store candidates establish the following dispositions:

| Candidate | Direct context | Disposition |
| --- | --- | --- |
| R28 0x6489c | 0x6487c d7f81c24 is LDR.W r2,[r7,#0x41c]; 0x6489a 0df25c70 is ADDW r0,sp,#0x75c | Reject: apparent MOVS at 0x6487e and STRB at 0x6489c are both second halfwords |
| R19 0x8fcc4 | MOVS r3,#0x13 at 0x8fcb6 is stored at sp+0; LDRB r3,[r5,#1] at 0x8fcc2 overwrites r3 | Reject the claimed constant-to-store flow, not the entire containing function |
| R24 0x9b5a2 | actual MOVS r0,#0x18 at 0x9b59c and STRB r0,[r2,#1]; adjacent byte zero receives 0x1a | Keep unresolved: no demonstrated sensor-envelope relationship |

No R25 store candidate and no additional unresolved-revision
metadata initializer argument candidate were retained in the scan.
This does not establish absence of those packet families.

### All seven additional checksum calls inspected

| Call offset | Direct instruction-level observation |
| --- | --- |
| 0x30378 | buffer copied from source+8 into local storage; checksum length reduced by four; source/consumer identity unresolved |
| 0x3062c | fixed 16-byte checksum at object+0x50, result at +0x60; halfword 0x002f stored at +0x50; full object identity unresolved |
| 0x34938 | frame length minus four bounded to 64; updates timestamp-like fields and writes CRC after payload |
| 0x34a02 | same bounded length and CRC comparison against trailing four bytes |
| 0x34b7a | inner type 0x32 set at 0x34b50; format-1-like header checksum then payload checksum |
| 0x4a474 | generic frame validator, checks header checksum and trailing payload checksum |
| 0x4c50a | fixed 36-byte object, type/revision halfword 0x0228 at object+0x0c, checksum over 20 bytes at +0x0c; result at +0x20; not a qualified R28 serializer |

The direct reads agree with the seven raw BL encodings in the report.
The firmware function-read tool was busy or returned not_found for these
queries; the present claims are bounded Thumb instruction observations,
not recovered full function bodies.

### Actual scheduler route linkage

Direct reads of the contiguous reference block 0x4c55e..0x4c780
establish the call-site conditions, immediate route argument in r1,
and wrapper targets. Offsets are relative to the same local r4 context;
they are not BLE command selectors or a live memory map.

| Revision | Route | Gate offset | BL site | Wrapper target |
| --- | --- | --- | --- | --- |
| R18 | 0x2f | +0x7a | 0x4c588 | 0x4fc48 |
| R20 | 0x2f | +0x7b | 0x4c5b6 | 0x4fd60 |
| R20 | 0x2b | +0x78 | 0x4c5e4 | 0x4fd60 |
| R21 | 0x2f | +0x7c | 0x4c612 | 0x4fe80 |
| R21 | 0x2b | +0x79 | 0x4c640 | 0x4fe80 |
| R22 | 0x2f | +0x7d | 0x4c66e | 0x4ffa0 |
| R26 | 0x2f | +0x7e and acquisition object +0x3b7 | 0x4c6a6 | 0x500cc |
| R16 | 0x2f | +0x7f | 0x4c6da | 0x501ec |
| R16 | 0x2b | +0x76 | 0x4c70e | 0x501ec |
| R17 | 0x2f | +0x80 | 0x4c73c | 0x50308 |
| R17 | 0x2b | +0x77 | 0x4c76a | 0x50308 |

All 11 direct wrapper-call candidates in the full report now have
instruction-level corroboration. These branches use the previously
verified seven writer targets. Historical and live R21 are distinct
scheduler paths into the same wrapper. The observed block increments
the sequence-like context word +0x30 at 0x4c774..0x4c778.
No direct R28 wrapper is established in this block; alternate dispatch,
other firmware components and indirect branches remain possible.
Do not reinterpret the genuine R18 spectral code as an R28 packet.

### Offline integration

The batch report now includes candidate_context_reviews without
changing the raw census counts or dropping candidate rows. It checks
exact context fragments for the R19/R28 rejected candidates and
the unresolved R24 candidate, and records the seven reviewed checksum
call contexts. A changed fragment or candidate origin is explicitly
unreviewed. The full image hash gate remains in run_batch. Two synthetic
regression methods cover retained raw totals, context/origin mismatch,
and no promotion to serializer/absence verification. Updated tests and
a fresh full-image run of the annotated report have not yet been
executed. The already retrieved prior report and current Thumb reads
are real reference-image evidence.

No production decoder, metric algorithm, band operation, firmware
security, raw storage or device configuration changed. Installed
50.44.1.0 equivalence is not claimed.


## R24 candidate context extension

Additional aligned Thumb reads of 0x9b520..0x9b6ae establish that
0x9b5a2 lies in a sample-processing/state-management path. At
0x9b588..0x9b58e the sample-like r7 value is compared with 0x7fff;
only equality enters the candidate structure update. The byte
at structure +5 selects whether 0x18 is written at +1. Both
branches write 0x1a at +0; the inspected branches subsequently
write 1 at +3 and replace the input sentinel with zero before
signed-to-float conversion at 0x9b5ac..0x9b5ba. Nearby paths
maintain counters and a 100-position halfword ring (indices
wrap after 99). PC-relative literal at 0x9b6d0 resolves to
static value 0x1110c030 for the structure referenced by the
candidate branch. This is a static pointer, not a proven live
address or an exact event type. The observed control flow is
consistent with sample sentinel/status handling; it does not
establish processed-step record serialization. Retain R24 as
unresolved rather than assign a body layout. Firmware xref
queries returned busy, and the attempted static RAM address
lookup was unsupported. No newly qualified R28 or R24 writer.

The independent retained R21 continuity replay in PR #640
establishes 89 consecutive full six-axis blocks after two
partial startup blocks on a capture marked WHOOP 5.0 / 50.44.1.0.
This is separate physical input evidence, not proof of the
reference 50.41.1.0 scheduler's complete runtime equivalence,
an R28 wire layout, or sport classification. No band connection,
configuration or production decoder change.
