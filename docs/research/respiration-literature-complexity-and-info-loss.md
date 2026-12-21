# Respiration: literature, spectral diagnostics, information loss and complexity (research note)

Status: shadow research only, on PR #498. No production calculation, gate, threshold, or decoder behaviour is changed. Algorithm-freeze is not bypassed. No benchmark result is reported here. Where a measurement is needed it is marked as pending CI log or retained-hardware replay.

## 1. Literature

Verified in this session by retrieving the source:

- Charlton et al., "An assessment of algorithms to estimate respiratory rate from the electrocardiogram and photoplethysmogram" (Physiological Measurement, 2018; PMC5390977). Over 100 RR algorithms have been proposed since 1985. Their study compared them systematically against a nasal-oral pressure reference. Four ECG-based algorithms outperformed impedance pneumography, and ECG outperformed PPG. The authors released a toolbox, RRest, at peterhcharlton.github.io/RRest. The paper also argues that algorithms should be compared with a consistent statistical measure, which the field had not done.
- Varon et al., "A Comparative Study of ECG-derived Respiration in Ambulatory Monitoring using the Single-lead ECG" (Scientific Reports 10:5704, 2020). Ten single-lead EDR methods were compared under noise, artifacts, baseline wander and changes in breathing rate. I did not retrieve their numeric results, so none are quoted here.
- BIDMC PPG and Respiration Dataset (Pimentel et al., IEEE TBME 2016; PhysioNet v1.0.0). 53 records of 8 minutes at 125 Hz, with ECG, PPG and impedance pneumography, and manual breath annotations by two annotators. Limitation for this branch: the records are intensive-care patients, and at 8 minutes they hold only one or two 5-minute consensus windows, so they cannot exercise the consensus gate fully.
- Heart-rate-variability band convention (Task Force of the ESC and NASPE, 1996, as summarized by Shaffer and Ginsberg, Front. Public Health 2017). The HF band is 0.15 to 0.40 Hz, described as 9 to 24 breaths/min. Production respiration uses 8 to 25 bpm, which is slightly wider, and a 0.05 to 0.50 Hz search band.
- NeuroKit2 HRV tutorial (Pham et al., Sensors 2021). It documents NeuroKit2 for HRV and RSA. I did not verify NeuroKit2's respiration-rate algorithm list or its implementation details.

Not retrieved in this session, so not cited as sourced: Lomb-Scargle for unevenly sampled RR (Lomb 1976; Scargle 1982), RSA-specific published methods, and the RRest per-algorithm details. Lomb-Scargle is a candidate alternative to the 4 Hz linear-interpolation grid used here. It avoids interpolation but has not been evaluated on this data.

In-repo references: Hrv.nnDiffAcf1 and Hrv.rrCoverage are observation-only diagnostics that cite OpenStrap thresholds (ACF1 floor -0.35, RR coverage ceiling 1.10). I did not verify those thresholds independently.

## 2. Method comparison (identical fixtures)

All three estimators read the same decoded records in the existing sweep test (RESP_LOWHR lines). Their outputs are not reproduced here: the test has not been run by me, and fabricating numbers is not acceptable. Extract them from the CI log of the head commit. Known structural differences, verified from code:

- Production Respiration: ends a segment on any one-second record with no valid RR. Bridges a missing record within 3 s. Drops out-of-range RR values in place, so the cumulative time axis loses the dropped beat's duration.
- V4 (RespirationV4Evidence): 120 s windows, requires measured quiet seconds and a 98.4 s beat span, rejects outlier-rich windows, uses a 0.165 to 0.44 Hz band and a concentration gate. Uses its own RR gate of 320 to 1800 ms.
- Shadow candidate: tolerates observed empty seconds only when physically consistent, and ends a segment on any invalid RR value rather than dropping it.

## 3. Robust spectral prominence, harmonics and autocorrelation

Added in RespirationShadowSpectralDiagnostics.swift with deterministic tests:

- Peak-to-median power ratio. A sinusoid is asserted above 50. Uniform white noise is asserted below 40 for four seeds. Both bounds are far from the expected values, so the assertions should hold.
- Autocorrelation lag peak. A 15 cpm sinusoid is recovered exactly, because its period is an integer number of samples at 4 Hz.
- Harmonic ratio. Equal-amplitude 0.25 Hz and 0.50 Hz components give a ratio of exactly 1, so power alone cannot rank them. The fixture is orthogonal because both frequencies fall exactly on the DFT grid for 1200 samples at 4 Hz.

On the existing SNR gate: for white noise the expected maximum over about 90 search bins is roughly 5 times the mean. The gate needs a peak at least twice the mean, so it rejects only a small fraction of noise-only windows. Consensus does most of the discrimination. This is analytic, not measured.

## 4. What RR alone cannot distinguish

These cases produce identical or near-identical RR series, so no estimator that uses RR alone can separate them. They are documented, not asserted as correct behaviour.

- A periodic artifact at 15 cpm that modulates RR the same way as RSA. Asserted only as an indistinguishability characterization (testInBandPeriodicArtifactIsIndistinguishableFromRSA).
- A harmonic at equal amplitude to its fundamental, as above.
- Motion or mechanical rhythms that are phase-locked to breathing. Their RR signature is the same as RSA.
- Ectopy with a fixed periodic pattern. Partly catchable by the NN outlier filter, not in general.
- A 0.10 Hz Mayer-band component. Out of band, so rejected by the 8 bpm floor. Asserted (testMayerWaveBelowRespiratoryBandIsNotPublished).

Distinguishing these needs an independent channel: accelerometer or gravity-vector periodicity, ECG morphology (QRS amplitude modulation, which the ECG literature above uses), or optical respiration where available. None of these is decoded for respiration on this wire.

Adversarial cross-window drift (15 cpm for ten minutes, then about 20 cpm) is asserted to be refused by consensus. The expectation is derived analytically, and the CI log should confirm it.

## 5. Quality metadata from the V18 classifier

Yes, it is feasible, with one design constraint. The classifier (V18RRClassifier) reads the same raw bytes as decode, so it can run alongside decode and record each second's disposition without changing any decoded value.

Recommended design: a sidecar map keyed by the record's second and index, produced at the same ingestion site. Do not add a field to V18Sample. V18Sample is Codable and persisted in archives. Adding a field would change what is written on encode, even though decodeIfPresent keeps old archives readable. That is a shared-archive change and needs review first.

With a sidecar, the per-night counts of observed empty, empty with invalid padding, all-invalid, over-capacity and partially invalid records become available as provenance. Those counts are what the coverage metrics below are missing.

## 6. Does the same information loss affect HRV, sleep staging and recovery?

Verified from code, using refs/pull/498/head:

- HRV (Hrv.swift). The decoder has already removed out-of-range RR values by the time HRV sees a record. HRV's own check that treats an invalid beat as a boundary (map to 0 when out of range) is therefore a no-op on decoded arrays. Consecutive valid beats inside one record are paired across a dropped beat, and the successive difference is computed across it. Magnitude is not quantified here. Separately, coverage diagnostics (detailedDiagnostics and extendedDiagnostics) use the decoded beat count as the denominator, so dropped beats are invisible and coverage is overstated. The resting-window coverage gate uses decoded RR sums, so windows containing dropped beats look sparse. That is conservative, but it is silent.
- Sleep staging (SleepStager.swift). Uses a different RR gate, 300 to 2000 ms, than the decoder and HRV at 200 to 3000 ms. A beat of 2500 ms is therefore accepted by HRV and respiration and rejected by staging. The replay selector differs too: staging's preferRecord breaks ties by subsecond, record index and heart rate, while HRV's preferRetransmittedRR counts valid and invalid beats. Dropped beats also reduce the per-epoch beat count below 12, so the respiratory-regularity feature becomes nil. A nil feature is treated as neutral, so the loss is silent rather than biased.
- Recovery (RecoveryDiagnostics.swift and the recovery score). Not verified in this session. It consumes HRV and resting heart rate, so it inherits the HRV coverage overstatement, but I did not read its code.

Separately, production Respiration has the time-axis issue in section 2: dropping an invalid beat shortens the cumulative axis by that beat's duration. This is a candidate defect for owner review. It is not changed here.

## 7. CPU and memory complexity for a full night

Analytic estimates from the code read in this session. Not measured on a device.

- Decode and classification: O(bytes) per record, constant per second.
- Respiration.beatSegments: O(N log N) for the per-second sort, with a dictionary of N unique seconds.
- Respiration spectral path: for an 8-hour night, about 115,000 grid samples at 4 Hz, about 96 five-minute windows, about 91 Goertzel bins over 1200 samples each. Roughly 10 million multiply-adds. Expected tens of milliseconds on device, not measured.
- Hrv: linear in N with a small rolling reference. Window and bucket passes are O(N).
- SleepStager: local heart-rate z-scores use a two-pointer window, but compute a median per epoch over about 180 epochs. Respiratory regularity runs a Goertzel sweep per 30 s epoch over about 210 s of beats, which is about 170,000 operations per epoch and about 170 million for a night. This is the most expensive path and is worth profiling.
- V4: 240 two-minute windows per night, each doing 56 bins over 394 samples plus a small cycle reconstruction. About 25 million operations per night, linear overall.
- Memory: a V18Sample holds about 25 optional fields and an array, roughly 200 to 300 bytes, so about 6 to 9 MB for 8 hours at 1 Hz. The 4 Hz grids add about 1 MB. Not measured.

## 8. Open items (need owner confirmation before any production change)

1. Surfacing the classifier through decode or as a shared sidecar changes shared archives and needs regression review.
2. Decode dropping invalid beats mid-record makes HRV bridge across them, and production Respiration shortens its time axis. Both are production defects for owner review. Neither is fixed here.
3. Unify the RR gate and replay selector across HRV, respiration, staging and V4. This changes production scoring and needs before/after evidence.
4. Coverage denominators should count dropped beats. This changes reported diagnostics and needs review.
5. In-band periodic artifacts beyond the single 15 cpm characterization need a reference source for an expected outcome.
6. Profile the SleepStager respiratory path on device before any change.

## 9. Not done here

- No code has been compiled or executed locally. The sandbox has no network access and no repository clone, so all tests run only in CI.
- No retained-capture or BIDMC replay has been run. No accuracy result is claimed.
- Recovery code has not been read.
- PR #499 is untouched.
