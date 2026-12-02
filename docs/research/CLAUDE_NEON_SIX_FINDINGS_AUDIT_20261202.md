# Claude + Neon six-finding integration audit (2026-12-02)

Status: **research-only**. No production decoder, biometric score, or calibration is changed. Reports were based on public sources and did not inspect STRAP. Findings below are independently checked against STRAP main's `whoop/records.py` and `ios/Strap/Band/BandLink.swift`. Hardware-level parity is **not** claimed.

| Finding | Existing STRAP evidence | Required follow-up / acceptance gate |
|---|---|---|
| V26 PPG conflict | `decode_v26` reconstructs a 20-bit anchor + 24 signed deltas into 25 samples (inner length 76); Neon proposes 24 direct i16 from absolute frame [27:75] | Run **same CRC-valid raw capture** through both candidate decoders; verify timestamp, firmware, frame-vs-inner offsets, reconstructed beat count, and pulse morphology against V18 HR. Do not replace working decoder from text-only evidence. |
| V18 quality bytes | `decode_v18` reads `hr_quality_flags=inner[28]`, quality log-variance from `inner[105]`, and pSNR from `inner[100:102]`. Neon uses **absolute frame** offsets 36/40/108/109. | First normalize absolute-frame vs inner-relative offsets (Gen5 header = 8 bytes). Preserve RR independently; do not hard-gate RR on bit 7 because existing STRAP capture observations contradict this. Compare candidate confidence against paired quality/HR errors before promotion. |
| R16/R17 ECG | Existing MG ECG decoder and sentinel tests/PR #428 must be consulted; 0xFFFF means missing, not 65535 ms. | Add CRC-valid real-frame fixture tests for status block, declared sample counts, R16 lead-off I/Q little-endian and sentinel, keeping native HRV units unknown until non-sentinel paired data exists. Avoid duplicating #428. |
| Type 51/52 IMU | V21 100 Hz motion decoder exists; this is **not** proof of Type 51/52 scaling. | Archive raw Type 51/52 packet bytes, firmware, timestamp, declared counts and raw u16 words; only enable physical acceleration/gyro values after known-orientation hardware captures confirm axis, signedness and scale. |
| V20/V21 alignment | `whoop/records.py` has V20/V21 decoding; header has Unix seconds and 1/32768 subsecond field. | Test exact (unix, subsecond) pairing on real capture, retain burst index/layout marker where verified, quarantine future timestamps from biometrics while preserving raw frames. |
| Respiration RSA + PPG | Existing candidate native respiration byte and RSA work must be benchmarked; V26 waveform is not a validated SpO2 source. | Shadow-only quality-gated RR RSA and high-SNR V26 respiratory modulation; require paired official nightly reference, sufficient valid stationary windows, error distribution and confidence before changing displayed metric. |

## Safety invariants

1. Proprietary V18 historical RR is decoded as **milliseconds** in `decode_v18`; standard GATT 0x2A37 RR uses 1/1024-second units. Do not apply the GATT converter to historical records.
2. STRAP Gen5 envelope uses **CRC16-Modbus header + CRC32 payload**, not the proposed CRC8 header; the verified CLIENT_HELLO vector is consistent with CRC16.
3. `BandLink.persistHistoryChunk` flushes raw capture and commits the archive before enqueueing HISTORY_END ACK. Both failure branches stall ACK. Audit coverage of *unknown/partial* raw records separately.
4. V18 @82 is **experimental SpO2 candidate only**, never a calibrated measurement or recovery input.
5. Unknown layouts and future timestamps must not poison HRV, Recovery, Sleep, Stress or sync cursors.
6. No production metric change until real-frame parity and full CI pass.

## Requested fixtures

For each real record: full unmodified hex frame (with privacy-safe timestamp handling and original CRC retained separately), hardware model, firmware, record version, packet type, record length, declared sample count, expected parsed values, and source provenance. For V26 include simultaneous V18 HR; for respiration include official WHOOP nightly respiration; for Type 51/52 include known device orientations. Never invent golden bytes.
