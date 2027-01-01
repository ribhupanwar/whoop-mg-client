# WAD V32 — retained physical movement transitions and event discrimination

Scope: automatic whole-workout detection. No new BLE session, vendor account network access, model import or classifier training.

## Retained MG replay

Read all 159501 bytes of r22-activation-20261214-010317_20261214_012227.log through bounded 16000-byte windows. Session identifies WHOOP MG 50.44.1.0. Independently reconstruct AA01 frames per characteristic, check declared length, Modbus CRC16 over header, inbound direction and payload CRC32. Do not treat logged decoded mirrors as primary evidence.

- 22 valid frames on FD4B0003 and 208 on FD4B0005. Zero discarded bytes, header/payload checksum failures or pending bytes on those two streams.
- FD4B0007 memfault notifications do not form AA01 envelopes in this replay: 214 non-SOF byte positions and seven trailing bytes in the attempted framed interpretation. Exclude that stream rather than call these CRC failures or silently declare all capture bytes framed.
- 230 valid inbound frame occurrences, exact multiset agreement with 230 logged inner mirrors. 22 responses, 12 metadata, 32 hardware events, 110 console fragments, 54 R18 records.
- R18 identities use record index u32 at inner 3, epoch u32 at 7 and subsecond u16 at 11, as in whoop/records.py. Dedup gives 27 distinct records, 27 repeats, zero conflicting identities. All 26 adjacent pairs have one-second and one-index continuity with identical subsecond field. Two raw state transitions.
- Inner 55: raw code 0 occurs 18 times; code 1 occurs 9 times. No code 2 or 255. All source flags inner 56 are 0x10. All inspected coarse sleep states 0.
- Source-continuous selected step-counter increments for pairs ending at code 0: 17 zero increments. Pairs ending at code 1: six zero, two +1 and one +12 (batching or another explanation unresolved). Raw inner 51 values: code 0 has one 97 and seventeen 100; code 1 has 89,92,94,97,99,107. This independently corroborates the existing caution against treating inner 51 as actual steps/minute. No physical unit or gait label is promoted.
- Console: 110 fragments on data stream 2; sequence gaps detected three times, partial line cleared on gaps. 76 complete nonempty lines, no matching workout/running/cycling/elliptical/sport/cadence/gait/activity/step/motion keywords in recognized structured lines. This is an incomplete console stream, not proof that a classifier does not exist.

Hardware-event occurrences: 0x7b eight (20-byte inner), 0x0c two, 0x0b two, 0x0e fourteen, 0x78 four (44-byte inner), 0x0a two. Do not interpret unqualified event 0x78 as workout state or use generic-event payload bytes as sport IDs.

## Independent retained 5.0 event observation

Read only first and final 16000 bytes of firmware-imu-research.log (573199 bytes total). Session metadata identifies 5.0 / 50.44.1.0. Only complete JSON lines and complete FD4B0004 inbound AA01 chunks with both checksums valid were considered. Four type-0x30 event 0x7c occurrences (24-byte inner) appear 30.8–33.0 ms after logged START_RAW_DATA (81); two appear 22.4–24.0 ms after STOP_RAW_DATA (82). Raw inner 12..15 observed groups: start [1,1,1,3], [1,1,1,4], [1,3,1,5] twice; stop [1,2,1,5] twice. These are temporal associations with an explicitly commanded acquisition lifecycle, not evidence of an automatically recognized workout or its exact boundaries. Remaining packet semantics unqualified; no new activation command sent.

## Decision

The physical R18 field changes and correlates with selected-counter movement in this limited, unlabelled window. It does not distinguish general sport IDs or establish the vendor workout start/end algorithm. Do not modify existing production thresholds or name a session from raw code alone. Prior firmware 50.41.1.0 static range clamp evidence remains separately scoped. The full WAD IPA xref scanner added in 7e76432f remains unexecuted on the private executable: no report found among shared diagnostics and bridge cannot run arbitrary local scripts. For the next evidence gate, run the pinned local scanner and use owner-authorized labelled workout windows with exact acquisition-time joins; keep start/end timestamps distinct from confirmation time. This document records executed retained-data observations, not a new production decoder. No raw log or user identifiers committed.
