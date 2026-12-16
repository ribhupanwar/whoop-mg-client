# V21 native Swift / Python physical MG parity — 2026-12-14

Research-only follow-up to V20. The three private captures were replayed again through strict inbound AA01 qualification; no raw capture, personal feature vector or absolute timestamp is committed. This is not an iOS app build, activity-label evaluation, or a fitted MG-domain model.

## Method

Compile the unchanged Gen5IMUBuffer declaration (isolated before the unrelated app-only declarations in its source file) and the full Swift MotionFamilyReference, MotionDirectionalReference and MotionHybridReference with Swift 6.2.1 on Linux. No decoder or feature stubs. Compare each decoded frame header and each scaled scalar sample against independent Python struct unpacking; compare every 10-frame window against the existing Python hybrid descriptor. Qualification and rejection decisions must agree, descriptor lengths must be 32, values must be finite, and absolute difference must not exceed 1e-10. The input data and native output are passed only through local subprocess pipes; the tool emits aggregate counts. Source pin: 6c73d478ea2c3d1366892004ea58b7601dcd27d1. Three complete Swift descriptor Git blob hashes and all three complete Python descriptor hashes matched the pinned source; decoder declaration copied unchanged (9,835 characters, FNV-1a ed914854, matching the repository prefix). The full iOS decoder file was not compiled because it also includes other app-only types.

## Actual results

| Metric | Office | Wrist probe 1 | Wrist probe 2 |
|---|---:|---:|---:|
| CRC-valid frames | 71 | 14 | 52 |
| Live R21 frames decoded and matched | 0 | 0 | 31 |
| Scalar axis samples exactly matched | 0 | 0 | 18,294 |
| Candidate ten-second windows | 0 | 0 | 22 |
| Qualified in both implementations | 0 | 0 | 20 |
| Rejected in both implementations | 0 | 0 | 2 |
| Finite feature values compared | 0 | 0 | 640 |

Maximum observed absolute feature difference: 5.6343818499726694e-15. Empty captures provide no positive inference evidence. Twenty overlapping windows include only two disjoint ten-second windows from one participant. These values validate decoder/descriptor numerical parity, not exercise labels, wearable sensor physical calibration or classification accuracy.

## Regression and reproducibility

Eleven synthetic scenarios passed: valid full window, empty input, gap, duplicate, wrong revision, wrong route, partial gyro, configuration change, sample-rate change, changed subsecond and gyro rail. All ten non-positive cases (including empty) yield no qualified window; the valid case qualifies. No thresholds altered. Run:

    python -m tools.benchmark_activity_mg_native_parity --self-test PRIVATE_CAPTURE.jsonl

The new Swift and Python harness blobs are verified against the local tested Git blob hashes before branch update. Requires swiftc and a repository checkout. Full iOS CI and on-device execution remain pending. No production BLE, activity persistence, sleep, recovery, strain or HRV changes. No trained MG model is installed. Next: same-domain labeled data collection and separate held-out validation, causal exercise/set inference and native app integration only after validation. Keep research draft.
