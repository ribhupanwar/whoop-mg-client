# Sleep classification: reproducible mathematical experiments

## Evidence boundary

The executable experiment driver is `tools/research/sleep_classification_audit/run_audit.py`. It imports the actual Python reference scoring functions, runs explicit controlled inputs and writes numeric JSON files. This is supplementary mathematical evidence. It is **not** execution of Swift, captured WHOOP data, PSG scoring, training or threshold tuning. Native Swift comparisons are separately recorded in `SLEEP_PYTHON_SWIFT_PARITY.md` and the source-exact harness outputs.

Every reported result below comes from a supplied output file. `Reproducible synthetic failure` means failure of a specified numerical/behavioral expectation under the stated generated input, not a proven physiological staging error. Mathematical model concerns retain that distinction. There are no private recordings in this work and no estimate of real affected-night prevalence.

Run all experiments with:

```bash
python tools/research/sleep_classification_audit/run_audit.py
```

The stationary-distribution calculation needs NumPy; other experiments use Python's standard library. Reproduction used Python 3.12.16 and NumPy 2.3.5. Every stochastic generator has an explicit seed. `--only quiet|hr|priors|motion|rr` reruns a single experiment family.

## 1. Quiet Awake: local, sequence and final decisions

**Confirmed source fact:** V1 clips positive cardiac Wake evidence in positively measured quiescence. That gives a local disadvantage relative to constant Light evidence for many quiet inputs. Viterbi nevertheless compares complete paths. A local comparison cannot establish that Wake is impossible.

For a terminal quiet epoch, even a Wake/Light local log-score disadvantage of `log(5)=1.60944` can be overcome by staying Wake: `log(0.90/0.10)=2.19722`. The outcome also depends on following observations and the earlier path scores. The all-night offline decoder may revise the first quiet epoch when more quiet epochs are appended.

`quiet_awake.json.gz` contains 49 feature-level sequences, two full quiet/missing-motion scenarios and a 75-case transition sensitivity search. The sequence families cover quiet before onset, strong Wake then quiet, subsequent sleep-like inputs, a quiet interval between strong Wake inputs, isolated high-HR quiescence between sleep-like epochs and a bathroom-like movement interval followed by motionless elevated HR. Inputs named “sleep” or “quiet Awake” describe the experiment's intent, not independent labels.

A counterexample produced by the scoring equations uses 30 baseline quiet epochs, 10 strong-Wake feature epochs and a terminal motionless elevated-HR epoch. In that terminal epoch:

- Light local emission is −0.693147; Wake local emission is approximately −2.870547.
- The local winner is **Light**.
- The decoded sequence winner is **Wake**.
- After the reference's pre-onset override, the final label remains **Wake**.

This is a feature-level counterexample to the previous categorical impossibility claim. It does not establish the physical frequency of such inputs. On appending further quiet epochs, the offline solution changes:

| Terminal quiet period | Local quiet winner | Viterbi and final quiet labels | First Light epoch (zero-based) |
|---|---|---|---|
| 1 epoch | Light | Wake | None in this sequence |
| 2 epochs | Light | Light, Light | 40, the first quiet epoch |
| 3 epochs | Light | All Light | 40 |
| 5 epochs | Light | All Light | 40 |
| 10 epochs | Light | All Light | 40 |

The simple emission-controlled search varies Wake self-transition over 0.75, 0.85, 0.90, 0.95 and 0.99 and changes the suffix between terminal, strong Wake and sleep-like evidence. It is a sensitivity analysis; the production matrix is unchanged. The per-epoch JSON records emissions before/after guards, local labels, provisional labels, decoded labels and final reference labels. The reference does not implement Swift's firmware state-3 override; those published-label tests belong to the native harness.

Other constructed sequences show elevated HR during motionlessness being assigned REM, or local REM evidence being smoothed to Light after a movement interval. These are **unverified research hypotheses about physiology**, not accuracy measurements.

Correct conclusion: **V1 has weak independent evidence for sustained motionless Wake; short Wake persistence may still occur through HMM transitions.**

## 2. Priors and transition matrix

**Confirmed source fact:** the implementation combines additive stage potentials with transition log-probabilities. In the stage order Deep, REM, Light, Wake, the non-latency core is

\[
\begin{aligned}
E_D&=\log(.15)-1.1z_V-.5z_M-5\max(0,F-.25)+1.2\max(0,1-c/.55)+.6z_R,\\
E_R&=\log(.22)+.6z_V-.6z_M+.4z_H+.60c-.6z_R,\\
E_L&=\log(.50),\\
E_W&=\log(.10)+z_M+C_W+2I_{J>55j_0}+6I_{A\ge .25},
\end{aligned}
\]

where respiratory contributions are omitted if absent; `C_W=.8z_V+.4z_H` is clipped to `min(0,C_W)` for measured V1 quiescence. The dynamic-acceleration term is present in Swift and absent in the legacy Python reference. Flatness `F` is upper-bound percentile in V1. Deep and REM receive latency subtractions in a second decode; final overrides are separate control flow.

\[
V_0(s)=E_0(s),\qquad V_t(s)=E_t(s)+\max_j\{V_{t-1}(j)+\log(\max(P_{js},10^{-9}))\}.
\]

Nominal zero transitions are therefore tiny finite potentials, not absolute forbidden transitions. There is no explicit general stage minimum duration; the ten-epoch threshold is an onset heuristic. The two-pass onset depends on provisional model outputs, so this is more complicated than a homogeneous generative HMM with independently known observation likelihoods.

The exact row-stochastic matrix has stationary distribution:

| Stage | Stationary transition distribution | Raw emission prior | Normalized emission prior |
|---|---:|---:|---:|
| Deep | 0.1876759462 | 0.15 | 0.1546391753 |
| REM | 0.2207069127 | 0.22 | 0.2268041237 |
| Light | 0.4195182984 | 0.50 | 0.5154639175 |
| Wake | 0.1720988427 | 0.10 | 0.1030927835 |

The raw priors sum to 0.97. Their common normalization adds the same constant at every state/epoch and does not change a fixed-length Viterbi path. A mismatch between these priors and the stationary transition distribution is **not by itself a mathematical defect**: the handbuilt emissions have never been shown to be calibrated conditional likelihoods. A coherent interpretation is an unnormalized conditional distribution over state sequences, using exponentiated scores as node potentials and transitions as edge potentials. It is not automatically a calibrated posterior or an identifiable physiological generative model.

`transition_priors.json` contains the matrix, row sums, stationary residual, all inputs and outputs. Removing the emission potentials changes a constructed 120-minute quiet case from Light 120 minutes to Light 0.5, REM 65.0 and Wake 54.5 minutes. A constructed alternating-HR case changes from Light 100/REM 20 to Light 80/REM 40 minutes. Replacing the emission prior with log stationary mass changes the alternating-HR case to Light 90/REM 30 minutes. None of those outputs is an improvement metric because no independent labels exist.

Empirical recalibration has not been performed: it would require training participants and strictly separate held-out PSG participants. The stationary substitution is only a transparent analytic sensitivity intervention. Classification: **model-design concern / unverified research hypothesis**, with verified numerical consequences. No production matrix or prior changed.

## 3. Local HR plateau absorption

**Confirmed source fact:** local HR uses the median of epochs whose starts lie in `[t−2700,t+2700)`. Scale is RMS deviation from that median, floored at 1 BPM. This is not a fixed personal resting-HR reference. A long plateau can become its own reference.

The full factorial experiment contains **648** cases: baseline HR 40, 55 and 80 BPM; variability amplitudes 0, 0.5 and 3 BPM; increments +4, +8 and +12 BPM; plateaus 5, 10, 15, 20, 30, 45, 60 and 90 minutes; no gap, a centered 30-second gap or a centered 20-minute gap. The synthetic measured-second signal is explicit in the output file. HR moments are extracted, gravity is constant and RR absent. Valid runs restart at gaps; global feature-population normalization remains session-level.

For a +8 BPM plateau on a constant 55 BPM baseline, without missing data:

| Plateau minutes | Mean local HR z | Center local HR z | Fraction of plateau epochs at zero z |
|---|---:|---:|---:|
| 5 | 4.242641 | 4.242641 | 0% |
| 10 | 3.000000 | 3.000000 | 0% |
| 15 | 2.449490 | 2.449490 | 0% |
| 20 | 2.121320 | 2.121320 | 0% |
| 30 | 1.732051 | 1.732051 | 0% |
| 45 | 1.000000 | 1.000000 | 0% |
| 60 | 0.008333 | 0.000000 | 99.1667% |
| 90 | 0.005556 | 0.000000 | 99.4444% |

At the exact 45-minute tie, the median of an even-sized local window averages the two middle values, so the result differs from the majority-plateau case. The +4/+8/+12 amplitude does not map linearly to z when the scale grows with the plateau. Missing windows can remove the external baseline entirely; the effect is explicitly reported rather than interpolated across gaps.

Each row includes matched baseline-to-plateau changes in Wake, REM and Deep emission scores, local-z extrema/mean/center values, final reference stage-duration changes and number of changed labels. In the constant-baseline 60-minute +8 case, mean emission changes are approximately **Deep +0.204885, REM +0.126332, Wake −0.150332, Light 0**. Those combined changes also include variability/flatness population effects and Wake clipping; they must not be attributed entirely to the HR term.

The observed absorption is a normalization property. It does not tell whether elevated HR was Wake, REM, illness, alcohol, exercise recovery or something else. Therefore it does not establish a staging error and does not justify changing production normalization.

## 4. Motion, zero-median jerk and quantization

`motion_quantization.json` covers nine numerical resolutions from unquantized to 0.05 g, four motion amplitudes, four missing-data patterns and a seven-second final epoch. The input is a deterministic slow sinusoidal x-axis gravity component; it is not a reconstruction of WHOOP quantization or wrist mechanics.

For amplitude 0.0005 g, no missing motion:

| Numerical resolution | Jerk scale | Mean moving fraction | Quiescent epochs / 21 | Final reference Wake epochs |
|---|---:|---:|---:|---:|
| Unquantized | 0.0000230821 | 0 | 21 | 0 |
| 0.0001 g | 0.000001 fallback | 0.198686 | 1 | 20 |
| 0.001 g | 0.000001 fallback | 0 | 21 | 0 |
| 0.002 g | 0.000001 fallback | 0 | 21 | 0 |

This is nonmonotonic: coarse quantization can remove motion completely, while an intermediate quantization can make sparse steps large relative to the zero-median fallback. It is wrong to say constant gravity can never pass quiescence: all-zero measured jerk does pass it. Missing motion remains unknown after the reference fix.

Isolated spikes are tested through the full reference decoder and pre-onset overrides. A 0.00001 g isolated spike remains Light in the fixture; spikes ≥0.0001 g cause one Wake epoch in that fixture. This is a conditional synthetic result, not proof that every jerk forces Wake or that those amplitudes match physical device noise. No hardware-specific floor is proposed.

Evidence classification: **hardware-dependent hypothesis**, with reproducible synthetic sensitivity. Required next evidence is raw gravity capture precision, sample adjacency, actual quantization/histogram and annotated motion/quiet segments from the specific device firmware.

## 5. Low-HR adjacent-pair retention

`rr_rsa.json.gz` tests every integer HR from **35 through 220 BPM**, both exact constant RR and 1% seeded beat noise. The packet model assumes each second contains the intervals of true beats physically occurring in that second, in order, with all seconds measured. This model is explicitly **unverified for STRAP/WHOOP packet semantics**.

For the 1% noise model over 600 seconds:

| HR BPM | Potential in-range adjacent pairs | Retained by floor-second rule | Lost fraction |
|---|---:|---:|---:|
| 35 | 348 | 99 | 71.5517% |
| 40 | 399 | 200 | 49.8747% |
| 45 | 448 | 298 | 33.4821% |
| 50 | 498 | 398 | 20.0803% |
| 55 | 548 | 498 | 9.1241% |
| 60 | 598 | 598 | 0% |
| 65 | 648 | 648 | 0% |

The direction of the earlier 49/33/19/8% report is reproduced, but the exact magnitudes are not: this deterministic model gives roughly **49.9/33.5/20.1/9.1%** at 40/45/50/55 BPM. No parameters were adjusted to reproduce the earlier percentages. The zero-noise case tends to the expected asymptotic fractions 50%, 33⅓%, 20% and 9.09%, subject to window edges.

The reported pair metric is distinct from beat coverage: at 40 BPM essentially all expected beats are present even though half the possible pairs fail the timing-floor rule. These results are before the local-median artifact filter and cannot establish hardware-induced RMSSD bias. At HR above 200, the 300 ms staging RR lower bound removes many/all generated RR values; that is separate from HR acceptance and is not called a floor-second effect.

Measured empty seconds alone do not prove continuity: transport loss, firmware aggregation or rejected intervals can produce similar observed records. The experiment does not authorize bridging them. The conservative shadow option and boundary tests are assessed in the native source audit.

## 6. Respiratory regularity

There are **225** deterministic cases spanning HR 40/50/60/90/120, lengths 20/30/60/120/210 seconds, modulation fractions 0/0.02/0.08, and complete data/periodic packet gaps/one timestamp reversal. The known synthetic modulation is 0.25 Hz; all cases have 0.5% seeded beat noise. “No modulation” means no respiratory sinusoid, not a perfectly constant beat series.

The standalone replica applies Swift's finite/chronological run splitting, floor-second rule, longest-first usable-run fallback and existing Goertzel concentration function. A privileged true-time comparison uses generated physical beat times, not a realizable device feature. Neither it nor Lomb–Scargle is presented as an improved classifier.

At 60 BPM with **no respiratory modulation**, the packet-time concentration is approximately **0.6764 at 20 s**, **0.2633 at 60 s** and **0.1237 at 210 s** in this seed. The number of admissible DFT bins increases with span; max/sum concentration therefore changes in scale with run duration. At 40 BPM, the floor-second split prevents any qualifying 12-beat run in these cases, so the feature is missing. A known modulation can coexist with missing feature output; nonzero concentration can exist with no modulation.

These observations demonstrate dependence on timing, span, spectrum and missing-data selection. They do not establish a real respiratory rate, REM label or accuracy change. Identifiability requires enough real, trustworthy beat timing over a suitable span and accounting for sampling/aliasing; a large concentration value alone does not supply that evidence. Native probe confirms where the older Python reference diverges from Swift on packet gaps and multiple RR values.

## 7. HR validity floor and hardware evidence

The native fixture collection includes 34 BPM, 35 BPM and 221 BPM, missing HR and off-wrist inputs. Exact raw sample count, accepted coverage, valid epochs and stage segments are in the native outputs. A 900-record constant 34 BPM synthetic input is refused by Swift, while 35 BPM is accepted. The older reference accepts positive HR and therefore disagrees; the parity report records the difference explicitly.

**No real captures were supplied or available in this work.** Consequently there is no measured number of affected device nights, no estimate of valid-second loss in athletes and no empirical rationale to alter the 35 BPM limit. Athlete physiology and low-HR examples are validation scenarios, not a hardware impact claim.

## 8. Reproduction outputs and limits

| Output | Contents |
|---|---|
| `quiet_awake.json.gz` | Feature inputs, all emissions/decisions, counterexample search and transition sensitivity |
| `hr_plateaus.json.gz` | 648 cases with local HR z, matched emission deltas and reference duration changes |
| `transition_priors.json` | Matrix, stationary distribution/residual and retained/removed/stationary-potential sequence outputs |
| `motion_quantization.json` | Resolution/amplitude/missing combinations, partial-epoch counts and full decoded isolated-spike cases |
| `rr_rsa.json.gz` | 372 HR/pair-loss cases and 225 RSA cases with exact timing assumptions |
| `native_parity.json` | Direct executed Python/native Swift per-feature and per-output comparisons |
| `python_regressions_before.txt`, `python_regressions_after.txt` | Actual failing/passing reference regression runs |

No experiment tunes weights against synthetic labels. No candidate is promoted to production. Source facts establish implemented rules; synthetic experiments establish conditional numerical behavior; real hardware and independent PSG validation remain separate, unfilled evidence requirements.
