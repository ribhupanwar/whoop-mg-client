# V18 cardiac-word diagnostic sideband, 2026-12-13

## Pinned reference evidence

Expanded 50.41.1.0 firmware SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All instruction addresses are file offsets (base-zero import), not
verified runtime addresses. Cross-version equivalence is unproven.

0x603fc calls 0x66910 on the first cardiac status word after the
0x636ec signal-processing call, before the word is copied into
result+0xa3c, output+4 and serialized at V18 inner[24..27].
0x66910 collects three blocks of 25 input values, differences
adjacent values and scales the result into three-byte signed-magnitude
representations. At 0x66a5c..0x66a70 the active output path sets
0x80000000 when its internal output index is zero. Instructions
0x66a72..0x66a8a alternate low and high nibbles of one buffered byte
and OR them into bits 24..27 of the status word. In mode 2, the
branch at 0x66a8c..0x66aaa also clears bits 16..23 and inserts a
separate byte from the buffer. The index increments and resets at
0x1cc (460) at 0x66aac..0x66ac8. The conditional byte branch has
a 900-position bound; do not infer a 900-frame wire stream.

Accordingly inner[27] low nibble has an established writer,
inner[26] has an optional overwritten byte, and inner[27] bit 7
can mark the beginning of this one diagnostic path. It is not a
universal start marker or proof of waveform availability, because
other writers and firmware versions can contribute these bits.
Inner[27] bit 4 (word bit 28) is independent of the nibble;
bits 5..6 retain the separate mirrored state. No sleep stage,
RR, pulse amplitude, or physiological unit is assigned. No
new stream assembler is enabled; sampled diagnostics cannot
establish sequence continuity.

## Actual capture comparison

Independently reassembled original FD4B0005 chunks (CRC16 and CRC32):
- post-firmware-research.log, complete, 50.44.1.0: 124 valid frames,
  46 unique V18; 0 marker bits set, 42 nonzero nibbles, 46 nonzero
  byte26, 0 bit12 set.
- STRAP-diagnostics-95D19041 archive capture-20261117-073348,
  eight 12000-byte windows at 0,400000,1000000,2000000,4000000,
  6000000,8000000,10000000: 144 valid frames, 109 unique V18;
  0 marker bits set, 102 nonzero nibbles, 92 nonzero byte26,
  0 bit12 set. Historical firmware not independently known.
- Both samples: zero CRC failures, skipped/trailing bytes and
  same-identity payload conflicts. These windows overlap earlier
  investigation samples, not an additional full-corpus count.
  The 155 aggregate nibble histogram is
  [11,20,12,17,6,14,8,7,8,6,7,8,9,8,5,9] for codes 0..15.

A nonzero nibble or byte26 without bit15 is commonplace. A marker
positive physical sequence has not been validated in these windows.
The observed branch does not prove all 50.44.1.0 values use this path.

## STRAP integration

Existing V18 persisted raw bytes gain separate accessors for
the nibble, bit12 and byte26. The optional CardiacSidebandEvidence
counts the nibble histogram, byte26 nonzero and independent bit12
by raw bit15 state in the existing sampled parsed-inner path.
Older diagnostic exports retain separate denominators. No change
to accepted frames, RR decoding, physiology, storage or BLE.

Linux Swift 6.2.1 compiled the isolated new counter type (exact
snippet Git blob b8ab74f69b732fd2564f6be6930fa206ff3f486c) and passed
a synthetic 155-observation aggregate regression, bit15/bit12
separation, invalid-layout exclusion, Codable and legacy denominator
checks in a standalone wrapper. The new native parsed-inner XCTest
is added but not yet run. This is not full native replay of raw frames.
No private raw data committed.

## Byte 97 follow-up

0x60314 copies 0xb8 bytes from 0x100abf18 to result+0xa48
(reference literal at 0x6054c). The result base from 0x58a18 is
0x1009a920; 0x58690 then copies the same 0xb8-byte region
(0x1009b368, literal at 0x58a3c) to output+0x25c. Therefore
the later output+0x300 read corresponds to source+0xa4
(0x100abfbc) on that path. 0x5a1a4..0x5a1ae loads this
unsigned word, clamps above 254 via 0x5fb24, then stores
output+0x448, serialized at inner[97]. Exact upstream writer
and physiological units remain unknown; no new meaning promoted.

The two frequency conversion routines 0x5fad0 and 0x5fae0
multiply and divide by the binary32 literal 0x42700000 (60.0)
respectively, corroborating candidate conversion without identifying
a native respiratory-rate field.
