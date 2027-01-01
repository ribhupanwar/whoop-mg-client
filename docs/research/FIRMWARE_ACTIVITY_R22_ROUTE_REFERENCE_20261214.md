# Firmware activity-side R22 routing and reference evidence — 2026-12-14

Reference expanded firmware 50.41.1.0 SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Addresses below are file offsets; static mapping +0x49000; live runtime mapping and exact 50.44 equivalence not verified.

## Dispatcher and producer chain

Direct fresh Thumb reads 0x5a1a8..0x5a1e8 and 0x5a3d4..0x5a428, corroborated by the retained rebased 0x58dd8 report, establish master byte [r4+0xeec] and the following first-selected branch order when enabled:
- +0xef2 -> 0x68bec (queued optical manager, may fall back to tag 4).
- +0xef1 -> 0x68a74 (tag 6).
- +0xef0 -> 0x689fa (tag 5 when helper succeeds, otherwise tag 4).
- +0xeef -> 0x689c8 (tag 4).
- +0xeee -> 0x688dc (tag 3).
- +0xeed -> 0x6887c (tag 2).
- otherwise -> 0x687ec (tag 1).

The destination pointer is signal output +0x314 (0x5a1d6). This is a priority decision tree, not proof of command payload mappings, simultaneous packet generation or permission to alter settings. The 0x58dd8 processing routine is called from file 0x47644 (retained rebased 0x90644, call file 0x476fa), and R22 tag-6 invocation at 0x5a3de is corroborated by the fresh Ghidra xref. Upstream context-population and sport/gait producers are still unlocated. No arbitrary firmware or BLE writes were performed.

## Tag 4 duplicate metadata

Fresh complete decompilation and Thumb at 0x689e4..0x689f4 show the same context +0x1a12 u16 copied to body +0x7e and +0x92 (inner 139..140 and 159..160). Context +0x1a16 is copied to body +0x96 (inner 163). The tag-6 writer copies those same context fields at inner 15..16 and 171, in addition to the raw gait byte at 17, three raw axis counters 168..170 and zero-extended byte at 172..173. No same-timestamp or cross-record freshness assumption. Tag 4's two words can be compared inside a single record; a mismatch remains raw diagnostic evidence, not a rejection condition.

## Tag-6 counter arithmetic

Fresh Thumb 0x68aa2..0x68ac6 sums the signed int16 samples already in the output buffer, then uses **UDIV** by 25. Only afterwards does the 0x68ae6 loop overwrite the samples. 0x68b06..0x68b3a uses 32-bit subtract, low-32-bit multiply and product sign bit; the previous centered value starts at zero. Consequently a simple signed mean/current-window zero-crossing reconstruction is not equivalent, even for the same current samples. For example a synthetic alternating +1/-1 current block with prior zeros yields 24; with prior +2 yields zero. Prior -1 and current -1 can yield 24 because the observed arithmetic wraps. These are synthetic instruction-reference results, not physical cadence or observed device behavior. Previous output buffer contents are unknown and not assumed to equal a preceding wire record.

## Implementation and validation

Add independent Swift/Python raw reference views for tag 4/6, native latest-tag diagnostic integration and Python counter reference function requiring explicit prior output. Do not merge this into the scoring path, change wire acceptance, raw persistence, or replace the existing #639 raw tag-6 and optical diagnostics. Three Python synthetic tests and an isolated Swift compile/assertion harness were executed locally; native XCTest and full CI remain pending. No new confirmed physical R22: latest completed available 50.44.1.0 activation log 010059 reports 30 historical R18 and no R22. Neither gait/sport labels nor model callers recovered. The owner-run Ghidra index reports remain absent from the shared diagnostics inventory. No claim of a complete sport classifier.
