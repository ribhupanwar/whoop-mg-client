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

## December 12 targeted timing and low-word negative evidence

Read-only direct raw notification replay from the owner-supplied Dec12 ZIP;
two previously unexamined 114688-byte regions of Dec4 and Dec1 capture
members, respectively at offsets 393216 and 262144. Independent CRC16/32,
separate routes, partial JSONL edge exclusion, exact full-inner dedup within
each member. No CRC errors or residual wire bytes. Respect separate cohorts.

| Observation | Dec4 | Dec1 |
| --- | ---: | ---: |
| V18 occurrences | 157 | 139 |
| Exact distinct V18 | 97 | 139 |
| Exact adjacent time/index transitions | 96 | 138 |
| Distinct lower-13-bit values | 97 | 119 |
| Observed range | 84..4093 | 0..4084 |
| Step override transitions | 0 | 0 |

Both cohorts have no bit12 set in the packed lower13 word. This is
bounded negative evidence, not proof that bit12 is reserved. Retain the
full word and current masks. Correlation of this word with HR was 0.1301
and -0.0003 respectively, with dynamic acceleration -0.1499 and -0.0039.
Dec1 RR-first correlation -0.0217 and declared-mean RR correlation 0.0032
(137 populated observations); Dec4 had no declared positive RR evidence.
Neither cohort supports direct HR or RR scaling. A simple adjacent-word
phase-difference hypothesis (scaled word difference compared with declared
RR sum minus 1000 ms, both signs, several candidate scales) had zero
within-5-ms matches at the best residual scales among 136 Dec1 eligible
pairs. This rejects only those tested unwrapped phase hypotheses; does
not prove the word lacks timing information. No step-source transition
was observed; do not alter step accumulation on these cohorts.

Full retained post-firmware-research.log (92187 bytes, explicit 50.44.1.0):
133 CRC-valid frames, no residual or failures. Its 46 consecutive R18
seconds contain 74 declared positive RR words, raw sum 46036. Treating
the raw words as milliseconds gives 46.036 seconds, whereas treating them
as 1/1024 second gives 44.95703125 seconds. Finite-window boundary/beat
availability can shift totals; this is additional support for existing
historical milliseconds, not independent ECG calibration. Type40 has 60
consecutive seconds, 57 declared positive words, 25 zero-count seconds,
raw sum 35213. Incomplete beat coverage makes elapsed-time comparison
inconclusive. The Type40 and R18 periods do not overlap. No unit or
physiological formula change.

Public references checked:
- https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md
- https://github.com/LeonardSEO/wearable5.0/blob/main/FINDINGS.md
- https://github.com/eugenehp/whoop-rs

The first and third references document a tick conversion; the second
reports physical evidence favoring milliseconds on its own capture.
The references disagree, so do not promote generic HRS conversion to all
proprietary paths. Firmware-specific beat identity, complete consecutive
beat windows and independent timing references remain the next test.
No entire archive rerun, new decoder, historical backfill or claimed
physical mapping of the low word follows from these bounded observations.
