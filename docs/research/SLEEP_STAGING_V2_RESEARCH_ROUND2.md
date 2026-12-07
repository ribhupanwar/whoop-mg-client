# Sleep Staging V2 — scientific research, round 2 (2026-12-07)

Scope: evidence for SDNN, RMSSD, respiratory regularity, personalized HR and REM/Light/Awake discrimination, to guide default-off shadow hypotheses. This is literature and public-source review only. Nothing here was tested against STRAP data. Nothing here promotes V2.

Method and limits: search-result excerpts were read for every source below. Full-text reading was NOT done for most sources. Each row says what was actually read. Claims are paraphrased. No source code of a sleep stager was read (see the OpenStrap/NOOP section).

Evidence labels:
- EXCERPT: read from a search-result excerpt, not full text.
- PUBLISHED: the source reports this result.
- INFERENCE: our reasoning from a published result.
- UNVERIFIED: claimed by a secondary source, primary source not read.

## 1. SDNN versus RMSSD in short windows

| Source | URL | Evidence (EXCERPT) | Applicability to STRAP | Limitations |
|---|---|---|---|---|
| Validity of (ultra-)short recordings for HRV (PLoS One 2015) | https://www.ncbi.nlm.nih.gov/pmc/articles/PMC4586373/ | SDNN and RMSSD from 10 s, 30 s and 120 s recordings compared with 240–300 s gold standard. Agreement rose with length and was near-perfect at 120 s. RMSSD outperformed SDNN at every length. | Supports RMSSD over SDNN for a 3.5-minute window. | ECG-based, resting, not sleep. |
| Ultra-short HRV reliability (Ann Noninvasive Electrocardiol 2011) | https://pmc.ncbi.nlm.nih.gov/articles/PMC6932379 | RMSSD, but not SDNN, was reliable from 1-minute and 10-second ECG recordings. | Same direction. | Resting ECG. |
| Test-retest reliability by duration (5 min to 24 h) | https://pmc.ncbi.nlm.nih.gov/articles/PMC10691965/table/Tab2 | At 5 minutes, SDNN ICC was 0.71 and RMSSD ICC was 0.57 over days (EXCERPT, Table 2). Reliability depends on duration and parameter. | Shows that 5-minute values are themselves noisy. | Small sample, n=45, daytime. |
| Stage-dependent HRV reproducibility (Front Physiol 2018) | https://www.frontiersin.org/articles/10.3389/fphys.2017.01100/full | PSG-based study, 15 males, 3 nights. Reproducibility of HRV depends on parameter and sleep stage. A 5-minute HRV-based search located slow-wave sleep in 87% of cases. | Relevant to using HRV for deep-sleep evidence. | Very small sample. |
| Stage-specific HRV is non-stationary (PMC8923916) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8923916 | Within REM and N2 epochs, HRV changes over time. The authors argue that averaging across epochs hides transient effects. | Argues for epoch-level, not night-level, HRV. Supports our per-epoch approach. | Not wrist data. |

INFERENCE for SDNN: at the 3.5-minute window STRAP uses (±90 s around a 30 s epoch), SDNN is the less reliable of the two time-domain indices. Published evidence supports RMSSD and does not support SDNN as an independent Deep or REM discriminator at this window. SDNN should stay diagnostic. Any SDNN classification term must be a separately selectable, default-off ablation with a stated reason, and it should not be added to the candidate by default.

## 2. RMSSD and respiratory regularity for staging

| Source | URL | Evidence (EXCERPT) | Applicability | Limitations |
|---|---|---|---|---|
| Direct ECG-based staging on wrist PPG IBIs (Sleep Breath / PMC) | https://www.ncbi.nlm.nih.gov/pmc/articles/PMC7653690/ | 389 PSG recordings. An ECG-trained staging algorithm applied to wrist PPG IBIs gave four-class kappa 0.56 and accuracy 73.0%, against 0.60 and 75.9% with ECG IBIs (PUBLISHED). Agreement difference correlated with the difference in signal coverage across the night (ρ≈0.25). | Strong support for an NN-coverage gate. Coverage matters. | Algorithm not ours. Clinical population. |
| Wrist PPG and accelerometry, clinical population (Nat Sci Sleep 2021) | https://pubmed.ncbi.nlm.nih.gov/34234595/ | 244 adults and 48 children, PSG reference. Four-class kappa 0.62, accuracy 76.4% (PUBLISHED). REM performance was lower (kappa 0.55, accuracy 72.3%) than non-REM. | Shows the REM weakness is common. | Trained on its own data. Not a rule-based stager. |
| Accelerometry plus PPG interbeat intervals, neural classifier (PMC10244431) | https://pmc.ncbi.nlm.nih.gov/articles/PMC10244431 | Classes wake, N1+N2, N3, REM, 30 s epochs, separate hold-out set. Abstract read only (EXCERPT). | Demonstrates feasibility with the same channels STRAP has. | Neural model. Full results not read. |
| Four-class staging with actigraphy and ANS features (Altini and Kinnunen, PMC8271886) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8271886 | Accelerometry alone: four-class accuracy 57%, kappa about 0.5. Adding ANS and circadian features: accuracy 79%, kappa about 0.6 (PUBLISHED, EXCERPT). Band-adapted frequency-domain HRV added small increments. | Supports using autonomic features for Deep and REM, not only motion. | Full text not read. Cross-validation, not held-out. |
| RSA and HRV by sleep stage (autonomic physiology) | Cited within PMC10244431 and PMC8923916 | Breathing becomes slow and regular in deep sleep, so respiratory-band power rises. In REM, LF power and mean HR are higher and the LF/HF shift is toward sympathetic dominance (EXCERPT). | Supports respiratory regularity as a Deep feature and HR-level and LF as REM features. | Mechanistic summary. Measured on ECG or PSG, not STRAP. |

INFERENCE for respiratory regularity: the current V1 RSA term (weight 0.6, Deep versus REM) has physiological support. It should be kept as is. A new respiratory term needs an ablation against this, not an addition on top.

INFERENCE for NN coverage: the coverage correlation in PMC7653690 supports a coverage gate on RMSSD. It does not justify gating the other features.

## 3. Personalized HR baseline

| Source | URL | Evidence (EXCERPT) | Applicability | Limitations |
|---|---|---|---|---|
| Stage-specific HR and HRV (PMC8923916) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8923916 | HR differs by stage, with a significant stage effect (F statistics reported in the linear mixed model). | Supports HR-level evidence for Deep. | Within-person variation was not used as a normaliser in the excerpt. |
| Sleep stage HR pattern (validation study of wrist PPG, medRxiv 2026) | https://www.medrxiv.org/content/10.64898/2026.06.10.26355348v1.full | Empatica HR channel: Wake about 70.9 bpm, N3 about 61.2 bpm. Stage pattern physiologically plausible. Wrist-BVP RMSSD biased upward by 400–560 ms against PSG ECG, so BVP-derived HRV was judged not valid (EXCERPT). | Supports HR level as a Deep signal. Warns that wrist-PPG HRV needs strict artifact control. | Preprint, not peer-reviewed in this excerpt. |

INFERENCE for personalized HR: the current design (blend weight min(0.5, nights/28), robust median/MAD, prior nights only) is consistent with the published stage pattern and with the need to avoid future leakage. Its benefit has not been shown. It can only be judged by multi-night, subject-level validation. The PhysioNet multi-night dataset in round 1 is the right test bed for this, but it has no RR, so it can test HR-level terms only.

## 4. Consumer wearable validation

| Source | URL | Evidence (EXCERPT) | Applicability | Limitations |
|---|---|---|---|---|
| WHOOP vs PSG, two- and four-stage (PubMed 32713257) | https://pubmed.ncbi.nlm.nih.gov/32713257/ | Two-stage agreement 89%, sensitivity to sleep 95%, specificity for wake 51%, kappa 0.49. Four-stage result not in excerpt. | Shows wake detection is weak, and that a consumer device's stage accuracy is moderate. | Excerpt only. Device generation may differ from current firmware. |
| WHOOP 2.0 PPG HR and RMSSD vs ECG, including during slow-wave sleep (Sensors 2021) | https://pmc.ncbi.nlm.nih.gov/articles/PMC8160717 | WHOOP RMSSD was compared to ECG RMSSD during PSG-derived slow-wave sleep and by sleep stage (EXCERPT). Result numbers not read. | Directly relevant to whether WHOOP RMSSD tracks ECG in Deep. | Full text not read. Needs check before citing a conclusion. |
| Six commercial wrist wearables vs PSG (SLEEP Advances 2025) | https://academic.oup.com/sleepadvances/article/6/2/zpaf021/8090472 | Updated evaluation of six wrist devices against PSG (EXCERPT). | Context for expected accuracy of consumer staging. | Excerpt only. |

## 5. WHOOP public patents and reports

| Source | URL | Evidence | Applicability | Limitations |
|---|---|---|---|---|
| WHOOP patent assignee list (Justia) | https://patents.justia.com/assignee/whoop-inc | Lists WHOOP patents, including 11925473 (sleep intention), 11627946 (HRV and respiratory rate correlated with cycles), 11185292 (data quality against ground truth). | Confirms WHOOP patents exist in these areas. | Abstracts only. Claims not read. |
| Secondary report on a breathing-variability patent (the5krunner, 2026-11-18) | https://the5krunner.com/2026/11/18/whoop-sleep-stage-detection-patent/ | Describes a filing that derives breathing from the heart-rate sensor, scores breathing variability (SDNN- and RMSSD-like), low variability for deep sleep, high for light sleep, calibrates on deep sleep, and uses a classifier for REM and other stages. The article says the method is not confirmed in the app and gives no accuracy results. | Suggests a respiratory-variability candidate. Supports the deep-sleep-calibration idea. | UNVERIFIED. Secondary report. Patent number and claims not identified. Do not cite as WHOOP's method. |
| Patent "Methods and systems for labeling sleep states" (USPTO 11207021 and 11877861) | https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/11207021 | Describes training a classifier on scorer-labelled epochs from HR and accelerometry, with artefact and off-wrist classes. | Supports artefact and off-wrist as explicit classes, not forced into a stage. Matches our missing-data rule. | Assignee not confirmed in the excerpt. Do not attribute to WHOOP without confirmation. |

## 6. OpenStrap and NOOP

| Source | URL | What was read | Applicability | Limitations |
|---|---|---|---|---|
| NOOP repository (NoopApp) | https://github.com/NoopApp/noop | README excerpt: local-first, documented methods, claims that WHOOP 5.0/MG sleep staging is hardware-verified in that project. | Confirms a comparable project exists and states its methods are cited. | Stager source NOT read. The "Science" page was not fetched. Claims are the project's own. |
| NOOP wiki (sleep section) | https://github.com/NoopApp/noop/wiki | Table of contents only. | None until the page is read. | Not read. |
| OpenStrap Edge issue 225 | https://github.com/OpenStrap/edge/issues/225 | Bug report: sleep stages written to Apple Health are fragmented and offset. | Shows the importance of contiguous, correctly timed stage output and of session boundaries. | Bug report, not method. |

Not done in this round: reading the NOOP stager source, reading the Atria project, and reading any OpenStrap sleep-staging source. The earlier claim that NOOP SleepStagerV2 was reimplemented from a description stands as recorded in the code header; we have not re-verified it. These reviews are still needed.

## 7. Implications for STRAP shadow hypotheses (default-off, to be tested)

1. RMSSD evidence: keep, gated. Published ultra-short evidence supports RMSSD over SDNN. Keep the NN-coverage gate and quiescence gate as separate ablations.
2. SDNN evidence: do NOT add a weight. Keep diagnostic. A future SDNN ablation needs a stated reason and must not be enabled by default.
3. Respiratory regularity: keep V1 term as the baseline. Any respiratory-variability candidate must be an ablation against V1, not an addition.
4. Personalized HR: keep as an ablation. Judge it on subject-level multi-night data only.
5. REM versus Light and Awake: published accuracy is lowest for REM. Autonomic features help four-class staging more than motion alone. Any REM term should come from published LF, HR-level and RSA differences, tested separately.
6. Artifact and off-wrist: keep as explicit missing or artefact classes, not forced into a stage.

## 8. Open verification list

- Read full text of PMC8160717 (WHOOP RMSSD vs ECG during SWS) before citing a result.
- Read full text of PMC8271886 (Altini and Kinnunen) for feature-ablation numbers.
- Confirm the assignee and claims of USPTO 11207021 and 11877861.
- Identify the patent number behind the breathing-variability report, and read its claims, before treating it as a WHOOP method.
- Read the NOOP sleep stager source and the Atria source, if accessible.
