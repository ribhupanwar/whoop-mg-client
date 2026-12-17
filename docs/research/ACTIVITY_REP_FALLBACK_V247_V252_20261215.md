# Shoulder press and missing repetition estimates, V247–V252

15 December 2026 • Research only • Reference [V246 at 0d31cfd3](https://github.com/ribhupanwar/whoop-mg-client/blob/0d31cfd3a6f3148b33fb300b2281626b66c05e4d/docs/research/ACTIVITY_PAIRED_ABLATION_V244_V246_20261215.md)

**With V246 naming held fixed, the stricter fallback added one exact shoulder press count.** Joint results within one repetition increased from 5/16 to 6/16. The broader experiment reached 7/16. The extra seventh result depends on a missing-input condition unseen in calibration. Keep both in research.

## Data and comparison

The [pinned RecoFit conversion](https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data) contains 232,046 six-axis samples across 99 annotated sets. Both files passed the V246 Git blob checks. The same five exclusions leave 58 training sets from 27 people, 20 calibration sets from eight others and 16 development sets from another eight. The runner compares its cohort sizes, policies, accepted and correct name totals and baseline count metrics with the V246 JSON before writing a report.

These are reused, presegmented sets with three known exercises. The period check was developed after inspecting calibration failures. The separate period estimator and missing-input check were developed after observing limited coverage and stress failures. All results are exploratory. No reserved evaluation data, physical MG recording or production code was used.

## V247 • Missing inputs

Four of six shoulder press development sets lack one or more estimates from the original three channels. Of the selected indices, 5 was missing twice, 9 three times and 20 twice. These cases overlap. An unavailable estimate means the extractor lacked a qualified period for that channel. The raw six-axis inputs passed integrity checks.

| Among four affected sets | Counts returned | Exact | Within one |
| --- | ---: | ---: | ---: |
| Broader fallback with supplied exercise name | 2 | 0 | 2 |
| Broader fallback with V246 original invariant naming | 1 | 0 | 1 |
| Stricter fallback with V246 original invariant naming | 0 | 0 | 0 |

None of the six shoulder press calibration sets lacked a selected estimate. The stricter rule therefore withholds these cases. Its one gain came from a set with all three estimates present where V242 had disabled the entire exercise policy.

## V248–V250 • Independent estimates and calibration

- **Vote** compares periods and excursion counts across available channels. Both accelerometer and gyroscope must contribute. Magnitudes share evidence with their axes.
- **Projection** estimates lag using vector autocorrelation, removes slow drift, smooths over half a period to attenuate doubled frequency and counts crossings on each sensor's dominant direction. The two sensors must agree. Only two shoulder sets qualified after the spread check, below calibration support.
- **Period** gives the two sensor groups equal weight using their median period-derived repetition estimates. It can return a result when crossing evidence is absent.

Rounding is fitted by participant-balanced absolute error on training data. Calibration considers only sets where the original counter abstained. Each method needs at least three returned counts from two people with zero errors beyond one repetition. Before the spread check, both vote and projection missed two shoulder sets. Checking the full set of available period estimates for a spread of at most two excluded both conflicts. Vote and period each passed on four sets from three people. Neither chest press nor lateral raise qualified for a fallback.

## V251 • Joint evaluation with fixed names

A wrong exercise receives no joint credit. Every existing count is preserved. The broader combination uses qualified projection or voting, rejects conflicts between them and tries the period estimate last. The stricter rule additionally requires calibration support for the actual method and whether an original estimate was missing. It also rechecks calibration with the unavailable channels removed as described below.

| Development comparison | Correct names / accepted | V246 within one | Broader within one | Stricter within one | Stricter exact |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original invariant naming | 10/10 | 5/16 | 7/16 | 6/16 | 4/16 |
| Participant-balanced invariant naming | 11/12 | 6/16 | 8/16 | 7/16 | 4/16 |
| Supplied exercise name | Supplied | 7/16 | 11/16 | 8/16 | 5/16 |

Before fallback the original invariant arm had three exact joint results. The two broader additions were one exact and one off by one. Across 27 leave-one-training-person-out folds with fixed separate calibration, the original invariant arm had 19/58 joint hits within one from 21 outputs. The broader combination had 28/58 from 31 outputs, including one count attached to a wrong name. Requiring the two rankers to agree on new names removed that wrong-name count. The stricter count rule alone had 26/58 from 28 outputs, preserving two prior errors and adding seven hits within one. These folds reuse training participants for research and do not constitute a fresh independent test.

## V252 • Removing one channel's estimates

Each of eight scenarios removes all three V242 outputs for one descriptor. The original samples and naming inputs remain intact. Treat scenarios as repeated stress tests of the same sets.

Removing the gyro Y or gyro Z estimates hid conflicting evidence on two different shoulder calibration sets. Checking only the method and selected inputs allowed five counts in each scenario with one miss each. The additional check applies the same missing pattern to calibration data and requires the particular method to retain the original minimum support and accuracy. It can veto outputs but cannot create support by duplicating samples.

The stricter rule withheld all five counts in each of those two scenarios. This avoids both observed errors at a real coverage cost. On development data, removing acceleration Z caused one broader fallback count to miss by two. The stricter rule withheld that count. Its development outputs across the eight scenarios ranged from zero to six. No new miss appeared in the eight training-fold stress comparisons. These checks do not simulate missing BLE packets.

**Remaining gap.** Collect independent shoulder press examples with naturally missing selected estimates and varied cadence before evaluating the broader fallback for release. Broader and stricter comparisons remain disabled in production. Detection of set boundaries, rest rejection and physical band accuracy remain unevaluated here.

## Reproduction

```sh
node --test tests/activity_rep_fallback_v252.test.cjs
node tools/research_activity_paired_ablation_v246.cjs recofit "$RECOFIT_ROOT" > paired-recofit-v246.json
node tools/research_activity_rep_fallback_v252.cjs "$RECOFIT_ROOT" paired-recofit-v246.json > rep-fallback-v252.json
```

The activity-development-replay workflow performs these steps using the same inputs. Its JSON distinguishes the broader combined result, the route-specific supported result and the stricter maskChecked result. It publishes aggregate metrics only for this comparison.
