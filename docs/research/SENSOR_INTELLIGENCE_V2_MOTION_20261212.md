# Sensor Intelligence V2: physical V21 metadata and R11 parser follow-up

Date: 2026-12-12. Extend the existing #572 motion branch; do not replace
the validated capture recovery or introduce new scored physiological models.

## Independently checked retained hardware evidence

Read the first 114,688 bytes of the explicitly shared firmware-imu-research.log
from the owner-supplied WG50_r45 device on firmware 50.44.1.0. Reassembled
raw notifications by characteristic; required CRC16 and CRC32 before reading
the inner record. Excluded frame mirrors and the unfinished text edge.

- 26 complete protocol frames, zero CRC/reassembly failures, zero residual bytes.
- 18 distinct Type43/R21 1232-byte inner records.
- Accelerometer/gyro counts: one 100/0 startup block, one 99/99 block,
  sixteen 100/100 blocks.
- Raw metadata: peripheral 4; accel ODR word inner 14–15 = 100;
  accel range code inner 18 = 3; accel flags inner 19 = 0;
  gyro ODR word inner 620–621 = 100; gyro range code inner 624 = 5;
  gyro flags inner 625 = 2. Constant over these 18 records.
- All 17 adjacent record transitions have +1 record index, +1 epoch second
  and equal subsecond, metadata and bias words.
- 1,799 acceleration vectors, no signed-16 rail; 1,699 gyro vectors,
  four vectors containing at least one signed-16 rail.
- Raw gyro bias words at inner 626/628/630 all zero in this slice. This
  does not prove their semantics, nor that the physical gyro has no bias.
- Eight complete acceleration blocks with centered vector RMS <= 0.025 g:
  mean-vector gravity magnitude 1.0026–1.0050 g (median 1.0031 g) using
  the existing 1/4096 scale. This supports that scale for this configuration,
  not a universal firmware enum table or a reference-calibrated accelerometer.
- Seven of those quiet blocks had complete rail-free gyro samples; mean
  angular-velocity vector magnitude 0.3806–1.6675 deg/s under the existing
  provisional scale. No controlled rotation reference, so do not infer
  absolute gyro scale from these data.

This is a bounded subset of the retained capture, not the full-corpus census.
The larger retained capture verification is already documented in #572.

## Fresh static IPA analysis

Owner-supplied decrypted WHOOP 5.83.0, build 805928, ARM64. Reused the
read-only hash-verified Ghidra project. V21 field metadata 0x10ace6998
has data xrefs at 0x10a978d50 and to 0x10a25442e; no new range-enum
mapping established.

R11 helper at 0x101853278 takes a bounded 425-byte slice and calls
0x101947ec8. The latter calls typed field-reader dispatch functions and
0x1019252f0 for 50 elements at relative offsets 25 and 225. Fresh
decompilation of 0x1019252f0 establishes four-byte reads and four-byte
array elements, including rejection of short reads. This corroborates the
existing offline R11 parser body layout, not wire routing, signed physical
units, active sample count or optical wavelength. 0x10192ede4 and
0x101945ee8 are still not resolved as functions by the available lookup.
Do not create a second R11 decoder or label an absent revision decoded.

## Implemented consumer correctness fixes

- Swift and Python require actual revision selector 21 as well as the
  verified Type43/47 route, exact length and valid independent sample
  counts. An equal-size unknown record cannot silently become IMU.
- Preserve raw gyro-only and partial blocks. Expose centered acceleration
  as unavailable for zero or one acceleration samples or invalid RMS.
  Historical conflict-marked motion also remains unavailable.
- Keep gyro qualification independent of acceleration availability; no
  discarded raw packets and no change to the signed-rail guard.
- Use qualified motion in sleep/night/activity/daily/live feature queries,
  oxygen/respiratory evidence and sleep-inactivity summaries. Missing
  acceleration no longer supplies a false motion-free vote.
- Diagnostic acceleration text distinguishes unavailable from measured
  zero. No layout redesign, no motion threshold change, no new step
  formula, sleep stage, recovery or strain score algorithm.
- Regression fixtures exercise same-size wrong revision, independent
  sensor availability, single-sample acceleration, and actual zero motion.

## Validation boundary

The retained slice supports current acceleration scaling only. CI and
native tests must pass at the exact updated head. The overlapping #573
optical branch and #572 must be reconciled together before promotion to
main, particularly the provider, health monitor and history database.
Do not assume one branch's cached summaries qualify the other branch.
No live BLE or firmware command has been issued. Current PC bridge has
live capture disabled, so physical acquisitions of missing layouts need
a separately enabled authorized notification-only capture or owner-run
controlled experiment. Preserve the daily working band.

## Chip register codes are not record enums

Current NOOP sensor documentation identifies the ICM-45686 for the
reference R21 and dedicated IMU path:
https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md

TDK's product page confirms selectable accelerometer/gyro ranges:
https://www.invensense.tdk.com/en-us/products/6-axis/icm-45686
The ICM45686 driver interface documents hardware register enumeration:
https://bridle.tiac-systems.net/doc/latest/zephyr/doxygen/html/group__icm45686__interface.html

The accelerometer register selector 3 corresponds to +/-4 g (8192
counts/g), whereas observed STRAP R21 range code 3 yields stationary
gravity 1.0026..1.0050 g under 4096 counts/g. Directly applying the
chip selector table would instead give approximately 0.5013..0.5025 g.
The prior gravity evidence therefore contradicts treating the recorded
range byte as the unchanged hardware register selector, assuming the
retained samples are stationary and on the expected scale. This does
not establish the full firmware enum mapping or prove the exact chip
identity on every MG board. The gyro register selector 5 corresponds
to +/-125 deg/s, not the provisional +/-2000 deg/s interpretation.
Do not automatically replace the gyro scale with the register value;
a reference rotation remains necessary.

## Exact Python metadata parity

The existing Swift decoder preserves the two full prefixes; Python
previously returned the scaled axes without exposing them. Python now
provides optional V21RawMetadata, constructed from the exact 7-byte
accelerometer and 12-byte gyro prefixes, with raw peripheral, declared
counts, rate fields, range codes, flags and signed bias words. Existing
synthetic constructors without metadata remain compatible. No bias
subtraction or rate/range-based physical rescaling has been introduced.
Constructed regression checks use nonzero reserved flags and signed
bias extrema; sanitized real firmware-50.43.1.0 fixtures independently
assert retained prefix equality and declared sample counts.

R22 public-reference follow-up: v9/sub0 already exposes the numeric
channel identifier, packed metadata groups, raw delta words, retained
channel status and first ambiguous reconstruction index. Public
documentation still does not qualify v8. The prior all-pass #575
acquisition experiment has no new physical R22 output. Do not create
a guessed v8 layout or enable feature settings as a consequence of this
paper comparison.

No fresh live capture or fresh executable decompilation in this
follow-up. The comparison uses previously verified raw gravity evidence,
the retained metadata descriptor and public hardware documentation.

## Integrated follow-up: R21 cadence acquisition identity

The exact decoded raw accelerometer prefix now contributes to the existing
research-only cadence window, rather than inferring 100 Hz from an array's
length alone. Require declared 100 Hz rate, 100 samples, valid Q15 subsecond,
three complete rail-free axes and an unchanged 7-byte accelerometer prefix.
Peripheral, range or flag changes restart the six-second window. Missing
metadata, partial or clipped blocks cannot supply a cadence candidate.
Gyro configuration changes do not interrupt accelerometer-only cadence.
No absolute motion scale, workout step algorithm or physiological score
formula is changed. Raw decoded data remains available even when the research
window is unqualified.

Swift now exposes the raw declared accelerometer and gyro counts, and the
number of declared accelerometer vectors containing either signed Int16 rail.
Python counts the same raw vectors before rounding scaled data. Absent
acceleration is unavailable, not zero clipping; unused capacity is excluded.

Focused local verification: the exact edited pure-Swift decoder and rhythm
region (Git blob 0680d42ffe7dbd656d14a902cd321a647e5fa964) compiled under
Swift 6.2.1 on Linux and passed 38 constructed assertions, including both
rail signs, multiple rail components in one vector, stale capacity, missing
metadata, incompatible nominal rates, configuration transitions and stable
2 Hz rhythm. This is a standalone decoder test, not the full Xcode/iOS
suite or physical calibration. Added native XCTest and Python regression
cases for combined CI. No fresh band capture or IPA decompilation.
