# Full pinned-image dispatch scan and direct emission block

2026-12-14. Owner executed the combined batch from commit fd82edaa.
Read back all 23203 bytes of firmware-dispatch-full.log via STRAP-PC.
JSON reports 1734960 bytes, exact pinned SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80,
all seven revision controls, seven metadata call controls, seven
direct writer call controls and twelve checksum controls matched.
No candidate-group truncation was reported. Static 50.41.1.0
reference only; installed firmware equivalence is not proven.

## Direct dispatch block

Full-image encoding scan identified eleven additional BL candidates to
the seven known wrappers; no pointer-word, literal-load, materialized
address or register branch candidates under the scanner's bounded
recognizers. All eleven BL sites were corroborated by continuous
Thumb reads in the block 0x4c55e..0x4c770. Gate loads are byte reads
from r4, each followed by a zero-branch that skips that emission.
All sites allocate 0x8a4 bytes via 0xa3c7c, pass wire type in r1,
the sequence word at context+0x30 in r2, context+0xec in r3,
then submit the result to 0x9830c. The allocation selector in r2
before the allocator is 0x4b for history and 0x50 for live.

| Revision | Route | Context gate | Gate load | Wrapper call | Handoff call |
|---|---|---|---|---|---|
|18|0x2f|0x7a|0x4c55e|0x4c588|0x4c58e|
|20|0x2f|0x7b|0x4c592|0x4c5b6|0x4c5bc|
|20|0x2b|0x78|0x4c5c0|0x4c5e4|0x4c5ea|
|21|0x2f|0x7c|0x4c5ee|0x4c612|0x4c618|
|21|0x2b|0x79|0x4c61c|0x4c640|0x4c646|
|22|0x2f|0x7d|0x4c64a|0x4c66e|0x4c674|
|26|0x2f|0x7e|0x4c678|0x4c6a6|0x4c6ac|
|16|0x2f|0x7f|0x4c6b0|0x4c6da|0x4c6e0|
|16|0x2b|0x76|0x4c6e4|0x4c70e|0x4c714|
|17|0x2f|0x80|0x4c718|0x4c73c|0x4c742|
|17|0x2b|0x77|0x4c746|0x4c76a|0x4c770|

R26 additionally reads the pointer at context+0x104 and requires
its byte+0x3b7 nonzero (0x4c67e..0x4c686).
R22 uses context+0x104 as its stack-passed source pointer.
The sequence word increments once at 0x4c774..0x4c778, after
the block; this is not a claim of identical sequence across all
stored records or all runtime producers. Live routes for R18,
R22 and R26 were not identified in this block. These context
offsets are not BLE command IDs or proof of policy write mapping.

## Resolve the scan's three revision-store candidates

- R28 0x6489c: false halfword boundary. Continuous disassembly
  from 0x6486c shows 0x6487e is part of LDR.W at 0x6487c
  (d7f81c24), not MOVS r4,#0x1c. 0x6489c is the second halfword
  of ADDW at 0x6489a (0df25c70), not STRB. Both candidate
  instructions are rejected.
- R19 0x8fcc4: stale immediate association. MOVS r3,#0x13 at
  0x8fcb6 stores the byte at sp+0 at 0x8fcb8. Two intervening
  LDRB instructions overwrite r3; 0x8fcc2 reads [r5,#1]
  immediately before the candidate store to sp+9. The following
  calls build two spans (one-byte opcode and three address bytes)
  and submit them to 0x85cc. Not a proven R19 frame writer.
- R24 0x9b5a2: real STRB of 0x18 into a RAM structure.
  0x9b590 loads a literal pointer, 0x9b592 checks byte+5,
  0x9b59e writes 0x1a to byte+0, then +1 receives 0x18,
  +5 clears and +3 sets to 1. The alternate branch
  0x9b6ac writes byte+0 and returns to 0x9b5a6. The literal
  pointer word at 0x9b6d0 is 0x1011c030 (corrected by direct literal read). No 0x2b/0x2f
  envelope, qualified revision or packet handoff established.
- R25: zero revision-store candidates in the inspected recognizers.
- No unresolved revision argument found at the seven metadata calls.
  None of these observations establishes that a revision is absent.

## Complete checksum candidate disposition

All seven additional BL encodings are real instruction boundaries
and call 0x12694. Direct disassembly establishes the following
local roles, without claiming complete caller semantics:

| Site | Local purpose |
|---|---|
|0x30378|copy preexisting frame body, checksum and compare trailer|
|0x3062c|16-byte body checksum in 28-byte record, type 0x2f revision 0|
|0x34938|update existing frame timestamp fields then recompute CRC|
|0x34a02|bounded existing frame payload checksum comparison|
|0x34b7a|format-1 type 0x32 event builder, not a sensor revision|
|0x4a474|generic frame payload checksum verification|
|0x4c50a|20-byte inner checksum of separate type 0x28/revision 2 packet|

The last builder is gated by context+0x74; its enclosing allocation
is 0x24 bytes with a four-byte internal prefix. 0x4c4b0 writes
AA01 at allocation+4; +6 receives declared length 24, +8 receives
direction 1, +0xc receives 0x0228 (inner type 0x28, byte 1=2).
Do not confuse decimal revision 28 with hexadecimal type 0x28.

All 19 raw checksum candidates are now assigned local call-site roles.
No additional sensor writer for R19/R24/R25/R28 is qualified.
Ghidra function reads for the emission block returned not_found or
busy; direct disassembly is the supporting evidence.

## STRAP integration

Extend existing offline reference_record_layout helper consumed
by the CRC-validated audit. Count a route observed in the inspected
dispatch block separately from a route not seen there; preserve
all size counters, unexpected routes, and unknown-revision behavior.
Metadata carries eleven state gate and call-site locations.
No decoder acceptance changes, production scoring changes,
BLE writes, firmware modification, or raw private capture commits.

Four local isolated Python unittest methods passed, including
42 route/size fixtures (33 observations on reference routes,
9 observations on routes not seen in this block). Exact tested blobs:
3bc290b6d77169b46344e38f28296074d02fcca2
a5ce06f365b4220240652d99f167b9cb7acea5e9
Full repository and native CI pending. Real wire observations
from previous sessions corroborate R16/R17/R21 live and R18 history
shapes, but no fresh physical R22 or R28 specimen is available.
Remaining investigation: trace state initialization and safe policy
mapping for R22, other serialization families, IPA consumer and
physical wire evidence. R19/R24/R25/R28 and R22 tag 8 unresolved.


## Follow-up: R24 countdown-state candidate resolved

The previously unqualified real STRB at 0x9b5a2 is now rejected as a
revision-field candidate, using independent initialization and consumption
rather than an assumed adjacent route. See
[R24_COUNTDOWN_CANDIDATE_RESOLUTION_20261214.md](R24_COUNTDOWN_CANDIDATE_RESOLUTION_20261214.md).
Raw matches and counts are retained. No R24 serializer absence claim.
