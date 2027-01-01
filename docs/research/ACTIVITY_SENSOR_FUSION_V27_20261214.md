# Activity Intelligence V27 — spectral motion and qualified summary alignment

Research-only. Preserve the V21/V22 32-value hybrid descriptor verbatim. Append sixteen native-rate spectral features from 10-second, 100 Hz six-axis windows: per accel/gyro group five normalized frequency-band powers (0.3–0.8, 0.8–1.5, 1.5–3, 3–6, 6–15 Hz), dominant bin, peak power fraction, and log band energy. Sum physical-axis spectral power after mean removal and Hann taper. No recovered vendor weights, gait-to-sport rules, or rep count inferred from the spectrum.

The aggregate CLI connects existing strict AA01 reassembly, existing V30 reference-profile qualified segments and existing V21 hybrid to V27 features. The stricter consecutive-index/reference-metadata arm may reject otherwise V22-eligible interleaved records; it is a research comparison, not a replacement for V22 or a production data-loss policy.

Optional R18 input is an explicitly source- and clock-qualified JSONL sidecar, with acquisition Q15 tick and availability mapped to the same clock. Its qualification and clock mapping must be independently established by the caller; the tool does not authenticate them or derive R18 from raw bytes. Each exact ten-position join rejects foreign clocks/devices, conflicting duplicate seconds and data not available by window close. Full HR context requires ten independently quality-qualified plausible HR values. Full gait context requires ten valid raw gait values, with walk/run/unknown/unavailable/other separate. No interpolation, zero imputation, unknown-as-rest, fabricated labels, or silent motion-only model substitution. HR/gait are separate context vectors; there is no trained fused model. No private features or identifiers emitted by CLI.

Added seven unittest methods for frequency, rotation, legacy prefix, joins, missingness and CRC-to-context. **Tests committed, not locally executed in this pass**; repository CI and actual R18/R21 overlap replay pending. The sidecar test values are synthetic and do not constitute physical paired samples. Existing owner reference evidence showed no qualified overlap on the selected 59 workout intervals. No new public dataset, model fit, sport accuracy, physical validation, calorie or native integration claimed.

Run:
- python -m unittest tests.test_activity_sensor_fusion_v27 -v
- python -m tools.benchmark_activity_sensor_fusion_v27 CAPTURE.jsonl
- optionally add --qualified-summary-jsonl FILE --source SOURCE --clock CLOCK only with independently established source/clock evidence.

V24–V26 gym wiring remains unchanged. Preserve V1–V23 models, all native physiological algorithms and production persistence. Keep #640 draft.
