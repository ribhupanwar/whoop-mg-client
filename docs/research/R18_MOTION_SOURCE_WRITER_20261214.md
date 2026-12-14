# R18 byte 97 — three-axis source writer resolved (2026-12-14)

## Evidence scope

Expanded reference firmware 50.41.1.0 SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All instruction addresses are base-zero file offsets. Reference
static pointers are not a live runtime memory map. The installed
50.44.1.0 hardware, firmware authenticity and physical calibration
remain independently unqualified.

The existing read-only rebased report
firmware-rebased-result-v2-20261213-183713-695212.log identifies the
three-axis copy loop in function 0xa1dd8 (file offset 0x58dd8).
Fresh bounded Thumb reads independently close the source/destination
chain and verify the exact conversion constant.

## Exact writer

| File offset | Verified operation |
| --- | --- |
| 0x591e6..0x5920c | Read input+0x1555 byte count, form three raw source bases +0x155a, +0x1622, +0x16ea |
| 0x591f2 | Load destination base from literal 0x5944c (bytes a0 c2 09 10 = 0x1009c2a0) |
| 0x591f6 | Load float32 literal at 0x5941c (bytes 00 00 80 39 = 1/4096) |
| 0x5921e..0x5923a | Load signed int16 samples from the three sources at index r7 and convert to float32 |
| 0x5923e | Store first scaled axis and advance destination pointer by four bytes |
| 0x5924a | Store second scaled axis at advanced pointer +0x18c, i.e. first-axis position +400 bytes |
| 0x59266 | Store third scaled axis at advanced pointer +0x31c, i.e. +800 bytes |
| 0x5924e..0x5926e | Square second axis, fused multiply-add first and third axes, call 0xac148 |
| 0xac148 / 0xacec0 | Wrapper delegates nonnegative square root to VSQRT.F32 |
| 0x59272..0x59278 | Store fourth stream at advanced pointer +0x4ac, i.e. +1200 bytes |
| 0x59294..0x592a0 | For declared count 1..100, increment source index only while below count-1; iterate 100 destinations |

The three input spans in the prior spectral and fit classifier traces
are therefore exactly the three scaled signed motion axes, and the
fourth span is Euclidean vector magnitude:

| Context offset | Static literal-derived address | Source |
| --- | --- | --- |
| +0xe18 | 0x1009c2a0 | input+0x155a, signed axis 0 |
| +0xfa8 | 0x1009c430 | input+0x1622, signed axis 1 |
| +0x1138 | 0x1009c5c0 | input+0x16ea, signed axis 2 |
| +0x12c8 | 0x1009c750 | sqrt(axis0² + axis1² + axis2²) |

This resolves the reference motion-stream source, not the exact
physical axis orientation on a wrist. The numeric factor is the
same as STRAP's existing R21 acceleration scale convention
(4096 counts/g). A firmware literal is not independent SI calibration.

The source arrays are independently read by the reference R22 tag-6
writer 0x68a74: 0x68aea, 0x68af2, 0x68afc read the same raw three
axis arrays; 0x68b3c advances by 8 bytes (four int16 positions)
and the loop writes 25 values per axis. Tag 6 therefore offers a
future direct raw comparison against a complete R21 block using
declared sample offsets 20,220,420. Existing R21 wire evidence
establishes that layout; the direct R21 firmware serializer and
a same-acquisition physical R22 pair have not yet been qualified.

## Distinguish measurement from internal signal processing

For a nonzero short count (1..99), the reference writer holds the
last source sample until its 100-position processing window is full.
The zero-count path is not established as safe/valid: do not project
it. The existing production R21 decoder correctly reads only declared
positions, so its behavior remains unchanged. The research projection
is a model of the reference input preparation only. Do not persist
held positions, use them as genuine measurements or infer cadence from
a partial block. No bit-identical magnitude/FMA model is claimed.

The exact same three arrays feed both previously verified spectral
source and strap-fit paths, closing the missing acquisition linkage.
Byte 97 is now a reference motion-spectrum-derived code; the final
physical unit, harmonic selection policy and meaning of zero remain
unqualified. This does not prove the higher-level workout sport
classifier or R28 packet serializer.

## Independent retained-data validation

Re-read the first 96000 bytes of firmware-imu-research.log (573199
total bytes, marker 50.44.1.0). Independent CRC16/CRC32 validation
of fd4b0005 raw notifications yields 15 complete live R21 frames
and 15 distinct inner payloads. No CRC errors, invalid JSON or
trailing raw bytes in the inspected complete lines. Counts: 13
100/100, one 100/0 and one 99/99. Acceleration contains 1499
declared vector positions across the 15 blocks, no block with an
accel int16 rail. The short block would have one reference-only
held position, not a recovered measurement. No R18 or R28
observed in this prefix, so no physical byte-97 correlation.
The attempt to read the entire file in one connector batch exceeded
the tool-call limit; this report is deliberately prefix-scoped.

## Integration and validation

Add whoop/reference_motion_source.py as a read-only raw comparison
helper, with a separate reference processing projection, exact
full-block tag-6 raw projection and bounded per-route census.
The existing CRC-validated ZIP audit counts full, short, zero and
malformed acceleration declarations without changing decode acceptance.
The four new standalone Python tests ran successfully locally,
covering all 100 nonzero count values, signed rails, malformed
counts/routes/lengths and independent live/history counters.
Tested git blob SHA-1:
39f4ebc588e7e54bd92d402dfcab377c7f583328 (helper)
6b8e029c4b9ec6c14a00bbd56229820a3f31ee47 (tests).
A new synthetic ZIP CRC/mirror integration test is included but
has not been executed locally. Full native CI remains required.
No private raw captures, firmware binaries, production scoring,
BLE commands, archive storage or firmware security gates changed.


## Follow-up direct R21 writer verification

The previously missing direct R21 serializer is now traced at file
0x4f694. Its fixed 200-byte array copies read input+0x155a/+0x1622/+0x16ea,
identical to the spectral input writer and verified R22 tag-6 source.
The full retained IMU log has now been replayed with 91 valid live
R21 occurrences. See [R21 direct writer and complete capture](R21_DIRECT_WRITER_AND_FULL_CAPTURE_20261214.md)
for exact offsets, rate-flag distinction, independent count evidence
and native integration. Same-acquisition physical R22 remains pending.
