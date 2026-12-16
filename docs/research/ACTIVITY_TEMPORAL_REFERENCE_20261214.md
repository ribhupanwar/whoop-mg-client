# Activity Intelligence V7: temporal and repetition references — 2026-12-14

Research only, additive to the V6 branch. No production classifier replacement, live caller, model weights, Core ML integration, BLE, persistence or physiological algorithm changes.

## Temporal benchmark

Six synchronized acceleration/gyro axes; explicit boxcar resampling of 25/50/100 Hz input to 25 Hz, not a vendor filter. Four causal Conv1d layers (24 channels, kernel 5, dilations 1/2/4/8); 61-sample receptive field (nominal 2.44 seconds), mean/max pooled observed-window embedding and class logits. Window scores become available only after the full window. Fixed architecture, 40 training epochs, seed 20261214; train-only scaling, inverse class-count loss weights, separate subjects for calibration and test. Empirical per-class distance and logit-margin gates require at least three correctly ranked calibration windows, reject ties; not probability calibration. No trained weights are stored.

MHEALTH keeps the V6 right-lower-arm channels, 10-second windows, raw label/null boundaries and subject splits. DSADS uses individual five-second right-arm segments rather than assuming adjacent files are continuous; includes elliptical, stepper, rowing and two stationary bicycle classes, with jumping/basketball held out. Separate model per dataset. Public-data benchmark not executed: direct UCI and GitHub raw downloads both failed DNS in this environment. No real-data V7 accuracy, elliptical/rowing accuracy or physical MG result claimed. Reused MHEALTH test subjects cannot constitute a new deployment gate. The loader is not live segmentation and excludes MHEALTH null intervals. A strength-training exercise taxonomy is still missing.

Reproduce from root with a separately installed CPU PyTorch:
- python -m tools.benchmark_activity_temporal mhealth /path/to/MHEALTHDATASET
- python -m tools.benchmark_activity_temporal dsads /path/to/data

Dataset attribution and V6 provenance: MHEALTH_ACTIVITY_CALIBRATION_20261214.md and ACTIVITY_HYBRID_BENCHMARK_20261214.md.

## Repetition counter

Causal low-high-low hysteresis reference on an explicitly preselected, qualified scalar exercise signal. Exercise-specific axis/polarity/thresholds must be supplied by the caller. Enforces duration bounds, does not count partial cycles, resets on gaps/invalid samples or explicit exercise boundaries. The peak timestamp is the first upper-threshold crossing, not the physical maximum. No automatic exercise recognition, universal rep count, labeled strength data or physical performance claim.

## Validation

Seven new isolated Python tests passed with local CPU PyTorch: four temporal (including causal prefix, subject leakage and dataset boundaries) and three repetition tests. Synthetic constant-class fixture tests training and abstention mechanics only; it is not an accuracy benchmark. No whole-repository, native iOS or physical-band validation was performed for this change. Torch remains optional and the temporal tests skip if it is unavailable. Next gate: execute both real-data benchmarks; collect annotated strength reps and free-living MG recordings; compare against V6 on matched windows and measure false detections/latency; do not deploy before independent validation.
