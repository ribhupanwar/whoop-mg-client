# R22 shared processing flags and ring reset callers

2026-12-14. STRAP-PC connection restored; live image inventory again verifies the pinned expanded 50.41.1.0 SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Base-zero Ghidra is complete (1828 functions); complete decompilations and xrefs below were cross-checked with direct Thumb reads. All code locations are file offsets. Numeric RAM literals are statically derived addresses, not live snapshots. Installed 50.44.1.0 equivalence remains unverified.

## Actual startup literals

Direct bounded read of 0x1520..0x153f recovered all words:
- 0x1520 = 0xe000ed08, 0x1524 = 0x49200, 0x1528 = 0xe000ed88.
- Copy source 0x152c = 0x1e7424; destination 0x1530 = 0x10060000 through exclusive 0x1534 = 0x1006950c.
- Zero range 0x1538 = 0x10069510 through exclusive 0x153c = 0x10121b5c.
- Complete R22 state [0x100cecd8,0x100cfffc) is within the observed zero range. Correction from exact literal re-read: both 384-byte scratch blocks at 0x10112434 and 0x101125b4 are also within this zero range; the prior 0x1110... transcription was wrong. This establishes the shown reference reset-path writes, not contents at subsequent calls or a complete memory map. Per-inference scratch initialization remains unresolved. Full original coefficient arrays were not read or exported.

## Two reset paths, not one

Ghidra xref to 0x68ea4: call at 0x602ec in 0x602c8; xrefs to 0x602c8: calls at 0x58342 (0x58340) and 0x60368 (0x60314). Direct 0x602ec calls 0x68ea4, which passes literal 0x100cecd8 to 0x6907c. Clears 0x1324 bytes then stores little-endian halfword 0x438 (1080) at +6; returns one on non-null. The other processing-state initializers in 0x602c8 precede it. 0x60314 has two non-null argument checks, then at 0x60352..0x60368 loads current low/high from input+8 and +12, previous from +16 and +20, subtracts 64-bit with borrow, compares signed difference to 0x493e0=300000 (pool at 0x60534), and calls 0x602c8 only for greater-than. Direct 0x586ac..0x586c4 shows parent 0x58690 moving previous/current pairs into those slots; caller 0x5889e invokes 0x60314. Clock source, units, and wall-clock threshold are not yet established. Do not translate the counter to seconds or treat a history transfer gap as this internal processing condition.

Distinct partial reset at 0x6906c: zero byte +4 and halfword +6 only; all other bytes retained. Its recovered xref is call 0x5a1ba; 0x5a1ac..0x5a1ba tests and clears the byte at literal 0x5a390 = 0x10098d41 before calling it. This precedes 0x5a1c8 processing. On the next permitted normal state-0 processing call, decrement of zero can immediately enter the nonpositive-count branch; do not conflate partial reset with the full 1080-count initialization. No policy command is inferred from either path.

## Absolute shared flag relationship

0x68ed0 complete function decompilation and Thumb confirm gate: input+0x1ef3 == 0 OR input+0x1ef0 != 0; otherwise 0x693d8 is skipped. Its recovered call at 0x5a1c8 passes r0 literal at 0x5a394 = 0x1009b488. Thus processing reads 0x1009d37b and 0x1009d378. If permitted, normal function writes output+0x3b7 based on ring state+4 == 1 and copies the selected 72-byte record to output+0x3b8 only in that case. The skipped branch does not write these fields. This is preparation, not proof of publication.

Read first 49152 bytes of retained hash-bound firmware-sensor-result-v3-20261213-204352-799462.log; mapped parent 0xa1dd8 (file 0x58dd8) resolves the same call, and identifies puVar24 = DAT_000a3374 before the master/preferences checks. Direct literal read at file 0x5a374 gives 0x1009c8f0. The decompiled master check puVar24+0x2a1 (4-byte pointer arithmetic, +0xa84) and preference byte offsets +0xa85..+0xa8a correspond to direct r4-relative checks at 0x5a1cc and 0x5a3d4..0x5a414.

| Static byte address | Directly observed role |
| --- | --- |
| 0x1009d374 | R22 master preparation gate |
| 0x1009d375 | tag 2 preference |
| 0x1009d376 | tag 3 preference |
| 0x1009d377 | tag 4 preference |
| 0x1009d378 | tag 5 preference AND override of processing suppression |
| 0x1009d379 | tag 6 preference |
| 0x1009d37a | tag 9 preference |
| 0x1009d37b | processing suppression input when tag-5 flag is zero |

The raw block is distinct from named persistent tri-state ASCII policies; do not populate it with GET results or claim the last byte is a specific named key. R22 master preparation and the PIP processing/copy path are independent. Master zero does not by itself disable processing; a nonzero tag-5 byte can permit processing even with suppression input set. Tag-5 writer still requires state exactly one or falls back to tag four. The independent R22 envelope publication wrapper 0x4ffa0 returned no xrefs in base-zero Ghidra; absence of recovered xrefs is not absence of callers. Named configuration writers and v8 mapping remain unresolved.

## Implementation and verification

Add whoop/research_r22_runtime.py as a research-only pure projection from explicitly supplied eight raw internal bytes and post-processing state, exact raw signed-gap comparison and separate full/partial reset memory effects on a local copy. No calls from production decoders, physiological algorithms, BLE or capture tools. New regression uses live-observed startup literal values in a synthetic image, checks 6561 raw flag combinations across four state values (26244 cases), exact threshold and signed wrap, reset write sets and invalid input guards. Executed 12/12 isolated Python unittest methods including six existing startup tests. Tested source/test Git blobs 93163bbd567e21257eae6be6e1418d8b700e6442 and 56aeea18cef03c6283c142dcdf772e93fb99ac4d. Not physical firmware execution or a production scoring gate. No live band commands, settings, firmware installation, original data or physiological changes.

## Follow-up

The named-key descriptor-to-internal-preparation mapping and local R22/R26 serializer/dispatch branch predicates are recovered in R22_NAMED_FLAGS_AND_DISPATCH_20261214.md. Actual runtime flag bytes, context flag writers and matching-version physical publication remain unresolved.
