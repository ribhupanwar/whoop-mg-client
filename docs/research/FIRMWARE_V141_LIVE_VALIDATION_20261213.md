# STRAP-PC 1.4.1 live validation and optical replay parity — 2026-12-13

## Verified bridge results
- STRAP-PC reports version 1.4.1, Ghidra 12.2 ready; repository writes remain disabled. The owner reported 47/47 installer regressions and passing local read-only smoke tests.
- Live MCP firmware Ghidra status: complete, 1,828 functions, SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
- Firmware 50.41.1.0, whole-file base-zero import. Addresses below are Ghidra import addresses, not verified runtime addresses.
- Full function decompilations: 0x4a4ec (format-1), 0x4a558 (format-2), 0x4a5c4 (dual response serializer), 0x126f0 (reflected table-based 16-bit checksum with initial 0xffff), 0x12694 (wrapper), 0x126f8 (hardware-assisted 32-bit checksum). The format-2 response branch starts with 0x40/0x01 and uses a different inner structure. Shared checksum routines do not by themselves establish the table polynomial or peripheral configuration.
- WHOOP 5.83.0 build 805928 IPA: hash-verified reused 210,741-function project. Live decompilation and xrefs work. Query 0x10182b500 resolved to FUN_10182b3f0, with a truncated result. V21 metadata xrefs remain data references, not executable serializer/decoder equivalence. No new sensor calibration or format-2 production support is qualified.

## Independent bounded 50.44.1.0 wire replay
Reassembled notification chunks by characteristic and checked CRC16 and CRC32. These are capture observations, not unique device records or a full archive replay.
- live-optical-r20_20261211_232605.log, first 72,000 bytes: 10 CRC-valid format-1 frames; 7 live 0x2b/R20 2128-byte records. Each record has 25 declared samples per detector in blocks 0, 3 and 4 and zero in blocks 1 and 2.
- Across 7 live R20 frames: 1,050 declared samples, 1,050 valid signed-20-bit containers, zero invalid containers, 9 rail samples, 28 empty detector slots, 7 populated zero-drive blocks, zero flatline slots. Container validity includes rail codes; it is not a physiological usability rate. The 9 rail samples occurred in block 0. The live route itself is already addressed by draft PR #591; no duplicate route or live-to-historical rewriting is added here.
- post-firmware-research.log, all 92,187 bytes: 133 CRC-valid format-1 frames, 60 type-40 live summaries and 46 historical R18 records; no R26 or R22 in this window.
- R18 raw bytes in the 46 records: 24/25/97 all zero; 32 all 255; 53 all 36; 54 all zero; 56 all 16; 26 spans 53..254, 27 spans 0..15; 98 spans 179..181, 99 spans 181..184, 100 spans 34..36, 101 spans 32..35. These observed ranges do not establish field semantics, units or a validity mask.
- Zero observed payload CRC failures or header CRC failures in these two windows. No AA/02 observed. Do not infer cross-version serializer equivalence.

## Implementation and safety boundary
Python V20DrainQuality now reports declared and valid sample counts, empty detector slots and a nullable valid-container fraction, matching the native diagnostic definition. The existing archive-copy reference replay exposes these aggregates only for an explicitly attributed source, otherwise null. No raw samples or identifiers are added to the summary. Synthetic tests cover rails, invalid containers, flatline, empty slots and attribution. This does not change decoded samples, physiological gates, live route acceptance, storage, firmware installation, or the pinned production algorithms. CI must pass before merge.

Still pending: complete executable sensor serializer/IPA field correlation, matching authorized 50.44.1.0 firmware, physical optical wavelength/calibration, unresolved V18 and V22 fields, R16/R17 evidence, and format-2 physical captures.
