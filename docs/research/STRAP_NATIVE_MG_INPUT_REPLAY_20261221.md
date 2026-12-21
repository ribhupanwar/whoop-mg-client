# STRAP native sensor replay and classifier handoff

Base: `6711c6b261c168584617d5fb36b0505adaf941f1`. This branch only extends existing offline replay and adds an opt-in exact Python decode. It does not modify live scoring, BLE, policy flags, firmware, or model training.

## Verified in source and replay

- **R21:** Both decoders read signed, little-endian X/Y/Z arrays from offsets 20/220/420 (accel) and 632/832/1032 (gyro), preserving axis order and independent declared counts. Offline Python now opts into exact decoder units (`raw / 4096` g and `raw × 2000 / 32768` degrees/s), matching Swift instead of passing through the legacy 4/2 decimal rounding. Existing callers unchanged. Local sanitized WHOOP 5.0 packet replay verified 1,494 scalars across three checksum-qualified blocks; gyro counts 0/99/100. Largest rounding errors on those samples: 0.00005 g and 0.005 degrees/s. This is not physical calibration or mounting orientation.
- **Time/quality:** Use device seconds and Q15 phase, not host arrivals. Ten qualified seconds at nominal 100 Hz, with consistent metadata and no rails or duplicate record indices, are required by the existing shadow descriptor. Offline replay now also rejects windows mixing the live and historical routes or carrying a gyro range code other than the observed reference code 5. Unknown ranges can still be observed in decoder parity; they do not produce a model input. Missing or partial channels are not filled; a measured zero is not missing. Physical packet-loss rate cannot be inferred from these short startup fixtures.
- **R18:** Both actual decoders agree on selected motion fields in mixed synthetic replay. Byte 97 is a motion spectral bin, `0.732421875` cycles/min per nonzero bin, not step cadence or activity ID. Hardware cadence period is retained raw; the prior firmware-specific `12000 / raw` conversion depends on the 50 Hz pedometer and cannot establish freshness by itself.
- **R22:** Both actual decoders agree on subversion-0 Tag-6 axis layout, raw counters, adjacent magnitude delta (g), and the raw cadence word in synthetic replay. The 25 Hz stream is not upsampled or treated as independent gyro. Prior writer audit explains state-dependent counters; do not use them as an independent cadence oracle. Opaque variants remain missing.
- **Alignment:** The aggregate report counts only unique exact (seconds, Q15 phase, record index) matches; it does not impute fallback features or stitch rows with merely matching integer seconds.

## Hydrogen handoff

From its own checkout, with Python and Swift available:

```sh
python -m tools.benchmark_activity_mg_native_parity --self-test
python -m tools.benchmark_activity_mg_native_parity PRIVATE.jsonl --private-features LOCAL_FEATURES.json
```

Input is the existing capture schema with inbound chunks plus their decoded frame mirror. Framing, lengths and CRCs are checked before replay. If input exceeds the offline limit, take a bounded capture segment beginning and ending on complete frames. The optional file is new-only, local, and sensitive: it contains device timestamps and versioned 32-dimensional shadow input vectors, each covering ten seconds. Nine adjacent windows can overlap one window; split by subject/session, not by window. Never commit the file or conflate feature parity with classifier accuracy.

## Remaining gates

STRAP-PC was offline; existing Ghidra exports and recorded writer findings were reused rather than repeated. No new firmware producer qualified. The locally replayed physical fixture is WHOOP 5.0, **not** labelled MG. The prior authorized MG report documents a separate 12-packet 50.44.1.0 capture, but its raw file was not accessible in this pass. No fresh MG-labelled workout or paired physical R18/R22 replay; no physical axes/orientation calibration; no native iPhone CI result claimed. Routine app validation remains required before any production adoption.

## Follow-up: canonical labelled windows and retained MG checks

For labelled comparisons, use the same non-overlapping, ten-second tiles and
whole-interval annotations as the existing qualification/scoring tool:

```sh
python -m tools.benchmark_activity_mg_labelled PRIVATE_MANIFEST.json --private-windows LOCAL_WINDOWS.json
```

This mode qualifies and exports only; it never fits or scores a model. It
preserves the canonical participant split, capture boundaries, exact
retransmission handling, and relative Q15 start/end. Participant and capture
names are not exported. The file still contains sensitive activity labels and
derived motion: keep it private. A window crossing an annotation boundary has
a null label, not an inferred activity. Use the existing evaluation rules and
minimum cohort coverage before comparing scores. The dense parity export above
is a separate one-second-stride input witness, not scored ground truth. Do not
label it by the start or pick every tenth surviving row after missing windows.

Read-only replays after STRAP-PC returned online:
- Retained MG 50.44.1.0 live capture: 12 R21 packets, 7,188 exact
  sensor scalar matches. One complete ten-second descriptor qualified;
  all 32 features agreed within 8.89e-16. Two startup windows were rejected.
- Separate retained MG 50.44.1.0 historical baseline: 107 inbound frames with
  verified CRC, including 30 distinct R18 records. Swift and Python agreed on
  R18 motion and spectral fields; 8 records had a nonzero spectral bin and all
  30 had a nonzero period byte with zero high byte. A nonzero period alone does
  not establish freshness or physical step cadence. No R21 or R22 Tag-6 was
  present in this capture. Neither capture has independent workout labels.

No raw capture or derived personal vector was committed. This does not qualify
R22 live fallback or any new firmware producer for production.
