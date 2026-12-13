# V20 metadata alignment and passive optical integrity diagnostics — 2026-12-10

## Evidence and scope

Hydrogen's read-only WHOOP 5.83.0 binary report identifies the leading channel flags at inner[17] and packet metadata at inner[13], inner[14], and inner[2127]. This change preserves the existing absolute count, emitter, detector metadata and waveform offsets; in particular Group 3 PD A/B remain at 1305/1505. Raw IDs are not wavelength identities or calibration data.

Independent local replay of the owner's Dec 10 diagnostic archive located 22 files with R20 frames among 1,813 JSONL files deduplicated by size and ZIP CRC. Reassembly of original notifications checked header CRC16 and payload CRC32. 21,442 R20 frames (20,789 distinct inner payloads) were recovered on the data characteristic. An independent Python offset comparison of all 20,789 unique frames accepted every frame under both layouts and found zero differences in sample counts, emitter configuration, detector metadata, or waveform samples. Every unique frame was 25 Hz, AFE/config bytes 4/0; every frame had one populated zero-drive block (zero-based block 3). The physical set had zero channel flags and zero tail padding, so distinct flag/padding offsets are also tested with synthetic nonzero bytes across all five channels. These results verify offset equivalence, not independent execution of the IPA disassembly or a calibrated physiological measurement.

## Changes

- Swift and Python expose leading flags, AFE, collection configuration and trailing padding accurately, retaining raw body and signed ADC behavior.
- Count populated zero-drive blocks as passive diagnostics; preserve raw samples and existing quality totals. Do not alter pulse or respiratory gates in this PR. Persisted V20 respiratory candidates require versioned provenance/replay before changing eligibility.
- Four binary-reported sensor-integrity event IDs are recognized only within the framed event namespace on iOS, with passive live/archived diagnostic counters. No live state changes, new commands or trim policy changes.
- Synthetic tests distinguish all five flags and padding, both detector offsets, full 50-sample capacity and dark-block classification. No private capture is committed.

Native iOS/Watch CI and Python repository-suite execution pending at creation. No physiology, cache recipe, Golden UI, production SpO2, or firmware-control changes.
