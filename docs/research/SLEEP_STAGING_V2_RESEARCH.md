# Sleep Staging V2 — scientific and external-source review (Phase B)

Date: 2026-12-07. Status: first pass. Everything below was read as search-result excerpts, not full papers. Claims are paraphrased and attributed; none establishes the cause of the 2026-12-07 STRAP-vs-WHOOP gap. Nothing here was executed against retained STRAP nights.

Evidence labels: PUBLISHED (reported by the cited source), INFERENCE (our reasoning from it), UNTESTED (hypothesis awaiting multi-night replay).

## What the literature supports for the V2 hypotheses

| Hypothesis in code | Support | Label |
|---|---|---|
| Deep: lower HR than other sleep, flatter HR | A 2023 four-class HRV paper states HR slows and becomes more regular in NREM, while in REM it is elevated and more variable (https://www.mdpi.com/2151930). A 2026 preprint expects HR lowest in N3 and RMSSD highest in N3, citing Tobaldini 2013 (https://www.medrxiv.org/content/10.64898/2026.06.10.26355348v1.full). | PUBLISHED; applying it as a relative-HR Deep term is UNTESTED |
| REM: more variable HR, higher low-frequency / lower high-frequency HRV | PMC9584568 reports an increase in LF and a decrease in HF power of the HR-variability signal in REM relative to NREM (https://pmc.ncbi.nlm.nih.gov/articles/PMC9584568/). | PUBLISHED |
| RMSSD must be quality-gated on wrist PPG | The same 2026 preprint found Empatica BVP-derived RMSSD badly biased upward against PSG ECG in every stage (hundreds of ms), while its HR channel behaved plausibly. A direct ECG-trained HRV stager applied to wrist-PPG interbeat intervals lost agreement (kappa 0.56 vs 0.60) (https://www.ncbi.nlm.nih.gov/pmc/articles/PMC7653690/). | PUBLISHED; our NN-coverage, artifact and motion gates are INFERENCE |
| Typical error pattern of wrist HR+motion stagers | A wrist accelerometer+PPG staging study reported overall 69% epoch accuracy (kappa 0.52), no systematic bias for wake, light or deep duration, slight REM over-estimation, and light/REM and light/wake as the most common confusions (https://iopscience.iop.org/article/10.1088/1361-6579/aa9047/meta). | PUBLISHED |
| Four-class staging from motion + PPG interbeat intervals is feasible | A neural classifier on accelerometer + PPG IBI separated wake, N1/N2, N3 and REM against PSG on a held-out set (https://link.springer.com/10.1038/s41598-023-36444-2). | PUBLISHED; not a rule-based stager like ours |

## What this means for the current candidate

- The candidate (relative-HR Deep term, quiescence-gated RMSSD term, neutral missing-flatness) is consistent with the published stage physiology. It is not shown to fix the Dec 7 Deep deficit. INFERENCE.
- The published error pattern (light/REM and light/wake confusion) matches the direction of the Dec 7 REM and Awake surpluses. It does not explain a 50-minute Deep deficit, and it does not say whether the deficit is in this stager, in the reference product, or in sleep-onset timing. INFERENCE.
- RMSSD and SDNN here are computed over the epoch plus-or-minus 90 s (about 3.5 minutes), because shorter windows hold too few beats. Published epoch-level HRV features usually use their own windows; do not compare values.
- Beat times inside a packet second are synthetic (spread evenly), and a second with no beat breaks a pair. At low HR (deep sleep) a larger share of seconds has no beat start, so pair counts fall slightly more in exactly the state of interest. The 20-pair minimum rarely binds on a 3.5-minute window, but this is a known measurement limitation. INFERENCE.

## Independent multi-night data (not yet used)

PhysioNet "A Multi-Night Instantaneous Heart Rate and Accelerometry Dataset with EEG Sleep Stage Labels" (Song, Zhang, Zhou, Dutta; doi 10.13026/rees-1092; https://www.physionet.org/content/bidsleep-dataset/1.0.1/Bidslab56/5/). Reported contents: 47 healthy adults, up to seven nights each (253 nights), Apple Watch instantaneous heart rate at roughly 0.2 Hz plus three-axis accelerometry, Dreem 2 EEG headband labels (Wake/N1/N2/N3/REM, 30 s). The authors advise subject-level rather than night-mixed cross-validation.

Use and limits:
- It is the only independent, multi-night, EEG-labelled source found so far, so it is the natural external check for the HR-level, flatness, prior and motion hypotheses without relying on one owner night or one consumer product.
- It has no beat-to-beat intervals, so RMSSD, SDNN, NN coverage and RSA cannot be tested on it.
- Its HR cadence (about 0.2 Hz) is far below STRAP's 1 Hz, and `SleepStager` requires 50% HR-second coverage per epoch. It cannot be replayed through the Swift stager unchanged; it needs a separate adaptation and its own agreement baseline. This is not done.
- Dreem 2 is not full PSG; the dataset notes this.

## Not done (be explicit)
- No external open-source stager repository was read (the NOOP SleepStagerV2 source named in the code header was not located; the in-repo `whoop.sleep_ai_max` and `whoop.sleep_neural_shadow` tools were not re-read this session).
- No full-text reading of any cited paper; excerpts only.
- No numerical comparison of any published feature distribution against STRAP epochs.

## Validation protocol (unchanged gate)
A candidate may be promoted only after: (1) replay on at least several independent retained nights spanning normal and disturbed sleep, with per-variant mean/median absolute error, signed bias and worst case per stage (`SleepStagerReplay.ablationAggregateCSV`); (2) no regression in duration conservation or detected sleep boundaries; (3) personal-baseline variants evaluated only with `priorNightBaselines` (no future leakage); (4) review by the owner. Agreement with a consumer wearable is agreement, not accuracy.
