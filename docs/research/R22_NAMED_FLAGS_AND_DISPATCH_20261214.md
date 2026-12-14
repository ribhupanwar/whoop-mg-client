# R22 named preparation flags and local publication dispatch

2026-12-14. Read all 14275 bytes of owner-run r22-runtime-candidates.log (scanner commit 28ce0733), matching pinned expanded 50.41.1.0 SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Nine named strings, one direct branch candidate per each of eight targets, no truncation. The sole wide-store displacement candidate 0x5de2a increments a counter; its base is not established as configuration memory. Followed relevant candidates by live bounded Thumb reads and Ghidra; instruction addresses below are file offsets, not verified live runtime mapping.

## Named configuration-to-preparation mapping

0x7aab0..0x7aac4 computes descriptor static address 0x1b0100 + ID*0x28 for ID <=22 (literal at 0x7aac8); named strings from the full-image report match that table exactly. 0x7aafc reads a typed storage entry and returns success. Complete 0x68580 decompilation and Thumb confirm successful stored value 1 returns true, 0/2 and read failure return false for the relevant IDs. Unknown external GET results are not known storage failures.

The owner report located pointer 0x1009d374 at 0x58584 and 0x5b344; direct 0x584fc..0x58502 and 0x5b2d2..0x5b2dc load it and call 0x6870e. Ghidra cross-references recover all sixteen calls from 0x6870e to 0x68580. Direct stores of first eight bytes establish:

| Named key | Descriptor ID | File string start | Offset from 0x1009d374 |
| --- | ---: | --- | --- |
| enable_r22_packets | 1 | 0x167128 | +0 |
| enable_r22_v2_packets | 2 | 0x167150 | +1 |
| enable_r22_v3_packets | 3 | 0x167178 | +2 |
| enable_r22_v4_packets | 4 | 0x1671a0 | +3 |
| enable_r22_v5_packets | 5 | 0x1671c8 | +4 |
| enable_r22_v6_packets | 6 | 0x1671f0 | +5 |
| enable_r22_v8_packets | 7 | 0x167218 | not read by inspected initializer |
| enable_r22_v9_packets | 8 | 0x167240 | +6 |
| disable_pip_r26_packets | 10 | 0x167290 | +7 |

Other initializer stores: ID11 at +8, ID14 at +9, ID15 at +10, ID17 at +11, ID19 at +12, ID20 at +13, ID21 at +14 and ID22 at +15. No additional named semantics inferred. V8 descriptor identity does not prove support/absence in other paths. PIP processing uses suppression=0 OR tag-5 preference nonzero; R22 master is independent.

## Separate local publication branches

Direct BL candidates 0x4c66e -> 0x4ffa0 and 0x4c6a6 -> 0x500cc independently verified with executable context.
- R22: 0x4c64a reads context+0x7d, 0x4c64e skips if zero. Otherwise allocates message at 0x4c65a, reads prepared pointer context+0x104, supplies outer type 0x2f and calls wrapper at 0x4c66e, then internal dispatcher 0x9830c at 0x4c674.
- R26: 0x4c678 reads context+0x7e, 0x4c67c skips if zero; 0x4c67e..0x4c686 also checks prepared pointer+0x3b7 nonzero. Same allocation and outer type; wrapper call 0x4c6a6, dispatch call 0x4c6ac.
- Context initialization path at 0x4adcc stores 0x00010000 at +0x7c and zero at +0x80, making shown defaults +0x7d=0 and +0x7e=1. Later context flag writers, upstream conditions, subscriber retention and physical delivery are unresolved. Do not equate context bytes with named preparation flags.
- Base-zero Ghidra containing-function lookup for 0x4c66e returned not_found; full-image candidate census plus direct instruction reads establish these local branches. No actual emission or 50.44.1.0 equivalence claimed.

## Scratch pointer correction

The prior audit used mistranscribed addresses and therefore found no raw pointer matches. Exact re-read: file 0x7d260 bytes 34 24 11 10 = 0x10112434; file 0x7d2ac bytes b4 25 11 10 = 0x101125b4. Both 384-byte regions fall entirely inside the observed boot zero range [0x10069510,0x10121b5c). Zero-region SHA-256 a1a4f5721c1c4610af7f71078f3a68c330536d679803b0e0507ee8dc10c5dfca. This is computed startup write coverage, not measured RAM or per-call initialization. Corrected scanner and fixtures are handled in a separate commit; old no-coverage conclusion is superseded.

## Integration and validation

Read-only preparation projection added to the existing qualified GET report; separate raw-byte local dispatcher helper. Retain legacy 50.42 R26 permission for compatibility, not as the independently verified 50.41 dispatcher gate. Eight isolated CI-style Python unittest methods of this configuration/integration change passed locally, covering 19683 named-policy combinations, 64 raw local-gate combinations, unknown and invalid inputs, and qualified GET separation. Tested blobs c90f3e6339b9a6b5ebe9ec6895fa56871bd85d1d, 9d035e3f09fa86188349dfcbe5862f50c8ba9314, 158398dfe7134e3bc46798649942ce27ff8819a6, 8f794616e558488e9f2c623a4cdf3c4b49493a33. Prior 28ce0733 all four workflows passed; latest GitHub PR state dirty. No merge, no physical execution, no band commands, policy writes, firmware install, coefficient export or production physiological algorithm changes.

## Follow-up: publication context writers recovered (2026-12-14)

Bounded direct Thumb reads on the pinned reference locate initial and refresh writers. Earlier unresolved-writer statements above are superseded for these specific paths.

- Constructor 0x4adac stores the default word 0x00010000 at context+0x7c (R22 flag +0x7d=0, R26 flag +0x7e=1). This is an initial default, not a policy read.
- Handler entry 0x4ca6c loads the event halfword at 0x4ca6e and preserves context in r4. Event 1 is selected at 0x4ca8e..90 and reaches 0x4cba8; 0x4cbfa reaches 0x4cc48 whether the preceding 0x7add0 read succeeds or the error-handling path finishes. At 0x4cc48/4a, ID 1 is passed to 0x4edfc, and 0x4cc4e stores the result to context+0x7d. At 0x4cc52/54, ID 10 is passed to the same resolver; XOR 1 at 0x4cc58 precedes the store to context+0x7e at 0x4cc5c.
- The handler subscribes to internal event 0x1a at 0x4cc80..84. At 0x4ca88..8a this event selects the refresh path 0x4ccec. The same ID 1 resolver call at 0x4ccf2 and write at 0x4ccf8 refresh +0x7d; the ID 10 call at 0x4cd5a, inversion at 0x4cd5e and write at 0x4cd66 refresh +0x7e. The subsequent compare/logging branches do not condition these stores. No external command/event mapping is inferred.
- Resolver 0x4edfc calls the bounded descriptor lookup 0x7aab0 at 0x4ee0e, and the typed storage reader 0x7aafc at 0x4ee1a. Read failure returns zero. Successful value 1 returns the success value (1 on inspected storage success path); value 2 returns zero; successful value 0 returns zero for IDs 1 and 10 (including the 0x4eefc move of the zero value). Invalid values take the error/fallback path. This proves named master and inverse suppression mappings, independently of preparation writer 0x6870e.
- R22 local dispatch at 0x4c64a checks +0x7d; R26 at 0x4c678 checks +0x7e AND a nonzero prepared record byte +0x3b7. Tag-5 can override processing suppression without making the R26 dispatch flag true. These are static local branch predicates only; preceding conditions, actual refresh timing, subscriber retention, fresh record generation, and installed 50.44.1.0 equivalence are not established.
- Ghidra returned no references to 0x4edfc and only one caller of 0x7aab0, omitting the directly observed 0x4ee0e call. Therefore the indexed xref coverage is incomplete; no negative conclusion about other v8 consumers is justified. ID 7 is absent from the inspected preparation and publication callers, not proven unused globally.

Add a distinct qualified GET-only 50.41 publication projection; unknown GET remains unknown, rather than assuming the firmware experienced a storage read failure. Context flags are conditional on the corresponding reference resolver reading the supplied values. R26 local gate is unknown if its context permits dispatch but the prepared byte was not supplied. Retain legacy fields and runtime/effective-emission false; add explicitly true static mapping evidence field. No changes to policy writes, BLE, physiology or production decoding. Isolated local CI-layout discovery executed 15/15 methods including the five new tests (64 policy/prepared-byte cases, unknown/invalid input, GET qualification and tag-5 override separation), six existing config tests, two GET integration tests and two pointer tests. Tested modified/new source blobs bbc7bf868d165c9e642b844938b37dbbf23e7e68, 82dc8ea63f93935a7a1125308b42156965dc1f7f and 605fd126b8a4ad6d75bc38d59e49545f4ee0e065. Full CI pending.

## Combined owner-local follow-up

To address incomplete Ghidra reference coverage and avoid separate owner-local runs, add whoop/research_r22_batch.py. It hash-gates the image using the startup inspector (including exact scratch literals), includes the existing candidate report, and separately enumerates Thumb BL/B.W/B.n encoding candidates to 0x68580, 0x4edfc, 0x7aab0, 0x7aafc and 0x6870e. For the two Boolean resolvers it checks immediately preceding MOVS/MOVW immediate candidates to r0; for descriptor lookup it checks r1. ID 7 adjacent counts are not an exhaustive descriptor consumer search. Raw halfword candidates may overlap data or other instructions; indirect calls, other immediate forms, nonadjacent definitions, copied/computed arguments, and actual runtime use are not certified. All candidates are capped at 128 per target with counts and truncation.

The same local batch invokes the existing pinned-image PIP synthetic probe on original local weights/biases, reports only the existing tensor geometry/digests and synthetic output digests/MSE, and retains independent startup/census results if the numerical candidate fails. No firmware bytes, coefficients, private measurements, or actual inference equivalence exported. It does not run the firmware itself. Four additional isolated unittest methods passed (observed branch encodings plus synthetic ID 7 cases, truncation, hash guard and mocked numerical orchestration/error handling); tested blobs c790bb8e9fef3d97ba7e9845c5cd7e61bf0e216b and 932eb2ee54e747aa9ff571ed45b92df929426791. Actual pinned-image batch execution is owner-local and pending. No changes to production algorithms or live band settings.

Run from an updated detached worktree using the already established pinned expanded image path:

    python -m whoop.research_r22_batch --image "C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin" | Set-Content -Encoding utf8 "C:\STRAP-MCP\diagnostics\r22-batch-evidence.log"

The resulting aggregate report can be reviewed over the existing diagnostics interface. The batch is read-only with respect to firmware and band; the shell writes the requested diagnostic report only.
