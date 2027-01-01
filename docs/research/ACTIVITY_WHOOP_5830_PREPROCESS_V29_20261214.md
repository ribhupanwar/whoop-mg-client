# V29 — orientation and fixed-rate filtering reference

## Original executable evidence

Live read-only Ghidra 12.2 queries on the pinned WHOOP 5.83.0 project (job 95754227e5b446b58961e3202f3594c1):

- 0x106a8c294: quaternion derivative update with normalized acceleration and normalized correction gradient, consistent with gradient-descent fusion. Exact gains and mode names are unresolved.
- 0x106a8c4d8: alternate quaternion update with proportional and accumulated integral correction. Exact mode selection is unresolved.
- 0x106a8c68c: quaternion-to-Euler equations with clamped asin argument. Storage consistent with w,x,y,z.
- 0x106aa5e1c: finite angle check, wrap by 360 to +/-180 and accumulate wrapped differences.
- 0x106aa560c: interpolation of four three-component vectors, a + fraction*(b-a).
- 0x106aa6574: four vector filtering calls and output-grid index / 50.0.

Variable timestamps, source changes and placement transforms in the vendor pipeline are not reproduced by this fixed-rate reference. No new final repetition aggregation or general sport-classifier producer was verified.

## Independent implementation and tests

The standalone research module implements standard quaternion normalization, gravity projection, gravity subtraction, Euler angles, degree unwrapping, fourth-order Butterworth filtering with a 20 Hz cutoff at 100 Hz, then decimation to 50 Hz. Nominal 50 Hz passes through. First-value steady-state initialization, phase-zero grid, double precision and explicit segment resets are independent choices, not verified original behavior. No fusion estimator, model weights, production callers or missing-sample synthesis.

Six local unittest methods passed. Tested source blobs a4fc9e8be917aa5bc63d9777181143115693f4fc and b8e8227b0c170d9a9a4b93ea6ec91590b2a62062.
Run: python -m unittest discover -s tools/research -p test_motion_preprocess_reference_v29.py

## Actual private MG raw-vector replay

Independent strict inbound AA01 envelope/header CRC16/payload CRC32 parser checked reassembly against the frame log. Selected R21 blocks with full 100/100 sample counts, exact reference metadata, valid Q15 subseconds, rail-free samples and consecutive record indices/ticks. Split at invalid blocks or discontinuities. Used existing reference scaling, not new physical calibration.

| Capture | CRC-valid frames | R21 blocks | Excluded | Input vectors | Output vectors |
|---|---:|---:|---:|---:|---:|
| Office | 71 | 0 | 0 | 0 | 0 |
| First wrist probe | 14 | 0 | 0 | 0 | 0 |
| Successful wrist probe | 52 | 31 | 2 | 2900 | 1450 |

All 8700 output scalar values compared with scipy.signal.butter(4,20,fs=100,output='sos') and sosfilt with steady-state initialization then decimation. Maximum absolute difference: 2.842170943040401e-14. This is raw-axis filter validation, not original fused-vector or model parity. Ad hoc private replay harness not included; standalone implementation and synthetic tests are committed. No individual values, identifiers or raw captures committed.

Remaining: verify source placement mappings, fusion mode selection and initialization, quaternion trajectories, variable timestamp resampling, model mode selection, final repetition aggregation and separate sport detection. No production BLE, sleep, recovery, strain, HRV, activity thresholds or persistence changes. Research draft only.
