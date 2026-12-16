# Reference spectral harmonic and history gates — 2026-12-14

Pinned expanded 50.41.1.0 image SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Fresh inventory saved_image_matches=true, 1734960 bytes. All addresses
are base-zero file offsets, not a proven runtime memory mapping.

## Harmonic comparison

Direct Thumb read of 0x69c5c..0x69d32 establishes:
- Nonzero unsigned input bins scaled by float32 375/512
  (0x69d28 literal bytes 00 80 3b 3f).
- Tolerance is max(2*scale, (base_scaled+scale)*(1+relative)-base_scaled);
  first additions are rounded to float32, then VFNMS at 0x69caa performs
  the fused product minus accumulator. The minimum literal at 0x69d2c
  is 1.46484375. The relative inputs 0.05 and 0.1 are present at
  0x6b438 and 0x69e48 respectively, loaded by the inspected callers.
- Positive ratio rounded to nearest with ties away from zero by
  0xabdc8..0xabe0e. Integer order must exceed 1. Residual
  abs(base_scaled-candidate_scaled/order) must be <= tolerance.
- Optional nonzero r2 enables a separate residual comparison using
  float32 4/3 (literal ab aa aa 3f at 0x69d30); a match overrides the
  output order even if the integer path matched. Caller flags at
  0x69dde/0x69df0 and 0x6b35e/0x6b370 are zero. Do not assume this
  optional branch is always enabled in the full selector.
- VFNMS semantics cross-checked against Arm Compiler armasm User Guide,
  "VFMA, VFMS, VFNMA, VFNMS":
  https://support.arm.com/documentation/dui0379/e/vfp-instructions/vfma--vfms--vfnma--vfnms

## History qualification

0x6b21a..0x6b26a shifts four 21-position histories by one and prepends
the new values. 0x6b27a calls 0x69ba4 on the fourth history at +0xfc.
0x69ba4..0x69c5a reports positive fraction, nonzero median and fraction
strictly within median*0.2. The 0x69c58 literal is cd cc 4c 3e.
The helper at 0x5fc0c excludes zeros and averages the central pair for
even nonzero counts (0x5fcc0..0x5fcc8). The inspected domain is finite
nonnegative internal spectral coordinates.
0x6b28a..0x6b2fc requires both fractions strictly greater than float32
0.6 (literal 9a 99 19 3f at 0x6b430) and the two newest values strictly
within the median*0.2 band (literal cd cc 4c 3e at 0x6b434).
For this 21-position branch, 12/21 is insufficient and 13/21 is the
minimum positive and near-median count. This is a branch of the
selector, not the final output eligibility rule.

## Implementation

Read-only offline reference_spectral_harmonics.py exposes accepted
harmonic order (not the firmware's failure output slot), history counts,
median, float32 fractions and this particular history gate. Inputs are
bounded to nominal FFT coordinates and observed relative constants.
No claim of FPSCR exceptional-state equivalence, measured frequency,
heart rate, cadence, sport recognition or full R18 byte-97 parity.
No production scoring or BLE changes.

Six isolated Python unittest methods passed on synthetic vectors,
including 511 exact double harmonics, 341 triple harmonics, identity
and zero rejection, 4/3 override, tolerance differences, 12/21 vs
13/21, strict 20 percent boundary and the two newest samples.
Exact locally tested Git blob hashes:
328b2cbe0b2d094d3f2516ebe2877793a8fd0d6d
3ae63d077a6c043ea60ad6a0c8b6d0a4d9854714

## R28 and alternate packet producers

The bridge is connected, but its fixed read-only tools do not execute
the complete image-dispatch scanner. No dispatch scan result log is
present in the inspected diagnostics listing. Reinspection of 0x4a4ec
and its two indexed callers confirms known format-1 metadata/response
framing; the alternate 0x4a558 call from 0x4a5c4 is the already
documented format-2 path. Neither is qualified as an R28 serializer.
R19/R24/R25/R28 actual writers and R22 tag 8 remain unresolved.
Do not mistake the R18 spectral harmonic calculation for an R28
wire layout. Full-image run and matching real wire captures required.
