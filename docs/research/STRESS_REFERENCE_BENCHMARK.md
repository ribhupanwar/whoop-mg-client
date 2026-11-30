# Offline WHOOP stress reference benchmark

Source inspection pinned to Totem ef9b0502a9203d0a210f6d25ecdb636dab88804f
(src/projections/v2/stress.ts) and Atria 8fedbbdfb6a2de7640c14b4f9ddfd80123c909fb
(Atria/Atria/AtriaPhysiologicalStressModel.swift, MIT).
The equations are independently expressed for STRAP common evidence;
this is an adapter, not a byte-identical Atria V4 replay.

Totem's public projected stress timeline is 30-minute averages, not minute-level
ground truth. Its raw graph contains finer samples but their timing/coverage
requires separate verification. No account access, private API login, tokens,
or network calls are added by this PR. Import a user-authorized, local,
credential-free timeline JSON only. For independently verified finer reference,
supply explicit nonoverlapping UTC epoch-second bins with score 0–3.
Do not upload raw account responses or credentials to GitHub.

The benchmark consumes the native V3 research report (or wrapper with
stressEngineV3) from PR #395. A later diagnostic export UI must surface this
report; existing snapshot extraction is local-only. Current archived STRAP data
does not include a paired WHOOP stress timeline, so no accuracy claim is made.

Run:
python tools/benchmark_stress_reference.py --strap-report local-v3.json --reference local-reference.json --rhr YOUR_RHR --max-hr YOUR_MAX_HR --output local-comparison.csv

Uses common qualified historical windows and one past-only reference.
Atria adapter differs from native Atria: V3 uses median HR, window-level
log-RMSSD reference, and a transparent acceleration-to-intensity adapter;
Atria uses mean HR, its own pooled quiet-awake HR and daily HRV references.
Three-minute EMA half-life resets at gaps. Compare only common bins with at
least 80% STRAP minute coverage. No interpolation or future calibration.
Report resolution and missing bins. No physiological accuracy claim without
paired reference. This standalone tooling can merge independently of V3;
production stress/recovery/HRV and other algorithms untouched.

New research leads for subsequent work:
- WHOOP US20260263002A1: passive/GPS/lab-calibrated VO2 max modes. Official
  validation reports 3.7 and 3.3 mL/kg/min MAE for passive/GPS. Weights undisclosed.
- WHOOP 2025 Healthspan white paper: age impact = 10 ln(hazard ratio);
  nine contributors, correlation adjustment and 30-day to six-month projection.
  Do not invent hazard curves or correlation adjustment coefficients.
