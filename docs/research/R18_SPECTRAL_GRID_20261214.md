# R18 reference spectral grid and gait separation — 2026-12-14

## Reference transform correction

Pinned expanded 50.41.1.0 image SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All addresses are base-zero file offsets. No physical calibration,
runtime map, manufacturer authenticity or 50.44.1.0 equivalence is
established by this static analysis.

The 0x65404 wrapper checks 250 input positions and argument 0x400.
0x65406..0x6541c clears 0x2000 bytes (2048 float32 slots).
0x6543c..0x65452 copies the 250 values, multiplying by 8 and
the window coefficients. 0x65456 calls 0xa4bb4. This initializer calls
0xa52cc, whose 0xa52d6..0xa52de stores 0x400 to the complex length
at structure +0. 0xa4bc4..0xa4bc8 separately stores 0x800 at +0x10.
0xa4a50 invokes the complex transform and reconstructs the packed
real spectrum from paired complex values; 0x65476 calls 0xa40ec
with 0x400 complex magnitudes. Thus the earlier shorthand 1024 FFT
was the complex length, not the real input length. The real FFT
has 2048 points. The 250 physical/preprocessed input positions are
zero-padded, not 2048 measured positions.

0x619bc shifts the rolling 250-float window by 25 positions and
appends 25 new ones, updates a ten-position history statistic,
and marks its filled state when the update count exceeds nine.
0x5faf0 selects every fourth position of the 100-position input.
For nominal 100 Hz input this means 25 Hz FFT input, 10 seconds
of data per full analysis window, and one-second updates. These
time units are conditional on the reference nominal input rate,
not a measured acquisition-clock calibration.

Grid spacing = 25/2048 Hz = 0.01220703125 Hz.
Nominal cycles/minute per bin = 375/512 = 0.732421875.
The literal bytes 00 80 3b 3f occur independently at 0x621ec,
0x69b24, 0x69d28, 0x6b41c and 0x660c0. The exact equality
resolves the previous factor-of-two discrepancy.

## Pair agreement, harmonic handling and zero

Direct Thumb 0x69ab0..0x69b1e:
- input two positive unsigned bins, convert to float32;
- tolerance = clamp(first * float32(0x3d610001), 3, 6);
- compare abs(first-second) * 0.732421875 strictly below tolerance;
- if both nonzero and agreement passes, return their mean;
  otherwise return zero (literal 0x69b28).
This is ordered and not necessarily symmetric. 0x69c5c..0x69cf2
uses the same grid scale, divides candidate by base, rounds to an
integer harmonic order, requires order >=2 and compares the
harmonic-adjusted residual against a tolerance. The optional path
uses literal 4/3 at 0x69d30. No complete harmonic-selection
algorithm or sport-specific label is reconstructed.

0x6b0c4..0x6b11e uses a separate per-axis statistic at +0x410
with literal 0.02, admitting the corresponding selected bin at
+0x1c98 or replacing it with zero. At 0x6b21a..0x6b26a four
21-entry histories are shifted. 0x69ba4 computes positive-bin
fraction, zero-excluding median, and fraction within a reference
tolerance of that median. The caller checks both fractions against
0.6 (0x6b430) and compares recent values against a relative tolerance
before the state transition. This supports an unavailable/
unqualified candidate interpretation for some zeros, not a universal
no-motion, no-step, or invalid-sensor flag. The null-input zero path
and final round/clamp were independently verified earlier. The
stateful result can involve harmonic-adjusted/averaged bins; do
not treat it as the current dominant FFT peak or direct step count.

The new helper exposes nominal rounded grid coordinates for codes
1..254, no qualified coordinate for zero, and a lower rounded
coordinate only for saturated 255. Those are comparison coordinates,
not confidence intervals or actual observed frequencies.
No BPM, SPM, sport classification or scoring consumer is enabled.

## Retained-data check

Three complete log reads, 206155 bytes, marker 50.44.1.0, fd4b0005
raw notification chunks, independent CRC16/CRC32 validation.
Each log's exact R18 payloads were deduplicated; the two missing-R22
logs also have 29 distinct payloads across the pair. The third log
has 46 distinct payloads; a cross-cohort overlap is not assumed
absent, so sums describe per-cohort distinct observations.

| Capture | CRC-valid frames | R18 | Code zero | Interior |
| --- | ---: | ---: | ---: | ---: |
| missing-r22_20261212_001347.log | 64 | 15 | combined below | combined below |
| missing-r22_20261212_003550.log | 57 | 14 | combined below | combined below |
| Both missing-R22 logs | 121 | 29 | 19 | 10 |
| post-firmware-research.log | 124 | 46 | 46 | 0 |

No CRC errors, invalid JSON, trailing raw bytes, R21 or R28 in
these inspected routes. The initial four-log single-batch read
exceeded the connector call budget; the three logs above were
re-read successfully in smaller complete batches.

Joint raw gait results for the two missing-R22 logs:
- raw gait 0: 12 zero and 3 interior spectral codes;
- raw gait 1: 1 zero and 0 interior;
- raw gait 2: 6 zero and 7 interior.
The post-firmware log has 46 zero/gait-0 records, all with raw
cadence word 255. The separate reference hardware gait trace
associates class 2 with running, but these captured labels are not
independent ground truth. Six class-2 zero codes demonstrate why
a byte97==0 gate must not erase hardware gait evidence. Neither
same-frame co-occurrence nor cadence-word presence proves rate
agreement. No new real-world activity label or physical rate
is qualified.

The reference writer 0x4f35c..0x4f360 zero-extends the hardware
cadence byte into complete-frame +0x3b (inner 51..52) on its
identified path. The diagnostic now reads the full raw word,
including any wider values, rather than masking or assigning
units. R28 remains an unqualified wire serializer; do not use
the internal 184-byte result as its packet body.

## Implementation and local validation

Add an exact-rational comparison grid, ordered reference axis-pair
helper and bounded joint raw gait/cadence counts to the existing
CRC-validated ZIP relationship audit. Report the conditional
reference grid separately from recorded values. Four isolated
Python tests passed on the exact helper and test blobs:
78bce86f6bf9b2a9dbd08e7d1e7d2c39c07c89e8 and
74eeb796e33b87c14543c746191b5f7f8fecdbbe.
Coverage includes all 256 raw byte codes, same/zero-input pairs
across 1023 positive bins, ordered tolerance examples and 7680
synthetic raw-code/gait/word combinations. The first test run
exposed an incorrect asymmetric example in the test expectation;
the corrected 62/67 versus 67/62 example passed. No source formula
was changed to force the test to pass.

Add one archive integration regression; full repository and
native CI execution remain pending. No private payloads, firmware
binaries, metric algorithms, history data, BLE settings or
firmware security changes.
