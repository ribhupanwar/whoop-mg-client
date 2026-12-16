# WAD V41 — actual V40 request provenance and focused witness trace

Owner executed V40. Read all 190672 bytes of wad-ipa-request-provenance-v40.log in twelve contiguous windows. Pinned executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e; 671160 linker starts. Eleven nominal types, 77642 conformance records, 17 nominal matches, 17 resilient-relative function candidates, five unqualified flag-zero conformances. Both format-6 chained-fixup segments parsed; 871926 visited slots and 20 selected local target slots. No skipped multi-start pages or unsupported segments.

## Qualified evidence
- PostActivityDetectedRequest declares activityDetected and validServerCodes. Its flag-zero conformance descriptor is 0x109cbf6dc and witness pattern address is 0x10bfc4820. One static ADRP+ADD_SLOT_ADDRESS candidate at 0x107ee9b24 (192-byte linker span starting 0x107ee9a8c, ending 0x107ee9b4c). This constructs a table address, not proof of calling a witness, HTTP request execution or classification. V40 deliberately excludes slot-address-only hits from ranked inbound spans, so this important lead needs direct focused inspection.
- PostActivityWithIdRequest has analogous flag-zero conformance descriptor 0x109bc4c8c, witness pattern 0x10bf28c60, one slot-address reference in span 0x1064872e8.
- ProcessNowTriggerMetadata accessor 0x101c5ec10. It has 23 direct BL references. The ready-to-upload constructor candidate 0x101c61aa0 imports Combine map/filter/merge/debounce/sink and Date; 0x101c64ed8 imports PassthroughSubject.send and Date. These are sync/publisher leads, not sensor classifier math.
- 36 inbound spans ranked, 32 selected. Twelve SIP body-helper callers are HTTP request construction leads. Neither request descriptor nor accessor has a direct matched reference under the V40 census. No absence claim: indirect Swift calls, non-adjacent instructions and inlining remain possible.
- Ghidra direct read at 0x107ee9a8c failed again. No runtime or new physical observations.

## Focused tool
wad_ipa_request_witness_v41.cjs, commit 9f4dbf72b3867942da7a986dab8c3f8df46d08fb, reuses the hash-pinned V40 readers. Validates each selected witness table header against the known conformance descriptor via actual local dyld chained rebase membership; adjacent exact code-start pointers remain candidates with unverified table extent. Inspects the two excluded slot-reference spans, relevant sync controls, NewWorkoutDTO bodies and bounded nearby callees. Resolves named classic imported symbols through up to four unconditional ARM64 tail-branch veneers. BL, cyclic and non-branch paths are not promoted. Includes bounded private executable windows (maximum 512 bytes per span) for direct disassembly, with explicit truncation and no raw account or sensor data. Keep the resulting local report private; never commit it. Six new synthetic fixture groups passed against the new function definitions in JavaScript; full pinned-image run and standalone Node CLI pending.

Run:
    node tools/research/wad_ipa_request_witness_v41.cjs --self-test
    node tools/research/wad_ipa_request_witness_v41.cjs EXTRACTED_EXECUTABLE > PRIVATE_DIAGNOSTICS/wad-ipa-request-witness-v41.log

No band connection, vendor calls, production changes, or original multi-sport classifier recovery claim. The actual sportId/interval producer remains unverified.
