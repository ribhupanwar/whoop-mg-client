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
