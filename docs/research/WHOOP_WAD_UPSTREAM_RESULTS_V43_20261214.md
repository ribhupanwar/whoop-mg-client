# V43 — actual upstream replay and classification boundary

Owner executed V42; read complete 36884-byte wad-ipa-upstream-v42.log in three contiguous bounded windows. SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Five seeds; three predecessor rounds returned 6, 2 and 0 new candidate spans, respectively, no parent cap. Each round inspected 3396011 aligned relative constant words, zero reported section failures, and visited 871926 chained slots. This is bounded static coverage, not a complete runtime call graph.

## Verified incoming adapters
Fresh complete Capstone reads on the actual owner-provided bounded windows:
- 0x107ee9dbc (96 bytes) saves supplied x0, extracts two words from x20, reads allocation size at 0x109cbf06c, allocates async context, forwards supplied x0 and the extracted two words, tail B at 0x107ee9e18 to 0x107ee9a70. The previously established async request path starts from preexisting input rather than calculating a sport.
- 0x106487918 (272 bytes) receives x0..x6; calls two Foundation Date Objective-C bridging operations and one String bridging operation, allocates task using the word at 0x109bc4884, forwards arguments and the bridged values, and tails B at 0x106487a24 to 0x106487278. Input adaptation, not evidence of original sport inference. No matched direct incoming reference to either adapter in this census.
- 0x107eede20 (516-byte span, first 512 bytes disassembled; four-byte tail not inspected) shares copy helper 0x107ee9e1c with the detected request continuation and detected model decoder. Named imports and direct instruction inspection confirm URLRequest initialization, header setter, JSONEncoder construction and encode at 0x107eedf88, HTTP body setter at 0x107eedfe0, HTTP method setter at 0x107eee000. One direct caller 0x107eee038. This is request-body construction; exact endpoint and complete type identity/dispatch association remain unverified. Shared helper use alone is not a classifier path.

## Relative async leads
Two actual relative references plus following words agree with observed allocation-size reads:
- 0x109cbf068 -> 0x107ee9a70; following 0x109cbf06c = 320 (0x140).
- 0x109bc4880 -> 0x106487278; following 0x109bc4884 = 528 (0x210).
These are strong static async-function descriptor candidates, not independently qualified ABI structure identities or argument sources. Other candidates at 0x109cbf060 -> 0x107ee9dbc (following word 32), 0x109bc48d0 -> 0x106487918 (112), and Codable conformance-adjacent 0x109cc2d10 -> 0x107f48604 (65536) must not be promoted as descriptor records merely because a signed relative offset matches.

The parallel existing wad_ipa_async_provenance_v42.cjs at f916cf96873dc61b288544f6351efb24d2fee821 already specifically scans these descriptor candidates and reverse references, including additional data sections. Its owner execution has not appeared in the diagnostic list. Do not add another overlapping scanner. If desired, run this single remaining bounded descriptor follow-up and stop expanding the submission path if no argument producer is qualified.

The earlier IPA activity-index report was also re-read: original ActivityClassifierCoreML has model/classes/centroid fields, and ActivityDetectionPreferences separately has auto_detect_workout and auto_classify_workout. Neither establishes a link from the strength-related classifier asset to general workout prediction. Firmware normal hardware gait source is already verified separately in #627. Original general classification and exact automatic workout start/end remain unresolved. No native code or scoring change, no new physical data, no vendor network execution. Keep #640 draft; no original-classifier parity claim.
