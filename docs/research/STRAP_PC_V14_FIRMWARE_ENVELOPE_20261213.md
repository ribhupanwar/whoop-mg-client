# STRAP-PC v1.4.0 firmware envelope evidence — 2026-12-13

## Provenance and scope

- GitHub baseline: 5fc930fb2144f630e4e782e5a20bb0904f23a46c.
- Read-only firmware Ghidra project: Maverick 50.41.1.0, ARM:LE:32:Cortex, 1,828 reported functions, whole-file base-zero import.
- Expanded firmware SHA-256: 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80; outer SHA-256: 1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04. Both nested CRCs passed and saved image matched.
- WHOOP 5.83.0 build 805928, ARM64, unencrypted main executable, SHA-256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e; existing IPA project reused with 210,741 functions.
- These are not same-version firmware and live captures. No manufacturer signature, target compatibility, or installation authorization has been established.

## Firmware static observations

All addresses below are **file offsets / current base-zero Ghidra addresses**, not verified runtime addresses. The vector table at 0x200 admits more than one plausible mapping. Do not use these offsets for a hardware write or flash operation.

| Evidence | Static observation |
| --- | --- |
| 0x4a4ec..0x4a554 | AA/01 envelope builder candidate: aligns body length to four, uses body start +8, writes format byte 1, length at +2, marker bytes at +4/+5, stores 16-bit checksum at +6 and 32-bit trailer after aligned body. |
| 0x4a558..0x4a5c0 | AA/02 envelope builder candidate: same outer offsets, format byte 2, same checksum helper call sites (0x126f0 and 0x12694). |
| 0x4a5c4 | Caller includes a format-1 branch constructing a type 0x24 inner response and a different format-2 branch beginning with 0x40/0x01. |
| 0x4a646 / 0x4a6e6 | Ghidra reports calls from this function to the format-1 and format-2 candidates respectively. |

Shared helper calls support structural similarity, but do not establish identical checksum polynomials/configuration or body semantics on all hardware. No physical format-2 capture was validated in this pass. Do not reinterpret type 0x40 as a Gen5 sensor reading.

## IPA correlation and remaining limits

The repository's existing 5.83.0 BLE parity matrix identifies PacketStitcher around 0x10182b500 and existing CRC checks. A fresh decompilation query failed, and the direct xref query returned no references. Do not treat the prior report as a freshly confirmed format-2 decoder.

The V21 metadata address 0x10ace6998 has data references from 0x10a978d50 and to 0x10a25442e in the reused IPA project. These are data references, not an executable serializer/decoder pairing. The existing SENSOR_DECODING_5830_PHASE1 report documents capture-qualified V21 fields and unresolved V18 fields. No new physiological offset reached sufficient evidence for promotion.

The firmware query bridge labels successful Ghidra subprocess output as query_failed despite return code 0 and STRAP_FW end markers. Only bounded diagnostic tails are available for some function reads. Fix output parsing on the owner-controlled bridge and expose bounded function discovery/search before attempting full serializer identification. The two Thumb disassemblies and reported call references provide independent static evidence for this limited envelope observation.

## Implementation

Add a research-only Format2EnvelopeObservation and inspect_format2_envelope to the existing Python accuracy envelope validation module. It reports exact declared length, raw marker word, aligned body length, and separate comparisons to format-1 checksum algorithms. It never returns body bytes, declares a valid format-2 sensor packet, or changes format-1 decode/encode behavior. The new tests use synthetic structural fixtures, not captured firmware packets.

Production Swift framing, history ACK durability, biometric decoding, protected physiological algorithms, firmware signature/authenticity gates, and firmware installation remain unchanged. No BLE operation or device write was performed.

## Promotion requirements

Before any production format-2 support or V18/V20/V21/V22/V26/ECG offset change: repair Ghidra query output and enumerate relevant firmware functions; identify verified serializer buffer base and field stores; match to executable IPA reads or explicitly document raw upload; obtain same-family/version physical captures; check independent differential replay and native CI. Unknown fields remain raw and unqualified.
