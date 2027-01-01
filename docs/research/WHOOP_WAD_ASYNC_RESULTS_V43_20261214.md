# V43 supplement — completed async descriptor scan; bounded submission-path stop

Owner completed both V42 scans. Entire wad-ipa-async-v42.log (34899 bytes) and wad-ipa-upstream-v42.log (36884 bytes) read with contiguous offset and length checks. Same pinned executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e; 671160 linker starts. This supplements the concurrent WHOOP_WAD_UPSTREAM_RESULTS_V43_20261214.md; the remaining async scan is no longer pending.

## Async descriptor evidence

V42 selected 18 file-mapped data/reflection sections and examined 8631966 aligned relative words per census. Two relative function references in __TEXT,__const meet observed context size minima:
- 0x109cbf068 -> 0x107ee9a70, following word 0x140 (320); matching actual allocation at 0x107ee9ddc..0x107ee9de4 reading 0x109cbf06c.
- 0x109bc4880 -> 0x106487278, following word 0x210 (528); matching actual allocation at 0x1064879bc..0x1064879d0 reading 0x109bc4884.

These allocation-size corroborations strengthen async descriptor identification, but not ownership or actual invocation. Reverse relative data census found exactly one reference candidate to 0x109cbf068 at 0x109c8f068 (following word 6), none to 0x109bc4880. The one candidate's containing metadata structure and role remain unknown. No selected local chained rebase slots targeted these roots/descriptors; 871926 slots inspected, no unsupported segment or skipped multi-start page. No direct text reference to either candidate descriptor in the restricted encoding census. Four first-layer and two second-layer text candidate spans, no caps. The parallel predecessor scan (six, two, zero) corroborates the termination of this bounded direct path. Neither proves absence of runtime indirect callers.

## Actual instruction verification

Fresh Capstone disassembly of 0x107ee9dbc (96 bytes), 0x106487918 (272 bytes), 0x107eede20 (516-byte span; 512-byte window from +4, omits first instruction), confirms argument forwarding and JSON body construction rather than classification. 0x107eedea4..a8 passes cache policy 0 and double 60.0 to URLRequest initializer (d0 set at 0x107eede94..98). JSONEncoder encode at 0x107eedf88, httpBody setter at 0x107eedfe0, httpMethod setter at 0x107eee000. One direct wrapper 0x107eee038. ActivityDetectedModel decoder and request-related paths share the copy helper; exact HTTP endpoint, runtime request transaction and end-to-end model/dispatch linkage are not claimed. Timeout is not a workout threshold.

## Disposition and next gate

The input wrappers receive preexisting activity information. The original source of sportId and interval is not recovered; general classifier placement, decision thresholds and full session boundary algorithm remain unverified. Do not keep recursively expanding serializers, transport, sync scheduling, or repeated nominal metadata scans and call that original classifier progress. Remaining single data lead 0x109c8f068 requires an independently qualified containing record or concrete new caller evidence. Preserve it as unresolved, not a new speculative implementation. A separate useful investigation requires new evidence, e.g. already retained labeled activity sessions with independent WHOOP result timestamps, an actual classifier asset or executable producer, or verified WAD-related event provenance. No PC band connection requested or performed. No new runtime observation, vendor network request, firmware change, physiological scoring or production change. Keep #640 draft, no original-parity promotion.
