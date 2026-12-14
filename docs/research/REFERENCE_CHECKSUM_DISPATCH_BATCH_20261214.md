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
