# Firmware clock grid and sensor string anchors — 2026-12-13

## Scope and provenance

Read-only analysis of expanded firmware 50.41.1.0, 1,734,960 bytes, SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. All instruction addresses in this report are file offsets/base-zero import addresses, NOT verified runtime addresses. Manufacturer authenticity and installation authorization are unverified.

### RTC helper

Complete decompilation of 0x2f4e0: Gregorian calendar conversion to a 32-bit seconds word; the 16-bit fractional word is (local_40 << 15) / 100, truncated to integer. A second helper at 0x2f6d4 converts a seconds/fraction pair to milliseconds using seconds*1000 + ((fraction*1000)>>15). This establishes Q15 fractional arithmetic and a candidate centisecond source clock. Do not round or reject arbitrary in-range fractions on this basis: other clocks/versions may differ, and within-packet sample timing is separate.

0x344e8 constructs format-1 event/console packets: outer absolute offset 8 type (0x30, 0x32, or 0x36), 9 sequence, 10..11 event ID, 12..15 seconds, 16..17 Q15, 18..19 padded body length, body starting at 20. It pads the payload to four-byte alignment and calls the existing checksum helpers. 0x249ec..0x24a3a contains a 24-byte inner HISTORY_END serializer; 0x24672..0x24696 contains a HISTORY_COMPLETE builder. Existing native burst accounting already handles the observed archived families and duplicate tokens; no ACK rules are changed.

### Independent capture clock validation

Reassembled chunks by characteristic; checked CRC16 and CRC32 against standard 123456789 check vectors before replay. Five saved 50.44.1.0 capture windows, 318 CRC-valid wire frames, no header or payload CRC failures or leftover frame bytes in these windows. Selected timestamp-bearing packets (not all wire frames):

| Capture | R18 | R20 | R21 | History metadata | Event/console | On centisecond grid |
|---|---:|---:|---:|---:|---:|---:|
| missing-r22_20261212_003550.log, all 53,609 bytes | 14 | 0 | 0 | 6 | 37 | 57 |
| missing-r22_20261212_001347.log, all 60,359 bytes | 15 | 0 | 0 | 6 | 44 | 65 |
| post-firmware-research.log, all 92,187 bytes | 46 | 0 | 0 | 6 | 12 | 64 |
| firmware-imu-research.log, first 96,000 bytes | 0 | 0 | 15 | 0 | 4 | 19 |
| live-optical-r20_20261211_232605.log, first 72,000 bytes | 0 | 7 | 0 | 0 | 0 | 7 |
| Total | 75 | 7 | 15 | 18 | 97 | 212 |

All 212 inspected fractions equal floor(centisecond*32768/100) for centisecond in 0..99. All 97 inspected event/console payload-length words equal inner length minus 12. These are occurrences, not unique records, and not archive-wide or calibrated ECG sample timing. The two history bursts contained respectively 14+11+26=51 and 15+22+21=58 historical/event/console packets, equal to declared HISTORY_END counts; each had five end occurrences sharing one token. No raw tokens, timestamps or sample values are included.

## Sensor research leads

Direct bounded reads of printable firmware text establish:
- File offset 0x10aec3 begins a SLEEPFLAG transition format (UP to SLEEP), mentioning motion_long and pos_changed_long; another message around 0x10af2b names UP to WAKE.
- File offset 0x10b0f7 begins a SIGPROC_PDAF diagnostic mentioning beta_zero; neighboring strings reference negative variance, Kalman gain and p_tilde.
These strings are evidence of diagnostic/state vocabulary only; they do not establish executable reach, sleep-stage labels, coefficient values, state thresholds or mapping to R18 offsets.

## Why the current import needs mapping analysis

Vector table at file 0x200: initial SP 0x10009c40, reset pointer 0x4a4d9, repeated handler pointer 0x4a541, fault pointers around 0xeb4ed..0xeb56d. Direct decoding at zero-based targets lands in the framing builder or data, not established entry points. Adding 0x200 also lands in existing code/literal pools. Several plausible aligned load bases were tested by bounded disassembly without establishing an independent consistent mapping. A generic MCU memory map is not proof of the band's link layout.

An independent candidate anchor is the literal at file 0x2f5e4 (0x10aefc), used as a two-row 12-byte month-days lookup by the calendar routine. Other literal values in the event builder's pool at 0x34690..0x346b0 are candidate C-string arguments. The new tools/firmware_static_map_probe.py searches the exact standard Gregorian month table in the full pinned local image, ranks candidate runtime-minus-file deltas using independent printable string evidence, emits vector prefixes for inspection, and scans for raw aligned pointer candidates to selected sensor diagnostic strings. A nonempty candidate list does NOT verify runtime mapping or executable references. No result is promoted automatically; absent/multiple anchors remain explicit. The input must match the pinned image size and SHA-256. The script is offline and does not modify Ghidra, the firmware file, the band, or any security setting.

The bridge only exposes bounded Thumb reads and read-only project queries, not a whole-image scan or arbitrary Python execution; this exact full-image probe has not yet run on the physical Windows file. Synthetic tests are added; CI required. Further work: run the probe on the exact pinned expanded image, independently inspect vector entries and executable xrefs, then locate actual sensor field stores. Preserve Q15 values as received and all frozen physiological algorithms.
