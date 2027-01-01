# Complete IPA enum and envelope-versus-payload boundary

Owner report ipa-mandatory-parser-leaves-5830.log, 354155 bytes, SHA256
0bce95cb2de147f07317f778158a0c4f9aa4eb7e13da769276e078d38c4e5b57.
Program hash c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
Seven indexed roots fully decompiled, one unindexed root recovered
through exact instruction window. Both tables complete. Reverse
bytes for revisions 26,27,28 are respectively 13,15,14. All 15
forward values invert; five in-range values use sentinel 15.

The previously named dynamic handler registry is an envelope
format registry, not a revision registry. 0x101898170 explicitly
inserts key 1 (0x1018981b4, stored at 0x1018981e4) and key 2
(0x10189820c, stored at 0x10189823c), publishes the dictionary at
0x101898268, and returns at 0x101898278. 0x101898db0 takes a
one-byte slice at input offset 1 and performs a registry lookup.
The two descriptor addresses are 0x10b53cd98 and 0x10b53d020;
the actual witness functions and sensor handlers are not yet
qualified.

0x10188f020 constructs a 0x01aa header prefix, length payload+4,
two supplied marker bytes, a header checksum via 0x10188d374
and zlib CRC32 over the payload. This corroborates existing
Gen5 AA01 framing. 0x10189a910 is the separate AA-only legacy
builder with a length checksum via 0x10188d2a8 and payload CRC32.
The envelope parsing children 0x1018977b0 and 0x101899cf8 are
now inspected, but their payload calls 0x1018512c8 and
0x1018510b0 require actual handler tracing. Do not equate
envelope registry keys with sensor revision bytes or infer
format-2 payload layout from envelope metadata.

Existing audit now recognizes all 15 observed enum entries and
uses the reverse sentinel only as numeric correspondence, not
decoder admission. Isolated tests 6/6 pass, all 256 values
tested; exact source and test Git blobs 419f439430fa6f7b32846784473f467394efeef8
and bb278e8f22c3608da15af9daf2bf77dfdc44e990.
No production code or device settings change. Existing format-2
quarantine remains, R19/R24/R25/R28 payload layouts and R22 tag8
unresolved. Direct bridge exact-function queries still fail despite
completed hash-matched analysis. Full CI pending.
