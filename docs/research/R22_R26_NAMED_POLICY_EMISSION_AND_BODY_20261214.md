# R22 / R26 named policy and independent body refresh linkage

2026-12-14. Direct Thumb inspection and Ghidra reference queries,
pinned expanded 50.41.1.0 image SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All executable offsets below are base-zero file offsets. Static data
pointer values are explicitly identified, not asserted runtime mappings.

## Named table

0x7aab0 validates index <=22 and returns base + 40 * index.
The literal at 0x7aac8 is 0x001b0100, corresponding to file 0x167100
under the reference static base 0x49000. Each of the following 40-byte
entries was read at its original file offset. Byte 31 is 1, word +32
is a bit offset, byte +36 is zero (two-bit extraction format).
0x7aafc calls 0x7b24c to assemble a 75-byte settings buffer and
extracts two bits at the declared offset, MSB first within the byte.
No runtime storage contents or authority to write those contents inferred.

| Index | Name | File offset | Bit offset |
|---|---|---|---|
|1|enable_r22_packets|0x167128|2|
|2|enable_r22_v2_packets|0x167150|4|
|3|enable_r22_v3_packets|0x167178|6|
|4|enable_r22_v4_packets|0x1671a0|8|
|5|enable_r22_v5_packets|0x1671c8|10|
|6|enable_r22_v6_packets|0x1671f0|12|
|7|enable_r22_v8_packets|0x167218|24|
|8|enable_r22_v9_packets|0x167240|36|
|10|disable_pip_r26_packets|0x167290|14|

## Historical emission gate

0x4cc48..0x4cc4e calls 0x4edfc(1) and writes the result at context+0x7d.
0x4cc52..0x4cc5c calls 0x4edfc(10), XORs the result with 1 and writes
context+0x7e. 0x4ccec..0x4ccf8 refreshes the first gate; 0x4cd54..
0x4cd66 refreshes the second. The changed-value comparisons surround
logging. 0x4edfc calls 0x7aab0 and 0x7aafc; for index 1 and index 10,
only policy 1 yields true. Values 0/2/3 or failed helper calls yield zero.
This means the R26 inverse gate permits its branch on a failed policy
read, not that a valid R26 record is guaranteed. R26 additionally checks
source+0x3b7 at 0x4c682. No actual accessor failure observed on MG.

The previously verified historical R22 wrapper at 0x4c66e and R26
wrapper at 0x4c6a6 read these gates. The indices are not BLE opcodes.
The previous global dispatch_gate_policy_mapping_verified=false
remains correct for the full 11-site inventory; this report qualifies
only the named R22/R26 reference mappings.

## Separate research body gates

0x68580 is a second boolean evaluator, sharing the same descriptor
lookup and accessor. For consulted R22 entries 1..6 and 8, successful
value 1 returns true; all other values or failures return zero.
0x6870e calls it for sixteen indexes, writing the seven relevant
R22 values at output+0..6. Index 10 writes output+7; other fields
are not reinterpreted here. Index 7 (named v8) is not called by
this inspected refresh routine.

Both indexed callers of 0x6870e, 0x58502 and 0x5b2dc, pass a pointer
from literals 0x58584 and 0x5b344 respectively, both 0x1009d374.
0x5b2e0 uses literal 0x5b348 = 0x1009c488.
In the output-processing chain, 0x5a08e loads the literal at
0x5a374 (0x1009c8f0), then 0x5a0ac subtracts 0x468 to get
0x1009c488. Continuous instruction inspection through the selection
block establishes that +0xeec..+0xef2 correspond to the seven R22
flags written by 0x6870e. Thus the source-body master is independent
state from the emission-context master.

0x5a1cc checks the body master, 0x5a1d2 checks the v9 flag; the latter
selects 0x68bec, the tag-9 queue path. Otherwise 0x5a3d4..0x5a428
tests flags in priority order 6,5,4,3,2, falling back to tag 1.
The corresponding writers are 0x68a74, 0x689fa, 0x689c8, 0x688dc,
0x6887c and 0x687ec. Previously verified internal fallback conditions
mean a selected entry is not proof of an emitted tag.
No v8 writer is established.

## Prior physical experiment

PR #575 documents master=2, v4=1 and the other named version
selectors=2 before the bounded enable/restore experiment on installed
50.44.1.0. Master=1 received a correlated stored-value readback.
Under the pinned reference truth table, if BOTH internal evaluations
successfully read that enabled pattern, the R22 emission gate is true
and the body dispatch selects tag 4. This is conditional static
prediction, not observation of the installed firmware's internal flags.
Both baseline and enabled histories were stale identical replay, so
no physical R22 generation or tag selection can be inferred.
Do not repeat SET experiments just because static evidence improved.
The outstanding physical requirement is fresh durable ordinary sync
and actual CRC-validated R22 acquisition.

## STRAP integration and validation

Add a read-only Python reference evaluator and expose its policy
metadata through the existing offline CRC audit metadata. Distinguish
explicit accessor failure (None) from a missing readback (not a
complete snapshot). Keep body and emission inputs separate.
Five isolated unittest methods passed locally, including 25 emission
combinations, 128 body boolean combinations, the prior policy pattern,
failure/missing separation, and reference-only metadata. Exact tested
new blobs e91e3a775a2020d2eb48e8c1d73e8048d1702057 and
75dd947076b66c345317456bebeb7123be07b60f. Combined repository and
native CI pending; metadata integration test added but not run locally.
No production decoder gates, BLE writes, security changes or
physiological algorithm modifications. R19/R24/R25/R28 writers and
R22 tag 8 remain unresolved; installed-firmware equivalence not proven.
