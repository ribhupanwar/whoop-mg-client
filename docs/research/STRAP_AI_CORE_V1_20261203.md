# STRAP AI CORE V1 — native continual-learning foundation

One local batch, no cloud or paid API. Existing production scores, raw capture,
BLE, Sleep AI MAX Python model and V6 sensor fusion remain unchanged.

- Native Swift daily learner runs opportunistically on foreground, calendar day
  changes and after settled history updates. iOS does not guarantee execution
  while suspended. No new BGTask registration; no Core ML model is bundled.
- Learns only from explicit complete overnight manual corrections with original
  detector start/end, matching current algorithm version and local timezone.
  Duplicate or conflicting nights are not counted twice. The existing cached
  summary lacks band identity on each historical sleep; this is a personal
  boundary advisory, NOT device-specific sensor calibration.
- Minimum 14 training and 14 held-out correction nights; median offset bounded
  to 15 minutes, must improve boundary MAE by at least 60 seconds without
  worsening either endpoint. New model must beat the prior model on a fresh
  holdout. Five new regressing nights or deleted training evidence rolls back
  to baseline. Original records stay intact.
- Atomic local model ledger with model version, accepted/rejected counts and
  rollback history counters. Settings exposes status, opt-out and reset.
- This V1 is a real native statistical learner, not a neural-network claim.
  The learned offsets are advisory only; no production detector calls them.
  No autonomous code/firmware modifications or synthetic labels.
- Next: provenance-qualified sleep epoch/label adapter, independently validated
  Core ML classifier, V6 sensor calibration data adapter, qualified physiological
  metric evidence and self-healing diagnostics integration. Separate production
  promotion requires real longitudinal evidence and explicit review.

Tests: synthetic policy and persistence checks; full native build and real
device replay required. No claim of improved actual accuracy or competitor parity.
