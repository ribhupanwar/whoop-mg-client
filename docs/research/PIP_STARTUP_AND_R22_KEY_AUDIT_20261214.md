# PIP scratch startup and R22 named-key audit

2026-12-14. Current STRAP-PC tunnel returned NOT_FOUND (not seen for 300 seconds) on both firmware and connection-test requests. No new image bytes, decompilation, runtime writes, or physical measurements were retrieved. The following checker uses previously recorded direct Thumb instructions and exact pinned 50.41.1.0 image identity. It is ready for an owner-local run, not evidence that any target is actually initialized.

The reset path at file 0x14d8 sets VTOR from the pool at 0x1520/0x1524 and reloads SP. At 0x14f4/0x14f6/0x14f8 the PC-relative loads read copy source, destination start and exclusive destination end from 0x152c/0x1530/0x1534, respectively. At 0x1506/0x1508 the zero-loop endpoints are loaded from 0x1538/0x153c. The 4-byte copy runs before the 4-byte zero loop. Both precede the call at 0x1518 to 0x156c. The literal values at 0x152c..0x153c were not available in the retained instruction reads. In particular, do not infer that the shown zero range covers either PIP buffer, or that boot initialization establishes the state at later inference calls.

The checker hash-gates the whole expanded image, checks the retained reset instruction bytes and vector/VTOR anchors, interprets the shown ranges, and counts target overlap. It reports only known-byte counts and a digest when the whole target can be reconstructed under the static file mapping hypothesis. Copied-byte interpretation assumes the established static offset relation for that source range and is not a proof of a complete runtime memory map. Zeroing supersedes copied values. Targets: scratch A 0x11102434 (384 bytes), scratch B 0x111025b4 (384 bytes), R22 ring state 0x100cecd8 (0x1324 bytes). Any unassigned or unmapped portions remain unknown.

For the nine named R22/R26 feature keys, it finds bounded NUL-terminated exact string candidates, aligned and unaligned raw pointer matches, and possible Thumb literal-load instructions (16-bit PC-relative LDR or 32-bit positive/negative literal LDR). These are candidate locations, not verified function boundaries, writers or persistent-to-runtime mappings. There is no inference that a missing string means the feature is unsupported. The runtime and publication flags remain false.

Run locally from the branch:

    python -m whoop.research_pip_startup --image PATH_TO_EXPANDED_IMAGE

Six synthetic Python unittest methods actually ran locally in an isolated directory and passed, including exact retained instruction shape, copy/zero overlap, unknown unmapped input, three Thumb load forms, key suffix rejection and hash guard. Git blobs of the tested sources: fd7daa3ad4609e24971df8473a1e3f5f0b1d6558 and 2bdf1db9440365e766cff8d6d248234d386198e9. Full repository CI and real pinned-image output pending. No physiological algorithm, production wire interpretation, policy write, BLE or installation change.

## Live follow-up

The bridge reconnected on 2026-12-14. The actual five startup range words were recovered and the complete R22 state is covered by the zero loop, but neither PIP scratch block is covered. See R22_SHARED_FLAGS_AND_RESET_CALLERS_20261214.md for exact observed literals, reset callers and the new regression. The initial absence of literal values described above is superseded; scratch contents at inference and named configuration writers remain unresolved.

## Follow-up: boot flags, adjacent wrappers and targeted caller scan

The complete eight-byte internal flag block [0x1009d374,0x1009d37c) lies inside the previously observed startup zero range [0x10069510,0x10121b5c). All eight bytes are assigned zero by that shown boot path; this does not establish the state after later configuration initialization. The direct live reads of the adjacent R26 wrapper at 0x500cc..0x5011c identify revision 26, 88-byte frame, 76-byte inner length, call to serializer 0x4f79e and descriptor writes +0x40/+0x48. R22 wrapper 0x4ffa0..0x4fffe similarly uses revision 22, 188-byte frame and 176-byte inner length. These are staging paths, not proven publication gates. The retained mapped caller at file 0x47644 dispatches internal event 7 with the prepared output pointer; registration at 0x4ae64 alone does not resolve the recipient's dynamic handler. Ghidra xref queries for the wrappers returned busy again, so no new executable caller or persistent-policy writer is claimed.

The existing startup audit now has an opt-in --trace-candidates switch. It scans the pinned image locally for Thumb-2 direct BL/B.W encodings targeting eight known functions, STRB/STRH/STR immediate12 displacements overlapping the two observed flag-block relative ranges, and literal candidates for the eight absolute flag addresses and three observed/derived base pointers. Results are bounded with explicit truncation, never asserted as instruction boundaries or verified runtime data flow. Indirect calls, computed addresses, other store forms and later initialization remain unresolved. The new flag-block coverage is separately reported even without the opt-in scan. No coefficient arrays or private sensor records are emitted. Actual full-image scan must run on the owner PC.

The six Python CI jobs of 186b1cae failed due to importing the startup fixture without the tests package prefix; no production implementation failure was reported in that job log. Commit dc44b78b fixes that import. The corrected exact files plus the new scanner and tests ran with the CI discovery layout/command in an isolated local checkout of the four relevant files: 14/14 passed, tested scanner blob da6714b7ffabcbaa75b095d247bbce0b5f51c063, test blob 84badacdae35f9fc020e28618dbd4422d945c5b0. Full-repository CI is separate. No firmware/physiology/production behavior changed.

From the updated branch on the owner PC, write a shareable aggregate report to the existing diagnostics folder (PowerShell):

    python -m whoop.research_pip_startup --image "C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin" --trace-candidates | Set-Content -Encoding utf8 "C:\STRAP-MCP\diagnostics\r22-runtime-candidates.log"

The image path is the previously documented default; use the actual pinned image path if it differs. The report's candidate offsets require follow-up executable context before any mapping promotion.
