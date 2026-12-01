# STRAP / WHOOP paired VO2 Max and Healthspan benchmark protocol

Status: research-only. Do not infer proprietary WHOOP coefficients from public patents or synthetic fixtures.

## Data collection (user-authorized exports only)

Collect a dated, pseudonymous, local CSV for each observed WHOOP weekly VO2 Max point, including:
- `subject_key`, `whoop_observed_at_utc`, `whoop_vo2_ml_kg_min`, `whoop_model_version_if_known`
- `strap_vo2_ml_kg_min`, `strap_estimator_version`, `strap_estimate_at_utc`
- `last_qualifying_gps_run_at_utc`, `gps_run_duration_seconds`, `gps_quality`, `hr_source`
- `recovery_count_last_21d`, `rhr_bpm`, `hrv_ms`, `max_hr_bpm`, `age_years`, `sex_if_voluntarily_provided`
- `coverage_minutes`, `missing_reason`, `device_firmware`

For Healthspan, capture `whoop_age_years`, `whoop_pace_of_aging`, observation date, and *separate* timestamped rows for the nine contributor values and any WHOOP-reported age impacts. Retain 180-day raw histories and 30-day trend windows with sensor provenance. Never equate absent contributors to zero, and never fabricate a WHOOP age impact.

## Evaluation safeguards

1. Keep all data local by default; no credentials, private tokens, names, or raw WHOOP API session cookies in commits, issues, logs, or PR attachments.
2. Compare only paired observations with declared date alignment; weekly VO2 Max publication is not the same timestamp as every underlying activity.
3. Split by time and subject where possible, with **holdout observations strictly later than training**; prevent overlapping 180-day feature windows from leaking holdout labels.
4. Report N, missingness, MAE, median absolute error, bias, P90 absolute error, Bland-Altman limits, calibration slope, and subgroup differences. Use bootstrapped confidence intervals where data volume permits.
5. Compare baselines (current Uth/ACSM/STRAP estimates) against proposed calibrated models on the **same** holdout set. A model is not an improvement just because training error decreases.
6. For Healthspan, assess nine-contributor completeness and projected-age fidelity separately. Check double-counting/covariance sensitivity. A public `10 * ln(hazard_ratio)` identity alone does not reconstruct WHOOP Age.
7. Never describe candidate GPS, recovery, or 90-day thresholds as confirmed WHOOP production gates without empirical evidence.
8. Production promotion requires stable, repeatable accuracy gains, documented physiological plausibility, privacy review, and passing native iOS/watchOS tests and algorithm safeguards.

## Current benchmark result

No paired WHOOP/STRAP dataset has been supplied or verified. **Accuracy: unknown**. The research functions in this PR do not calculate WHOOP's undisclosed regression or covariance weights.
