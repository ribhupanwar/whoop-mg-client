# WHOOP 5.83.0 revision group and validation boundary

2026-12-14. Owner report ipa-exact-decoder-trace-5830.log, 161089 bytes,
SHA256 3ec1ac75a70a6c8a19db3b6d70403ace656c488bd1e3047c3c624b08c4972308.
Pinned program SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
30/30 attempted decompilations completed without truncation. One
root was unindexed; the bounded selection is not a complete census.

Direct labels: 0x109e6f3a0 Spectrum Information Packet (R28);
0x109e6f410 Maverick Research Data (R22); 0x109e6f450 Research Data
(R19). Function 0x101c43220 constructs NSNumber arrays, called by
the data-family description 0x101c41d4c and the persistence query
0x10049490c. Selectors 0:[12,18] conditionally prepend 9; 2:[10];
3:[11]; 4:[16,17]; 5:[19]; 6:[20]; 7:[21]; 8:[22]; 9:[24];
10:[25]; 11:[26]; 19:[28]. Selectors 1,12..18 return empty lists.
The predicate for optional R9 is not resolved. Neither the enum
selectors nor these arrays define BLE routes, payload lengths, R22
nested tags, support status or device emission.

The packet-validity wrapper 0x100493dd0 invokes 0x10188d74c at
0x100493dfc with last argument (binary_version != 4). It checks a
result discriminator and performs dynamic casts via 0x100495320;
failure returns false. The actual callee body is not in this trace.
The BLE callback 0x1004ae0b8 is an indirect-call adapter, not a
decoder. The routing function 0x1004ad9a8 has characteristic-specific
paths, including status processing and raw packet aggregation.

The previously orphaned Spectrum reference belongs to a jump-table
string-description routine beginning 0x1018a3320, with table address
0x1098d265f. 0x1018a3208 reads a byte from 0x1098d27b6 indexed by
the low byte of its argument. The exact table values were not
extracted. 0x1018a0ff8 builds named envelope error descriptions,
not an established payload decoder. The directly verified labels
include failed parse for packet type, revision, flags, sequence,
epoch, payload data and payload.

STRAP adds reference-only numeric group counters to the existing
CRC audit. Unknown revision observations remain counted; conditional
R9 is explicitly separate, never treated as R22 tag 9. No routing,
admission, scored algorithms or band settings change. Five isolated
Python tests passed, including all 256 revision-byte values, both
routes, invalid routes and metadata limitations. Tested blob hashes:
0f8e7d81d767856b5005c002356c216c396a5c60 and
1a1fbe3e19ab262b3f1801fae9c6162013c6439c. Full integration CI pending.
Actual R19/R24/R25/R28 body layouts and R22 tag8 remain unresolved.
