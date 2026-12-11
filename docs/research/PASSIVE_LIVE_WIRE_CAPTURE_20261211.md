# STRAP: live wire retention and missing byte acquisition — 2026-12-11

## Production archive census

STRAP-PC 1.2.0 ran a fresh, read-only census of the 11 December export using audit source commit `dbc9c5bd661072c9836d5f5ef02bc8a0a382f68c`. 1,972 capture files (1,940 nonempty), 2,049,881 CRC-verified frame occurrences, zero bad frames/hex lines/CRC rejects/dropped bytes in the captured corpus. Frame occurrences are not unique sensor records or proof that every notification was received.

| Revision | Decoded occurrences | Distinct payloads |
|---|---:|---:|
| 18 | 1,646,629 | 1,579,578 |
| 20 | 21,442 | 20,789 |
| 21 | 21,443 | 20,790 |
| 26 | 54,236 | 51,790 |

All four reported zero decoder failures. V20 contained 3,216,100 optical ADC sample occurrences; V21 contained 2,144,267 accelerometer and 2,142,067 gyroscope sample occurrences. The strict database replay was running when this note was prepared. Do not substitute this census for verified native insertion or clinical validity. The previous 88,701 exact-payload gap and 88,702 identity-gap count describe the same backlog under different counting rules.

## New code

- Retain inbound data-characteristic and standard HR notifications from the confirmed physical peer outside existing history/armed raw captures, without any additional device command.
- Keep full compact wire chunks, including unknown and CRC-invalid inputs; do not infer revision, timestamp, units or physiological meaning on admission.
- Store under `captures/passive-live/`. The diagnostic ZIP exporter recursively includes this directory. Ordinary native historical recovery is intentionally top-level only; known live records still follow the existing native persistence pipeline. Passive files require separate qualification before replay into production metrics.
- Register each segment's source in the existing local registry and durable capture-source inventory. Do not expose the identifier in the passive raw file itself. Stop the segment when starting a history/raw capture or resetting the link.
- Use a 4 MiB queue budget and 256 MiB total passive archive reservation, including queued compact framing bytes. No automatic evidence deletion. Quota exhaustion or storage errors stop new passive admissions and are counted. Files are periodically fsynced while notifications arrive; background transition requests a flush. An admission count is not a disk-durability guarantee.
- Existing history archive-before-ACK, algorithm freeze, sleep/Recovery publication, BLE subscriptions, command policy and known sensor routing remain unchanged.

## Remaining offset and acquisition boundaries

All offsets below are zero-based inner payload offsets (subtract eight from format-1 wire positions).

| Offset / layout | Evidence | Boundary |
|---|---|---|
| R18 24–25 | Metadata/cardiac-adjacent raw flags | Bit semantics not fully established |
| R18 26–27 | Changing little-endian word adjacent to cardiac/RR region | No confirmed timing unit or physiological mapping |
| R18 32 | Raw auxiliary byte | Not a verified measurement or universal padding |
| R18 53–54, 56 | Alternate hardware counter and override marker in NOOP's reference | Do not change step scoring or assume all firmware behaves alike |
| R18 97 | Raw optical-adjacent tail byte | Unknown meaning |
| R18 98–99 | Separate baseline-like optical bytes in reference decoder | Not wavelength or calibrated oxygen values |
| R18 100–101 | Raw amplitude/quality-like pair with observed 128 sentinel | Not a general valid/off-wrist rule |
| R20 | Exact fixed block/sample layout with independent valid counts | Unpopulated blocks are not missing measurements; emitter and detector enums/physical units require evidence |
| R21 | Independent acceleration/gyro counts; metadata accessors in #565 | Range enums, bias correction and physical scaling require hardware qualification |
| R26 | Base optical code plus adjacent deltas | Wavelength and physical calibration not established |
| R22, R16/R17, R19/R24/R25/R28, other unseen versions, Type 51/52 | Preserve any actual emitted wire payload | Absent in this census; cannot infer firmware emission from archive absence |

Public cross-checks: [NOOP sensor map](https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md), [NOOP configuration map](https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_CONFIGURATION.md), [Dofek protocol](https://github.com/Asherlc/dofek/blob/main/docs/whoop-ble-protocol.md). Earlier repository evidence: `ADAPTIVE_BYTE_EVIDENCE.md` and #565. No fresh binary decompilation or live BLE configuration readback was performed: STRAP-PC's available tool surface reports BLE unavailable and does not expose arbitrary IPA binary reads or arbitrary commands.

## Acceptance / remaining

Native CI and physical iPhone build verification are required. Check passive admitted/rejected counters, fsync failures and actual exported raw files; independent CRC census must distinguish fragmented segment boundaries and transport mirrors. Test storage pressure, interruption, battery/thermal behavior and unchanged history ACK/sleep behavior. The passive archive is deliberately bounded and does not claim complete capture when iOS suspends the app, a notification never reaches CoreBluetooth, a different producer is disabled, quota is exhausted, or disk writes fail. Read-only R22 feature-policy checks and dedicated ECG/raw-IMU capture require an authorized physical-device session. Never activate unknown firmware commands or invent offset meanings.

## Follow-up V18 real-corpus relationship audit

Recomputed on the retained CRC-verified inner matrix matching the STRAP-PC
census (1,646,629 occurrences; 1,579,578 distinct record-index/seconds/subseconds
keys; no conflicting payloads within those keys). The observed records span 26
IST calendar dates, 2026-11-16 through 2026-12-11. Counts below are aggregate;
no personal measurements, identifiers or capture content are committed.

| Relationship or event | Occurrences | Distinct keys |
|---|---:|---:|
| Offset 25 bit 0 equals offset 73 bit 0 | 1,646,629 | 1,579,578 |
| Offset 25 bit 0 set | 375,150 | 364,724 |
| Offset 25 bit 3 set | 2,047 | 2,030 |
| Offset 25 bit 3 set without 73 bit 3 | 0 | 0 |
| Offset 27 bits 5–6 equal offset 73 bits 4–5 | 1,646,629 | 1,579,578 |
| Offset 24 bit 6 differs from offset 28 bit 6 | 2 | 2 |
| Optical baseline bytes 98/99 both zero | 1,869 | 1,869 |
| Exactly one baseline byte zero | 0 | 0 |
| Optical amplitude bytes 100/101 both 128 | 567,723 | 555,487 |
| Exactly one amplitude byte 128 | 0 | 0 |
| Offset 56 inactive (0) | 1,603,816 | 1,536,765 |
| Inactive override with nonzero 53–54 | 0 | 0 |
| Active override (16) | 42,813 | 42,813 |
| Other override code | 0 | 0 |
| Offset 28 bits 4 and 5 both set | 19 | 19 |
| Offset 28 bit 4 set without bit 5 | 0 | 0 |
| Offset 28 bit 5 set without bit 4 | 161 | 161 |

New finding: byte 25 bit 0 agrees with the existing contact/validity-related
raw band-state bit on all 26 dates, including positive observations on each
date. Its clinical meaning is not established. Bit 3 is a one-way implication
in this corpus, not a complete equivalence. The 26–27 word retains independent
raw low-13 and top-bit fields; neither has a validated unit or interpretation.
The two bit-6 mismatches and one-way relationships must never be rejected.
Source/hold observations do not establish a timer: contiguous hold-only runs
have lengths 6, 26 and 129 records. The public NOOP description refers to
qualifying updates, not wall-clock seconds.

Swift and Python expose raw derived fields without modifying stored V18
representation, physiological formulas, step totals, wear decisions or
sleep classification. Native sampled diagnostics count the above relationships
and contradictions with their own backward-compatible denominator. Synthetic
tests cover match, mismatch, mixed optical values and unknown override codes;
native CI remains required.

The completed fixed-commit strict PC replay was successful as an offline
reference replay: 1,940 nonempty files examined, all 1,940 skipped on repeat,
zero read/reject errors, originals unchanged. It isolated 97,121 eligible
V20/V21/V26 frame occurrences without durable attribution and inserted zero
new revisions. This is not a test of the newer PR #564 explicit registration
mechanism. Do not add the occurrence count to the exact-payload or
distinct-identity backlog. No live band readback was performed.
