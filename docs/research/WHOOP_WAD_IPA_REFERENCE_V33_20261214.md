# WAD V33 — first actual SIP executable reference census

Owner executed the pinned V31 Node scanner with all eight synthetic fixture groups passing and SCAN COMPLETE. Read the entire 2850-byte wad-ipa-xrefs.log through STRAP-PC. Report identifies executable size 218610240, SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e, 671160 linker starts, 13 exact targets. Three uncapped adjacent ADRP/ADD pairs:

| Target | Instruction pair | Linker span |
|---|---|---|
| SIP upload string 0x109e84190 | 0x101c381fc / 0x101c38200 | 0x101c381e0..0x101c38244 |
| Spectrum Information Packet label 0x109e6f3a0 | 0x1018a336c / 0x1018a3370 | 0x1018a3320..0x1018a34d0 |
| UploadSipDataRequest descriptor 0x10a985024 | 0x101c37f1c / 0x101c37f20 | 0x101c37efc..0x101c37f34 |

Ten remaining targets returned zero matches under the limited direct encoding recognizers. No proof of absence or runtime invocation. Adjacent address materialization in text is stronger than a string alone but does not establish an actual network call or sport-classifier execution. Reused hash-verified Ghidra job 95754227e5b446b58961e3202f3594c1; function reads at all three linker entries and xrefs at two entries failed, not zero results.

Reinspected retained ipa-activity-index.log: 0x109f9aa90, 0x109f9ab20 and 0x109f9aae0 each have one adjacent reference at 0x1077f6260, 0x1077f633c and 0x1077f6360 respectively. These are activity-detection-related string references, not proof of classifier location. The separate sport-result log identifies NewWorkoutDTO accessor as a tiny metadata accessor with tail branch. Do not equate accessors with business logic.

## Follow-up tool

wad_ipa_trace_v33.cjs reuses V31 Mach-O layout validation, checks exact size/SHA, verifies the three observed linker entry candidates, inspects nine fixed reference sites, enumerates static incoming direct B/BL encodings, retains up to twelve distinct uncapped caller windows and enumerates a second direct-caller layer. Each local code window is aligned and at most 512 bytes; its exact extent, containing linker span, truncation, direct targets and indirect branch register candidates are reported. Private diagnostics contain the small targeted code windows to permit bounded disassembly by the owner's bridge, not a full executable, model weights, keys or account data. Do not commit private report or raw bytes. Cap counts and unknown coverage remain visible. Seven synthetic fixture groups executed in JS; standalone Node CLI and actual V33 binary execution pending. V31 real execution is verified, not V33.

Run with both V31 and V33 files in same local directory:

    node wad_ipa_trace_v33.cjs --self-test
    node wad_ipa_trace_v33.cjs PATH_TO_EXTRACTED_WHOOP_EXECUTABLE

No band connection, vendor API request, firmware writes or production scoring change.
