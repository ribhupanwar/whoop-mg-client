# R21 direct writer and complete retained motion capture

2026-12-14. Reference expanded Maverick 50.41.1.0 image SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All instruction addresses are base-zero file offsets. Reference
source offsets describe the same acquisition structure, not a
live runtime map or calibrated physical axis orientation.

## Direct serializer linkage

R21 serializer 0x4f694, frame base r4, acquisition structure r6.
The earlier acceleration processing trace and R22 tag-6 writer
used the following same input arrays. Direct R21 Thumb evidence
now closes their static acquisition-source linkage.

| R21 inner offset | Source/constant | Writer evidence |
|---|---|---|
| 13 | 4 | 0x4f6ea |
| 14..15 | 100, LE u16 | 0x4f6ee..0x4f6f2 |
| 16..17 | zero-extended byte at input+0x1555 | 0x4f6f4..0x4f6f8 |
| 18 | 3 | 0x4f6fa..0x4f6fc |
| 19 | input+0x1559 byte | 0x4f6fe..0x4f702 |
| 20..219 | input+0x155a, 200 bytes | 0x4f704..0x4f710 |
| 220..419 | input+0x1622, 200 bytes | 0x4f714..0x4f720 |
| 420..619 | input+0x16ea, 200 bytes | 0x4f724..0x4f730 |
| 620..621 | 100, LE u16 | 0x4f734..0x4f738 |
| 622..623 | zero-extended byte at input+0x1556 | 0x4f73c..0x4f740 |
| 624 | 5 | 0x4f744..0x4f746 |
| 625 | input+0x17b3 byte | 0x4f74a..0x4f74e |
| 626..631 | six explicit zero bytes | 0x4f756..0x4f76a |
| 632..831 | input+0x17b4, 200 bytes | 0x4f752/0x4f76e..0x4f776 |
| 832..1031 | input+0x187c, 200 bytes | 0x4f77a..0x4f786 |
| 1032..1231 | input+0x1944, 200 bytes | 0x4f78a..0x4f79a |

The two raw count bytes are independent; all six arrays are copied
at fixed capacity, regardless of declared count. A nonzero unused
tail is not a declared sample, corruption, or a new rejection
condition. Six zero bias bytes are explicit writer output in the
reference image, not independent proof of zero physical bias.

Fresh direct Thumb at 0x68ad0/0x68ad8 forms the R22 tag-6 raw
source base input+0x155a. 0x68aea, 0x68af2, 0x68afc load signed
halfwords at offsets 0, 200, 400. 0x68b38 compares loop count
with 25, and 0x68b3c advances source pointer by eight bytes.
The earlier R18 spectral processor at 0x591e6..0x592a0 uses
the same raw axes and independent internal 1/4096 float scale.
A same-acquisition physical R22 specimen remains unavailable.

## Shared rate flag is not the IMU acquisition rate

0x4f6cc calls shared header helper 0x4f26a and 0x4f6d0 stores
its return at inner[2]. The helper zero-initializes a local
word, calls 0x0276c, compares the word to 25, and returns
0x80 only on equality. 0x0276c checks a hardware/configuration
state byte for 4, then loads a configuration selector and
tail-branches to 0x77210. The latter maps 0 to 50 and 1 to
25, and returns 4 without writing the result for other values.
This corroborates the previously documented optical AFE rate
flag. A clear bit can also arise from an unavailable lookup;
it is not an independent measured 50 Hz acquisition proof.
The R21 writer separately emits 100 in both IMU rate fields.
No change to production scales, timing or metadata interpretation.

## Full retained capture replay

Read all 573199 bytes of firmware-imu-research.log, previously
only the first 96000 bytes were inspected. Session marker
50.44.1.0. Use three ownership ranges [0,192000),
[192000,384000), [384000,573199), with 16000-byte overlaps
to avoid split JSONL rows or wire frames. Assign a frame once
by the byte offset of the JSONL row carrying its first byte.
Boundary check: the first frame after each ownership range
starts at byte 197612 and 389258 respectively, matching
the next range's first owned frame. Each overlap contains
complete preceding frames, and the next range contains the
last owned start of the previous range. Verify CRC16 and
CRC32 independently from fd4b0005 notification bytes; ignore
logger frame mirrors. No leading skipped wire bytes, checksum
failures, invalid complete JSONL rows, or trailing wire bytes
in any of the three reassembled windows.

| Owned log range | CRC-valid live R21 occurrences | Accel/gyro counts |
|---|---:|---|
| 0..191999 | 31 | 29 full/full, 1 99/99, 1 100/0 |
| 192000..383999 | 31 | 31 full/full |
| 384000..573198 | 29 | 29 full/full |
| Total | 91 | 89 full/full, 1 99/99, 1 100/0 |

All 91 match fixed writer metadata: peripheral 4, accel and
gyro rate fields 100, range fields 3 and 5, flags 0 and 2,
header 0x80, six bias bytes zero. Declared accel positions
9099 and gyro positions 8999 (each position has 3 axis
components). The one short accel array set and two short/empty
gyro array sets have zero unused capacity in these observations.
No R18 or R28 in this inspected characteristic. Frame counts
are occurrences across nonoverlapping owned ranges, not a
claim of global distinctness or missing-frame recovery.
Session marker and nominal rate fields do not independently
calibrate actual sample clock, signed gyro bias or range scales.

## Native integration

Add V21ReferenceWriterEvidence to the existing RawPipelineDiagnostics
parsed-inner ingestion path. Fixed, route-separated counters for
receipt, writer-reported JSONL admission, exact/different lengths,
fixed metadata, rate-flag co-occurrence, nonzero bias words,
independent raw counts and unused capacity. No new raw waveform
copy, no storage writes, and no decoder acceptance or scoring
changes. Optional section allows legacy exports to decode.
The helper is available via the existing native JSON diagnostics.
No new UI control, BLE operations, or firmware modifications.

Four isolated Swift 6.2.1 XCTest methods (Swift 5 language mode)
passed, including all 101 complementary count pairs, malformed
counts, route/revision negatives, unused nonzero capacity and
Codable round trip. Source blob
117fccc08428fa929f11eb82e8d1332baf86de94;
native test blob eda39723088a087b509830f77f5c601d28b77764
(local test module import Evidence instead of Strap, otherwise
identical; local blob 34dfa9096fd31ea58f4f596b5b28d85ad6c44ebe).
Native integration test added; full iOS build, JSON export on
device and repository CI not run in isolated harness.

## Remaining dispatch investigation

Complete base-zero xref queries to wrapper entries 0x4fc48,
0x4ffa0 and 0x501ec returned no references; the known adjacent
serializer calls show the index is incomplete. The rebased
addresses queried against the base-zero import are unrelated
address-space references, not rebased wrapper evidence. The
available bridge cannot execute the full-image scanner. No
indirect dispatch table or new R28/R19/R24/R25 serializer
qualified this pass. Do not claim their absence or use this
R21 mapping as a guessed R28 layout.
