# Extended IPA registry and static witness branches

2026-12-14. Owner report ipa-witness-handler-trace-5830.log,
30824 bytes, SHA256 464c3abc6b1fcf04878fdd44c9a0bbc00d6a682360b2aa202f31950712228b58.
Pinned executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
9 conformance descriptors, 9 patterns, 26 executable candidates;
10/10 attempted decompilations complete. The decompiled functions
are getters and an accessor, not the seven unindexed parser candidates.

## Extended type registry

Cross-check ipa-mandatory-parser-leaves-5830.log, exact raw window
0x10188f5b4..0x10188f7e0, 140 words, SHA256
57423650ca6b0a5a6401afe1e3f05b4db1f41bce16604c29c588243cb29fba89.
Stack triples at SP+0x38, stride24, reconstruct 17 rows.
Allocation at 0x10188f738 passes 17; insertion loop terminates at
0x198 bytes. Published global 0x10c0a5b10 at 0x10188f7bc.
Adapter 0x10185149c loads the same global and initializer.
All ten legacy entries match exactly. Seven additional keys:
0x25/0x26 reuse 0x23/0x24 metadata and witnesses, respectively;
0x29,0x35,0x36,0x37,0x38 use additional descriptor pairs.
Static registration is not proof of Gen5 frame admission or emission.

## Static witness branch candidates

Generic dispatch at 0x101847748 invokes the runtime witness at +0x20.
The corresponding raw conformance-pattern slot in all seven legacy
groups is an executable direct branch:

| Type hex | Static slot +32 | Branch destination |
| --- | --- | --- |
| 23 | 10187ca84 | 10187c558 |
| 24 | 10187f7e0 | 10187eef8 |
| 31 | 10189fb48 | 10189f40c |
| 30/32 | 101889a6c | 101888e38 |
| 2b/2f | 1018a1ec8 | 1018a1414 |
| 33/34 | 1019324dc | 10192ede4 |
| 28 | 101964fdc | 101964db0 |

Verified direct getter/descriptor and raw pattern links, not a
runtime-instantiated witness or body-layout proof. In particular
type 0x28 is not revision R28. All body candidates are unindexed
in the provided report. Exact bridge function reads still error.

## Validation and scope

Shared offline reconstruction now supports both registry windows,
including callee-saved register preservation across symbolic getters.
CRC audit adds numeric extended-type correspondence counters only.
10 isolated Python unittest methods passed. Actual owner report
replay reconstructed 17 extended entries, 10 legacy entries and
verified seven getter/pattern/direct-branch paths; three damaged
extended reports rejected. Tested Git blob hashes:
cab067994c1b88db5c3e4cbe7446ed382cd33992
dfd988a9044e4ea182cfaf76ab03f974bb280fa4.
Integration CI not run locally. No production code, admission policy,
physiology algorithm, BLE command or firmware modifications. Actual
R19/R24/R25/R28, R22 tag8 and Type51/52 payload layouts unresolved.
Next extraction must retain executable words even when Ghidra has
not created functions, and resolve static type/field descriptors
before assigning any sensor semantics.
