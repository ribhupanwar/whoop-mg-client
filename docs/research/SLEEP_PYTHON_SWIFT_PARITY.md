# Sleep classification: Python–Swift behavioral parity matrix

## Authority and reproducible comparison

Production authority is `ios/Strap/Analysis/SleepStager.swift`. The audited reference is commit `c9ebda6626ad8a70894ae9a84acac088692b3539`; this work resumes branch `fix/sleep-classification-correctness` at `5ef3e32d442843d3a469af88110c03565fad90c8`. `whoop/sleep_stage.py` is an older reference, not a substitute for the iOS classifier.

`tools/research/sleep_classification_audit/parity.py` generates identical raw records for the source-exact native Swift probe and for Python. It compares per-epoch features, local emissions and winners, Viterbi sequence labels, final labels, boundaries, coverage and stage durations. Missing values are compared as missing, rather than converted to zero. Numeric comparison uses absolute tolerance `1e-8` and relative tolerance `1e-6`; categorical labels and segment bounds require exact equality. These tolerances accommodate arithmetic-order differences, not threshold changes.

Run:

```bash
python tools/research/sleep_classification_audit/parity.py --write-input /tmp/strap-parity-input.json
python tools/test_sleep_classification.py --probe /tmp/strap-parity-input.json --output /tmp/strap-parity-native.json
python tools/research/sleep_classification_audit/parity.py --swift-output /tmp/strap-parity-native.json
```

The raw comparison is `tools/research/sleep_classification_audit/results/native_parity.json`. If that file has not been produced by an actual successful native execution, parity remains unverified. The comparator does not fail merely because a known difference is discovered: it reports the differing values and the first epoch for every field. A separately required regression gate protects native V1 equivalence.

### Fixture coverage

The 21 generated cases include constant HR/gravity, a clipped first and last epoch, absent HR, absent motion, HR at/below/above the Swift validity bounds, off-wrist records, variable HR, gaps around onset and mid-session, sparse HR, partial gravity, an isolated gravity spike, dynamic acceleration, one/multiple RR values per packet, empty/invalid RR, timestamp discontinuities and duplicate packets. Every fixture is synthetic and has no PSG labels. The fixtures are generated, not copied from private captures.

## Actual direct-execution result

The source-exact Swift probe executed all **21** generated cases successfully under Swift 6.2.1 on Linux. The native output was then compared with Python 3.12.16. **17/21 cases have identical stage segments.** The four differing output cases are 34 BPM, 221 BPM, off-wrist input (older Python accepts these) and dynamic-acceleration-only movement (Python lacks the Swift +6 Wake term). This is not full parity.

Of the cases with common classified epochs, **12** match every compared field under the stated tolerance. Native and Python output can agree on labels while intermediate features disagree: multiple-RR packets and RR packet gaps differ in respiratory features/emissions; duplicate packets differ in HR, short-window variability and flatness. These mismatches are retained in the raw report, not silently omitted. Zero-trace cases are not counted as per-feature matches.

Native V1 equivalence before/after the branch change is a different comparison, run by the native harness against the pinned reference source. Its results must not be conflated with Python/Swift parity.

## Matrix

Classification is one of **intentional**, **obsolete reference behavior**, **confirmed defect**, or **unresolved**. Matching source equations alone is not an execution result. Source facts below refer to the exact reference Swift revision; new shadow safeguards are documented in the source audit.

| Component | Production Swift behavior | Python reference behavior after this change | Difference classification | Verification scope |
|---|---|---|---|---|
| Input interval | Uses inclusive period end + 1; only in-window samples | Same half-open range; outside padding no longer affects moments | Confirmed reference defect corrected | Boundary regression and native probe |
| Grid | Absolute 30 s grid, both ends clipped | Same; first partial epoch no longer omitted | Confirmed reference defect corrected | Exact starts/ends and duration regression |
| Short session | Can retain a sufficiently covered clipped epoch | Historical API still refuses windows shorter than 30 s | Obsolete reference behavior | Source comparison; not hidden |
| Night HR coverage | Unique valid worn seconds / duration | Unique HR-positive seconds / duration | Coverage denominator defect corrected; validity differs | Sparse-HR regression, floor/off-wrist probe |
| Per-epoch coverage | At least 50% of actual clipped duration | Same threshold using Python's accepted HR | Confirmed reference defect corrected | 14/30 seconds unclassified; partial bounds |
| Low overall coverage | Retain at least 120 valid epochs with low-coverage reason | Same | Confirmed reference defect corrected | Measured hour in four-hour window |
| HR acceptance | Worn and 35–220 BPM | Positive HR, legacy reference | Obsolete reference behavior | Below/at/above floor and off-wrist fixtures |
| Duplicate records | Deterministic whole-packet selection | Averages HR/gravity, concatenates RR | Obsolete reference behavior | Duplicate fixture; not hardware truth |
| HR variability | Population SD of [epochStart−150, epochEnd+150), clipped to session | Same bounds and population SD | Intentional shared formulation | Native `hrVar` numeric comparison |
| HR flatness | Population SD of [epochStart−330, epochEnd+360), 12 minutes for full epoch | Same; documentation corrected to 12 minutes | Confirmed documentation defect corrected | Source boundaries and probe |
| Sparse surrounding HR | A moment may exist with only two valid seconds | Same mathematical minimum | Unresolved physiological adequacy | Not a confirmed staging error |
| Local HR | ±2700 s by epoch start, lower inclusive/upper exclusive, rolling median; RMS around median with SD floor 1 | Same, within each valid run | Shared equation; gap handling defect corrected | Native localHRZ plus deterministic plateau experiments |
| Feature population | Global valid epochs for zVar/zMove/zResp and flatness rank | Same global valid population, separate local-HR run windows | Confirmed reference temporal defect corrected | Gap fixture |
| Gravity jerk | Only adjacent measured seconds within a valid epoch; finite norm | Same adjacency and finite-norm check | Confirmed reference defect corrected | Missing-gravity pair regression |
| Motion availability | Requires ≥80% expected gravity pairs; missing remains nil | Same | Confirmed reference missing-data defect corrected | Partial/missing-motion fixtures |
| Dynamic acceleration | Separate observed motion channel, threshold 0.12 g; fraction ≥0.25 adds Wake +6 | Not implemented | Obsolete reference behavior | Dynamic-only fixture deliberately exposes mismatch |
| Jerk scale | Median all within-epoch jerks; nonpositive/absent → 1e−6 | Same | Intentional shared formulation; hardware hypothesis remains | Deterministic quantization/spike experiments |
| Quiet-motion gate | Requires positive evidence from gravity or dynamic motion, checks neither moving | Python only has gravity evidence; missing gravity is no longer treated as measured quiet | Corrected reference defect with remaining obsolete channel difference | Missing-motion and dynamic fixtures |
| RR range | Stager 300–2000 ms; decoder broader 200–3000 ms | 300–2000 ms in reference stager | Shared stager threshold | Invalid-RR fixture; no clinical floor recommendation |
| Beat timestamp | `second + index / packetRRCount`, preserving supplied order; packet anchor not established | All packet values stamped at integer second; RSA sorts by time and value | Obsolete reference behavior | Multiple-RR fixture; temporal hypotheses remain unverified |
| RSA continuity | Splits nonincreasing timestamps/floor-second gaps, tries longest usable run then shorter runs | Legacy reference interpolates across whole sorted list | Obsolete reference behavior | Packet-gap/multiple-RR fixture; no claimed native equality |
| RSA statistic | 4 Hz linear resampling; mean removal; Goertzel bins 0.15–0.40 Hz; max/sum band power | Same core statistic, but input run/time differs | Shared calculation with obsolete input construction | One-RR/no-gap numerical comparison and deterministic spectrum tests |
| RMSSD qualification | V2 only: local-median artifact screening, minimum adjacent pairs, optional NN coverage/quiescence | No V2 RMSSD feature | Intentional scope difference | No Python/V2 parity claim |
| RR quality vs beat coverage | Distinct quantities; raw coverage can exceed 1 before clipping | Not implemented | Intentional scope difference | Native tests/probe diagnostics, not Python equations |
| Base priors | Log .15/.22/.50/.10 for Deep/REM/Light/Wake | Same | Intentional shared potential model | Stationary distribution and output sensitivity experiments |
| Cycle/latency guards | Deep clock bonus; REM clock bonus; two-pass onset then Deep/REM latency penalties | Same equations and session run control | Corrected temporal/reference difference; design concern remains | Native score, onset and final-label comparisons |
| HMM across gaps | Restart at every unclassified gap | Same; old reference concatenated runs | Confirmed reference defect corrected | Spy decoder regression verifies run lengths 8 and 11, never 19 |
| Gapped onset | Only first valid run can supply explicit Wake→sustained non-Wake anchor | Same; otherwise latency unanchored | Confirmed reference defect corrected | Gap tests and probe |
| Initial state | First emission directly initializes Viterbi; no separate stationary start prior | Same | Intentional shared formulation | Source and path comparisons |
| Transition matrix | Fixed 4×4 stochastic matrix; `log(max(p,1e−9))` makes nominal zeros tiny finite potentials | Same V1 recurrence | Intentional shared formulation | Matrix row/stationary check; no production matrix change |
| Equal-score ties | Strict `>`; Deep, REM, Light, Wake order | Same | Intentional shared formulation | Native regression fixture required; not inferred from random paths |
| Pre-onset override | Earlier valid epochs forced Wake after sequence decoding | Same | Intentional shared control flow | Local / sequence / final fields compared separately |
| Firmware-state override | Sustained state-3 run plus measured activity can force Wake; quiet tail is not automatically forced | Not implemented | Obsolete reference behavior | Native-specific regression; no reference final-label equivalence claim |
| Aggregation | Coalesces only same-stage exactly adjacent labelled epochs | Same; missing duration never credited to a neighbor | Confirmed reference defect corrected | Middle/boundary gaps and exact segment duration checks |
| V2/personalization | Opt-in, quality gates and prior-night baselines | Not implemented | Intentional scope difference | Native tests; no full Python parity claim |

## Confirmed reference defects: before/after

Source locations below refer to the original branch head `5ef3e32d442843d3a469af88110c03565fad90c8` and the corrected file in this branch. They are Python-only defects; the audited Swift already implements the corrected temporal behavior.

| Finding | Original expression and location | Corrected location | Expected / observed before fix | Reproduction and evidence class |
|---|---|---|---|---|
| Gap duration credited to neighbors | `whoop/sleep_stage.py:275–277` skips empty epochs; `553–561` uses next feature start as previous end and coalesces without adjacency | `whoop/sleep_stage.py:603–614` | Missing two minutes should remain unknown; reported 10 instead of 8 stage minutes | `test_missing_middle_is_not_credited_to_either_stage`; **Confirmed mathematical defect** in reference duration accounting |
| First partial epoch lost | `whoop/sleep_stage.py:231` rounds start upward | `whoop/sleep_stage.py:232,265–274,339` | Covered `[start,next-grid)` should be extracted; it was omitted and later credited without measurement | `test_boundary_epochs_are_clipped_and_use_actual_duration`; **Reproducible synthetic failure** |
| Sparse HR passes coverage | `whoop/sleep_stage.py:300` accepts any HR; `529–543` counts HR-bearing epochs | `whoop/sleep_stage.py:274,585–597` | One second per 30 s is 3.333% coverage; previously reported 100% | `test_one_hr_per_epoch_is_not_full_coverage`; **Reproducible synthetic failure** |
| HMM crosses missing epoch | Dropped epochs feed `_stage_epochs(feats)` as one sequence at `549` | `whoop/sleep_stage.py:509–538,599` | Separate measured runs should reset decoder and onset counting; decoder saw 19 joined epochs instead of runs of 8 and 11 | `test_hmm_runs_do_not_cross_an_unclassified_epoch`; **Reproducible synthetic failure** |
| Gravity gap treated as observed jump | `whoop/sleep_stage.py:272–283` compacts gravity before differencing | `whoop/sleep_stage.py:276–284,332–347` | Seconds 0 and 29 alone do not provide adjacent motion evidence; previously produced jerk 1.0 and apparent motion | `test_gravity_discontinuity_is_not_a_measured_jerk`; **Reproducible synthetic failure** |


The new regression file is `tests/test_sleep_classification_correctness.py`. Its original nine tests ran against the pre-change Python source: **eight failed and one passed**. After the fixes all nine passed. The raw before and after unittest outputs are retained under `tools/research/sleep_classification_audit/results/`.

The most direct counterexample is a ten-minute session with no records from minute four to minute six. Before the fix, stage minutes summed to **10.0**, because the earlier segment was extended to the next feature start. After the fix they sum to **8.0**, and the two-minute interval is absent from all stage segments. This is a confirmed defect in the Python reference; Swift at `c9ebda6` already handled it correctly.

One measurement per 30-second epoch previously reported full night coverage and labelled ten minutes. The corrected reference reports coverage **1/30**, zero valid epochs and zero stage minutes. A single 14/30-second epoch within an otherwise covered night remains unclassified. Constant gravity sampled only at seconds 0 and 29 previously created a one-g jump across missing time; it now has no measured consecutive pair and missing motion evidence.

The longstanding nonaligned four-hour fixture contains **481 clipped grid epochs**, not 480. Any previous assertion of 480 reflects omission of the first partial epoch. Correcting that assertion must retain exact duration conservation and all HRV/RHR checks; no protected algorithm or tolerance should be weakened.

## Limits

Native equality on a fixture subset does not establish physiological accuracy, equivalence on all inputs, or hardware packet semantics. The full Python reference still differs in accepted HR/wear, duplicates, dynamic acceleration, RR construction/continuity and firmware overrides. Those differences are reported explicitly rather than silently describing Python results as production Swift behavior. No experiment here establishes PSG accuracy or justifies promoting a shadow feature.
