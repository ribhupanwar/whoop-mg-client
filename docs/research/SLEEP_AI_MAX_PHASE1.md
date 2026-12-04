# Sleep AI MAX — paired staging research, phase 1

This is an independent trainable **research** softmax classifier plus learned
temporal transitions, not a neural network, WHOOP's model, or a production
replacement. No trained model or private data is committed.

References: WHOOP respiratory cycle patent WO2026198331A1; van der Aar et al.,
Physiological Measurement 2025 (PMID 40882681); DCA-Sleep (PMID 41828078);
OpenStrap Edge v0.13.0 (75059a1). These motivate inputs and personalization,
not proprietary coefficients or copied source.

## Local input and run

Prepare a private CSV with night,epoch_unix,reference_stage,baseline_stage,
hr,rmssd,motion,band_asleep_fraction,resp_rate,breath_rmssd,pulse_amplitude_cv.
Use aligned 30-second epochs, valid reference labels and existing STRAP HMM
labels on the same timestamps. Stage labels: awake,light,deep,rem.
Missing feature fields stay empty. Breath RMSSD is respiratory-cycle
length variability, not heartbeat RMSSD; use documented consistent units.
Optional optical inputs must be quality-qualified. Never synthesize reference
epochs from nightly duration summaries. No credentials or raw records in Git.
Use a single wearer for this personal benchmark; multiple wearers require
subject-level split and separate validation.

    python -m whoop.sleep_ai_max /private/epochs.csv --test-nights 5 --model-out /private/model.json

Chronologically last nights are held out; feature scaling, class weights and
transition estimates use training nights only. Metrics report confusion,
accuracy, kappa, macro-F1, matched-epoch per-night stage-duration MAE, coverage
and the baseline on the same eligible epochs. Unknown/gaps cannot be scored
as sleep. Duration MAE here is NOT full-night duration error when coverage
is incomplete. Report missingness and unaligned epochs separately.

Next: build provenance-qualified raw-to-epoch export, verify true breathing
cycle features, compare pretrained wearable/PSG models and train on actual
paired reference data. Add multi-night validation, independent PSG evaluation,
calibration, stage uncertainty, a Swift/Core ML shadow path, opt-in rollback
and on-device performance before production adoption. Synthetic tests check
plumbing only. Do not change HRV/RHR/recovery or existing sleep detection.

## V16 / HRV adaptive / drift research batch (2026-12-04)

Opt-in SleepStager.stage(samples:period:decisionSink:shadowV16:true) runs the
experimental two-minute up-state/motion gate (only observed HR epochs),
attenuated quiet-wake evidence, and Hann-windowed RSA peakedness over 0.10–0.40 Hz
with hard splitting at rejected beats. Existing default code path remains
unchanged. Compare candidates with aligned labels before promoting any threshold;
Hann changes peak concentration and cannot be assumed superior. Do not infer
sleep stage from a single HRV feature. Multi-night priors and epoch RMSSD are
not wired into scoring in this batch.

AdaptiveHRVShadow is a conservative MAD-based candidate, not an exact
Lipponen/Tarvainen or Systole implementation. Keeps continuity breaks, never
repairs/synthesizes beats. Caller must provide deduplicated measured intervals;
no production invocation. Diagnostic RR coverage retains same-second genuine
beats, corrects the seeded beat's packet timestamp, and documents that the
coverage ratio detects overcoverage, not beat identity. No guessed timestamp
deduplication or production HRV change.

PhysiologicalDriftShadow is a deterministic frozen-baseline CUSUM experiment
with distinct nights, robust MAD scale and latched first alert. Not persisted,
not connected to calibration or rollback, and never an illness diagnosis.
Parameters are provisional. No actual personal-data evaluation yet.

Six synthetic native tests added. Real hardware, Xcode CI, complete
prospective manifests, persistent model artifacts, public dataset training,
Core ML conversion/inference and clinical/WHOOP comparison remain pending.

### Neural training entry point

Optional dependencies: Python 3.10+; NumPy, PyTorch (2.4+ for torch.amp),
scikit-learn, optional coremltools. Install the appropriate CUDA PyTorch wheel
for the local machine. Input is a provenance-qualified, already extracted
30-second epoch CSV: add subject to the existing Sleep AI MAX schema. Blank
reference/baseline labels are unclassified, blank features are missing.
Use independent PSG labels where available; paired wearable labels are parity
references, not clinical truth. Do not use forward-filled IBI rows as beats.

    python -m whoop.sleep_neural_shadow /private/epochs.csv --reference psg --out /private/neural-shadow

The script splits by subject, fits normalization on training observations only,
uses feature presence masks and separate measured runs, trains a masked TCN,
selects by validation macro-F1, and reports later held-out participant metrics
and matched baseline comparison. No access to DREAMT raw files or verified
STRAP-compatible extraction in this task: preprocessed input is required.
Fixed nonoverlapping 256-epoch chunks have edge-context limitations; the optional
--coreml flag attempts FP16 conversion but is not tested on Windows or iPhone.
Private artifacts stay outside Git. No weights were trained or bundled.
