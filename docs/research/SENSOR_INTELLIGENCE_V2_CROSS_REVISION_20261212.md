# Sensor Intelligence V2: cross-revision field identity

2026-12-12. Continue the existing optical and motion research branches.
No new scoring formula, firmware write, BLE command or original database
modification.

## Retained signal evidence: R18 and R26 exact pairing

The Dec 12 diagnostic ZIP contains a Dec 7 legacy capture of 1,230,839 bytes.
Read a bounded 98,304-byte region at byte offset 753,664. Exclude incomplete
text edges and frame mirrors; reassemble raw notifications per characteristic
and independently validate header CRC16 and payload CRC32 before accepting
inner bytes.

159 verified frames, zero CRC/reassembly errors, zero leftover wire bytes:
94 R18 and 54 R26 occurrences (80 and 40 exact distinct payloads),
plus 3 Type36, 2 Type40 and 6 Type49 frames. Pair only within this capture
using exact record index, Unix seconds and raw subsecond, with exactly one
distinct R18 and R26 per identity. All 26 such pairs matched these fields:

| R18 inner | R26 inner | Match count |
| --- | --- | --- |
| 33..36 | 67..70 | 26/26 raw float bits |
| 67..68 | 71..72 | 26/26 raw first optical status word |
| 73 | 73 | 26/26 raw band-state byte |

The R26 word did not equal the second or third R18 status words in any
of these 26 pairs. Observed raw status words for R18 slots 0/1/2 were
2992/3073/3078 (R26 2992) throughout these pairs; 21 pairs had shared
band-state byte 1 and morphology 0, five had shared band-state byte 0
and morphology 1. No inference of morphology meaning or wear truth
from this limited relationship. The constant status word cannot prove a
universal channel-selection mapping or imply that each nibble represents
the same physical units. Motion agreement is not independent motion
calibration. The R26 optical state word remains preserved raw.

Additional bounded sections from Dec 1 and Dec 4 captures, and three
nonoverlapping sections of the Dec 7 capture, yielded no exact paired
identities. These are negative coverage results, not mapping failures.
Do not extrapolate the 26-pair denominator to the whole archive or
label the full archive replay as completed by this investigation.

## Public-reference correction

[Current NOOP canonical protocol](https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md)
and [canonical reverse engineering notes](https://github.com/ryanbr/noop/blob/main/docs/BLE_REVERSE_ENGINEERING.md)
identify the R26 burst word at frame 21..22, anchor at 23..26 and 24
signed adjacent deltas at 27..74. The 88-byte wire frame contains the
76-byte inner record; there is no separate 24-absolute-sample layout.
The older fork's interpretation must not be used as an independent oracle.

[OpenWHOOP sensor replication notes](https://github.com/hunterchen7/openwhoop/blob/main/docs/whoop-sensor-replication.md)
label R21 arrays at the IMU offsets as green/IR. This conflicts with the
owner's physical six-axis captures and verified 5.83.0 V21 field metadata
(accel/gyro counts, rates, ranges and bias words). The established motion
layout is 1232 inner bytes (1244 complete wire bytes). Do not convert
these six axes into optical or oxygen evidence. The historical
prototype is not a second optical sensor. Optical wavelength assignment
and oxygen calibration remain unresolved.

## Changes in this draft

- Remove unused, disproven HistoricalOpticalK21 optical prototype and
  replace its synthetic green/IR tests with a framed R21 motion fixture,
  verifying the independent declared counts and ignoring stale capacity.
  This is not a replacement of the established IMU decoder or sleep
  classifier. The frozen archived research snapshots are left intact.
- Replace old research_noop_v26 wire parser with the canonical reader:
  actual CRC validation, exact route/length, full 16-bit burst word and
  full 32-bit record index, signed anchor, raw delta vector, unambiguous
  reconstructed prefix, and raw summary metadata. No wavelength
  identifier is inferred.
- Replace the old cross-decoder test that constructed two non-equivalent
  records and claimed parity. The revised comparison requires exact
  payload identity and an independently validated complete wire frame,
  then compares reconstructed samples and metadata. Reframing the
  retained inner fixture generates a synthetic envelope, not a second
  physical capture. Add negative controls for corrupted CRC, wrong
  route/revision, different payload, invalid anchor and rail deltas.

These research-harness corrections do not change production oxygen,
RR, recovery, strain, sleep, BLE or storage. Exact-head CI and native
device validation remain required. Continue the existing #571 byte
relationships, #572 motion and #573 optical branches; do not introduce
another decoder for established layouts. Unobserved layouts and physical
calibration require actual new evidence, not invented names.
