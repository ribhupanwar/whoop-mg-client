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
