# Sleep Staging V2 — scientific research, round 2, corrected (2026-12-07)

Scope: evidence for SDNN, RMSSD, respiratory regularity, personalized HR, REM/Light/Awake discrimination, and Deep-to-Light transition costs, to guide default-off shadow hypotheses. This is literature and public-source review only. Nothing here was tested against STRAP data. Nothing here promotes V2 or changes production V1.

Method and limits: most sources were read as search-result excerpts, not full text. Each row says what was actually read. Claims are paraphrased. No source code of a sleep stager was read (see section 7).

Evidence labels:
- EXCERPT: read from a search-result excerpt, not full text.
- PUBLISHED: the source reports this result (excerpt-level).
- INFERENCE: our reasoning from a published result.
- UNVERIFIED: claimed by a secondary source, or identifier/author not confirmed.

## 0. Corrections to the earlier version of this document

1. PMC7653690. The earlier version labelled the journal "Sleep Breath / PMC". The journal was not verified and that label is removed. The excerpt title is "Direct application of an ECG-based sleep staging algorithm on reflective photoplethysmography data decreases performance". Use this title until the journal is checked on the PMC record.
2. RSA and LF/HF claim. The earlier version attributed the statement that REM has higher mean HR and higher LF power, and that deep sleep shows increased respiratory modulation, to PMC10244431 and PMC8923916. The statement actually comes from the Dovepress article "It is All in the Wrist: Wearable Sleep Staging in a Clinical Population versus Reference Polysomnography" (https://dovepress.com/it-is-all-in-the-wrist-wearable-sleep-staging-in-a-clinical-population-peer-reviewed-fulltext-article-NSS). PMC10244431 is cited only for the wake / N1+N2 / N3 / REM classifier design.
3. Altini and Kinnunen. The authors of PMC8271886 were not confirmed in the excerpt. The attribution was inferred from another article's citation. Treat as UNVERIFIED until checked on the PMC record. The figures (accelerometry alone 57% accuracy; with ANS and circadian features 79%) are from the PMC8271886 excerpt.
4. PMC6932379. The excerpt shows the citation "Ann Noninvasive Electrocardiol 2011;16(2):117–122" with a PMC identifier that does not look like a 2011 article. The identifier mismatch is UNVERIFIED. Confirm the PMID and DOI before citing.
5. PMC4586373. The excerpt identifier is "pone.0138921", consistent with PLoS One. Title: "Validity of (Ultra-)Short Recordings for Heart Rate Variability Measurements".
6. WHOOP 2.0 validation (PMC8160717). Title from the excerpt: "Wrist-Based Photoplethysmography Assessment of Heart Rate and Heart Rate Variability: Validation of WHOOP", Sensors 2021 May 20;21(10):3571, doi 10.3390/s21103571. Its SWS result numbers were not read.

## 1. SDNN versus RMSSD in short windows

| Source | URL | Evidence (EXCERPT) | Applicability to STRAP | Limitations |
|---|---|---|---|---|
| Validity of (ultra-)short recordings for HRV (PLoS One) | https://www.ncbi.nlm.nih.gov/pmc/articles/PMC4586373/ | SDNN and RMSSD from 10 s, 30 s and 120 s recordings compared with 240–300 s gold standard. Agreement rose with length and was near-perfect at 120 s. The authors state RMSSD outperformed SDNN at every recording length. | Supports RMSSD over SDNN for a 3.5-minute window. | ECG, resting, not sleep. |
| Ultra-short HRV reliability (Ann Noninvasive Electrocardiol 2011) | https://pmc.ncbi.nlm.nih.gov/articles/PMC6932379 | RMSSD, but not SDNN, was reliable from 1-minute and 10-second ECG recordings. | Same direction. | Resting ECG. Identifier mismatch, see section 0. |
| Test-retest reliability by duration (5 min to 24 h) | https://pmc.ncbi.nlm.nih.gov/articles/PMC10691965/table/Tab2 | At 5 minutes, SDNN ICC 0.71 and RMSSD ICC 0.57 across days (Table 2 excerpt). Reliability depends on duration and parameter. | Shows that 5-minute values are themselves noisy. | n=45, daytime. |
| Stage-dependent HRV reproducibility | https://www.frontiersin.org/articles/10.3389/fphys.2017.01100/full | PSG study, 15 males, 3 nights. HRV reproducibility depends on parameter and sleep stage. A 5-minute HRV-based search located slow-wave sleep in 87% of cases. | Relevant to HRV-based deep-sleep evidence. | Very small sample. |
| Stage-specific HRV is non-stationary (PMC8923916) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8923916 | Within REM and N2 epochs, HRV changes over time; the authors argue averaging across epochs hides transient effects. | Supports per-epoch rather than night-level HRV. | Not wrist data. |

INFERENCE for SDNN: at the 3.5-minute window STRAP uses (±90 s around a 30 s epoch), SDNN is the less reliable of the two time-domain indices. Published evidence supports RMSSD and does not support SDNN as an independent Deep or REM discriminator at this window. SDNN stays diagnostic. Any SDNN classification term must be a separately selectable, default-off ablation with a stated reason. It is not added to the candidate.

## 2. RMSSD, NN coverage and respiratory regularity for staging

| Source | URL | Evidence (EXCERPT) | Applicability | Limitations |
|---|---|---|---|---|
| ECG-trained staging applied to wrist PPG IBIs | https://www.ncbi.nlm.nih.gov/pmc/articles/PMC7653690/ | 389 PSG recordings. Four-class kappa 0.56, accuracy 73.0% with PPG IBIs, against 0.60 and 75.9% with ECG IBIs (PUBLISHED). The performance difference correlated with the difference in signal coverage across the night (ρ≈0.25). | Supports an NN-coverage gate on RMSSD. | Algorithm not ours. Clinical population. Journal unverified. |
| Wrist PPG and accelerometry, clinical population (Nat Sci Sleep 2021) | https://pubmed.ncbi.nlm.nih.gov/34234595/ | 244 adults and 48 children. Four-class kappa 0.62, accuracy 76.4% (PUBLISHED). REM performance lower (kappa 0.55, accuracy 72.3%) than non-REM. | Shows REM is the weakest class across wrist staging. | Trained on own data. Not rule-based. |
| Accelerometry plus PPG IBIs, neural classifier (wake, N1+N2, N3, REM) | https://pmc.ncbi.nlm.nih.gov/articles/PMC10244431 | Four-class design, 30 s epochs, separate hold-out set. Abstract excerpt only. | Confirms the same channels STRAP has are sufficient for this task. | Neural model. Full results not read. |
| Actigraphy and ANS features, four-class | https://pmc.ncbi.nlm.nih.gov/articles/PMC8271886 | Accelerometry alone: four-class accuracy 57%, kappa about 0.5. Adding ANS and circadian features: accuracy 79%, kappa about 0.6 (PUBLISHED, excerpt). Authors UNVERIFIED, see section 0. | Supports autonomic features for Deep and REM, not motion alone. | Cross-validated, not held-out. Full text not read. |
| Wrist accelerometry and PPG, Embletta study (Physiol Meas) | https://iopscience.iop.org/article/10.1088/1361-6579/aa9047/meta | Leave-one-out validation: per-epoch accuracy 69%, kappa 0.52. No observable bias for wake, light or deep duration. REM slightly over-estimated. Most common confusions: light/REM and light/wake (PUBLISHED, excerpt). | Directly identifies the confusions we care about. | Epoch-level only. Earlier wrist device. |
| RSA and autonomic physiology by stage | https://dovepress.com/it-is-all-in-the-wrist-wearable-sleep-staging-in-a-clinical-population-peer-reviewed-fulltext-article-NSS | Breathing becomes slow and regular in deep sleep, so respiratory-band HRV rises. In REM, mean HR and LF power are higher than NREM, and the LF/HF balance shifts toward sympathetic dominance (EXCERPT). | Supports respiratory regularity as a Deep feature (current V1 term) and HR-level and LF as REM features. | Mechanistic summary. Measured on ECG or PSG. |

INFERENCE for respiratory regularity: the V1 RSA term (weight 0.6, Deep versus REM) has physiological support. Keep it as the baseline. Any respiratory-variability candidate must be an ablation against V1, not an addition.

INFERENCE for NN coverage: the coverage correlation supports gating RMSSD. It does not justify gating the other features.

INFERENCE for LF: LF power (0.04–0.15 Hz) needs a long window. A 210 s window gives roughly 8 cycles at 0.04 Hz, which is marginal. LF-based REM evidence is not recommended for the current window length.

## 3. Personalized HR baseline

| Source | URL | Evidence (EXCERPT) | Applicability | Limitations |
|---|---|---|---|---|
| Stage-specific HR and HRV (PMC8923916) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8923916 | HR differs significantly by stage (linear mixed model). | Supports HR-level evidence for Deep and REM. | Within-person normalisation not the focus of the excerpt. |
| Sleep-stage HR pattern, wrist PPG preprint (medRxiv 2026) | https://www.medrxiv.org/content/10.64898/2026.06.10.26355348v1.full | Empatica HR: Wake about 70.9 bpm, N3 about 61.2 bpm; stage pattern plausible. Wrist-BVP RMSSD overestimated by 400–560 ms against PSG ECG, so BVP-derived HRV was judged not valid (EXCERPT). | Supports HR level as a Deep signal. Warns that wrist-PPG HRV needs strict artifact control. | Preprint. |
| Unsupervised personalized sleep/wake HMM (JMIR mHealth 2020) | https://mhealth.jmir.org/2020/8/e18370/XML | Fitbit HR and activity in 14 older adults over 3 months. The authors state a personalized model is necessary because estimated parameters vary between individuals (EXCERPT). | Supports per-person parameters, but for sleep/wake only, not four-class. | Sleep/wake, not staging. |

INFERENCE for personalized HR: the current design (median/MAD blend, weight min(0.5, nights/28), prior nights only) matches the published argument for personalisation and avoids future leakage. Its benefit is not shown. Judge it only with subject-level multi-night validation, and only where the PhysioNet dataset supports the test (it has no RR, so only HR-level terms).

## 4. REM, Light and Awake discrimination

| Source | URL | Evidence (EXCERPT) | Applicability | Limitations |
|---|---|---|---|---|
| Embletta four-class study (see section 2) | https://iopscience.iop.org/article/10.1088/1361-6579/aa9047/meta | Main confusions light/REM and light/wake. | Tells us where to spend ablation effort: REM-vs-Light and Awake-vs-Light. | Epoch-level, earlier device. |
| Wake-versus-REM from HR and motion (patent US 10321871, "Determining sleep stages and sleep events using sensor data") | https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/10321871 | Describes using motion to discriminate REM from wake (REM is highly paralysed), and noting wake HR can spike above 80 bpm from resting values of 55–66 bpm (EXCERPT). Describes a rule layer requiring light sleep before REM or SWS and ignoring short wake fluctuations inside REM. | Supports motion-gated wake evidence and a light-before-REM/SWS rule as a candidate. | UNVERIFIED assignee and claims. Patent text, not validated accuracy. |
| Quiet wake misclassified as sleep (actigraphy review) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8521807 | Algorithms more often score wake as sleep than sleep as wake; quiet wake is the main failure (EXCERPT). | Supports HR-based wake evidence when motion is quiet. | Review, not wearable HR data. |
| Quiet wake versus sleep, pediatric actigraphy review | https://www.ncbi.nlm.nih.gov/pmc/articles/PMC4139737/ | Sleep with movement is classified as wake, and quiet wake is hard to separate from sleep by movement alone (EXCERPT). | Same conclusion. | Pediatric focus. |
| Off-wrist versus inactivity threshold | https://pmc.ncbi.nlm.nih.gov/articles/PMC7712166 | Long inactivity and off-wrist are distinguished with a temporal threshold, and misclassifying inactivity as off-wrist discards valid data (EXCERPT). | Supports keeping off-wrist as an explicit state, not a stage. | Actigraphy only. |
| Nonwear vs sleep and wake with motion artifacts | https://www.ncbi.nlm.nih.gov/pmc/articles/PMC6942683/ | Nonwear is misclassified when motion artifacts occur; sleep is misclassified as nonwear when respiration is not examined (EXCERPT). | Supports artifact gating before Awake evidence. | Accelerometer-based. |

INFERENCE for REM vs Light: the best-supported REM-specific signals in this evidence are HR level, HR variability and motion, not one feature. The current V1 REM emission already uses HR-variability z, motion z and local HR z. A REM temporal prior (clock term) exists in V1 and is partly a guard. Its discriminative value is untested for STRAP.

INFERENCE for Awake vs Light: the most useful Awake cue in the excerpts is HR rising above baseline during quiet periods. V1 suppresses cardiac wake evidence whenever motion is quiet (min(0, ...)). That suppression is the main reason quiet wake can be labelled Light. A candidate hypothesis is to keep cardiac wake evidence on when HR is clearly above the personal or robust baseline, even when quiet. This must be an ablation (default off) and must be tested against retained nights.

INFERENCE for false Awake from wrist movement: motion alone is weak evidence of wake, because sleep also moves. The V1 motion boost thresholds (dynamic motion fraction 0.25, jerk above 55 times the scale) are already conservative. Changing them without evidence is not recommended.

## 5. Deep-to-Light transition costs and ablations

Current values (read from SleepStager.swift, not from literature): Deep→Deep 0.86, Deep→Light 0.126, Deep→REM 0.007, Deep→Wake 0.007; Light→Deep 0.06, Light→Light 0.85. Mean Deep bout is about 7 epochs (3.6 minutes) under these values (INFERENCE from the diagonal).

| Source | URL | Evidence | Applicability | Limitations |
|---|---|---|---|---|
| Time-varying transition matrices, N3 early and REM late (patent US 9655559, "Automated sleep staging using wearable sensors") | https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/9655559 | Describes an HMM with a time-varying transition matrix A[n] and prior P(Y[n]), reflecting N3 early and REM late in the night (EXCERPT). States it is rare to go directly from wake to N3 or REM. | Supports a clock-dependent Deep and REM prior (our clock terms are a simpler version). | UNVERIFIED assignee and claims. Patent text, not validated accuracy. |
| Transition-probability table, stage to stage (PMC6592508) | https://pmc.ncbi.nlm.nih.gov/articles/PMC6592508/table/table2 | Table of average transition probabilities (%) between Wake, Light, Deep and REM with 95% CI (EXCERPT: table header only; values not read). | Would give empirical values for Deep→Light and Light→Deep. | Values not read. Must be read before any numeric change. |
| Transition-aware HMM improves four-class staging (DHMM, PSG) | https://www.vanderbilt.edu/youngscientistjournal/article/automating-human-sleep-staging-analysis-from-polsomnographic-recordings-with-a-discrete-hidden-markov-predictive-model/ | Incorporating transition probabilities into the HMM improved accuracy over a model without them (EXCERPT). Uses PhysioNet Sleep-EDF. | Supports keeping an explicit transition matrix. | Student project. EEG, not wrist. |
| Rule layer: light before REM or SWS, and stable time before a change is confirmed (patent US 10321871) | https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/10321871 | Rules require detection of light sleep before REM or SWS, and a minimum stable time before a stage change is accepted (EXCERPT). | Supports a minimum-dwell or entry-rule ablation. | UNVERIFIED claims. |

Proposed default-off ablations (not implemented in this session; need a SleepStager edit):
- Deep entry cost: scale Light→Deep (exists as `lightToDeepTransitionScale`). Keep.
- Deep exit cost: separate switch scaling Deep→Light (and renormalising Deep→Deep), so exit and entry can be tested independently. New.
- Deep dwell guard: a minimum-run requirement for Deep (for example 3 epochs) as an ablation, to test the short-Deep-episode concern. New. Must be implemented in the Viterbi post-pass, not by editing the transition table, so V1 is untouched when off.
- REM temporal prior off: switch to zero the REM clock term, to measure its contribution. New.
- Awake override off: switch to disable the state-3 override. New.

Do NOT change the numeric transition values from literature until the PMC6592508 table is read and the change is validated against multi-night data.

## 6. WHOOP public patents and reports

| Source | URL | Evidence | Applicability | Limitations |
|---|---|---|---|---|
| WHOOP patent assignee list | https://patents.justia.com/assignee/whoop-inc | Lists WHOOP patents including 11925473 (sleep intention), 11627946 (HRV and respiratory rate correlated with cycles), 11185292 (data quality against ground truth). | Confirms WHOOP patents exist in these areas. | Abstracts only. |
| Secondary report on a breathing-variability patent (the5krunner, 2026-11-18) | https://the5krunner.com/2026/11/18/whoop-sleep-stage-detection-patent/ | Describes breathing derived from the heart-rate sensor, breathing-variability scoring (SDNN- and RMSSD-like), low variability for deep sleep and high for light, deep-sleep calibration, and a classifier for REM and other stages. Says the method is not confirmed in the app and gives no accuracy results. | Suggests a respiratory-variability candidate. | UNVERIFIED. Secondary report. Patent number and claims not identified. Do not cite as WHOOP's method. |
| Labelling sleep states (USPTO 11207021, 11877861) | https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/11207021 | Classifier trained on scorer-labelled epochs from HR and accelerometry, with artefact and off-wrist classes. | Supports explicit artefact and off-wrist classes. | Assignee not confirmed in the excerpt. |

## 7. OpenStrap and NOOP

| Source | URL | What was read | Applicability | Limitations |
|---|---|---|---|---|
| NOOP repository | https://github.com/NoopApp/noop | README excerpt: local-first; WHOOP 5.0/MG sleep staging described as hardware-verified in that project; methods said to be cited. | Confirms a comparable project exists. | Stager source NOT read. Claims are the project's own. |
| NOOP sleep-related README excerpts (community forks) | https://github.com/ujix/noop/wiki/FAQ | Forks of NOOP describe sleep sessions and hypnograms. | Context only. | Forks, not the reference. |
| OpenStrap Edge issue 225 | https://github.com/OpenStrap/edge/issues/225 | Bug report: sleep stages written to Apple Health were fragmented and offset. | Shows the importance of contiguous, correctly timed stage output. | Bug report, not method. |

Not done: reading the NOOP stager source, the NOOP "Science" page, the Atria source, and any OpenStrap sleep-stager source. These are required before any claim that a NOOP method was reimplemented, and they remain open. The "reimplemented from description" note in the code header is not re-verified.

## 8. Implications for STRAP shadow hypotheses (default-off, to be tested)

1. RMSSD evidence: keep the NN-coverage gate and quiescence gate as separate ablations (done by ChatGPT, 0fe70db).
2. SDNN evidence: no weight. Diagnostic only.
3. Respiratory regularity: keep V1 as baseline. A respiratory-variability candidate is an ablation against V1.
4. Personalized HR: ablation only. Judge on subject-level multi-night data.
5. Awake: candidate "cardiac wake evidence stays on when quiet and HR is clearly above baseline" (ablation, default off).
6. REM: REM temporal prior off and light-before-REM rule as separate ablations.
7. Transitions: Deep exit cost, Deep dwell guard, separate from the existing entry scale. No change to numeric literature values yet.
8. Artifact and off-wrist: keep as explicit states, not stages.

## 9. Open verification list

- Read PMC6592508 table values before any transition change.
- Read full text of PMC8160717 (WHOOP RMSSD vs ECG during SWS).
- Read full text of PMC8271886 and confirm the authors.
- Confirm PMID/DOI for PMC6932379.
- Confirm the assignees and claims of patents 10321871, 9655559, 11207021 and 11877861.
- Identify the patent behind the breathing-variability report and read its claims before treating it as a WHOOP method.
- Read NOOP stager source, NOOP "Science" page, and Atria, if accessible.
