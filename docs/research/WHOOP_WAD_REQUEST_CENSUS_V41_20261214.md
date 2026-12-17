# V41 supplementary — actual V40 request census and sync coverage

Complete 190,672-byte owner-run wad-ipa-request-v40.log read in twelve bounded contiguous windows and parsed. Pinned WHOOP 5.83.0 SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. 671,160 linker starts, 77,642 conformance records, 17 matches, 17 resilient witness candidates (not necessarily code), five flags-zero conformances, 871,926 chained slot visits, 20 selected target slots. 59 reference rows: 47 direct and five slot references, no reference row capped. 31 fixed plus 32 of 36 ranked inbound spans.

Independent exact report qualification found all five expected flags-zero conformance-pattern address references (see checker). Four reference-owning spans were not in V40 detail results; address-only materializations intentionally excluded by V40's inbound ranking, not evidence of missing functions. Only the ready-to-upload owner appeared through other refs.

| Pattern role | Conformance | Pattern | Reference owner | Site |
|---|---|---|---|---|
| PostActivityDetectedRequest | 0x109cbf6dc | 0x10bfc4820 | 0x107ee9a8c | 0x107ee9b24 |
| PostActivityWithIdRequest | 0x109bc4c8c | 0x10bf28c60 | 0x1064872e8 | 0x106487414 |
| ProcessNowTriggerPublisher | 0x109925d28 | 0x10b59d498 | 0x101c6c158 | 0x101c6c25c |
| ProcessNowReadyToUploadTrigger | 0x109925e2c | 0x10b59d788 | 0x101c6c2a8 | 0x101c6ee40 |
| ProcessNowTriggerSender | 0x109926148 | 0x10b59d970 | 0x101c6c124 | 0x101c6c144 |

All five are address materializations, not demonstrated table dispatch or argument flow. ProcessNowTriggerMetadata accessor has 23 static reference sites. Two large inspected spans (0x101c61aa0, 0x101c6c2a8) contain Combine map/filter/debounce/removeDuplicates/sink plus dispatch scheduling imports; unresolved direct and indirect lists capped. Supports reactive synchronization leads, not exercise detection thresholds. SIP file-to-body helper has twelve direct BL reference sites; no demonstrated link to sport-ID assignment.

The existing parallel V41 witness scanner is preserved and expanded from two to five table-pattern seeds, adding the three sync patterns and exact reference-owner spans. Adjacent table slots remain candidates only; no table extent/requirement-order assertion. New request census checker verifies exact flag-zero conformance, slot, instruction site and prior span presence. Actual report qualification using equivalent exact checks passed five of five. Six checker fixture groups and six existing focus fixture groups executed on the committed function definitions in isolated JavaScript; full Node CLI and private binary V41 execution pending. No vendor network traffic, model extraction, new BLE session or production changes.

Owner-local commands:
    node tools/research/wad_ipa_request_census_check_v41.cjs --self-test
    node tools/research/wad_ipa_request_census_check_v41.cjs V40_REPORT
    node tools/research/wad_ipa_request_witness_v41.cjs --self-test
    node tools/research/wad_ipa_request_witness_v41.cjs EXTRACTED_EXECUTABLE

Keep V41 output in scoped diagnostics, not in repository. General classifier execution location, sport-ID producer and exact workout boundaries remain unresolved. Keep PR draft.
