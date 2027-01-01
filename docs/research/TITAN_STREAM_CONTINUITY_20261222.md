# TITAN V2+ stream continuity and degraded motion inputs

Base `75bcb383` includes #688 and #689. The changes correct acquisition and evidence accounting. There is no validated increase in free-living workout accuracy. No model, rate, calibration, BLE command, archive schema, saved score or physiological algorithm changed.

## Scope and evidence

The existing [architecture report](STRAP_TITAN_ARCHITECTURE_AND_BENCHMARK_20261218.md) predates the shipped forests. The bundle builder, detector callers and merged tests establish what is now complete. The table refers to the authorized local evidence ledger by entry number. Private inputs stay outside Git.

| Evidence and status | Existing implementation and gap | Independent action and expected benefit | Validation and risk |
|---|---|---|---|
| #688, #689, complete | Gravity-aligned features, orientation modes, ExtraTrees, HMM, open-set gates, handlebar cycling, Stage E and cross-language vectors exist | Keep the same models and thresholds | Run existing tests and locked controls. No new claims about arbitrary mounts |
| E014, [IMU reader](IPA_SENSOR_REGISTRY_AND_IMU_READER_TABLES_20261214.md), partial | Raw R21 carries counts, index and subsecond. The continuous path dropped metadata and could use an old run or a short packet | Require a fresh suffix and complete seconds, preserve 32-bit wrap, check Q15 and index across the overlap, restart smoothing after a break, skipped observation, hard OOD or model change | Retained packets and fault tests below. Strict timing can reduce coverage. #678 concerns gym packet replay, #687 offline input parity |
| E010, E015, [spectral grid](R18_SPECTRAL_GRID_20261214.md), partial | R18 HR, gait, steps and spectral features already exist. Missing time could contribute to onset and pause grace | Split at a missing second, index jump or explicit reconnect. Keep observed rest eligible for pause grace. Require a consistent transition challenger | Test isolation, observed rest and alternating challengers. A dropped second can split a real workout. No firmware sport ID inferred |
| E016, [R22 counter provenance](FIRMWARE_R18_CHANNEL_AND_R22_MOTION_FEATURE_BOUNDARY_20261215.md), blocked | Tag-6 fallback exists. No paired R22 in the retained replay. A counter alone cannot establish cadence | Defer extra fusion. Compare aligned counters with measured cadence on labelled streams before use | Risk of multiplying a harmonic or mixing clocks. #575, #685 and #525 already cover related acquisition, diagnostics or alignment |
| E002–E006, [prediction response](IPA_583_GENERAL_SPORT_PREDICTION_RESPONSE_20261215.md), E020, blocked | IPA exercise metadata and prediction transport do not supply an independent on-device sport label. The Android audit could not verify the cited APK claim | Keep STRAP's own feature and rejection contracts. No vendor model or asset used | Require labelled held-out activities. Treating transport metadata as truth would contaminate evaluation |
| E014 and retained incomplete channels, missing on base | After 100 to 50 Hz reduction Python could reinterpret a short gyro prefix as a full trace. Swift gym slices could start past the end of a short axis | Choose the gyro route before reduction or set slicing, reject mismatched acceleration lengths and defer Python bundle loading until rep candidates exist | Compare against the accelerometer-only route. Dropping partial gyro may cost exercise specificity |
| Lifecycle replay, missing on base | Duplicate windows accrued duration, candidate shifts survived pauses and confidence arrays grew throughout a bout | Count new seconds once, clear pending transitions on pause and retain count and sum per sport | Test duplicate, overlap, reconnect and 24-hour streams. Floating-point reduction can change the last digits of a mean |

#676 already studies MHEALTH transition rejection and #679 walking versus stairs. No additional walking, cycling, rowing, incidental movement, partial-rep, speed, alternating-arm, isometric or range-of-motion thresholds were fitted. These remain partial. The reviewed sources do not establish a safer operating point.

## Batch results

1. **Stream isolation.** On the base, two 75-second active fragments with one missing second could confirm a 120-second workout. The candidate emits none. Alternating rowing and running challengers inside a walking fixture produced two sessions and dropped the middle interval. The candidate retains one continuous session. These are synthetic failure tests only.
2. **Gym channel integrity.** A static acceleration fixture with a half-length periodic gyro produced five reps and a periodic set in Python. The candidate returns zero and matches Swift's existing pre-decimation route. On 51 paired MM-Fit sets, removing the last half of the gyro produced 51 full-result disagreements with accelerometer-only counting before and zero after. This is an injected input fault, separate from labelled accuracy.
3. **Incremental lifecycle.** A one-second hole previously confirmed the next candidate prematurely. Two half-transitions separated by rest also split a session. Both tests now restart the respective evidence. The legacy max-gap initializer argument is retained for callers. Missing time always breaks evidence. Supply the first sample after an otherwise invisible reconnect via `reconnect_unix` or `reconnectUnix`, or mark the next incremental step `reconnected`. The archive has no new connection-event source. Seamless unmarked reconnects cannot be inferred.

### Retained replay

Read-only history contained 92 R21 seconds paired by integer epoch with R18. Of these, 84 had both complete axes groups, three had acceleration only and five had 99 samples per channel. Two adjacent pairs had a 327-tick phase change. A five-packet span with counts 100, 99, 99, 100, 100 produced 123 nominal 25 Hz values on base. The candidate withheld it because only two complete seconds remained. A timestamp match by itself does not prove subsecond synchronization.

The last 24 elapsed hours contained 72,210 R18 rows and 59 R21 seconds. Replay used available HR, RR, dynamic acceleration, gravity, steps, cadence and gait plus raw R21. No synthetic R22, R21 summaries or spectral values were added. Six baseline sessions became seven. In the last 86,400 records five boundaries were unchanged and one session spanning five time or index breaks became two shorter sessions. Across 172,800 records seven sessions became eight and one other duration changed by 25 seconds. No emitted session crossed a detected break in the latter replay. Real workout start and stop error, false workouts per hour, MG sport recall, MG rep errors and false gym sets are **blocked** without labelled MG workouts and labelled negative time. No matching `strap-mg-labelled-cardio-v1` manifest was found.

### Public paired controls

The following numerator/denominator pairs were identical on base and candidate. Precision and coverage use known classes only, following the builder. Rejection has a separate denominator. A dash means there were no eligible examples. These are window or set controls, not end-to-end workout scores.

| Dataset | Forced correct | Correct among accepted | Coverage | Unknown rejected |
|---|---:|---:|---:|---:|
| DSADS | 2045/2240 | 1640/1688 | 1688/2240 | 644/800 |
| MHEALTH | 268/288 | 160/160 | 160/288 | 99/104 |
| REALDISP subset | 83/100 | 31/42 | 42/100 | — |
| GeoTec TUG negative control | — | — | — | 246/300 |
| MM-Fit | 624/714 | 515/542 | 542/714 | — |
| RecoFit | 9/16 | 2/5 | 5/16 | — |
| uLift | 14/15 | — | 0/15 | — |

Forced recall by class omits classes with no support.

- DSADS — cycling 302/320, elliptical 147/160, rest 620/640, rowing 160/160, running 160/160, stairs 291/320, walking 365/480.
- MHEALTH — cycling 21/36, rest 107/108, running 72/72, stairs 35/36, walking 33/36.
- REALDISP — cycling 23/39, elliptical 32/33, rowing 28/28.
- MM-Fit — curls 75/82, row 61/61, jumping jack 18/18, lateral raise 44/44, lunge 108/108, push-up 70/76, shoulder press 75/75, sit-up 57/108, squat 46/72, triceps extension 70/70.
- RecoFit — chest press 1/2, lateral raise 5/8, shoulder press 3/6. uLift — shoulder press 10/10, squat 4/5.

**Protocol.** Used existing TITAN loaders and V2+ six-axis inference, with the accelerometer model on uLift. The deployed bundle includes development subjects, so the DSADS controls used the builder's four subject-pair folds, next pair for calibration, 20 segments per activity, seed 42. MHEALTH used subjects 8–10 and GeoTec the first 300 sorted 500-sample blocks. GeoTec is a TUG challenge set with some walking. Rejection there is a stress measure. The local REALDISP ZIP is truncated and a full retry timed out. Only complete CRC-checked ideal files for subjects 1, 2, 16 and 17 were used, with consecutive 20 ms right-lower-arm rows, labels 31–33, pair averaging and SI conversion.

For gym classification the existing 36-tree, depth-9, leaf-3, seed-42 validation configuration was fit on MM-Fit TRAIN and RecoFit train, with calibration only on RecoFit cal. Evaluated MM-Fit CAL people 7 and 8 (150-sample windows, stride 75) and RecoFit subject modulo 5 equal to zero (central 300 samples). These validation fits avoid evaluating deployed weights on their own training people. MM-Fit FINAL was untouched. uLift is external. No results were used for tuning.

| Stage E with supplied exercise hint, both versions | MAE | Exact | Within one |
|---|---:|---:|---:|
| MM-Fit CAL covered sets | 33/56 = 0.589 | 35/56 | 50/56 |
| RecoFit test | 20/16 = 1.250 | 11/16 | 14/16 |
| uLift | 6/15 = 0.400 | 9/15 | 15/15 |

**Continuous gym.** On the same MM-Fit CAL streams, used non-overlapping 300 s chunks, including a final chunk of at least 30 s, excluding chunks with invalid samples, uncovered labels or cut sets. Across 5,021.08 s and 47 labelled sets, both versions emitted 20 sets. Greedy one-to-one matching at interval IoU ≥0.5 matched 17, leaving 3 unmatched predictions and 30 misses. Mean absolute start and end errors on matches were 2.17 s and 3.13 s. The existing full-session gym analyzer on 223 whole GeoTec smartwatch files of at least 500 samples emitted 37 false sets in 37 files in both arms. These findings warrant future work. A periodicity flag alone is not a detected set.

## Sampling and performance

Run `python -m tools.research.titan_stage_e_rate_audit MMFIT_DIR` with NumPy. Identical groups of four native samples were used for all arms. Median MM-Fit native rate was 104.15 Hz. Results are nominal-rate sensitivity checks. The offline script excludes large gaps and misaligned pairs. It never fills a missing channel.

| Nominal input Hz | Rep MAE, both | Exact | Within one | Candidate CPU seconds, one Windows run | GeoTec rejected |
|---:|---:|---:|---:|---:|---:|
| 25 | 0.549 | 34/51 | 46/51 | 0.500 | 246/300 |
| 50 | 0.529 | 35/51 | 46/51 | 0.953 | 234/300 |
| 100 | 0.529 | 35/51 | 46/51 | 1.125 | 239/300 |

Stage E already reduces 100 Hz to 50 Hz. GeoTec used the fixed 25 Hz cardio model across rates, a distribution-shift probe only. Across 72 overlapping complete five-second MG windows the mean within-window X-axis acceleration standard deviation was 0.00642, 0.00723 and 0.00769 g respectively. Averaging loses variation. Neither this statistic nor the single extra exact MM-Fit count establishes a real workout gain. Keep higher rates offline.

On Windows Python 3.13, the standalone tracker on one continuous synthetic bout (30 s steps, median of five runs) took 44.5 → 4.2 ms over 24 h and 181.3 → 6.4 ms over 48 h. Separate tracemalloc peaks were 24,200 → 1,312 bytes and 48,096 → 1,200 bytes. Completed segments still scale with output. Whole-process peak working set on the retained 24 h replay was 132.8 → 132.2 MiB including inputs, detector CPU 1.03 → 1.06 s in a single run. Both replayed identically on repeat. These measurements do not establish a whole-app speedup.

Swift already decodes the embedded bundle once and Python caches it per process. The full detector still sorts and materializes history. A fresh detector starts clean. No durable checkpoint, background scheduling, live BLE timing, battery or device-memory claim is made. Validate those on hardware before rollout.

## Review and rollback

Run `python -m unittest discover -s tests -t .`, the activity research jobs and `python scripts/check_algorithm_freeze.py --base 75bcb383`. The local full suite ran 1,884 tests with seven skips and six expected failures. All 16 protected checks remained present. Native XCTest mirrors the continuity, overlap and channel contracts. Check the PR's iPhone, IPA, Watch and protocol matrix results separately. The shared provider edit only qualifies the continuous motion dictionary after the existing gym activity flag is computed. No stored data migration is required. Revert the respective commits for rollback.
