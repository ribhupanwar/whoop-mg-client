# R22 writer slot and status-word evidence (2026-12-13)

Scope: expanded firmware image 50.41.1.0, SHA-256
`74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`.
File offsets are used below. Static mapped address = file offset + 0x49000.
This is a reference-writer comparison, not proof that a captured frame came
from that image. No matching local physical R22 frame has established
equivalence with the current 50.44.1.0 band.

## Tag 3: both loops write 23 deltas

Function 0x688dc writes tag 3, subversion 0. The first anchor is at body+2
and the second at body+54. The two bounded loops compare against 0x17
at 0x6893e and 0x6896e, storing signed halfwords at 0x68940 and 0x68970.
Each loop writes 23 differences, not 24. Body bytes 52..53 and 104..105
(inner bytes 65..66 and 117..118) are not written by these loops.
Retain these bytes verbatim and do not assume they are zero padding,
fresh samples, or evidence of saturation. A writer-specific observation
therefore reports 24 written sample positions per window including its
anchor; rail ambiguity may reduce the usable prefix further.

Tags 1, 2 and 4 use the 49-delta layout of 0x687ec (tag 2 calls it
and tag 4 calls tag 2). The existing general decoder remains unchanged.

## Status-word linkage

The SLEEPFLAG routine 0x66bbc writes bits 29..30 of the internal output
word. The caller 0x58690 receives the output pointer in r3 (moves it to
r4 at 0x5869c) and passes output+4 at 0x58bb8/0x58bba.
The parent passes r5 as that output at 0x59fde/0x59fe0, then supplies
the output pointer as r1 to the diagnostic writers at 0x5a3fe,
0x5a40e, 0x5a41e and 0x5a424. The R22 body destination is formed at
0x5a1d6 as output+0x314.

The common tag 1 writer loads the word at input+4 and stores it at
body+104 (0x6883a/0x6883c), inherited by tags 2 and 4.
The tag 3 writer loads input+4 and stores at body+106
(0x68978/0x6897a). Thus the raw status-word positions are inner
117..120 (tags 1/2/4) and inner 119..122 (tag 3). The internal code
is the mask `(word >> 29) & 3`. The conditional producer call does
not establish freshness, validity, or a sleep stage for every frame.
This is not an R18 wire-offset proof.

## Implementation and verification

`whoop/research_firmware_r22.py` is an opt-in pinned-reference view.
It retains the full raw body, separates both unwritten slots from the
written deltas, provides the unambiguous prefix up to a rail, and exposes
the raw internal status word and code. The caller must establish
provenance separately; passing a reference-image hash is not capture
authentication. Production wire acceptance, physiological scoring,
calibration, native decoder behavior and history retention are unchanged.

Three isolated synthetic Python regressions passed locally. Source and
test Git blobs were checked against the tested copies. Full repository
CI and physical same-version validation remain outstanding.
