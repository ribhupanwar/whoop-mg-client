# R18 cardiac word bit-6 ordering

Pinned 50.41.1.0 expanded firmware SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. File offsets, not a verified runtime map. No clinical interpretation or assertion that every firmware uses this path.

## Executable evidence

- R18 serializer 0x4f310..0x4f316 copies source+4 and source+8 to frame+0x20/+0x24, i.e. inner 24..27 and 28..31.
- Producer 0x58690 copies the upstream status word into output+4. Earlier 0x636ec builds that word with independent internal conditions. Its bit 6 can be set from the count of local-minimum observations in a 30-entry rolling history (more than 21 entries exceed two minima on either input). This does not establish a clinical signal-quality flag.
- At 0x59fec the finalized first word is loaded. Instructions 0x59ff0..0x59ffa test bit 6 and conditionally OR 0x40 into the second word; 0x5a078..0x5a07a commits that second word when the original bit was set.
- Subsequently 0x5a07c..0x5a08c conditionally ORs 0x40 into the first word alone, when internal state+0x1c equals 2 or another internal global is nonzero. This is a separate condition, not a second copy.
- Thus both-clear, both-set and first-only are reference-compatible shapes. Second-only disagrees with this reference path (not an invalid packet or a proven physical anomaly). Prior corpus report V18_FULL_112BYTE_CENSUS_AND_REV11_PROOF_20261212.md records two first-only mismatches per archive, four occurrences total, which this ordering can explain. We did not independently replay those four exact observations or establish their unique identities.

The same session reverified byte 32 comes from the separate output byte produced by 0x636ec (passed through 0x60314, 0x58690 and writer 0x4f318..0x4f31a). Byte 97 still uses the independent unsigned source+0x300 capped at 255 by 0x5fb24. A fresh physical unit or validity semantics for bytes 32/97, a complete interpretation of low 13 bits at 26..27, and an exact IPA decoder of these fields remain unresolved.

## Independent bounded retained-data replay

18 nonoverlapping 16000-byte windows within four retained capture members from Nov 17, Dec 2, Dec 7 and Dec 9. Complete JSONL lines only, raw FD4B0005 notifications, independent CRC16-Modbus header/CRC32 payload validation, exclude frame mirrors. All requested windows returned. 426 complete inbound Format-1 frames, 361 R18 occurrences, 352 distinct exact R18 payloads across these selected windows (not a globally unique-second census). Zero bad header/payload CRCs, discarded bytes or trailing wire bytes within the selected windows.

Of the 352 distinct payloads, bit6 shape: both clear 351, both set 1, first-only 0, second-only 0. Byte 97 zero 351, interior nonzero 1, ceiling 0. The single nonzero observation had no declared in-range RR and no raw oxygen code 70..100. Byte32 <240: 81, >=240: 271. These are bounded co-occurrences and not grounds for a metric gate. No raw samples or identity fields committed.

## Implementation

Keep legacy equality counts and raw physiological inputs unchanged. Add a bounded optional directional reference census to the existing sampled raw-pipeline report; use the same four-case comparison in the existing native wire-evidence diagnostic summary. The archive writer-evidence accumulator reports all four outcomes plus reference-compatible count without dropping any frame. Missing legacy words stay unavailable. Three standalone Swift XCTest methods and two Python tests passed with exact tested source hashes. Added native decoder/snapshot integration and legacy JSON migration regressions, pending full iOS CI. No scoring, firmware installation, BLE commands or raw-history changes.
