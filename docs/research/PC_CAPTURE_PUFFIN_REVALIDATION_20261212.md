# PC capture revalidation — 2026-12-12

Scope: read-only offline analysis of the retained private capture `missing-ecg-r16-r17_20261211_235120.log` (212,071 bytes). Test band 7175, firmware 50.44.1.0. This is not a fresh capture from the owner's daily-use band 9325.

## Independent frame audit

Reassembled notification bytes separately for command, event and data characteristics, starting at complete JSONL line boundaries. Validated the Gen5 header CRC16 and payload CRC32, excluding the Memfault characteristic. Across the entire capture:

| Type | Valid frames |
| --- | ---: |
| 0x24 | 9 |
| 0x2B | 44 |
| 0x30 | 14 |
| 0x36 | 4 |
| Total | 71 |

Zero CRC failures, discarded bytes, incomplete frame tails or malformed JSONL rows. The ECG results corroborate the earlier acquisition report in PR #574:

| Revision | Frames | Samples | Empty blocks | Flatline blocks | Varying blocks |
| --- | ---: | ---: | ---: | ---: | ---: |
| R16 | 22 | 10,241 | 1 | 13 | 8 |
| R17 | 22 | 2,048 | 1 | 21 | 0 |

This establishes structurally valid raw packets, not clinically valid ECG, HRV or an improvement in any physiological metric. R17 remains unqualified for physiological use in this capture.

## Newly isolated diagnostic issue

All four CRC-valid 0x36 Puffin events have internally consistent body lengths and no trailing padding. Sub-event 20 has a 32-byte body, sub-event 2 a four-byte body, and sub-event 9 occurs twice with a four-byte body. The existing Python protocol decoder recognizes the packet family and the known battery layouts, but the Windows bridge previously fell through to the unknown-packet rejection path. Sub-event 9 has not been assigned a semantic meaning.

The bridge now validates the envelope body bounds and zero alignment padding, routes the known packet family through the existing decoder, and exposes only qualified battery data for the two known exact layouts. Other sub-events remain opaque. Raw capture retention is unchanged. No serial or Bluetooth address is added to decoded diagnostic records. Invalid bodies remain rejected.

Regression tests exercise fragmented notifications, known and opaque sub-events, out-of-range battery values and CRC-valid malformed inner lengths/padding. This change affects research diagnostics only: no production iOS BLE, firmware, packet transmission, sensor calibration or metric calculation is modified.
