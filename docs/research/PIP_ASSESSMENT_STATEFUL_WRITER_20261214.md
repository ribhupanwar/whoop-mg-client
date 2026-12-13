# PIP assessment byte: reference producer, not structural validity

2026-12-14. Pinned expanded 50.41.1.0 image SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All firmware addresses below are verified file offsets in the base-zero
import, not validated device runtime addresses. 50.44.1.0 equivalence,
manufacturer authenticity and install authorization are not established.

## Verified stateful writer

The 72-byte PIP ring producer at 0x693d8 writes the anchor and 24
signed clipped differences before evaluating the assessment.
0x694b6..0x694be loads the third argument and calls 0x691e4.
0x694c8 stores its return byte at ring base+slot*72+0x82b
(the last byte of the entry). 0x4f79e copies the ring entry to
R26 inner 3..74; tag-5 writer 0x689fa copies ring bytes 4..71
to R22 inner 15..82. Therefore R26 byte 74 and R22 tag-5 byte 82
are the corresponding assessment result in the reference image.

Direct Thumb branches and decompilation of 0x691e4 show:
- 0x6920e..0x69212 compares a state halfword to 19 and branches
  to 0x69398 when greater.
- 0x69398..0x693b6 sets return value 1, tests a second state
  halfword against 39, increments it or sets state fields including
  a countdown of 40, then returns without calling the 25-position
  morphology helper. This is a stateful acceptance branch, not a
  fresh per-waveform morphology measurement.
- The ordinary path checks inputs and conditionally calls 0x69130
  at 0x69372; 0x69378..0x69384 updates state counters on nonzero.
- 0x693c6..0x693cc sets return value zero and clears two counters.
  Other input conditions can lead to zero without that helper
  being called. Zero is therefore not proof of malformed samples,
  nor can we infer the exact reason (unavailable versus rejected)
  for an individual observed zero.
- 0x69130 operates on a derived 25-position shape vector, including
  normalization and a comparison. Do not recreate its unknown units,
  coefficients or physical meaning from this evidence alone.

Code 1 is a conservative firmware assessment input, not independent
proof of physiological validity. Code 0 is not a structural ADC failure.
Do not remove the production/shadow pulse or respiration qualification
gate. PR #639 already separates structural and morphology eligibility;
this patch does not change that branch.

## Cross-route raw evidence

In the 68-byte common footprint the origin occupies 0..5, acquisition
word 6..7, anchor/deltas 8..59, suffix metadata 60..66 and assessment
byte 67. New counters partition different, non-conflicting pairs into
same raw waveform with different metadata vs different waveform; an
assessment-byte mismatch is an overlapping count. Same-route conflicting
copies continue to quarantine the entire origin. No new deduplication,
wear classification, health metric or firmware behavior.

Five isolated Swift XCTest cases passed on Linux Swift 6.2.1, including
single-byte mutation of every shared offset 6..67 and conflict quarantine
after each mutation. Exact source Git blob
8bb840b44e7f213b6e470392107e4fedf493ccea; exact test blob
9b4b511a8749ee21d65077bea05e363a4a16ee33. Synthetic fixtures only.
Native integration/visual/Watch validation and physical paired R22/R26
capture remain pending. No private capture payloads committed.

## Other unresolved families

R11 WHOOP 5.83.0 ARM64 caller 0x10185ffe4 obtains a dynamic offset through
0x10192da68 / 0x10192d558; 0x101853278 uses a Data suffix helper
0x101872008, then a 425-byte prefix helper 0x10188d3ec before calling
channel reader 0x101947ec8. This corroborates fixed channel slicing, not
a specific Gen5 BLE frame position. Existing offline 1909-byte body
decoder remains appropriate; no guessed route. The reference serializer
family inspected here directly identifies R16/R17/R18/R20/R21/R22/R26,
not a complete proof of every writer in the image. R11 wire identity,
R28 and Type51/52 body semantics remain unqualified.
