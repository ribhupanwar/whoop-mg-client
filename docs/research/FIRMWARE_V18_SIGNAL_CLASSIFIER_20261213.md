# V18 signal-classifier byte 32: firmware and physical evidence

Reference expanded image SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Addresses are file offsets, with static mapped addresses at offset + 0x49000.

## Producer and serialization

The complete decompilation of 0x65aec identifies two table-driven tree
paths with 29 iterations each (0x1d). Thumb instructions at
0x65b70..0x65b88 confirm the accumulation and iteration count.
At 0x65b8a..0x65bce the accumulated value is offset and scaled,
bounded to [0,1], multiplied by 255 with 0.5 added, and converted
to the returned byte. The constant at 0x65c6c is float32 255
(0x437f0000). The mode-specific scale is 0.5 or 0.25.
This is a quantized signal-classifier result, not a calibrated
probability or a binary RR-validity bit.

The observed chain is 0x65aec -> 0x64668 -> 0x636ec ->
0x60314 -> 0x58690 -> 0x4f294. Instructions 0x650f0..0x650f8
store the classifier result through its output pointer. The
0x60314 decompilation receives it in local_3e and stores
it to result+0xa41. The 0x58690 decompilation copies that byte
to output+0. Instructions 0x4f318/0x4f31a copy output+0 to
frame[0x28], which is inner[32]. In 0x64668 the classifier
result is compared with 0xf0 on one conditional internal
path. That comparison is not a universal threshold for
discarding HR/RR, nor a demonstrated calibration for other
devices. Do not reproduce the tree model or use its score
as a new physiological gate.

## Physical validation: independent CRC checks

Reassembled only original FD4B0005 chunks in these three shared
complete log files, validating both format-1 CRCs and deduplicating
V18 by record index, epoch and fraction within each sample.
No CRC rejections, skipped bytes, trailing bytes or conflicting
same-identity bytes in the inspected windows.

| Log | CRC-valid frames | Unique V18 | Byte 32 | V18 with declared RR in 200..3000 ms |
|---|---:|---:|---|---:|
| missing-r22_20261212_001347.log | 64 | 15 | 156..206 | 0 |
| missing-r22_20261212_003550.log | 57 | 14 | 179..210 | 0 |
| post-firmware-research.log | 124 | 46 | 255 | 46 |

The 29 low-code observations all have nonzero HR and do not
have both pSNR bytes available. The 46 code-255 observations
all have nonzero HR and both pSNR bytes available. These
counts describe these particular captures, not independent
ground truth, overall sensitivity, specificity, causal
relationships or a score calibration. No private fixture
or original health record was committed.

## Native integration

V18FirmwareReferenceEvidence now has an optional bounded
ClassifierEvidence with an exact byte-domain histogram and
two diagnostic groups (<240 and >=240). Each counts declared
in-range RR presence, both pSNR available, and nonzero HR.
It is already on the native sampled historical V18 path.
It does not change decoding, score calculations, history
persistence or BLE ACKs. Separate denominator for legacy
exports, all mismatches preserved.

Exact Swift source blob 12b61ff5ad03424063bae4791d5b24b0d7a8a861
compiled and passed four standalone harness checks: the 75-record
aggregate histogram regression (constructed observations, not a
native replay of original records), threshold contradictions and
invalid layouts, Codable/legacy denominator, full 256-value bound.
Added an iOS XCTest for actual parsed-inner diagnostics routing
and unchanged RR extraction; full iOS/repository CI is pending.
