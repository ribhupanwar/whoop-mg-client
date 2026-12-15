# R28 acquisition evidence and direction-aware revision audit

2026-12-14. WHOOP 5.83.0 IPA executable SHA-256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e; pinned 50.41.1.0 expanded firmware SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Reused existing Ghidra projects. Firmware runtime mapping and equivalence remain unverified.

## R28 producer boundary

Existing metadata evidence labels R28 Spectrum Information Packet at IPA 0x109e6f3a0, with the StrapSensorDataEnvelopePacket descriptor 0x10a976d78, UploadSipDataRequest descriptor 0x10a985024 and SIP upload string 0x109e84190. These names do not establish executable body semantics or calibration. Initial xref queries errored; retry for 0x109e6f3a0 completed with zero returned references. Other queries were not resolved. Firmware cross-reference queries for known R18/R20/R26 writers returned zero/one/zero direct references (R20 caller 0x4fd98); the incomplete static mapping cannot establish an R28 dispatch table. No new verified R28 physical payload or writer obtained; no decoder enabled, endpoint contacted, upload performed or acquisition setting changed.

## Direction provenance correction

The Gen5 Format-1 header checksum covers the direction bytes, but FrameReassembler previously discarded the marker before passing inners to CaptureReplay. A valid CRC alone does not prove inbound acquisition. ReassembledFrame now carries the original marker after both existing CRC checks pass. Its direction is inbound for 01 00, outbound for 00 01, unknown for other Gen5 marker values, and not applicable for Gen4. The existing feed API returns exactly the same inners and retains acceptance, length and CRC policies. CaptureReplay carries the metadata in an optional trailing CapturedFrame field; explicit rows cannot attest direction and existing mirror deduplication remains unchanged.

The strict revision_gate_audit report now requires independent CRC and the inbound marker for primary write-predicate counts, separately counts all verified directions and excluded revision-direction observations, and continues separating assertions, failed CRC and synthetic provenance. Direction is evidence, not authentication, unique sensor identity, full source attribution or actual persistence. Other legacy decoder/audit consumers have not been converted to the stricter rule in this change; their behavior is preserved. This does not solve R28 body decoding.

## Validation

12/12 focused Python unittest methods passed using the exact modified framing module, CRC primitives, gate audit, three test modules, and exact CapturedFrame/CaptureReplay declarations in a reduced module (characteristic map and SOF constant supplied). Tested full-file hashes and capture-declaration hashes matched before push. Includes every single split position of a mixed-direction stream, damaged header/payload CRCs, Gen4 absence of direction, unknown markers, notification adapter and explicit mirror provenance, and previously verified native gate predicates. All fixtures synthetic; no new physical R28 result. Whole repository tests, full retained-corpus replay and native CI remain required. No physiological scoring, raw history or firmware security changes.
