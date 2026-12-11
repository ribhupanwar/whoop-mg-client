# V18 relationship spot checks — 2026-12-11

Read-only bounded archive queries through the owner-configured PC bridge.
No raw personal data or proprietary binaries are committed.

## New observations

Source: STRAP diagnostic archive ending 01685, 10 selected capture windows
across 2026-11-16 through 2026-12-10 (220 exact V18 payloads), plus 8 separated
windows in the long November 17 07:33:48 capture (173 exact V18 payloads).
Each successful window was 16,384 bytes; two larger-offset reads in the long
capture were rejected by the bridge. Independent Gen5 header/payload CRC checks
on complete reassembled raw frames, excluding frame mirrors and incomplete
window edges: 434 valid frames, no CRC failures, 393 exact V18 observations.
No within-batch duplicate V18 payloads; no global physical identity or firmware
attribution claimed for this archive sample.

- Inner 27 bits 5-6 and inner 73 bits 4-5 agreed in all 393 observations;
  265 had at least one nonzero group, all matched. The low 13 bits of the
  packed word at 26-27 and bit 15 remain unqualified.
- Inner 24/28 bit 6: both clear throughout these windows. No active-bit proof.
- Inner 32: 297/316 records with value 255 had positive declared RR; 67/77
  with other values also did. Not a binary RR-present flag.
- Inner 53-54: nonzero in 210/210 observations with inner 56 == 0x10;
  zero in 183/183 with inner 56 == 0. This corroborates the existing
  reference-derived alternate counter handling, not daily step accuracy.
- Inner 67-72: all three status words' low two bits matched 0,1,2
  respectively in 393/393. The third word has nonzero bits 2-3 in every
  observation (0x0c06 is a repeated example), contradicting a universal
  zero-reserved-bits assumption. All three upper nibbles were clear here;
  the all-channel saturation interpretation cannot be validated from
  these inactive cases. Existing production quality/scoring behavior unchanged.
- Inner 97 nonzero in four observations: two with pSNR unavailable (0x80)
  and two with neither pSNR byte equal to 0x80. This rejects a simple
  equivalence between nonzero byte 97 and the pSNR-unavailable sentinel;
  its actual semantics remain unknown.
- Byte 74 was zero throughout these selected windows. Do not infer that
  oxygen candidates are absent corpus-wide; earlier larger census found them.
- 22 exact 76-byte V26 frames were present among other valid frame types.

Separate, previously verified fresh firmware 50.44.1.0 session (band suffix
9325): 46 V18 raw records, all byte 97 zero and all override 0x10 with
nonzero alternate count. Not merged with older unlabelled archive sample.

## Interpretation and follow-up

Compare OpenStrap protocol gen5_records.dart (R18 packed channel status),
NOOP PROTOCOL_SENSORS.md (step override) and the existing V18Record.swift
raw fields. These are reference interpretations plus bounded observations,
not independent evidence of all physical units or causal relationships.

The direct-ZIP audit now tracks all three status-word nibbles separately,
unexpected channel ordering and bit 2/3 activity, and both pSNR sentinel
contexts of byte 97. No new production score gate. Full retained-corpus
execution is still disabled in the bridge; tests for the latest audit
commit and full replay are separate gates. The existing Ghidra R11 parser
address query 0x101945ee8 returned not_found; no new static R11 body proof
is asserted here.
