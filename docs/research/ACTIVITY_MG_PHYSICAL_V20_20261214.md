# V20 physical MG acquisition and descriptor replay — 2026-12-14

Research-only follow-up to V19. Owner-provided Windows captures from MG hardware WS50_r00, firmware 50.44.1.0. The earlier authentication problem concerned a different saved device (model 5.0); the intended MG accepted all five subscriptions and CLIENT_HELLO. Do not infer that all Gen5/MG devices share bonding behavior.

## Physical capture

Three private JSONL captures, independently reassembled from inbound notification chunks using strict AA01 length, direction, header CRC16 and body CRC32. Reassembled inners exactly matched logged frame records. Unframed memfault and HR characteristic data excluded from framed census. No private raw captures, identifiers, absolute timestamps, or feature vectors committed.

| Metric | Office | First wrist probe | Successful wrist probe |
|---|---:|---:|---:|
| Valid framed notifications | 71 | 14 | 52 |
| Historical V18 records | 15 | 0 | 0 |
| Live Type 43 revision 21 frames | 0 | 0 | 31 |
| Type 51/52 packet frames | 0 | 0 | 0 |
| Accelerometer vectors | 0 | 0 | 3099 |
| Gyroscope vectors | 0 | 0 | 2999 |
| Full 100/100 six-axis frames | 0 | 0 | 29 |
| Gyro vectors containing int16 rail | 0 | 0 | 4 |
| Accelerometer rail vectors | 0 | 0 | 0 |

Successful probe: initial HELLO reported wrist off; a subsequent Type 48 event 9 and Type 40 wearing indication preceded live IMU. The first IMU frame had 100 accel / 0 gyro, the next 99 / 99 and four gyro rail vectors. The remaining 29 were full and rail-free. All 30 adjacent live record-index pairs advanced by one; timestamps advanced one second with constant Q15 subsecond. Raw rate fields were 100 Hz. This is nominal acquisition evidence, not independently calibrated physical sampling timing. A wear-state transition and emission are associated in this capture; causation or universal firmware behavior is not established.

## Existing motion qualification

Replay every contiguous ten-frame candidate through the existing Python R21 hybrid reference descriptor (16 magnitude + 16 directional features); no thresholds or scale changes, no imputation, no partial-frame promotion. Twenty of 22 overlapping candidates accepted; two rejected because they include startup/partial/rail data. Two disjoint ten-second windows accepted. The two silent captures yielded no candidate windows. All accepted descriptors were finite and 32-dimensional. No domain-matched trained and calibrated MG classifier is available here; no sport label, rest accuracy, false-positive rate or repetition count inferred. Overlapping windows are not independent observations. No workout persistence, BLE command writes, sleep, recovery, strain or HRV changes.

## Reproduce

Implementation commit: eb2432018147bdb61b5b63943583fe4ff2fb5c55.

- python -m tools.benchmark_activity_mg_capture PRIVATE_CAPTURE.jsonl
- python -m unittest discover -s tests -p test_activity_mg_capture.py

Six synthetic regression tests passed locally (CRC failure, incomplete tail, mismatched frame log, gap/duplicate, empty capture, and warm-up qualification). Three actual capture replays passed using the relevant descriptor function excerpts from the pinned branch, not a full repo or native iOS execution. Both new pushed blobs matched the locally tested Git blob hashes. Full repository CI and native Swift inference are pending. No changes to existing production code.

Next: locally consented labeled continuous MG sessions with known rest/workout boundaries, same-domain model fitting and separate held-out validation; native Swift feature parity against CRC-qualified private data; causal set boundaries and exercise-specific repetition validation. Public uLift development findings remain separate; final IDs 21–35 are not used in this capture experiment. Keep research draft; do not claim WHOOP classifier parity.
