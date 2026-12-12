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
