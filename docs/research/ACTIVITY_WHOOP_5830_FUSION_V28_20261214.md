# V28 — original WHOOP motion fusion, resampling and feature-row evidence

## Provenance and actual V27 run

Read the entire owner-run ipa-motion-metadata-v27.log (48,057 bytes) in four bounded windows via STRAP-PC. The report identifies the same pinned WHOOP 5.83.0 executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e and 671,160 linker starts. It reports 31,498 type-section records, 4,327 unresolved/invalid entries and 37 matching candidate types, uncapped. The count differs from prior index scope and does not imply complete type coverage. V27 resolved protocol names V2DetectionCore.Classifier (3 requirements) and V2DetectionCore.RepModel (2 requirements). Named requirement-to-witness mapping is not recovered. Common span 0x106a423f8..0x106a42a18 includes both table addresses and 8 indirect branch encodings. V27 counts 64 direct B/BL encodings including local branches, unlike V26's narrower retained branch report. No dynamic dispatch proof from those counts.

## New metadata and executable evidence

| Type | Descriptor | Selected fields |
|---|---|---|
| MotraMotionKit.RawMotionFrame | 0x10aa265f8 | timestamp, accelerationG, rotationRateDPS |
| V2DetectionCore.FusedSample | 0x10aa270c8 | userAcceleration, rotationRate, gravity, attitude, quaternion |
| V2DetectionCore.MotionNormalizer | 0x10aa27270 | rawFusion, rawFusionKey, timestamp state, resampler |
| V2DetectionCore.NormalizedMotion | 0x10aa27298 | timestamps, userAcceleration, rotationRate, gravity, attitudeDegrees, segmentBreaks |
| V2DetectionCore.ProcessedMotionSample | 0x10aa27358 | position, segmentID, timestamp, userAcceleration, rotationRate, gravity, attitudeDegrees |
| V2DetectionCore.StreamingMotionResampler | 0x10aa27728 | input period, regular/output grid, previous values, acceleration/rotation/gravity/attitude filters |

Live decompilations in the hash-pinned Ghidra project confirm the following, not merely type-name matches:

- 0x106a93d64 calls fusion routine 0x106a8c05c at 0x106a94188, then resampler 0x106aa4c44. Fusion routine converts gyro degrees to radians, updates and normalizes a quaternion, computes a gravity vector, subtracts gravity from acceleration, and computes attitude terms. Two update paths 0x106a8c294 and 0x106a8c4d8 are present. The exact algorithm mode selection, initialization, coordinate conventions and full physical parity are not established.
- 0x106a930a8 is another path calling the same resampler. 0x106a944dc performs timestamp selection/gap tracking. 0x106a94c40 resets state on a source-key change. No claim of exact gap threshold.
- 0x106aa5b04 initializes input-rate state, compares against 50 Hz with a 0.001 tolerance, and constructs two filter stages per vector family. Observed cutoff expression min(0.45 * input rate, 20) and denominator constants consistent with a fourth-order Butterworth lowpass design; exact coefficient implementation/initial conditions still require validation. 0x106aa6064 handles timestamp-grid interpolation and calls 0x106aa6574. The latter calls vector filtering at 0x106aa6ba4 and computes output timestamps using output-grid index / 50.0. Thus a 50 Hz grid is directly evidenced. The hardware's 100 Hz acquisition is not the same as the app's resampled grid.
- 0x106a9c3a8 calls row builder 0x106a9c4b0 at 0x106a9c42c for each processed sample. Row builder reads four vector fields through ProcessedMotionSample metadata offsets +0x1c, +0x20, +0x24, +0x28 (consistent with ordered userAcceleration, rotationRate, gravity, attitudeDegrees fields and Swift struct field-offset vector). It packs the first two three-axis vectors, computes their Euclidean magnitudes, and selects a width-dependent layout. Width 9: the six axes, two magnitudes and signed dot product of first vector and third vector. Width 11: six axes, third three-axis vector, then two magnitudes. Optional 13/14 branches add angle features; not implemented. Field names for these operands are inferred from the verified metadata order, not a runtime type reflection dump.
- Window extraction 0x106aaa0b4 calls MotionTimeline slice 0x106a97a5c and row batch 0x106a9c3a8, checking the expected row count. The mode and window length are supplied by state. 0x106aa8298 calls this extractor. Its observed hash-table helper 0x106abba5c is deduplication-related and not itself a model prediction.

The row builder's 9/11 widths are consistent with V24 model tensor contracts. The end-to-end model-specific mode selection, exact tensor units, window hops and final runtime connection to both models are not fully established. At 50 Hz, 100 and 300 positions would correspond to nominal 2- and 6-second windows if supplied directly from that grid; this is a conditional calculation, not measured inference latency. General automatic sport classification is still unresolved.

## Independent research implementation

Added tools/research/motion_feature_pack_reference.py and test_motion_feature_pack_reference.py. They implement only the mathematical row layouts on caller-supplied named normalized vectors. No raw six-axis input promotion, invented gravity, proprietary model import, fused-signal producer, resampler or production caller. Python double arithmetic is not a claim of Float32 bit parity. Five local unittest methods passed: exact 9/11 layouts, signed projection, stationary values, malformed/nonfinite/unsupported/overflow inputs. Source blob 882f2f934cbb0331806bfa3e3eef2ea58e0c8973, test blob 3f62a5c1e5db35ef975771e2ec17bd7f8a7d3ec6. Run: python -m unittest discover -s tools/research -p test_motion_feature_pack_reference.py

No actual MG fused-vector replay or original model runtime execution; the owner-run V27 report is actual IPA metadata evidence. No production BLE, sleep, recovery, strain, HRV, persistence or activity thresholds changed. Next: pin fusion modes/coordinate conventions, recover complete 50 Hz resampling and model window state, validate independently generated fused features on labeled MG data, and trace final repetition aggregation and separate sport-classifier producer. Keep research draft.
