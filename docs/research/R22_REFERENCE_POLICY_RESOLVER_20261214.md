# R22 reference policy resolver and physical readback

2026-12-14. Pinned expanded firmware 50.41.1.0 SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Addresses below are base-zero file offsets (not a verified runtime memory map). Named stored-value semantics from NOOP 50.42.1.0: https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_CONFIGURATION.md (retrieved blob 7da85e6b20cd9cd0581b6d9c087ace576c0e6207). The actual 50.44.1.0 runtime configuration resolver is not independently recovered.

## Direct preparation evidence

The retained hash-bound rebased decompilation of function file offset 0x58dd8 and new Thumb disassembly agree. At 0x5a1cc the caller loads byte [r4+0xeec]; a zero branches to 0x5a1e8, bypassing all R22 preparation. Nonzero reads the adjacent highest priority byte [r4+0xef2] and uses output+0x314 as the tagged body. If that byte is clear the branch at 0x5a1dc goes to the descending preference chain.

| File check | Internal boolean offset from r4 | Writer file offset | Prepared path |
| --- | --- | --- | --- |
| 0x5a1d2 | 0xef2 | 0x68bec | 9 |
| 0x5a3d4 | 0xef1 | 0x68a74 | 6 |
| 0x5a3e4 | 0xef0 | 0x689fa | 5 |
| 0x5a3f4 | 0xeef | 0x689c8 | 4 |
| 0x5a404 | 0xeee | 0x688dc | 3 |
| 0x5a414 | 0xeed | 0x6887c | 2 |
| 0x5a424 | fallback | 0x687ec | 1 |

The direct branches and stored tag bytes corroborate the reference preference order. Writer 0x688dc tests source+0x370 and +0x438; both zero branch to tag-2 writer at 0x688fe. Writer 0x689fa calls 0x68ec4 and requires result exactly 1 at 0x68a0c; otherwise falls back to tag 4 (reference 0x689c8). The retained decompilation of writer 0x68bec includes a queue exhaustion branch to tag 4, consistent with NOOP's version-9 fallback. The envelope writer 0x4f7e0 stores revision 22 at frame+9 and copies 163 bytes from source+0x314 at 0x4f828..0x4f836. Preparation, queued data availability, and publication are separate. Named configuration-to-boolean initialization and the independent publication caller on this pinned image remain unresolved; function/xref queries returned busy. In particular, do not treat every nonzero stored ASCII policy as a true internal byte. The version-8 named setting remains outside the proven selection chain.

## Physical control response replay

Independently replayed original command_tx full frames and FD4B0003 raw notification chunks from three complete retained 50.44.1.0 MG baseline captures (196961 bytes, same corpus as R22_CAPTURE_WINDOW_EVIDENCE_20261214.md). Verified both CRCs, outbound request/inbound response markers, exact named request revision and padded key, command echo 0x80, origin sequence, success result, exact reply shape, echoed key and ASCII tri-state with zero suffix. Nine verified requests and nine verified responses in each session, 27/27 matching in total, zero CRC failures, mismatches, unmatched replies, repeated request IDs, unanswered requests or pending bytes. All results match the recorded readback markers: master 2, v4 1, other six version preferences 2, inverse PIP R26 key 2. The reference projection is master not permitting R22 preparation; conditional selected preference 4; inverse R26 publication permission true. These are reference interpretations only. Prior data-channel replay in those sessions found 90 R18 observations (60 distinct), zero R22. Neither readback nor absence proves effective runtime state. No live setting changed.

## Integration and validation

Pure resolver added to the existing opt-in Windows GET-only readback report. Separates conditional priority, master gating, reference fallback, inverse PIP permission, unresolved v8, zero storage-fallback caveats, unknown values and runtime/emission verification. Missing higher-priority values are not assumed false. Existing GET allowlist, request bytes, transport handling and lifecycle unchanged. Six isolated Python unittest methods passed against the exact new module and test blobs, including 2187 combinations of master and six known preferences. Added assertions to existing bridge fake-device readback lifecycle test, which still requires only the original GETs; full lifecycle test/CI not executed locally. The separate owner-controlled acquisition experiment in PR #575 is not modified or activated. No firmware installation, setting write, production decoder, raw history or physiological formula changes.

## Live follow-up: shared raw flag block

R22_SHARED_FLAGS_AND_RESET_CALLERS_20261214.md establishes the static eight-byte flag block at 0x1009d374, including the shared tag-5 selection/processing override byte at 0x1009d378. The raw processing suppression byte at 0x1009d37b has no independently verified named persistent key mapping. Preparation and publication remain separate, and this does not change the qualified GET-only reference resolver.
