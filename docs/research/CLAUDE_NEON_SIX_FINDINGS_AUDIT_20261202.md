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


## NOOP #845 primary-source reconciliation (2026-12-02)

Primary source: https://github.com/ryanbr/noop/issues/845 (comments by vishk23, July 26, 2026). These are **author-reported census results**, directly verified as present in the issue discussion, **not independently reproduced from its raw 18,650 frames**.

- Corpus: 18,650 CRC-valid V18 records (18,602 from one contiguous 5.17-hour HCI/ATT sleep capture, 48 from NOOP). Essentially a single resting night, no validated walking/exercise/off-wrist comparison.
- Absolute frame @36 bit 7 clear: 748 records, 70.32% with `rr_count == 0`; bit 7 set: 19.83% missing. Consequently ~29.68% of bit-7-clear records **still emit RR**. This measures firmware withholding, **not ECG-verified beat error**.
- Absolute @108/@109 both 128: 757 records, no single-channel-only 128 occurrences. Reported RR missingness 79.44% vs 19.41% otherwise, relative risk **4.09×**; low-motion subset **4.11×**. **Neither ratio belongs to @36 bit 7.** These are RR-missingness associations, not ECG accuracy validation.
- Absolute @37 duplicates HR @22 in 99.51% of the 18,602-record subset; `u16@36 / 256` is **not** fractional HR. @36 is a flags byte; @37 is usually duplicate integer HR.
- Absolute @40 is interpreted by the NOOP author as a saturating 0–255 HR confidence-like signal, not an independently validated probability. Absolute @113–116 remains an unnamed f32.
- The author describes absolute @106 and @107 as independent raw u8 channels, and @108/@109 as paired optical amplitudes; their actual physiological/electronic meanings remain unverified.

**Coordinate contract:** Full Gen5 frame includes an 8-byte envelope header. Thus absolute @22/@36/@37/@40/@108/@109/@113 map to inner @14/@28/@29/@32/@100/@101/@105. Do not confuse full-frame and inner offsets or treat the complete 124-byte frame as the 124-byte inner payload. Validate the envelope CRC16-Modbus and CRC32 before using a real fixture.

**STRAP provenance gap:** On main, `whoop/records.py:decode_v18` exposes `psnr_b=signed_byte(100)` and `psnr_a=signed_byte(101)`, while NOOP calls the same raw offsets optical amplitude channels. No source here establishes these bytes as calibrated pSNR in dB, nor proves they are V26 FFT-derived spectral SNR. Audit every downstream consumer before renaming; expose neutral raw aliases in diagnostics only, retaining backwards compatibility until migration is safe. `signal_quality_log_variance` reads inner @105, also not an independently validated physical quantity.

**No scoring change:** Preserve every plausible emitted RR beat regardless of @36 bit 7, @40, @108/@109 sentinel, or @113 float. Do not infer inaccurate beats from `rr_count == 0`. Treat all such fields as shadow diagnostics until synchronized paired ECG/RR data support a filter across firmware, sleep, rest and movement.

**Paired-beat acceptance metrics:** Match WHOOP emitted beats against aligned ECG peaks using predeclared timestamp tolerance and RR error thresholds (20 ms and 50 ms sensitivity analyses). Track ECG reference coverage separately. With valid/invalid emitted beats as truth and keep/reject as the filter: TA=valid kept; FR=valid rejected; FA=invalid kept; TR=invalid rejected. FRR=FR/(TA+FR); FAR=FA/(FA+TR); rejection precision=TR/(TR+FR); bad-beat fraction among kept=FA/(TA+FA). Report undefined denominators as unavailable rather than zero. Unmatched device beats require clock/alignment quality checks before labeling them phantom.

**Regression acceptance:** (1) absolute-vs-inner offset equivalence; (2) bit7-clear with nonempty RR must remain ingested; (3) @108/@109 0x80 pair is logged, never hard-gates RR; (4) no unaligned UInt32 loads when decoding f32; (5) synthetic confusion-matrix tests distinguished from hardware evidence; (6) paired real-ECG replay and CI before any scoring change.

Source attribution: NOOP issue #845 discussion, based primarily on @digitalerdude's public PacketLogger capture. STRAP's own capture-specific observations may differ by firmware and source; do not silently merge population counts across corpora.
