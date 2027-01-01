# Respiration noise rejection and V18 RR classification (research note)

Status: shadow research only, on PR #498. No production code, gate, or threshold is changed. Algorithm-freeze guard is not bypassed. Production adoption requires independent retained-hardware replay under Controlled Algorithm Evolution and explicit owner confirmation.

## What this branch adds

- `ios/Strap/Protocol/V18DecodeDiagnostics.swift`: `V18RRClassifier` reads the same raw bytes as `V18Decoder.decode` and reports one of: undecodable, observed empty, empty with invalid padding, all declared RR invalid, declared count over capacity, or beats with valid and invalid counts. It exists only to make the states production collapses into an empty array distinguishable in shadow code.
- `ios/StrapTests/V18DecodeDiagnosticsTests.swift`: fixtures for each state. Production decode is run unmodified to show the collapse.
- `ios/StrapTests/RespirationNoiseFixtureTests.swift`: seeded splitmix64 fixtures for white RR noise, uniform RR jitter, colored (AR(1)) RR noise, and a 0.10 Hz Mayer-band sinusoid.

## Verified against production source

Read from `refs/pull/498/head` before writing this note:

- `V18Decoder.decode` keeps only RR values within 200 to 3000 ms. Declared counts above 4 drop the RR block and set `rrPaddingValid = false`. Declared beats that are all out of range decode to an empty array. Observed empty and these cases are therefore not separable from the decoded sample alone. This is the basis of the first review finding, and the classifier above addresses it in shadow.
- `Respiration.beatSegments` drops out-of-range RR values individually, ends the segment on a record with no valid RR, ends it on off-wrist, missing or excessive motion, and bridges a missing record only when the wall-clock gap minus the previous beat span is at most 3 s. The existing research note's table is accurate.
- `Respiration.estimate`, `spectralWindowRates`, and `windowRates` have the same gates the candidate reuses: 0.80 to 1.05 beat coverage, 150 s minimum, 2.0 SNR, 2 bpm agreement, half-of-windows consensus, and the 8 to 25 bpm band.

## Spectral SNR gate: analysis

The candidate and production both accept a spectral window when the best Goertzel bin's power is at least twice the mean over the search bins. For white noise the periodogram ordinates are approximately exponentially distributed with a common mean. The expected maximum of M such ordinates is about ln(M) + 0.58 times the mean. The search uses about 90 bins from 0.05 to 0.50 Hz at 0.005 Hz spacing, which is finer than the 1/300 Hz resolution, so the bins are not independent. Even so, the probability that the best bin falls below twice the mean is small for any plausible effective bin count (about 0.01 for 30 independent bins, below 1e-5 for 81). The SNR gate therefore rejects only a small share of noise-only windows. Its outcome on noise is decided mainly by the 8 to 25 bpm band and by half-of-windows consensus. The research note's earlier hypothesis that the SNR gate may admit noise is supported analytically. The fixtures print the observed rate rather than asserting it, because I have not executed them.

## Periodic artifacts

The 0.10 Hz Mayer-band case is asserted to be unpublished. Its dominant bin sits near 6 bpm, below the 8 bpm floor, so the spectral path discards the window before consensus. An in-band periodic artifact is not covered by this rejection and is an open risk. Examples include a rhythmic motion near 15 to 20 cycles per minute, or an aliased higher-frequency component. Beat-time sampling is irregular, so the Nyquist behaviour is only approximate. A fixture for this case needs a real artifact reference before it is written.

## Open items (need owner confirmation before any production change)

1. Surfacing `V18RRDisposition` through `V18Decoder` changes a shared decoder and needs shared-path regression review.
2. Replacing the SNR gate with a stricter prominence measure, for example peak-to-median or a tested false-positive budget, changes a production gate. It must not be applied until the noise false-positive rate is measured on retained captures.
3. Missing-record bridging and the empty-second tolerance remain shadow-only in `RespirationEmptySecondCandidate`.
4. In-band periodic artifact fixtures need a reference source and a defined expected outcome.

## Not done here

- The branch has not been compiled or executed locally. The sandbox has no network and no repository clone. Tests run only through CI.
- No retained-capture replay has been run. No accuracy result is claimed.
- PR #499 is untouched.
