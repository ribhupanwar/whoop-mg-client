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

## Generation boundary and retained decrypted-IPA findings — owner clarification

**WHOOP 4.0 ONLY — NOT USABLE FOR WHOOP 5.0/MG decoding.** These
documented legacy layouts are reference material, not missing Gen5 decoder
implementations. Do not import their offsets, scales, framing, commands,
or revision aliases into the Gen5 pipeline.

| Legacy layout | Classification | Reason |
|---|---|---|
| Gen4 v5/v7/v9 historical HR/RR | WHOOP 4.0 ONLY — NOT USABLE FOR WHOOP 5.0/MG | Legacy envelope and record layout; not Gen5 R22 tag 9 |
| Gen4 v12/v24 historical biometric | WHOOP 4.0 ONLY — NOT USABLE FOR WHOOP 5.0/MG | Legacy full-frame offset map; v12 shares reference v24 schema |
| Gen4 v25, 84-byte historical motion/optical record | WHOOP 4.0 ONLY — NOT USABLE FOR WHOOP 5.0/MG | Legacy frame byte 5 is version, time at 11, signed gravity at 73/75/77; not a Gen5 R25 schema |
| Gen4 Type 43 R10/R11 raw streaming | WHOOP 4.0 ONLY — NOT USABLE FOR WHOOP 5.0/MG | Legacy framing and producer control; distinct from the static app parser candidates below |

Sources: [NOOP sensor protocol](https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md),
[NOOP legacy reverse engineering](https://github.com/ryanbr/noop/blob/main/docs/BLE_REVERSE_ENGINEERING.md),
[WHOOP 4 protocol](https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_WHOOP4.md).

### Retained owner-provided IPA evidence (not a fresh binary analysis)

The earlier 5.83.0 ARM64 analysis is recorded in
[ADAPTIVE_BYTE_EVIDENCE.md](ADAPTIVE_BYTE_EVIDENCE.md), Phase 5. Build 805928,
executable SHA-256
`c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e`.
Earlier Rev10 evidence is in
[STRAP_PROTOCOL_FAMILIES_AUDIT_20261128.md](STRAP_PROTOCOL_FAMILIES_AUDIT_20261128.md).
PR #565 records additional 5.83.0 IMU/ECG metadata evidence in
`docs/SENSOR_DECODING_5830_PHASE1.md`. These are retained findings, not
assertions that a matching physical Gen5 frame has been captured.

| Family | Recovered exact evidence | Gen5 qualification |
|---|---|---|
| R10 | Earlier 5.78 Ghidra legacy parser: 1,932-byte candidate inner, timestamp 7, subsecond 11, HR 17, signed 100-sample axes at 85/285/485 and 688/888/1088 | Legacy-to-Gen5 wrapper hypothesis; Swift candidate exists; physical frame and scaling unverified |
| R11 | 5.83.0 descriptors 0x10a978c60 and 0x10a978c7c; parser 0x101945ee8, offset helper 0x1018611bc, channel parser 0x101947ec8. Body block starts 0/425/850/1275, 25-byte prefix, 50 i32 at +25 and +225, ambient metadata 1700 and 50 i32 at 1709; body length 1909 plus up to 3 zero padding bytes | Python body decoder exists; exact on-wire identity and body start not proven; no production dispatch by guessed revision |
| R16/R17 | 5.83.0 descriptors 0x10ace6b98 and 0x10ace5a00; ECG status inner 13–23; existing raw/filtered ECG decoder | Earlier 80 R17 live frames had zero waveform samples; voltage/variability units and populated ECG acquisition pending |
| R21 | 5.83.0 descriptor 0x10ace6998; peripheral 13, accel rate 14–15, count 16–17, range 18, flags 19; gyro rate 620–621, count 622–623, range 624, flags 625, signed bias 626–631 | Metadata corroborated with firmware 50.43.1.0 captures; range enum and bias/physical scaling not redefined |
| R22 | 176-byte inner / 188-byte wire; emitted variant inner 13 and subversion 14. Known tags 1–6 and 9; v8 unresolved | Reference decoder exists; old successful enable/capture recalled by owner but exact original capture/count not recovered here. Latest archive contains no R22. Reuse older real evidence if located; configuration readback is not capture |
| R9/R12/R19/R24/R25/R28 | 5.83.0 StrapSensorDataType at 0x10a976db0 names these categories; R24 label Processed Steps Data; R28 label Spectrum Information Packet; SIP upload string at 0x109e84190 | Names do not prove a body schema. Standalone R9 is not R22 tag 9; R24 alias in current registry is NOT on-wire equivalence. Preserve raw and do not relabel as V18 |
| Type 51/52 | Earlier competing inner count positions 16/18 vs 20/22, sample starts 20 vs 24; executable instructions at 0x10192ede4 do not prove parser association. Python candidate uses 16/18 counts and sample start 20 | Research only; actual CRC-valid frame, parser cross-reference and scaling required |
| Format-2 | 5.83.0 descriptor 0x10a976b44; parser 0x10189412c; helper 0x1019329dc. Header bytes 0/1, length 2–3, endpoints 4/5, CRC16 6–7, payload start 8, category 9, final CRC32 | Offline length/CRC candidate only; no verified live negotiation or ACK contract |

Coordinate systems: Gen5 format-1 wire = inner + 8. R11 coordinates are
**parser-body-relative**, not proven inner or wire positions. The R10
legacy offset comparison used a four-byte legacy envelope and must not
be silently shifted into a Gen5 decoder. A virtual address is not a packet
offset. Distinguish command opcodes from packet-type selectors.

The previously validated V18 raw relationships and step override convention
remain as recorded above. Low 13 bits of 26–27, byte 32 and byte 97 retain
their unknown semantic status. No WHOOP 4.0 layout is counted as remaining
Gen5 production work. No physiological formulas, registry routing, firmware
settings or source-identity acceptance were changed by this documentation.

## Follow-up decoder/registry alignment

- `r10_wire_candidate` now mirrors the retained 1,932-byte Swift static shape
  hypothesis, with exact Gen5 envelope/CRC checks, 100 signed raw codes per axis
  at 85/285/485 and 688/888/1088, timestamp 7, subsecond 11, HR 17, and full raw
  frame retention. This is research-only. Legacy WHOOP 4 framing, wrong lengths,
  corrupted frames, historical type and revision collisions must not qualify.
- R11's 1,909-byte parser-body helper is now reflected in registry evidence;
  wire/body starting position and Gen5 routing remain unqualified.
- Nested R22 v9 lookup now returns only decoded v9/sub0 queued optical evidence,
  not an opaque wrapper or a different tag/subversion.
- R24 is no longer presented as a V18 layout alias in the diagnostic registry.
  R28 is explicitly registered as an IPA-identified category without a decoder.
  R24 remains in the existing structured archive allowlist for compatibility;
  no native storage, ACK, routing, or physiological formula change is made.
- V18 offsets 32 and 97 are separately exposed as raw bytes in the Python
  evidence helper. Their exact meanings and the low 13 bits of the 26–27 word
  remain unresolved. No quality or scoring thresholds added.

Synthetic regression cases cover the positive and negative shape checks and
registry boundaries. These are not physical verification. STRAP-PC remote
connection was unavailable (300-second heartbeat timeout) during this pass.


## Follow-up after STRAP-PC connectivity restored

The V1.2.0 tunnel is connected again. Its approved diagnostic ZIP windows
can be read; it still cannot run Ghidra, live BLE, arbitrary binary extraction
or an arbitrary Python command. Existing larger corpus figures above are
retained evidence, not a new full-corpus replay.

Independent spot check of the first 16,000 bytes of each of six capture
JSONL files (November 17, November 24, December 1, 8, 10 and 11) in the
December 11 diagnostic ZIP: 96,000 log bytes examined; 172 complete
format-1 frames from the data characteristic after both CRCs, including
28 exact 112-byte V18 records, 128 console-log frames, eight hardware
events, six metadata frames and two live Type-40 frames. No rejected
bytes or conflicting V18 identities in these limited windows. Frame
mirrors excluded by using original notification chunks only. All 28
V18 records agree on the previously observed byte 27/73 state-bit
relationship and byte 24/28 bit-6 relationship; the 26/27, 32 and 97
values still vary. These small prefix windows do not establish missing
firmware streams, physical units or semantics of those bytes.

Implementation corrections:
- `WireCensus` now separates registered but unsupported sensor categories
  from unregistered selectors and decoder-capable transports. Tests cover
  R24, R28 and an actually unregistered selector; registration is not
  decoding or persistence evidence.
- `hydrate_v18_payload` restores the existing Swift JSONEncoder base64
  `auxiliaryDiagnostics` vector (exactly twelve bytes at inner offsets
  24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99). The previous Python
  hydration dropped this field despite native encoding support. Missing,
  malformed or future-sized vectors remain unavailable; audit counters
  distinguish present/absent/invalid. Other valid V18 fields still hydrate.
  No historic row is manufactured or rewritten.
- `tools/v18_corpus_bytes.py` now inventories all 112 inner offsets, with
  explicit +8 wire coordinates, recursive JSONL/strapcap inputs,
  duplicate-path suppression and separate CRC provenance. Assertion-only
  inner rows cannot establish byte distributions. Empty cohorts report
  unobserved, not zero or constant. This is an occurrence census, not
  deduplication of all physical records across exports.
- Synthetic regression fixtures cover malformed base64, incorrect lengths,
  legacy absent evidence, CRC provenance, fragmented notifications and
  overlapping capture roots. CI results for the new head remain required.

No physiological algorithm or native ACK policy changed in this follow-up.
The exact 26/27 low-13, 32, 97 meanings, optical calibration and unobserved
revision layouts remain open; read-only static analysis and qualified
hardware capture are required to establish more than raw evidence.
