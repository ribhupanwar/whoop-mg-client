# Adaptive Sensor Fusion V6 — offline research batch (2026-12-03)

This extends, not replaces, VitalAccuracyV3 and research_accuracy_v5. The new module accepts already decoded and independently quality-gated measurements. It is deliberately not connected to production health tiles, BLE, or raw waveform decoders. No clinical SpO2/ECG calibration, firmware assumptions, or proprietary WHOOP weights.

## New functionality
- Exact-window consensus, explicit device/firmware/method/unit identity, verified clock and channel mapping, motion and coverage gates.
- Require distinct modality and physical lineage; same PPG stream decoded twice is not independent. Disagreement is missing, not an average. IMU is a quality gate, not a fabricated respiratory measurement.
- Personal calibration: robust bounded offset on at least 14 prior reference nights, immutable chronological cutoff, at least 14 common held-out nights, coverage no worse than baseline or raw candidate, absolute error improvement and no regression against raw candidate. No automatic production promotion.
- Use existing error-stat implementation; compare on identical held-out nights, report availability separately. Scope rejects firmware/device mixing and duplicate dates/reference IDs.
- Local JSON CLI: `python tools/adaptive_fusion_lab.py input.json --output report.json`. No upload or cloud. Input is a local object with scope, optional windows and/or nights plus cutoff. Scope fields: device, firmware, metric, unit, method. Each window has start,end,observations (Evidence fields); each night has PairedNight fields. Each row must carry its own scope. See module dataclasses for exact fields. Reference kinds are caller-attested; the tool cannot authenticate exports. Do not label synthetic rows official in real use.

## Validation
`python -m unittest tests.test_adaptive_fusion -v`
Tests are synthetic and validate policy only; no hardware/WHOOP superiority demonstrated. Thresholds are proposed engineering defaults, not calibrated clinical limits. Need aligned native ECG/PPG/RR captures, verified source lineage and firmware, real export nights, chronological independent review. The existing Swift fusion does not yet have a persistent full-night optical archive; do not imply that this new offline interface supplies it. No algorithm-freeze changes or changes to existing production paths.

## Next integration gate
Capture/replay actual overlapping windows with verified sample clocks, channel mapping, IMU coverage and independent reference. Compare existing candidate and this layer on identical held-out nights, then review a separate native implementation. Never promote based solely on a synthetic test or an agreement statistic.
