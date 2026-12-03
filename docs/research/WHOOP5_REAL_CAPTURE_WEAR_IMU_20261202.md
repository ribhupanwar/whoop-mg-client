# WHOOP 5.0 real-capture evidence — 2026-12-02

Source: user's Windows Bleak capture and printed decoder/firmware-log summaries, device firmware 50.43.1.0. The complete raw JSONL was **not** supplied to this PR; these counts are user-reported, not independently replayed.

## Observed

- History drain: 4,339 reassembled frames (CRC not independently checked), 3,054 Type-47 historical frames, 69 HISTORY_END acknowledgements.
- Type-47 revisions: V18 2,912; V26 80; V20 31; V21 31.
- V26: 80 records, 2,000 optical samples at 25 Hz; reported V26-v18 acceleration difference at most 0.0000492 g. This supports the motion field, **not** PPG pulse accuracy.
- V21: 29 of 31 historical records decoded, 2,898 accelerometer samples. Independent accelerometer and gyroscope counts observed (99/99 and 100/100). Separate live frame reportedly showed accel 100 and gyro 99, with three early gyro-X raw int16 -32768 values.
- Firmware wear-state log: 10:01:19 on-body -> off-body; 10:03:24 off-body -> on-body. Other snapshots included 09:38:56 and 10:05:04; 42/42 reported off-body seconds had zero wrist metric. The exact clock/timezone and whether these logs can arrive live are not yet verified.
- No observed packet type 0x33 (51) or 0x34 (52). **Absence in these captures does not prove the firmware never emits them.**
- Packet 0x2B (43) is live raw IMU; command opcode 0x51 START_RAW_DATA is not packet type 51.

## Implemented here

V21 exposes diagnostic-only signed-int16 lower-rail candidates (scaled to -2000 dps). Raw decoded sample arrays, sample counts, scoring and activity algorithms remain unchanged. The value may indicate warm-up, clipping or an actual rail; further real frames are required to decide.

## On/off-body notification implementation gate

The firmware log supports an off-body state hypothesis, **not** proof that iOS receives timely state-change events. Before enabling notifications, establish the live event's exact packet/field and timestamp semantics using paired on/off wrist captures. Then add a debounced state machine (candidate 15–30 s), deduplicate notifications, mark HR=0 as unavailable rather than physiological zero, and test background permission behavior. Do not parse free-text firmware logs into production scoring.

## Required follow-ups

1. Obtain original `capture_51_52.jsonl`; validate CRC, timestamps, exact raw byte offsets and replay V20/V21/V26 across Python and Swift.
2. Explain 2 V21 records rejected in the user's historical decode; retain rejected bytes with reason codes.
3. Confirm whether -32768 gyro readings recur, are limited to warm-up, or occur as genuine saturation.
4. Verify on/off-body state transport live and add notification UX in a separate implementation PR.
5. Compare protected sleep, RHR, HRV, recovery input eligibility with off-body gaps before any production change.

No claims of 1–3% WHOOP parity or new Type 51/52 decoding are made.
