# Sensor Intelligence V2 — R16/R17 shared status and raw flags

2026-12-12. Continue #574, which already implements the live R16 ingress.
No new band command, physical acquisition, physiological score, database
mutation or firmware change.

## Independently verified retained capture

Read the complete existing 212071-byte MG ECG research log
missing-ecg-r16-r17_20261211_235120.log. Reassemble notification streams
separately; independently verify header CRC16 and payload CRC32.
No explicit frame mirror contributes another occurrence.

71 verified frames; zero CRC failures, dropped bytes or residual bytes:
9 Type36, 14 Type48, 4 Type54, 22 Type43/R16 and 22 Type43/R17.
R16 inner length 1572 for all 22, R17 inner length 228 for all 22.
All final alignment bytes and unused sample/lead-array capacity bytes
are zero. This supports the existing fixed-layout production guards,
not a universal guarantee about unknown revisions or future firmware.

All 22 exact R16/R17 pairs share Unix seconds, subsecond and record index.
All eleven shared status bytes at inner 13..23 are byte-identical in
every pair. The common sequence does not make these two different
layouts duplicate measurements. Counts raw/filtered: 0/0 once, 245/49
once, 496/99 once, 500/100 nineteen times. This agrees with a one-in-five
normal filtering relationship, without identifying absolute timing,
voltage scale or the filter algorithm.

All 44 records have variability word 0xffff, progress 0 and reserved
byte 23 zero. Presence bit is set in 13 pairs and clear in nine. The
capture was not a completed clinical ECG; no rhythm result, clinical HRV
or successful patient-contact claim. The R16 code shapes are one empty,
13 nonzero flatline, eight varying. R17 is one empty and 21 zero-flatline.

10241 declared R16 samples, signed 18-bit big-endian within three-byte
slots. Upper flag byte masked with 0xfc: 0x00 count 1129, 0x40 count 7687,
0x80 count 366, 0xc0 count 1059. No nonzero reserved bits 2..5 observed.
Lead counts: zero once, ten fourteen times, eleven seven times.
Variation in declared I/Q words in 13/14 frames respectively. Do not
convert these lead words into calibrated impedance or assign diagnostic
thresholds. The raw flags are not proof of contact or clinical quality.

## Static and public cross-check

Read-only WHOOP 5.83.0 build 805928, existing hash-verified Ghidra project.
R16 reflection descriptor 0x10ace6b98 links from 0x10a978d88 to type
0x10a2544ac; the type also has a data reference from 0x10ae870b8.
R17 descriptor 0x10ace5a00 links from 0x10a978b20 to type 0x10a254244,
with additional data reference 0x10ae86f50. No newly proven executable
parser or voltage calibration; these are reflection references.
The earlier RR count-bound address 0x1008d0a4c yielded no reference in
this query and is not evidence for a new decoder rule.

Current NOOP PROTOCOL_ECG.md
(https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_ECG.md)
corroborates fixed R16/R17 geometry, independent status bits 0..3,
separate per-sample flag 6 and slower-state flag 7, reserved bits 2..5,
signed lead I/Q words and conditional one-in-five output relationship.
Do not infer contact or clinical quality from flag 7.
Reference firmware calls byte 23 a zero placeholder, not stress.
The separate discussion
https://github.com/ryanbr/noop/issues/891
includes an explicit correction of an earlier interpretation that discarded
valid samples based on tag class. STRAP keeps all declared samples.
Public protocol facts and local evidence remain separately attributable.

## Implemented

Swift/Python raw bit accessors for R16 flags and shared R16/R17 state,
preserving unknown bits and native ADC samples. Keep legacy stress alias
for compatibility, clearly identify it as raw and unvalidated.
Correct Python R17 research quality check: nonzero constant and single
samples do not qualify as varying ECG. Resolve the longstanding D6
diagnostic comparator half-tie rounding mismatch by testing the actual
Python function against the existing Swift behavioral mirror. Keep
fixed-layout production guards (D1..D3) unchanged. These are constructed
regression fixtures and research comparator corrections, not a new
physiological HRV formula. Native CI and complete on-device ECG validation
remain pending.
