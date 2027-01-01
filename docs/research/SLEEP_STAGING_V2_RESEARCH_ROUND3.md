# Sleep Staging V2 — research round 3: citation verification, source review, validation gaps (2026-12-07)

Supersedes parts of round 2 as listed in section 1. Literature and public-source review only. Nothing here was tested against STRAP data. Nothing here promotes V2 or changes production V1.

## 1. Citation verification log

"VERIFIED" means the source page was fetched and the bibliographic data and the key claim were read. "EXCERPT" means only a search excerpt was read. "UNVERIFIED" means the identifier, author or claim has not been checked.

| Citation | Status | What was checked | Action |
|---|---|---|---|
| Munoz ML et al., "Validity of (Ultra-)Short Recordings for Heart Rate Variability Measurements", PLoS ONE 2015;10(9):e0138921. PMID 26414314. PMC4586373. | VERIFIED | Authors, journal, DOI, PMID and PMCID match. Results: RMSSD outperformed SDNN at every length; near-perfect agreement at 120 s; a single 10 s RMSSD valid. Methods: 3,387 PREVEND adults, ECG-based NN intervals, 240–300 s gold standard. Discussion: SDNN reflects all HRV components, RMSSD mainly high-frequency; successive differences need a continuous segment, and one interruption loses many pairs. | Round 2 listed the first author as absent and the journal as "PLoS One" without an author. Corrected here. |
| Nussinovitch U et al., "Reliability of ultra-short ECG indices for heart rate variability", Ann Noninvasive Electrocardiol 2011;16:117–122. PMC6932379. PMID 21496161. | VERIFIED (identifier only) | The PMCID appears in the reference list of PMC4586373 as this paper's PMC record. | RETRACTION: round 2 flagged PMC6932379 as an identifier mismatch. That flag was wrong. The identifier is correct. |
| Altini M, Kinnunen H, "The Promise of Sleep: A Multi-Sensor Approach for Accurate Sleep Stage Detection Using the Oura Ring", Sensors 2021;21(13):4302. PMID 34201861. PMC8271886. | VERIFIED | Authors confirmed. Results: four-class accuracy 57% accelerometer only, 60% with temperature, 76% with HRV, 79% with HRV and circadian features. Light-stage bias was the largest error source; circadian time-elapsed feature improved REM and deep. Features: per-night robust normalisation (5th–95th percentile), HRV from PPG with median-filter artifact rule (16 bpm from 7-point median; five consecutive normal intervals required). Stage counts and sensitivity tables read. | CONFLICT OF INTEREST: one author is employed by Oura Health and the other is an advisor. Treat as industry-authored. Round 2 marked authors UNVERIFIED; now resolved. |
| Dovepress: "It is All in the Wrist: Wearable Sleep Staging in a Clinical Population versus Reference Polysomnography", Nat Sci Sleep 2021;13:885–897. doi 10.2147/NSS.S306808. PubMed 34234595. | EXCERPT | Title, journal, DOI and PubMed ID appear in the search excerpt. Four-class kappa 0.62, accuracy 76.4%; REM kappa 0.55. | Full text not read. |
| Direct ECG-trained staging applied to wrist PPG IBIs (389 PSG recordings). PMC7653690. | EXCERPT | Title in excerpt: "Direct application of an ECG-based sleep staging algorithm on reflective photoplethysmography data decreases performance". Kappa 0.56 vs 0.60; coverage correlation rho about 0.25. Journal not confirmed. | Journal still UNVERIFIED. |
| Embletta wrist accelerometry and PPG staging (Physiol Meas), doi 10.1088/1361-6579/aa9047. | EXCERPT | Leave-one-out accuracy 69%, kappa 0.52; main confusions light/REM and light/wake. | Full text not read. |
| Wrist-based PPG HR and HRV, validation of WHOOP, Sensors 2021;21(10):3571, doi 10.3390/s21103571. PMC8160717. | EXCERPT | Title and journal confirmed in excerpt. SWS-matched RMSSD comparison design. Result numbers not read. | Read full text before citing any WHOOP-specific result. |
| Oura-related PSG study: "Sleep staging based on signals acquired through bed sensor" and others | not used | — | — |
| Breathing-variability patent report (the5krunner.com, 2026-11-18). | UNVERIFIED | Secondary report only. | Do not cite as WHOOP's method until a patent number and claims are read. |
| US patent 10321871 "Determining sleep stages and sleep events using sensor data"; US 9655559 "Automated sleep staging using wearable sensors"; US 11207021 and 11877861 "Methods and systems for labeling sleep states". | UNVERIFIED | Abstract-level excerpts read. Assignees not confirmed in excerpts. | Confirm assignees and claims before attribution. |
| Stage transition table, PMC6592508 table 2. | UNVERIFIED | Table header read; values not read. | Read before any numeric transition change. |
| Stage-specific HRV non-stationary (PMC8923916); stage HR (PMC8923916); HRV reproducibility by stage (Frontiers 2018, doi 10.3389/fphys.2017.01100); medRxiv 2026 wrist BVP preprint; Tab2 reliability (PMC10691965); PMC8521807 actigraphy review; PMC7712166 off-wrist threshold; PMC6942683 nonwear; JMIR 2020 HMM (PMC7439146 / mhealth.jmir.org/2020/8/e18370). | EXCERPT | Titles and numbers read from excerpts. | Verify before citing numbers. |

## 2. Retractions and corrections to round 2

1. RETRACTED: "identifier mismatch" flag on PMC6932379. The identifier is correct (section 1).
2. CORRECTED: the "hardware-verified WHOOP 5.0/MG sleep staging" claim was attributed to the NoopApp/noop repository. The search excerpt that contained it was from a different fork, github.com/tanarchytan/noop. The NoopApp/noop README was fetched this round and does not contain that claim. It states the WHOOP 5.0 path is ported from the goose project, and the iOS app is on the roadmap.
3. CORRECTED: PMC4586373 first author is Munoz ML, not Snieder H. Snieder is the last (senior) author.
4. ADDED: Altini and Kinnunen have an industry conflict (section 1).

## 3. NOOP, OpenStrap and Atria source review

| Project | URL | What was read | Relevance | Not read |
|---|---|---|---|---|
| NoopApp/noop (fetched) | https://github.com/NoopApp/noop | README: local-first; computes HRV, recovery, strain and sleep on-device; claims methods are cited; StrandAnalytics package contains a sleep stager described as approximate 4-class from cardiorespiratory and gravity features; attribution to johnmiddleton12/my-whoop (WHOOP 4) and b-nnett/goose (WHOOP 5.0/MG). | Confirms a comparable, documented stager exists. | Stager source file itself: Packages/StrandAnalytics/…/SleepStager.swift. Not reachable via the connector (not a URL returned by search). |
| NoopApp contributing wiki (fetched via search) | https://github.com/NoopApp/noop/wiki/Contributing | Package layout and per-package test commands. | Shows the stager is an analytics package, separate from the BLE protocol. | — |
| ryanbr/noop PR 351 and PR 925 (search excerpts) | https://github.com/ryanbr/noop/pull/351 ; https://github.com/ryanbr/noop/pull/925 | PR text (not code): one NOOP fork reverted V2 to V1 for WHOOP 4.0 because V2 "over-stages on sparse motion"; a fork added an offline replay harness (SleepBench) comparing V1 and V2 against references in a database. | Two relevant lessons: (a) V2 over-staging on sparse-motion data is a known failure mode for a related stager; (b) an offline benchmark over retained nights is the right yardstick, which is what our replay CLI attempts. | PR diffs and code not read. Claims are the PR authors'. |
| ryanbr/noop PR 883 (search excerpt) | https://github.com/ryanbr/noop/pull/883 | PR text: respiration rate from RSA is "confidently wrong by about 7–10 bpm" when beat timing is inaccurate; a beat-accuracy precondition was added to respRateFromRR; time-domain HRV (RMSSD) is described as unaffected. | DIRECTLY RELEVANT: our RSA term (V1, weight 0.6) uses within-second synthetic beat times. See section 5, gap 1. | Code not read. |
| OpenStrap organisation (fetched) | https://github.com/OpenStrap | Organisation page: WHOOP 4.0 app ("edge", Flutter/Dart); "published, peer-reviewed methods (Banister TRIMP, Cole-Kripke, Lomb-Scargle and friends)"; protocol and analytics live in separate repositories. | Lomb-Scargle is a spectral method designed for unevenly sampled series, which is the form RR intervals take. A candidate for a beat-timing-robust RSA estimate (section 5, gap 1). Cole-Kripke is an actigraphy wake/sleep method (candidate for a motion-only comparator). | The analytics repository was not found. Stager code not read. |
| OpenStrap/edge issue 225 (search excerpt) | https://github.com/OpenStrap/edge/issues/225 | Bug: sleep stages written to Apple Health were fragmented and offset. | Shows the importance of contiguous, correctly timed output. | Bug report. |
| Atria | — | Searched by name. No matching project was found in results. | — | NOT FOUND. Do not cite as read. |

## 4. Deep dwell-duration model (shadow experiment design, no fixed thresholds)

Problem: the current Deep self-transition (0.86) implies an exponential dwell with mean about 7 epochs (3.6 min). Real Deep bouts are not exponential, and the mean is not a physiological constant. A fixed minimum-run rule (for example "at least 3 epochs") would be an arbitrary physiological threshold, which the mission forbids.

Design (hidden semi-Markov, shadow only):
1. Model dwell time explicitly for Deep, not just the first-order self-transition.
2. Parameterise the dwell distribution as a discrete gamma (or negative binomial) with shape and scale. Do NOT pick the values by hand.
3. Estimate the parameters from data only: leave-one-night-out maximum likelihood on the retained nights' provisional V1 Deep runs. For each night, the parameters come from the other nights only, so no night is scored with its own dwell statistics.
4. Score a candidate Deep run with the log dwell probability under the estimated distribution, added to the Viterbi path as a run-level term. The term is default-off behind a new option (`deepDwellModel`). With the option off, behaviour is identical to V1.
5. Report the estimated shape and scale per night, so instability across nights is visible. If the estimates are unstable, the model is not usable.

Why this avoids arbitrary thresholds: no minimum length is chosen. The length scale comes from the data, and it is estimated out-of-night.

Limits: it needs at least several retained nights to estimate anything. With only the Dec 7 night it cannot run. Its effect on Deep should be compared with the existing self-transition ablations (`deep_to_light_half`, `deep_to_light_x2`) and with the REM and Awake ablations, using the same aggregate CSV, so the interactions are visible.

Implementation status: design only. Implementation requires a SleepStager Viterbi change and a new function, both shared with other ablations. Not done in this round.

## 5. Validation gaps (review, ranked)

1. RSA and RMSSD rest on synthetic within-second beat times. Beats within a packet second are spread evenly by index. The respiratory-regularity term is used in production V1 with weight 0.6 (Deep versus REM). Its validity therefore depends on beat timing that is not measured. The PR-883 excerpt reports the same failure mode for respiration in another project. This is the highest-priority validity gap, because it touches production V1. Action: determine whether the strap packet has sub-second beat timing; if not, quantify the bias of the RSA term on the retained nights, and do not change V1 without owner approval. Lomb-Scargle (OpenStrap reference) is a candidate for a timing-robust estimate in the shadow path.
2. No epoch-level reference labels. The only reference is a consumer product's totals for one night. Epoch accuracy, kappa and confusion matrices cannot be computed. Required: timestamped labels from a PSG or validated device on at least several nights, or an honest "no epoch accuracy claim" statement everywhere.
3. Non-causal normalisation. Per-night z-scores and in-night HR reference use the whole night. Acceptable for retrospective analysis, not for live inference.
4. Prior-night baseline is built from V1 staging of prior nights, so any systematic V1 bias enters the baseline.
5. Multi-night public data (PhysioNet multi-night HR and accelerometry dataset) has no RR intervals and a heart-rate cadence of about 0.2 Hz. It can test HR-level terms only, not RMSSD, SDNN, NN coverage or RSA.
6. Ablation interactions are not tested. One-factor-at-a-time ablations cannot show interactions. A factorial design over the Deep, REM and Awake switches is needed before any combination is considered.
7. Export memory is unmeasured. The streaming writer (b344b54) exists, but BandLink still calls the in-memory path. Until the call site changes, the streaming memory benefit does not apply.
8. Concurrency of the export guard. `stagingExportInFlight` in BandLink is a plain Bool. Its safety depends on BandLink being MainActor-isolated. Verify.
9. CI. The iOS build, watch build, IPA and algorithm-freeze jobs have not been seen on any recent head. Compile and XCTest results for all new files are unverified.
10. Industry-authored literature. The main 4-class accuracy figures (Altini and Kinnunen) come from a team with an Oura conflict. Use them as an upper reference, not as an independent benchmark.
11. Consumer-wearable agreement is not accuracy. Any "matches WHOOP" claim must say so.

## 6. Scientific conclusions carried forward (unchanged from round 2 unless stated)

- RMSSD is the better short-window HRV index; SDNN stays diagnostic (Munoz 2015, verified).
- Wrist HRV staging accuracy is moderate and REM is the weakest stage (EXCERPT sources).
- Autonomic features add roughly 15–20 points of four-class accuracy over motion alone in one large industry study (Altini and Kinnunen 2021, verified, with conflict).
- Respiratory-regularity claims depend on beat-timing accuracy (gap 1), which is currently unverified for STRAP.
- No numeric literature transition value is adopted until PMC6592508 is read.

## 7. Open verification list

- Read PMC6592508 transition values.
- Read full text of PMC8160717 before any WHOOP-specific RMSSD claim.
- Confirm journal of PMC7653690.
- Confirm assignees and claims of patents 10321871, 9655559, 11207021, 11877861.
- Read the NOOP stager source file and OpenStrap analytics repository, if reachable by a URL returned in a search or fetch.
- Determine whether the strap packet carries sub-second beat timing (gap 1).
- Obtain timestamped epoch labels for at least several nights (gap 2).
