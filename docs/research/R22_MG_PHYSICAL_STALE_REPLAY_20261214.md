# MG R22 physical acquisition: 2026-12-14

## Scope and evidence

Owner-run MG WS50_r00, firmware 50.44.1.0, original master stored value 2. The private source remains outside GitHub; SHA-256 of the exact uploaded JSONL is `87a0c011885ed43f06ee4590a20a0daa35f5f2c16aab8c53e28818880c7bea44`. No raw physiological samples or full device identifiers are included here.

- Positive HELLO, 38.5% battery, on wrist, off charger, MTU 247.
- All nine original named GET readbacks matched the required baseline (master 2, v4 1, other selectors 2, disable R26 2).
- SET master 1 acknowledged, correlated GET returned 1; 180-second enabled window.
- SET master 2 acknowledged; two subsequent correlated GETs returned 2; restore confirmed. This verifies stored policy, not rollback of internal acquisition state.
- Replayed directly from the 230 protocol notification chunks: all 230 wire lengths and payload CRC32 values matched. Bridge independently logged zero framing rejects or dropped bytes. Two memfault chunks are outside the protocol CRC census.
- Baseline and enabled captures each contained 98 archived frame bodies (27 R18, 16 historical events, 55 firmware-log frames). All 98 bodies were byte-for-byte identical, in the same order.
- Both captures delivered five HISTORY_END markers with the same declared count 98 and token. No new archived frame appeared after the first END in either capture.
- Last R18 timestamp: 1797191434 in both phases. Estimated post-enable cutoff: 1797191594. The only correlated range reply was before enable (read page 85606, trim page 85604, write page 85614, 10 pages behind). No post-enable range was captured in that run.
- Physical result: **inconclusive stale history replay**, not R22 emission failure. Zero R22/R26 frames and zero distinct post-enable sensor records were observed.

## Code changes

Bounded SHA-256 identity tracking compares full known-length historical inner frames across baseline/enabled phases. Repeated observations cannot increase fresh distinct R22 evidence. A bounded identity-tracking overflow is explicitly inconclusive. Repeated END count/token without any intervening archived frame or START allows an early, correlated nontrimming ABORT; it does not acknowledge a burst or authorize trim. A post-restoration range GET adds cursor evidence without modifying the device. Existing battery/wear/firmware/identity/journal and restoration guards remain.

## Reference firmware, not physical proof

Ghidra re-read from pinned expanded image SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`:
- Import-space function 0x4f7e0 writes revision 22 and copies 0xa3 bytes from the record context at +0x314 into the packet payload.
- Import-space 0x689fa checks three non-null arguments and calls 0x68ec4. Only when that accessor returns 1 does it select the PIP ring record and write the tag-5 body; otherwise it delegates to 0x689c8.
- 0x68ec4 reads a single byte at offset +4 from a referenced state structure. Its meaning and writer need further tracing; it must not be identified as the named persistent master flag without evidence. Executable xrefs for 0x4f7e0 were busy.

Neither these import offsets nor the pinned reference image establish the installed 50.44.1.0 runtime behavior.

## Remaining acquisition boundary

The current experiment never sends a HISTORY_RESULT/trim authorization. The observed repeated END and exact duplicate burst are consistent with a cursor stalled awaiting normal historical transfer progress. A repeated peek cannot force access to the latest stored records. Future physical validation requires a proven route to fresh post-enable data (normal durable sync or a verified nontrimming protocol path); no unverified cursor write, feature-selector change, arbitrary SET, or security bypass is authorized. No additional owner interaction is necessary to preserve or analyze this completed capture.

Keep the experiment draft-only pending CI and fresh physical evidence. No production physiological algorithms changed.
