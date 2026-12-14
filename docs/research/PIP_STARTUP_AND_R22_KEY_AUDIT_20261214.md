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
