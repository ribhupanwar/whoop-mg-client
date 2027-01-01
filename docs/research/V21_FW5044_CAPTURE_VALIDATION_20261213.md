# Current-firmware capture validation — 2026-12-13

Baseline f93d965c574c6a7ce8b8383fb2e9ba623b0905a8. Read-only replay of bounded JSONL windows via STRAP-PC 1.4.0. Per-characteristic byte reassembly, CRC16-Modbus header and CRC32 trailer checked independently; only complete frames counted. No original capture or device identity is committed.

| Local capture | Bytes inspected | CRC-valid format-1 frames | V18 historical | V21 live | R22 |
| --- | ---: | ---: | ---: | ---: | ---: |
| missing-r22_20261212_003550.log | 53609 | 72 | 14 | 0 | 0 |
| missing-r22_20261212_001347.log | 60359 | 80 | 15 | 0 | 0 |
| firmware-imu-research.log (prefix only) | 96000 | 23 | 0 | 15 | 0 |
| firmware-r22-readback.log | 14094 | 11 | 0 | 0 | 0 |

Total 186 complete CRC-valid frames, zero observed payload CRC failures among complete reassembled candidates. This is not an archive-wide census; a trailing partial frame is excluded. No AA/02 wire frames were observed in these bounded windows.

All 15 live V21 inner records have length 1232, packet type 0x2B, revision 21. Metadata at 13, 14..15, 18, 19, 620..621, 624, 625 matches the previously documented numeric layout: 4, 100, 3, 0, 100, 5, 2 respectively. Accel/gyro declared sample counts: 100/100 (13), 99/99 (1), 100/0 (1). These reinforce independent counts, not a new scale or range enumeration. The current firmware in these sessions is 50.44.1.0; the previously examined static firmware project is 50.41.1.0. Do not conflate the versions. R22 readback success does not establish effective packet emission. No R22 frame in these windows supports an additional tag decoder.

The Python Windows diagnostic bridge now retains the same exact V21 metadata byte spans as Swift and emits numeric fields for both live and historical diagnostics. It leaves sample scales, rate, acceptance, physiological models and BLE commands unchanged. New synthetic tests exercise the observed independent count patterns and reject malformed/non-V21 metadata labeling. Native validation and CI remain necessary; fixtures are not captured records.

Firmware Ghidra tool still reports query_failed despite returncode 0 and complete STRAP_FW markers. A likely stdout/log protocol mismatch requires inspection of the installed v1.4 module. The current connector cannot write the bridge directory, and the similarly named library entry is an older v1.3 launcher rather than the live v1.4 firmware tools module. Do not replace the installed bridge with that stale file. No production offset promotion or firmware security modification.
