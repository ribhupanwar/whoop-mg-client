# Guarded whole-set recovery and measured boundary regression

[Actual two-stage CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49580355740) passed five tests and source replay. Guarded calibration 56/152 correct, 15 wrong/unmatched, zero background/other/unscored; repeated development 50/130 correct, 9 wrong/unmatched, zero background/other/unscored, F1 .52910. Exploratory development 63/130 correct, 38 wrong/unmatched, one unsupported-exercise false name. Its sole calibrated shoulder press count emitted in development was outside ±1; no correct count. Guarded arm zero counts. No production qualification.

New experiment:
- Reproduce exact two-stage training proposal count and guarded naming results. Train multi-output boundary-offset forest exclusively on training positive proposals with full observed truth. Fixed 15-second offset range and class-conditioned features, participant/class cap and weighting. Adjust only inside the same measured run, snap to observed rows and reject conflicting or too-short corrections. Compare half/full correction.
- Existing guarded NMS decisions remain fixed during additional class-specific rescue. Only disjoint proposed intervals may be added. Twelve frozen policies; require at least three complete correct calibration additions from two people, zero wrong/unscored additions. Recheck combined rescue support.
- Six paired arms, baseline/rescue and each half/full refinement. Apply current legacy and V360 counters including concurrent signed-excursion candidate changes. Explicitly include >1 count errors in veto and reporting; this was not included in the prior combined wrongOrUnscored field. Preserve primary naming denominators, no test-driven selection. Boundary adjustment may shift original intervals, never crosses sensor gaps or other accepted sets.
- All choices frozen on calibration; V336/V342 development people reused, no independent-test or native MG claim. No raw data, model weights or production changes. MM-Fit reserved cohort unopened.

Microsoft RecoFit data, CDLA-Permissive-2.0; Morris et al., CHI 2014, DOI 10.1145/2556288.2557116. New CI pending at authoring.
