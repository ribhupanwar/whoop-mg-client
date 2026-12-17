# MM-Fit right-wrist replay after V140

15 December 2026 • Offline development study

The V140 split now runs on original [MM-Fit](https://mmfit.github.io/) watch streams. The experiment uses no native MG or WHOOP labels. The five reserved sessions remain sealed. There is no model export or app integration.

## Source and data checks

David Strömbäck, Sangxia Huang and Valentin Radu, [MM-Fit, IMWUT 2020](https://doi.org/10.1145/3432701). The [authors' notebook](https://github.com/KDMStromback/mm-fit/blob/e4b6b7e1fff68e3d93130ed087d23593c9016c94/EDA.ipynb) maps ordinary test sessions 09, 10 and 11 to people 1, 0 and 1, who also appear in their training split. The development replay keeps every visit of a person together.

| Role | People | Sessions | Labelled sets |
| --- | --- | ---: | ---: |
| Fit | 0, 1, 5, 6 | 14 | 421 |
| Calibration | 7, 8 | 2 | 56 |
| Reserved | 2, 3, 4, 9 | 5 | Unread |

The official 1,742,309,258-byte ZIP supports byte ranges. The intake tool verifies the ZIP directory SHA-256, source ETag, exact response range, member CRC on retrieval and local SHA-256 pins on every replay. The pins were computed from the first retrieval and checked against a second retrieval. No publisher hashes were supplied. An additional local cache later failed its hash check and was excluded. The complete replay used a reverified copy. No full-archive hash is claimed.

- 58 selected files total 311,599,753 bytes uncompressed. The 16 sessions span 622.31 minutes including gaps. They contain 3,887,854 accelerometer rows, 3,887,842 gyroscope rows, 477 sets and 4,761 annotated repetitions across ten exercises. Bench press remains outside this dataset.
- Ten sessions contain 23,047 right-watch HR rows. Sessions 03, 10, 11, 14, 18 and 19 lack that channel. Both calibration sessions are in this group. HR is audited only. No imputation, cross-wrist substitution or HR accuracy claim.
- Millisecond timestamps have ties and unequal row counts. Average each sensor independently into common 100 ms bins. Require four observations per sensor and invalidate bins touched by an interval longer than 100 ms. This excluded 100 bins, including a 7.94 s gyro gap in session 08. No interpolation. Both feature sets use identical valid windows.
- Map inclusive camera-frame labels to the accelerometer clock. Keep partial sets in the denominator. Only complete annotated intervals with continuous sensor coverage qualify for counting. In training, 419/421 qualify. All 56 calibration intervals qualify.

## What the comparison measures

The models receive sensor features only. They never see the person's identity, session order, absolute time, activity schedule, HR or repetition target. Features come from five-second windows with half-second spacing. The accelerometer model uses the three axes and their norm. The six-axis model adds gyroscope axes and their norm.

The baseline fits extremely randomized trees on 54,808 windows entirely inside or outside a set, with class and participant weighting. After inspecting early boundary errors, the second experiment labels 63,026 windows by their centre. It resamples each available person and class, averages six forests, smooths votes within contiguous runs and requires sustained support. Both approaches require six-second proposals. The second experiment compares zero, one and two seconds of extension at each edge. Extensions stop at adjacent proposal midpoints and are discarded if they cross invalid data. This is an offline experiment with look-ahead.

Match predicted and annotated intervals one-to-one at intersection over union of at least 0.50, independently of exercise and repetitions. Named sets must also match the exercise. Joint results require the right name and the indicated count tolerance on the predicted interval. Unmatched predictions include fragments. An entirely outside prediction lies in unannotated time, which can include transitions and other movements. There is no verified rest label.

Each exercise's peak channel and polarity minimize mean absolute count error across training people, weighting people equally. The predicted name routes the counter. The median control uses exactly the same accepted and countable intervals. The motion experiment never substitutes the median for missing counts.

## Calibration on two people

All joint and named columns use all 56 sets as the denominator. The one-second setting is highlighted for exploratory comparison because it had the highest exact joint count on calibration. These outcomes cannot estimate performance on the reserved group.

| Features | Training and extension | Predictions | Unmatched | Named | Joint exact | Joint ±1 | Median joint exact |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Acceleration | Pure | 36 | 10 | 26 | 0 | 4 | 22 |
| Acceleration | Centre, 0 s | 38 | 3 | 35 | 16 | 25 | 31 |
| Acceleration | Centre, 1 s | 38 | 2 | 36 | 27 | 34 | 32 |
| Acceleration | Centre, 2 s | 38 | 2 | 36 | 21 | 30 | 32 |
| Six-axis | Pure | 34 | 11 | 23 | 0 | 3 | 18 |
| Six-axis | Centre, 0 s | 31 | 0 | 31 | 10 | 24 | 26 |
| Six-axis | Centre, 1 s | 31 | 0 | 31 | 20 | 28 | 26 |
| Six-axis | Centre, 2 s | 31 | 0 | 31 | 13 | 30 | 26 |

The one-second acceleration model recovered 20/30 and 16/26 sets for the two people. All 36 matched sets had the correct name. Two extra proposals overlapped labelled sets without meeting the match threshold. There were no entirely outside predictions on calibration.

| Exercise | Sets | Acceleration named | Acceleration joint exact | Six-axis named | Six-axis joint exact |
| --- | ---: | ---: | ---: | ---: | ---: |
| Squats | 6 | 0 | 0 | 0 | 0 |
| Lunges | 6 | 3 | 2 | 3 | 0 |
| Bicep curls | 7 | 4 | 4 | 4 | 3 |
| Sit-ups | 6 | 3 | 1 | 0 | 0 |
| Push-ups | 6 | 3 | 0 | 3 | 1 |
| Tricep extensions | 6 | 6 | 6 | 6 | 5 |
| Dumbbell rows | 6 | 6 | 5 | 3 | 3 |
| Jumping jacks | 3 | 3 | 3 | 3 | 1 |
| Dumbbell shoulder press | 6 | 6 | 5 | 6 | 6 |
| Lateral shoulder raises | 4 | 2 | 1 | 3 | 1 |

## Training cross-validation

Refit the classifier, resampling, peak policies and median after excluding all visits by each of the four training people in turn. No calibration people enter these folds. These are pooled set counts on 421 labels. Two frequent participants contributed 354 sets, so the totals give them more influence.

| Features | Training and extension | Predictions | Unmatched | Named | Joint exact | Joint ±1 | Median joint exact |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Acceleration | Pure | 264 | 33 | 231 | 14 | 80 | 219 |
| Acceleration | Centre, 0 s | 347 | 25 | 321 | 103 | 203 | 303 |
| Acceleration | Centre, 1 s | 347 | 22 | 324 | 165 | 259 | 306 |
| Acceleration | Centre, 2 s | 347 | 18 | 328 | 153 | 252 | 310 |
| Six-axis | Pure | 272 | 41 | 231 | 9 | 62 | 219 |
| Six-axis | Centre, 0 s | 338 | 9 | 328 | 118 | 224 | 311 |
| Six-axis | Centre, 1 s | 338 | 8 | 329 | 186 | 288 | 312 |
| Six-axis | Centre, 2 s | 338 | 7 | 330 | 172 | 275 | 313 |

The one-second models each misnamed one matched interval. Five acceleration and four six-axis proposals fell entirely outside labelled sets. Both models named 42/42 shoulder press sets but only 6/43 and 4/43 squats respectively. One named set lacked complete count coverage in each model.

Replacing reflection with endpoint holding during peak smoothing recovered the first peak of a synthetic seven-cycle signal. With one-second extensions, joint exact counts changed from 168 to 165 for acceleration and 179 to 186 for six-axis in the four folds. Calibration joint exact counts stayed at 27 and 20. The change has mixed effects.

## Interpretation and reproduction

The median is ten for every training exercise. Fifty of the 56 calibration sets have ten reps. The one-second acceleration model counted four of the six exceptions exactly, yet the median still beats motion 32 to 27 on the same 36 named sets. In the training folds, motion recovered only 8/24 exceptions for acceleration and 6/24 for six-axis. A varied-count dataset and labelled native MG recordings are needed before considering live counts. The next priorities are squat misses, activity outside labelled intervals, and count testing on non-ten sets. Keep the final group sealed during development.

Run from the repository root with Python 3.12.16, NumPy 2.3.5, SciPy 1.17.0 and scikit-learn 1.8.0. The downloader needs only the standard library. Thirteen scientific unit tests require the numerical packages. Four source checks also run without them.

```sh
python3 -m unittest discover -s tests -p 'test_activity_mmfit.py' -v
data_dir="$(mktemp -d)"
python3 -m tools.mmfit_intake "$data_dir"
python3 -m tools.research_activity_mmfit "$data_dir" --cross-validate
```

The replay prints aggregate results. No raw samples, fitted models or personal results are committed. The sensor-data redistribution and commercial-use terms remain unverified. No production decision follows from these development scores.
