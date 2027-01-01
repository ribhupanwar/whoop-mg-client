# R24 candidate disposition: countdown state, not revision field

2026-12-14. Expanded reference 50.41.1.0, 1734960 bytes,
SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All executable addresses below are base-zero file offsets. Static
literal RAM addresses are not verified runtime mappings.

## Actual reference instruction linkage

The previously completed full-image scan reported one R24 store
candidate at 0x9b5a2 (STRB r0,[r2,#1], encoding 5070), with immediate
24 at 0x9b59c. The original report incorrectly transcribed the
pointer as 0x100ac030. A fresh direct read of literal bytes
30 c0 11 10 at 0x9b6d0 gives 0x1011c030. Ghidra's WRITE reference
from 0x9b5a2 to 0x1011c031 independently agrees.

The instruction at 0x9b312 loads the identical literal from
0x9b414. It occurs in initialized function 0x9b1c8, called by
0x992c0 at 0x99312. This routine initializes a group of DSP
state structures, primes filters and rings, and initializes
the target bytes. Direct instructions 0x9b318..0x9b340 write
+4=0, +5=1, +6=1, +7=0, +2=0, +0=100, +1=100, +3=0.

The inspected function beginning at 0x9b428 processes signed
16-bit samples and per-position input bytes, using bounded rings,
filter helpers and a count-controlled loop. The local path at
0x9b5c4 sets r7=0x7fff; 0x9b588..0x9b58e tests that sentinel.
On the sentinel branch 0x9b590 loads the literal 0x1011c030,
tests +5, and writes +0=26. If +5 was nonzero it also assigns
+1=24 and clears +5. Both arms set +3=1, substitute zero in
r7, convert to float and continue processing. No packet
envelope is created in this branch.

Crucially, 0x9b4c8 loads r4 from the same literal 0x9b6d0
before the output loop at 0x9b4ce. In that loop 0x9b876 reads
byte+1 for a zero-state test. 0x9b98a..0x9b992 reads byte+1,
decrements only if nonzero, and stores it back. 0x9b994..0x9b99c
does the same for byte+0 and 0x9b99e..0x9b9a6 for byte+2.
These are saturating countdown fields, not static wire revision
identifiers. The separate ring output and sentinel replacement
are not sufficient to identify the exact physiological meaning
or rate of the input, and no decoder or scoring change is warranted.

## Integration

Update existing pinned-image context review from unresolved_structure
to rejected_countdown_state, requiring the existing writer fragment
AND five independently inspected literal, initialization, base-load
and countdown fragments. A missing or changed fragment leaves the
raw candidate unreviewed. The existing census and SHA gate remain
unchanged. Regression tests exercise complete linkage, missing
linkage, each mutated fragment and retained raw candidate counts.

No full new image scan executed remotely; this is a review of the
existing scan and fresh direct instruction evidence. Local complete
repository tests and native CI are not yet established for this
commit. No R24, R19, R25 or R28 serializer is qualified; rejecting
all three observed store candidates does not exclude other encodings
or producer families. No physical packet or installed revision
equivalence is claimed. No firmware, BLE, or production metric changes.
