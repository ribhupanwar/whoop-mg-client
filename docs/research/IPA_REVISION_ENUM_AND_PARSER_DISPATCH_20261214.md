# WHOOP 5.83.0 revision enum tables and two-path validation dispatch

2026-12-14. Owner supplied ipa-envelope-parser-trace-5830.log
(136782 bytes; SHA256 caa23e9aabbcf7de69bd1753430af57b7e3532380241fb902f54eceada31f50b).
Pinned executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
20/20 decompilations completed; none truncated. Mandatory root
0x10188d74c has an exact indexed entry. No global scan was performed.

## Exact enum correspondence

The report exports 15 bytes beginning 0x1098d27b6, used by
0x1018a3208. In observed order these are
9,10,11,12,16,17,18,19,20,21,22,24,25,26,28.
Their set agrees with the earlier grouping inventory plus conditional
R9. This forward enumeration is not the data-family selector enum.

Function 0x1018a3618 subtracts 9 from its byte input, checks whether
the result exceeds 19, and otherwise reads the table at 0x1098d27c5.
Outside that range it returns 15. The current export extends only
17 bytes into this reverse table:
0,1,2,3,15,15,15,4,5,6,7,8,9,10,15,11,12.
Every observed non-sentinel entry inverts the corresponding forward
entry. R26, R27, R28 reverse bytes are unread, not assumed. The two
description jump tables at 0x1098d2650 and 0x1098d265f were also
exported; the report does not establish payload layouts.

## Validation paths

Prior wrapper 0x100493dd0 calls 0x10188d74c with the boolean
(binary_version != 4). At 0x10188d760..0x10188d770 the low byte is
tested for equality to one and selects child 0x1018977b0.
Otherwise 0x10188d79c invokes 0x101899cf8. Both child bodies remain
unextracted in this report. The common wrapper checks child result
tags at stack+0x2a or +0x3c and constructs a tagged result.
The caller-visible tag and copied object offsets are in-memory
Swift representation, NOT established wire byte offsets.

Related path 0x10188da58 calls 0x101898db0 or 0x10189b714 according
to the same selector, then 0x10188d930. The latter uses one-time
initializer 0x101898170, lookup against the low byte of its third
machine argument, and an indirect call through a table entry;
the alternate branch invokes 0x10189b930. Exact registered
decoder keys and handler targets are not yet established.
0x10188d3ec is a bounded Foundation Data slicing helper.
Do not treat heap object layouts, Swift witness-table pointers,
lookup indices, or result tag fields as firmware packet bytes.

## STRAP integration

Extend the existing offline CRC audit's IPA grouping metadata
and counters without changing wire admission. Separate observed
reverse matches, sentinel results and unread table entries.
R9 remains conditional in the grouping helper and distinct from
R22 tag 9. Six isolated unittest methods passed; exhaust all 256
revision bytes, both routes, unsupported routes, invalid values
and observed reverse/forward agreement. The source and test blobs
match the locally tested Git hashes
0f5b9096aaf2951f5fcdeb7e10a6e71ffd6baf56 and
bbeb2ff770795409377a2c5efefc8dddbc093a2c.
Full repository CI is not yet established for this commit.
No production decoder, physiology algorithm, BLE setting, or
firmware modification. R19/R24/R25/R28 body offsets and R22 tag 8
remain unresolved. Next exact roots are the two child parsers,
two related metadata parsers, initializer and alternate handler;
read the full 20-byte reverse table directly.
