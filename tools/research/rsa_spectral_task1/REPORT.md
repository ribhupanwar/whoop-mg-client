# TASK 1: RSA spectral validation, findings

Shadow research only. Synthetic beat trains only. Nothing here establishes STRAP packet semantics, real sleep physiology, or classifier accuracy. No production algorithm, Swift code, CI or GitHub state was changed.

**Summary (Hinglish):** Production floor-second run rule ki wajah se 40–50 bpm par respiratory feature 0% available hai. 55 bpm par availability respiratory modulation se correlated hai (null 62% vs strong 91% windows mein valid run), yani informative missingness. App ka synthetic within-second timing 1-second quantisation ki wajah se M1 baseline 45–55 bpm par ~0.45–0.6 tak badha deta hai, aur 10% missing packets bhi baseline badhate hain. Matched Lomb-Scargle (M3) low-HR short windows mein sabse achha discriminate karta hai, par sabse kam windows par valid hai. Surrogate z (M4) null par sabse calibrated hai (~5% FP), lekin long strong windows mein uski magnitude unstable hai. 40–50 bpm par 0.45 Hz out-of-band modulation alias hokar in-band dikhta hai, aur yeh sabhi methods ko affect karta hai.

## 0. What was run

- Heart rates 40, 45, 50, 55, 60, 65 bpm.
- Modulation: none; weak (A = 0.02) and strong (A = 0.08) at 0.15, 0.25, 0.35 Hz; out-of-band control (A = 0.08 at 0.45 Hz).
- Missing packets 0% or 10% (whole seconds dropped, same pattern for all arms).
- Timestamp jitter 0 or 0.03 s (main design); 0, 0.03, 0.10, 0.30 s (supplementary sweep, 45/60/65 bpm, short windows).
- Timing model: `truth` (simulated beat times) and `synthetic` (the app's current within-second spread). No anchor hypothesis is used.
- Run rule: `floor` (production `longest_run`) and `gap_rel` (sensitivity rule: a time step breaks the run only if it exceeds 1.5 times the later beat's RR interval; not a production rule, added because the production rule leaves nothing to compare below 55 bpm).
- Windows: short 60 s (10 per 600 s segment) and long 300 s (2 per segment).
- 20 seeds, 600 s segments. Beat-train noise is keyed by (heart rate, seed), so none, weak and strong conditions share their beat noise (paired).
- 184,320 analysis-window rows in total (`results/rsa_hr*.csv`).

Methods, all computed on the same run of beats:

| Key | Method | Validity |
| --- | --- | --- |
| M1 | Existing peak fraction (4 Hz resample, DFT band peak / band sum) | run ≥ 12 beats; ≥ 16 samples; ≥ 1 band bin |
| M2 | Run-length-normalised M1: (M1 − b_K) / (1 − b_K), b_K = white-noise expected peak share for K in-band bins, by Monte Carlo | as M1; K ≥ 2 |
| M3 | Lomb-Scargle with grid spacing 1/T_run, so the number of frequency points equals the DFT bin count | run ≥ 12 beats; ≥ 4 frequency points, i.e. run span ≥ 12 s |
| M4 | Surrogate z: (M1 − mean) / sd over 99 permutations of RR among the fixed beat times | as M1 |
| ref | Repository 60-point fixed-grid Lomb-Scargle (for comparison) | run ≥ 12 beats |

Frequency grids: M1 and M2 use the 4 Hz DFT grid (bin spacing 1/T_run). M3 uses spacing 1/T_run on the Lomb-Scargle grid. M4 uses M1's grid. The reference uses 60 points across the band.

Thresholds for false-positive rates use one threshold per method and window length: the 95th percentile of that method's null values pooled across all conditions (`results/summary_threshold.csv`). Cells with fewer than 20 finite null or strong windows are marked insufficient and not interpreted.

Two support sets are reported. `own` uses each method's own valid windows, so availability differences are visible. `common` uses only windows where all five methods return a value, so discrimination is compared on identical windows.

## 1. Feature availability

**1.1 Production floor rule, truth timing, clean packets.** Share of null windows with a valid value:

| Heart rate (bpm) | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- |
| M1, M2, M4, ref: short (60 s) | 0.00 | 0.00 | 0.00 | 0.54 | 1.00 | 1.00 |
| M1, M2, M4, ref: long (300 s) | 0.00 | 0.00 | 0.00 | 1.00 | 1.00 | 1.00 |
| M3: short | 0.00 | 0.00 | 0.00 | 0.01 | 1.00 | 1.00 |
| M3: long | 0.00 | 0.00 | 0.00 | 0.05 | 1.00 | 1.00 |

No method produces any value at 40–50 bpm under the production rule. This matches the earlier repository finding (docs/research/SLEEP_RSA_BEAT_TIMING_FINDINGS.md, section 3.3) and holds for both timing models. At 55 bpm the production runs are almost always exactly the 12-beat minimum (97% of valid null-window runs; 72% of valid strong-window runs), so short windows frequently fail and M3 (which needs a 12 s span) almost never passes.

**1.2 Availability depends on the modulation (informative missingness).** Under the production rule at 55 bpm, the share of windows with a run of at least 12 beats is:

| Role | None | Weak | Strong | Out-of-band |
| --- | --- | --- | --- | --- |
| Share with a valid run | 0.62 | 0.67 | 0.91 | 0.88 |

RR variability from the modulation keeps more beat pairs under the floor-second rule, so windows with respiratory modulation are more often valid than windows without it. Any feature computed under this rule is therefore more available in exactly the state it is meant to detect. Comparisons of raw availability or of "discrimination on available windows" under this rule are biased in favour of modulated windows. This is a validity hazard for the production rule independent of the statistic.

**1.3 Relative-gap sensitivity rule.** With truth timing, every method is valid in 100% of windows at every heart rate. With the app's synthetic timing, availability (M1, short / long) is:

| Heart rate (bpm) | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- |
| Short | 1.00 | 0.62 | 0.00 | 0.54 | 1.00 | 1.00 |
| Long | 1.00 | 1.00 | 0.00 | 1.00 | 1.00 | 1.00 |

At 50 bpm most synthetic time steps are whole seconds (one beat per packet), and about 20% of consecutive steps are 2 s, which exceeds 1.5 × RR (1.8 s). Runs then break too often to reach 12 beats. The dependence on heart rate is non-monotone: 40 bpm is unaffected, 45 bpm is partly affected (62% of short windows valid), 50 bpm fails completely, and 55 bpm is valid on long windows only (54% of short windows). The effect comes from the time axis, not from the statistic.

**1.4 Missing packets.** With 10% missing packets, the share of strong short windows with a valid run falls to 0.87–0.99 across heart rates (from 1.00 with no missing packets). Missing packets lower availability only modestly. They change the values, as shown in section 3.

## 2. False-positive behaviour

**2.1 Null baselines depend on heart rate and run length.** Null (no modulation) mean values, gap rule, truth timing, clean packets:

| Method | Window | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| M1 | short | 0.288 | 0.256 | 0.247 | 0.237 | 0.237 | 0.231 |
| M1 | long | 0.086 | 0.079 | 0.079 | 0.073 | 0.077 | 0.067 |
| M2 | short | 0.085 | 0.045 | 0.033 | 0.021 | 0.022 | 0.013 |
| M2 | long | 0.022 | 0.015 | 0.015 | 0.008 | 0.012 | 0.002 |
| M3 | short | 0.215 | 0.216 | 0.221 | 0.222 | 0.220 | 0.227 |
| M3 | long | 0.061 | 0.064 | 0.064 | 0.065 | 0.067 | 0.067 |
| ref | short | 0.062 | 0.063 | 0.067 | 0.066 | 0.067 | 0.068 |
| ref | long | 0.080 | 0.076 | 0.079 | 0.078 | 0.077 | 0.073 |
| M4 (mean z) | short | 0.148 | −0.019 | 0.020 | −0.007 | 0.085 | 0.029 |
| M4 (mean z) | long | −0.150 | −0.194 | 0.066 | −0.046 | 0.259 | −0.174 |

Readings:
- M1's null is dominated by run length (K) on short windows (0.29 at 40 bpm vs 0.23 at 65 bpm). It also drifts with heart rate on long windows, because sparse beats at low heart rate make the linear 4 Hz resample low-pass, which the threshold does not account for.
- M2 removes most of the run-length effect (short-window null falls from 0.29 to 0.09 at 40 bpm and to 0.01 at 65 bpm). A heart-rate-dependent residual remains, because the white-noise null it assumes does not hold for interpolated beat trains.
- M3's null is flat across heart rate but sits higher on short windows. Its null does not depend on the resampling step.
- The reference fixed-grid Lomb-Scargle has the most stable null (0.06–0.08 in all cells).
- M4's null mean is within noise of zero everywhere (the standard error on the 40-window long cells is about 0.16).

**2.2 Synthetic timing inflates the FFT and matched Lomb-Scargle baselines at 45–55 bpm.** Gap rule, clean packets, null windows:

| Method | Window | 40 | 45 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | long | 0.090 | 0.449 | 0.609 | 0.093 | 0.068 |
| M1 | short | 0.289 | 0.548 | 0.609 | 0.259 | 0.233 |
| M2 | long | 0.026 | 0.049 | −0.009 | 0.004 | 0.003 |
| M3 | long | 0.062 | 0.400 | not interpretable | 0.085 | 0.066 |
| M4 (mean z) | long | −0.045 | −0.069 | −0.088 | 0.005 | −0.164 |

At 55 bpm, M3 has too few valid null windows to interpret.

The cause was checked directly. Six seeds, null beat trains, 300 s windows, gap rule (M1 null):

| Heart rate | True times | True times floored to whole seconds | Synthetic (app model) |
| --- | --- | --- | --- |
| 40 | 0.089 | 0.099 | 0.099 |
| 45 | 0.073 | 0.438 | 0.438 |
| 55 | 0.075 | 0.596 | 0.596 |
| 60 | 0.090 | 0.115 | 0.112 |
| 65 | 0.081 | 0.586 | 0.078 |

At 45 and 55 bpm, whole-second flooring of the true beat times reproduces the synthetic-timing baseline exactly, so the inflation comes from one-second time quantisation. At 65 bpm, flooring gives repeated timestamps that the run rule splits on, so the mechanism is different there, and that case is not explained beyond this. The synthetic model is therefore not a valid timing model for low-heart-rate spectral features.

**2.3 Missing packets raise the FFT and matched Lomb-Scargle baselines.** Gap rule, truth timing, clean otherwise, short windows (null means, 0% missing → 10% missing):

| Method | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | 0.288 → 0.448 | 0.256 → 0.436 | 0.247 → 0.450 | 0.237 → 0.455 | 0.237 → 0.471 | 0.231 → 0.480 |
| M2 | 0.085 → 0.091 | 0.045 → 0.060 | 0.033 → 0.064 | 0.021 → 0.035 | 0.022 → 0.020 | 0.013 → 0.021 |
| M3 | 0.215 → 0.349 | 0.216 → 0.382 | 0.221 → 0.396 | 0.222 → 0.407 | 0.220 → 0.443 | 0.227 → 0.413 |
| ref | 0.062 → 0.049 | 0.063 → 0.051 | 0.067 → 0.053 | 0.066 → 0.050 | 0.067 → 0.051 | 0.068 → 0.049 |
| M4 (mean z) | −0.024 | −0.028 | 0.089 | −0.005 | 0.023 | 0.009 |

Gaps interpolated across in the 4 Hz resample, or left in the Lomb-Scargle time series, raise the null level for M1 and M3. M2 is affected much less. The fixed-grid reference is affected in the opposite direction. M4 stays centred on zero, because the permutation null is computed on the same gapped time axis.

**2.4 Surrogate normalisation holds its false-positive rate.** For null windows under the gap rule with truth timing:

- Share of null windows with |z| > 2: 4.9% (nominal 4.6% for a two-sided test). |z| > 3: 1.2%. |z| > 5: 0.04%. Largest |z| among null windows: 5.2. No null window in the full results exceeds |z| = 10.
- Share of null windows with permutation p < 0.05: 4.0% with no missing packets and 4.4% with 10% missing packets.
- The same permutation rate holds under synthetic timing at 40, 45, 55, 60 and 65 bpm (0.02–0.05 in every short and long cell, gap rule; 50 bpm has no valid cells). Under the production floor rule at 60 and 65 bpm it holds at 0.03–0.05. Under the floor rule at 55 bpm, the cells have too few valid null windows to interpret (see 1.1).

So M4 is the only method whose null false-positive rate stays near nominal across heart rate, timing model and missing packets.

**2.5 Out-of-band modulation is detected as in-band at 40–50 bpm.** Control: strong modulation at 0.45 Hz. AUC against the null (1.0 means the control is always scored above the null; 0.5 means no difference), gap rule, truth timing, clean:

| Method | Window | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| M1 | short | 0.99 | 0.99 | 1.00 | 0.40 | 0.39 | 0.52 |
| M1 | long | 1.00 | 1.00 | 1.00 | 0.43 | 0.39 | 0.91 |
| M3 | short | 1.00 | 1.00 | 1.00 | 0.63 | 0.56 | 0.54 |
| ref | short | 1.00 | 1.00 | 1.00 | 0.74 | 0.70 | 0.73 |
| M4 | short | 0.98 | 0.99 | 1.00 | 0.40 | 0.38 | 0.51 |

The cause at 40–50 bpm was checked. Beat trains are sampled at the heart rate, so a modulation above the beat-train Nyquist frequency (heart rate / 2) folds into the band at |f_beat − f|. Observed Lomb-Scargle peak (median over five seeds) against the aliasing prediction:

| Heart rate | Beat Nyquist (Hz) | Predicted alias (Hz) | Observed peak (Hz) |
| --- | --- | --- | --- |
| 40 | 0.333 | 0.217 | 0.214 |
| 45 | 0.375 | 0.300 | 0.298 |
| 50 | 0.417 | 0.383 | 0.383 |

At 55–65 bpm the aliasing prediction does not match the observed peak. At 65 bpm the long-window out-of-band AUC of 0.91 for M1 is not explained by aliasing, and its cause was not investigated further.

Consequence: below about 55 bpm, none of the four methods can distinguish respiration-band regularity from out-of-band modulation that the beat train aliases into the band. This is a specificity failure common to all methods, not one of them.

## 3. Discrimination

Discrimination is reported as AUC, which is threshold-free. Weak and strong modulation are each compared against the null, on the `common` support set, cells with enough windows only, gap rule, truth timing, clean packets.

**3.1 Weak modulation (A = 0.02), short windows:**

| Method | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | 0.88 | 0.93 | 0.99 | 0.99 | 1.00 | 1.00 |
| M2 | 0.88 | 0.93 | 0.99 | 0.99 | 1.00 | 1.00 |
| M3 | 0.99 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 |
| ref | 0.99 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 |
| M4 | 0.88 | 0.93 | 0.99 | 0.99 | 1.00 | 1.00 |

Long windows give AUC 1.00 at all heart rates for every method. Strong modulation (A = 0.08) is near ceiling for all methods (short windows at 40 bpm: M1 0.97, M2 0.97, M4 0.96, M3 1.00; from 45 bpm every method is at least 0.99). Differences are therefore concentrated in weak modulation on short windows at low heart rate.

**3.2 Degradation with 10% missing packets** (weak, short, gap rule, truth timing, jitter 0):

| Method | 40 | 45 | 50 | 55 | 60 | 65 |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | 0.75 | 0.77 | 0.80 | 0.83 | 0.80 | 0.81 |
| M2 | 0.75 | 0.78 | 0.78 | 0.83 | 0.80 | 0.81 |
| M3 | 0.89 | 0.88 | 0.93 | 0.92 | 0.90 | 0.93 |
| ref | 0.86 | 0.89 | 0.94 | 0.94 | 0.90 | 0.93 |
| M4 | 0.75 | 0.77 | 0.79 | 0.84 | 0.80 | 0.81 |

Missing packets cost M1, M2 and M4 about 0.13–0.20 AUC on weak short windows, and M3 and the reference about 0.06–0.13. Strong modulation is less affected.

**3.3 Timestamp jitter** (supplementary sweep, gap rule, truth timing, short windows, weak modulation AUC):

| Method | Jitter 0 / 30 / 100 ms → 300 ms, 45 bpm | 60 bpm | 65 bpm |
| --- | --- | --- | --- |
| M1 | 0.99 / 0.99 / 0.99 → 0.86 | 1.00 / 1.00 / 0.99 → 0.76 | 1.00 / 1.00 / 1.00 → 0.73 |
| M3 | 1.00 / 1.00 / 1.00 → 0.89 | 1.00 / 1.00 / 1.00 → 0.80 | 1.00 / 1.00 / 1.00 → 0.78 |
| ref | 1.00 / 1.00 / 1.00 → 0.92 | 1.00 / 1.00 / 1.00 → 0.83 | 1.00 / 1.00 / 1.00 → 0.77 |
| M4 | 0.99 / 0.98 / 0.99 → 0.86 | 1.00 / 1.00 / 0.99 → 0.76 | 1.00 / 1.00 / 1.00 → 0.73 |

Jitter up to 100 ms has no measurable effect on any method. At 300 ms, every method loses discrimination and the FFT and matched Lomb-Scargle null baselines rise sharply (M1 null mean 0.39, 0.53, 0.56 at 45, 60, 65 bpm, against about 0.24 without jitter). M4 keeps its null centred except at 60 bpm, where the mean z moves from 0.09 with no jitter to 0.13–0.14 at 100–300 ms (a small positive bias, roughly two standard errors). The reference fixed grid is the most robust to large jitter.

**3.4 Ranking, on the cells where it can be assessed.** The matched Lomb-Scargle (M3) gives the highest discrimination of the four at 40–55 bpm on short windows, and under missing packets and large jitter. It is also the method valid on the fewest windows, and its null rises with missing packets. M1 and M2 discriminate the same way in these cells, and M4 has the same separation as M1, since it is M1 normalised per run. M4's contribution is calibration, not separation. The fixed-grid reference is the most robust to large jitter and missing packets, but it has the weakest specificity to out-of-band modulation at 55–65 bpm (AUC 0.70–0.74 on short windows).

**3.5 Not interpretable:** the 55 bpm floor-rule cells. Only 2 null windows per cell have a valid M3 value, because M3 needs a 12 s span and 97% of the null-window runs at 55 bpm are the 12-beat minimum (about 11.9 s). The apparent M3 advantage at 55 bpm in the `own` support set is therefore conditional on a 1–5% subset of windows and is not reported as a finding.

## 4. Numerical stability

Checks in `results/stability.json` (`stability_checks.py`):

- **Reproduction.** On 144 windows (68 with a valid value), M1 agrees exactly (maximum absolute difference 0.0) with the repository's `rsa_peak_fraction`, and the fixed-grid Lomb-Scargle agrees exactly with the repository's `lomb_peak_fraction`. No NaN mismatches.
- **Time-offset invariance.** Shifting all times by 0.37 s changes features by at most 1e-12. Shifting by an epoch-scale offset of 1.7e9 s changes them by at most 3.8e-8 for M1–M3 and the reference, and 1.7e-6 for M4 (surrogate z). These are floating-point effects.
- **RR-scale invariance.** Scaling RR by 1000 or by 0.001 changes the spectral arithmetic by at most 1e-13 (M4: 6e-14), with run membership held fixed. Run membership under the gap rule depends on units, because the rule compares time steps against RR in milliseconds. This is a property of the rule, not of the estimators.
- **Surrogate Monte Carlo error (60 windows).** Comparing 99 with 999 permutations, the median absolute difference in z is 0.18 (maximum 2.8), with correlation 0.992. Across three surrogate seeds with 99 permutations each, the median standard deviation of z is 0.14, but the maximum is 3.6, and 25% of windows have a spread above 0.5. The problem is concentrated in long runs with many in-band bins (K above about 32), where the surrogate distribution is narrow: 42% of the sample had surrogate standard deviations below 0.03, and there the median spread was 0.46 against 0.12 elsewhere. The z-scores for those windows are large (roughly 20–45) and their magnitude is not reliable to better than about ±7%. Ranking and AUC are much less affected. Permutation p-values are bounded below by 1/100 with 99 permutations.
- **Null table.** b_K from 20,000 draws per K: standard error at most 0.0010 for K from 2 to 160. b_2 = 0.751, b_3 = 0.612, b_16 = 0.211, b_75 = 0.065, b_160 = 0.035; monotonically decreasing in K.
- **Degenerate outputs over all 184,320 rows.** No infinite values. M1, M3 and the reference lie within [0, 1]. M2 ranges from −0.70 to 0.999 (negative values are allowed by its definition). M1 is NaN only when the run has fewer than 12 beats (0 exceptions). M3 is NaN in 12,423 windows that do have a 12-beat run, because the run span is under 12 s. No surrogate standard deviation is below 1e-12.
- **Storage.** Values are stored with six significant figures. The CSVs are therefore not bit-exact copies of the in-memory values. The reproduction check above was run on in-memory values.

## 5. Limitations

- **Synthetic physiology only.** A single sinusoidal RSA per segment, 1% beat noise, no drift, no heart-rate change, no ectopy or artefacts, no sleep stages. Amplitudes 0.02 and 0.08 are assumed values, not calibrated to any STRAP or human recording.
- **Packet model is an assumption.** One packet per second carrying that second's beats, four slots, no duplicates. Real STRAP packet timing is unverified (see the repository findings doc, section 1). The `synthetic` timing is the app's current model. The `truth` timing is an idealisation, not a packet model.
- **No beat-anchor semantics.** As instructed, no anchor hypothesis is tested. Anchor-based timelines would change section 2.2 and section 1.3, and remain untested.
- **Jitter is iid Gaussian on the analyser's times.** Real clock errors may be systematic or discontinuous. Only the Gaussian model was tested, and only up to 300 ms in the sweep.
- **Run rules.** The gap rule with k = 1.5 was chosen a priori and not tuned. It is a sensitivity rule, not a candidate production change. The production floor rule gives no values below 55 bpm.
- **M2 assumes a white-noise null,** which the interpolated beat trains do not satisfy; a heart-rate-dependent residual remains.
- **M3's validity rule (≥ 4 frequency points) is a design choice.** A different rule changes its availability and the common-support set.
- **M4 assumes that permuting RR among fixed beat times is the right null.** It destroys any RR–time coupling (including timing artefacts) and any slow trend. Trends were not tested. Its calibration under the synthetic model is empirical, not a theorem.
- **Sample sizes.** 20 seeds, 600 s segments, 60 s and 300 s windows. Cells with fewer than 20 finite windows are excluded from interpretation. Standard errors on AUC and rates are not reported.
- **Thresholds.** Thresholds are pooled across conditions. They describe transferability, not operating points for any real use.
- **Not established by this work:** STRAP packet semantics; whether the respiratory-regularity feature tracks respiration in sleep; any effect on Deep/REM classification; any classification accuracy. The stager and retained nights were not used.
- **Unexplained:** the 65 bpm long-window out-of-band AUC of 0.91 for M1; and why whole-second flooring matches the synthetic baseline at 45 and 55 bpm but not at 65 bpm.

## 6. What this implies (no production change made)

- Under the production floor rule, respiratory-regularity features are unavailable at 40–50 bpm, and below about 55 bpm they are dominated by the run-length baseline. Any comparison of stage-conditioned features should report availability by heart rate and by stage.
- The informative-missingness result (section 1.2) means availability itself carries information about the signal. Imputing, dropping or comparing these features needs to account for that.
- The synthetic within-second timing inflates the M1 and M3 null levels at 45–55 bpm by about 0.2–0.5 units. Results computed on that timing model should not be compared with those from other timing models in absolute terms.
- Among these four estimators, M3 gave the best low-heart-rate discrimination but the least coverage. M4 gave the best-calibrated false-positive rate. M2 reduced the run-length, quantisation and missing-packet baseline shifts substantially, but not completely: a heart-rate-dependent residual remains. None of the four fixes the 40–50 bpm availability gap or out-of-band aliasing. Any shadow comparison should report all of these together.
