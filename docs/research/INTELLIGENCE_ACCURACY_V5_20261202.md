# Intelligence & Accuracy V5 — first adoption batch, 2026-12-02

Scope: offline Python research; no production algorithm replacements.

- Respiratory V4 candidate: irregular-time floating-mean harmonic regression, linear detrend, full-band competing-peak and Nyquist checks, no regular interpolation, explicit time provenance, coverage and all-minute consensus.
- Adaptive RR artifact flags: local robust median/MAD, possible missed/extra-beat classification, no invented beats or RMSSD differences across flagged beats. Inspired by Lipponen/Tarvainen, not their full validated correction method.
- V18 adapter: existing quiet/worn RR segmentation, conservative record-clock drift check. Reconstructed timing is not native beat timing.
- Shared paired benchmark: MAE on identical reference nights and separate missingness for baseline and candidate. Use chronological holdout; no calibration from reference nights in these functions.

References: https://github.com/peterhcharlton/RRest ; https://physionet.org/content/bidmc/1.0.0/ ; https://doi.org/10.1080/03091902.2019.1640306 ; https://github.com/neuropsychology/NeuroKit .

Tests: six synthetic regression tests; no hardware/PSG/WHOOP or iOS validation. The research gates are deliberately conservative and may lower availability. No claim of improved physiological accuracy yet.

Remaining V5 work, not implemented by this change:
- #456 SpO2 replay/wear gate; use nightly burst candidate with paired reference, not clinical saturation; #454 byte35 provenance; #455 END SLEEP lifecycle.
- Compare V3 optical/RR fusion and new RSA using aligned private recordings and BIDMC; persist complete optical coverage first.
- Sleep AI MAX existing trainable classifier: evaluate SLAMSS-IFS (https://github.com/BIDSLabUMass/SLAMSS-IFS) on compatible feature/PSG datasets, subject-disjoint split; no pretrained Apple Watch-to-WHOOP model transfer without validation.
- Recovery: existing parity lab already compares 7/28/all-day baselines. Use paired chronology before altering weights.
- Activity AI: https://github.com/OxWearables/ssl-wearables ; verify sampling/orientation domain and licensing, no fabricated gym rep labels.
- Stress, strain, VO2max, Healthspan: existing candidate engines; paired holdout before promotion.
- Native Swift/Core ML implementation and rollback after passing validation. No persistent archive or production health tile changes in this PR.
