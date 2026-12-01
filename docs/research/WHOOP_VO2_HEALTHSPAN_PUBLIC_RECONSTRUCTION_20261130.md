# WHOOP VO2 Max + Healthspan: public-method reconstruction (2026-11-30)

**Scope:** public patent / white-paper methodology, not WHOOP proprietary score recovery. Production STRAP calculations and display remain unchanged.

## Source evidence

- WHOOP patent application US20260263002A1 (published Sep 10, 2026): https://patents.google.com/patent/US20260263002A1/en
- WHOOP official VO2 accuracy (248 lab participants, 3.7 passive vs 3.3 GPS MAE): https://www.whoop.com/us/en/thelocker/how-accurate-is-whoop-vo2-max/
- WHOOP Healthspan white paper (42 pages): https://assets.ctfassets.net/rbzqg6pelgqa/3ONehqJslbqxI7CQlwGjfT/36429d6f66940e1fd866a772ed5bfc93/WHOOP_2025_White_Paper_Healthspan__6_.pdf

## Important distinction between patent possibilities and released behavior

Patent FIG. 6 describes selectable passive, active/GPS, passive-plus offset, lab/manual calibration modes with optional precedence. A patent describes implementations and alternatives; it is **not** evidence that every branch is deployed in today's WHOOP production. The published model regressors and possible model families do not disclose trained weights or an exact scoring function.

WHOOP product eligibility includes 14 recoveries/21 days, and a qualifying 15+ minute GPS run is recommended. The 90-day lookback is a patent example. Our research candidate takes an explicit input for each independently computed estimate; it does not train a WHOOP clone.

## Healthspan numerical reconstruction constraints

White paper p.12 defines delta years = 10 ln(HR), where HR is hazard ratio, **not heart rate**. Nine published contributors: sleep duration/consistency, steps, HR zones 1–3 and 4–5, strength activity, VO2 Max, resting HR, lean mass. Relative hazards must be measured against the health-optimized referent, with age-specific effects when evidence requires. On p.15, WHOOP explicitly describes structural-equation modeling from an internal empirical covariance matrix to avoid double counting. This matrix, fitted structural model, adjustment factors, individual complete hazard curves, and exact reference definitions are not disclosed in a machine-reproducible set.

White paper pp.18-19: current Age is based on prior six months, while Pace compares current Age to projected Age assuming recent 30-day behaviors continue for six months; reported pace range -1x to 3x. **Do not create projected scores or infer hidden coefficients without observed data.**

## Implemented research-only pure functions

- `VO2MaxPatentResearch`: deterministic candidate mode selection with eligibility, GPS staleness, last paired offset, lab input, validity checks and provenance. It is not a WHOOP regression model.
- `HealthspanHazardResearch`: exact published hazard-ratio transform, strict nine-contributor availability, no double-inputs, no missing = 0 imputation, explicitly provided projected Age for Pace.
- Unit tests use clearly synthetic values for deterministic algebra only. Such tests do not establish physiological accuracy or WHOOP parity.

## Next validation gate

1. Source complete timed samples from real STRAP/Apple Watch runs, user-authorized WHOOP VO2 trends and optional lab CPET. Align dates, protocol and input coverage before comparing.
2. Extract each historical WHOOP Healthspan contributor age-impact display at aligned times when authorized, along with raw 180-day metrics and 30-day trends. Fit transparent candidate curves on training captures; evaluate on separate holdout periods; preserve uncertainty and limits.
3. Independently verify correlation adjustment against longitudinal paired observations. No coefficient spoofing from a single snapshot.
4. Check full Swift compiler, simulator build, algorithm regression guard and matrix jobs in CI. Do not enable production outputs or claim parity before observed accuracy and provenance checks.
