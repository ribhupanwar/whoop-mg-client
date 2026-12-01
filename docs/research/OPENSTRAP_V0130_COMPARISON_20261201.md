# OpenStrap v0.13.0 comparison — 2026-12-01

Reference: Edge release v0.13.0 (2026-11-29); pinned protocol
c0341bc3444388b3c0a489c54cc50e617ebd467c and analytics
b92686a20e4a9a1852d5e43c52d3e3b42f360e7b. STRAP base ed9d298.
Independent implementation, not a port of OpenStrap's AGPL source.

## Changes in this batch
- Offline multi-night sleep AI research: within-night, preceding seven-day
  and long-term medians, minimum three eligible prior nights, atypical HR
  flag, optional explicitly qualified skin temperature. Held-out nights
  cannot update the profile; each training night folded once. Compare
  original AI, personalized AI and existing baseline on identical epochs.
- Private raw-to-epoch export with explicit reference-label join, coverage,
  and conservative gap-aware RR features. No synthetic reference stages.
- Stress diagnostics count unavailable minutes accurately and reject future
  records; legacy display cannot present future stress as current. Stress
  calibration/scoring formula unchanged.

## Local workflow
  python -m whoop.sleep_epoch_export capture.csv epochs.csv --night 2026-12-01
  python -m whoop.sleep_epoch_export capture.csv paired.csv --night 2026-12-01 --reference independent_stages.csv
  python -m whoop.sleep_ai_profile combined_paired.csv --test-nights 2

Reference CSV columns: epoch_unix (absolute 30-second UTC grid), reference_stage
(awake/light/deep/rem). Keep raw and paired exports outside Git. For benchmark,
retain only independently aligned rows with both reference and baseline labels
and report missing/unmatched counts; do not infer labels from stage durations.
Set profile_eligible=1 only for complete independently verified, non-overridden
canonical nights; set skin_temp_valid=1 only with documented signal quality and
units. Generic export intentionally leaves both flags zero. RR feature is an
experimental gap-aware approximation, not native STRAP HRV or WHOOP parity.
Respiration/pulse features remain empty without qualified optical measurements.

## Remaining review gates
- Bathroom continuity is independently tracked in #407; do not duplicate.
- STRAP Hrv already segments contiguous runs and deduplicates retransmissions;
  daily MetricHistoryView draws gaps. Verify cross-day HRV/health chart UI with
  actual gap fixtures before changing visualization.
- HistoryAnalysisCache fingerprints algorithm and inputs and saves night
  checkpoints. Background scheduling, durable pending job recovery and heavy
  derive contention need lifecycle/device replay, not a blind port.
- OpenStrap's Baevsky 0–100 floor change is a different algorithm from
  STRAP's personal 0–3 activation model. Do not import that scale. Audit low
  saturation, source gaps and calibration against independent minute-level
  reference before any score change. #395 remains research-only.
- HR broadcast, other-device support, new protocol decoders: no verified
  WHOOP V18/V21/V22/V26 decoder improvement in release pin delta. Hardware
  commands need on-device compatibility checks.
- Native CI and private held-out benchmark required; synthetic tests verify
  plumbing, not sleep or recovery accuracy. No production sleep-stage,
  HRV/RHR, SpO2 or recovery formula changes.
