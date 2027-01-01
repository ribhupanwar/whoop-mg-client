# Full retained-capture optical status replay — 2026-12-11

## Input and method

Owner-provided diagnostics ZIP (suffix 01685, 414,368,836 bytes).
Read the 1,940 nonempty JSONL capture members directly from a private copy;
1,612,933,114 uncompressed capture bytes. Do not extract or modify SQLite.
Reassemble raw notification chunks independently by member and characteristic.
Check the complete Format-1 header CRC16 and padded-inner CRC32.
Do not count explicit decoded-frame mirror rows as raw observations.
Deduplicate exact payload bytes for the revision-specific comparisons;
exact-payload deduplication is not proof of unique physiological measurements
or device attribution. No private raw captures or personal data are committed.

| Layout | Raw wire occurrences | Exact distinct payloads (where counted) |
|---|---:|---:|
| All complete protocol frames | 2,049,881 | not counted |
| Type 47 / V18 / 112 | 1,646,629 | 1,579,578 |
| Type 47 / V20 / 2128 | 21,442 | 20,789 |
| Type 47 / V21 / 1232 | 21,442 | not counted |
| Type 43 / V21 / 1232 | 1 | not counted |
| Type 47 / V26 / 76 | 54,236 | 51,790 |
| R22 | 0 | 0 |
| Type 51/52 | 0 | 0 |

No rejected header candidates, bad payload CRCs, dropped protocol bytes or
partial tails in these raw streams. The separate 371 non-protocol notification
chunks were not interpreted as Format-1 data. This is not a database backfill
or source-attribution audit.

## V18 verified structural observations

All offsets inner-relative; 8-byte envelope excluded. Public reference:
https://github.com/OpenStrap/protocol/blob/main/lib/src/gen5_records.dart
and https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md.

- All 1,579,578 distinct payloads have low-two-bit channel indices 0,1,2
  in the words starting 67,69,71 respectively. The third word has bits
  2-3 equal to 1 in 1,566,358 payloads and zero in 13,220. Preserve these
  auxiliary bits; never assume they are reserved zero.
- Existing opticalSaturated checks only word 2. Reference-described upper
  nibble is nonzero in word 0 in 942 payloads, word 1 in zero, and word 2
  in 22. The word-0 and word-2 positive sets are disjoint.
- Executed the new Python status-word helpers against every distinct V18
  payload: old positive count 22; new positive count 964; newly recognized
  count 942; unknown layout count zero. Constructed missing-word, malformed
  index, positive first/second/third-word and auxiliary-bit assertions passed.
- 7,112 in-band byte-74 oxygen candidates; all have band-state 2. None
  overlaps the newly recognized or old upper-nibble positives. Thus the
  added positive-flag exclusion does not remove any raw in-band candidate
  in this corpus. This is not a calibrated oxygen accuracy comparison or
  native nightly-median replay.
- Byte 27 bits 5-6 match byte 73 bits 4-5 in all 1,579,578 payloads,
  including 705,611 active-group cases. Remaining low 13 bits and bit 15
  of the packed word are raw only.
- Byte 24 bit 6 versus byte 28 bit 6: 24,361 active cases, 24,359 matches;
  two real exceptions. Not a universal mirror, not a new quality gate.
- Byte 32 value 255 coexists with positive declared RR in 742,539 of
  898,718 cases; other values coexist with it in 214,524 of 680,860.
  It is not a simple binary RR availability flag.
- Byte 56 == 0 in 1,536,765 payloads: alternate word 53-54 always zero.
  Byte 56 == 0x10 in 42,813 payloads: alternate nonzero in 42,503,
  zero in 310. Preserve zero as a possible counter value.
- Byte 97 nonzero in 78,273 payloads, with 69,883 paired pSNR-unavailable
  and 8,390 with neither pSNR sentinel. Nonzero byte 97 is not equivalent
  to unavailable pSNR. Its actual meaning remains unknown.
- No consecutive cross-mode step transition established in a single capture
  with matching next record index, timestamp and subsecond. Do not change
  the step accumulation formula from this evidence.

## V20 quality gate comparison

20,789 distinct exact payloads, all sample rate 25 Hz. Blocks 1 and 2 have
zero declared samples throughout this ZIP. Block 3 has 25 samples per slot
and zero configured emitter drive throughout. Treat it as a dark/ambient
candidate, not evidence of a driven optical slot. Blocks 0 and 4 are driven;
four records lack block 0 samples. All declared raw ADC containers in range.

Independent before/after replay of the provider's clean-25-Hz criterion
over all distinct V20 payloads: 20,753 accepted before, 20,753 after.
The new criterion also requires at least one non-dark slot with 25 valid,
nonrail, nonflatline samples. No raw sample removed. Dark-only constructed
regression case added. Existing pulse/respiration burst algorithms and their
persisted recipe are unchanged; their independent-channel consensus needs
separate native before/after evaluation.

## Integration and limits

V18 Swift/Python expose all status words and raw bitfield views; Python
also mirrors the existing Swift packed cardiac-state accessors. Positive
qualified saturation flags exclude an oxygen research candidate and
conflicting duplicate seconds; missing legacy status is not labelled clean
and keeps the prior PSNR/motion policy. Bump the oxygen candidate recipe so
existing day checkpoints are not silently reused. The daily feature provider
uses the same positive-flag exclusion. No clinical SpO2 promotion, optical
calibration or invented coefficients.

Public wearable5.0 independent research:
https://github.com/LeonardSEO/wearable5.0/blob/main/FINDINGS.md
supports the scheduled oxygen-candidate interpretation on its own
hardware/reference comparisons, while absolute V20 wavelength/current
calibration and R26 units remain unresolved. Do not transfer a calibration
from a different band/firmware or publish a medical measurement.

Raw replay and independent status/feature-gate comparisons executed on the
private ZIP. Native Swift/XCTest, full repository Python test suite and
exact nightly consumer replay not executed locally. CI required before
merge. No BLE changes, firmware writes, trim, raw archive or scoring
formula changes. No new R22/R19/R28/Type51/52 physical evidence in this ZIP.
