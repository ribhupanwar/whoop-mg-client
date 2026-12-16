# V60 — actual original sport contract scan

Read complete 55912-byte wad-ipa-sport-contract-v56.log from scoped PC bridge (replaces previous ENOENT log). Parsed STRAP_WAD_SPORT_CONTRACT_V56 with program SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e, consistent with pinned WHOOP 5.83.0 executable. This is an owner-local scanner result, not independent rehashing of the private binary. 31519 nominal entries, 31510 unique nominal candidates, 9737 imports, 671160 linker function starts. Direct nominal conformance census 77642 records, zero invalid in the report, 3897 unsupported type-reference kinds; nine selected conformances. Chained fixups format 6 in two segments, 871926 slots visited, all 28 requested slots resolved; zero unsupported segments or skipped multi-pages. Separate reference fixup pass found five slots. The eighteen selected reference targets and eight caller candidates were not capped.

## Actual contracts and executable evidence

| Type | Descriptor | Verified field representation |
|---|---|---|
| __C.WHPSportId | 0x10a91770c | rawValue, Swift Si (Int) |
| WhoopCoreDetails.ActivityTypeResponse | 0x10aa37cfc | activityType, Swift SS (String) |
| Whoop.GetSportsListRequest | 0x10a91e6fc | url, optional Foundation.URL (Sg + named zero-addend URL descriptor bind) |

WHPSportId has six selected wrapper-related conformances: _HasCustomAnyHashableRepresentation, RawRepresentable, _SwiftNewtypeWrapper, Equatable, Hashable and _ObjectiveCBridgeable. Accessor 0x10009ff64 has four ADRP_ADD references, including wrapper conformance setup candidates at 0x10009eaf0, 0x1000a0398, 0x1000a03c4 and 0x1000a03f0. No evidence of selecting an ID from motion. No numeric taxonomy values recovered by this scan.

ActivityTypeResponse Encodable conformance 0x109c4d7b8 resolves encode(to:) witness 0x107185fe0; Decodable conformance 0x109c4d7e0 resolves init(from:) witness 0x107185eb8. Both exact linker starts. Encode span 240 bytes with keyed container and String encode calls (0x10718607c, 0x107186094); decode span 296 bytes with keyed container and String decode calls (0x107185f58, 0x107185f70). The report proves a String codec, not that this is the auto-classifier output, or which request/endpoint supplies the value. Accessor 0x107185cb8, both codec entrypoints and the encode conformance have zero direct/slot hits in the selected census. Decoder conformance descriptor referenced at 0x10714845c, owner 0x107148444, calls swift_getWitnessTable; a conformance setup route, not an established predictor. 

GetSportsListRequest conformance 0x1097adde8 points to local protocol descriptor 0x10a96f2e4, consistent with the earlier request-contract investigation. Pattern 0x10bd173c0 has qualified conformance pointer header but no qualified linker-entry prefix. Accessor 0x10022c618 referenced by BL at 0x1000be450 (owner 0x1000be434) and ADRP_ADD at 0x1000bf838 (owner 0x1000bf834). 0x1000be47c has a pattern slot-address reference at 0x1000be570 and indirect BR at 0x1000be59c. No verified exact request method, response mapping, endpoint or ID selection path follows from these bounded references.

Attempted fresh Ghidra function reads at 0x107185eb8, 0x107185fe0, 0x107148444, 0x1000be47c, 0x1000bf600 and 0x1000bf7fc. All six returned tool execution errors, not a verified absence of code. Do not claim live decompilation or a complete call graph. The contract report is the actual new evidence. No demonstrated link between these three roots, original general sport predictor, exact start/end, or exclusive execution location. No further repeated metadata or same-archive scans justified without distinct producer evidence. Existing multi-source recovery guard remains unchanged.

No code/model extraction, production code, firmware, BLE, data/database writes, classifier changes or native test run. Keep #640 draft.
