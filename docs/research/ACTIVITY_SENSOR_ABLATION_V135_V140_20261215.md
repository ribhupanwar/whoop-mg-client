# V135–V140 — MM-Fit intake plan and RecoFit sensor ablation
Research-only, 2026-12-15 IST. Previous V134 module and production algorithms untouched. This is a three-exercise 50 Hz converted RecoFit set-level development diagnostic; not V134 native-rate MG or original WHOOP classifier validation.

## MM-Fit intake and correction
Official https://mmfit.github.io/ and https://github.com/KDMStromback/mm-fit/blob/e4b6b7e1fff68e3d93130ed087d23593c9016c94/EDA.ipynb (notebook blob 5466dfb0b8130cc318a6b7ca1cbdbd0de2bd9ef4) specify two 100 Hz smartwatch IMU streams, 1 Hz HR, and NumPy arrays (camera frame, synchronized timestamp, axes), HR (frame, timestamp, bpm), labels CSV (start/end frames, repetition count, class). 21 workout IDs and 10 participants; ten exercises; no bench press, push press or barbell military press label. The authors' ordinary test split repeats participants 0/1; their unseen-test cohort is separate. Preserve the unseen group, choose participants 0,1,5,6 train; 7,8 calibration; 2,3,4,9 final. 14 train sessions, 2 calibration sessions, 5 reserved final sessions. Manifest lists 64 right-watch train/cal files, no final file paths requested for reading. Before training audit actual units, per-stream timestamps, missing/gap handling, camera frame-to-clock mapping, repetition counts and within-person session imbalance. Official S3 archive HEAD failed DNS in execution environment; no raw MM-Fit recordings downloaded, no sensor/HR alignment validated. Sensor-data license not established by code MIT license. Research-only; clarify dataset use terms before distribution or production training. No two-wrist features in proposed one-wrist experiment.

## Actual public converted RecoFit replay
Pinned source https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data, Microsoft RecoFit (Morris et al., CHI 2014, DOI 10.1145/2556288.2557116), converted subset CDLA-Permissive-2.0 per source. Connector-reported blob SHAs bc7179fcec292eb46aadf4d3988e07eaaa6667f8 and 68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7; exact returned character lengths 10773, 50293636; not independent Git hash recomputation. 232046 samples, 99 sets, metadata exclusions 5, integrity exclusions 0. Cohorts {"train":{"sets":58,"people":27},"cal":{"sets":20,"people":8},"dev":{"sets":16,"people":8}}. Same subject split as V8; earlier test observations are now explicitly development, not untouched final. No new independent final cohort accessed. No raw data or fitted weights committed.
Fixed nearest-exemplar standardization fit only on train. Four arms: accelerometer 18 features; existing six-axis IMU 36 features; IMU + 24 scalar invariant features (acc norm, gyro norm, gyro components relative to instantaneous acceleration direction, which is NOT verified gravity); 80-feature ordered variant adds 20 five-phase RMS values. Same 50 Hz rows, five-sample binning; complete annotated sets, not causal/live detection. Phase order is only relative to known set boundaries, not session order. Class gates use only held-person calibration, require at least three correct accepted rows across two people and zero wrong accepted calibration rows. No rest or unknown exercise negatives available; acceptance is NOT deployable. Repetition baseline chooses hysteresis signal and polarity on training only, label predicted (not truth) selects policy; expanded arm includes invariant channels. Offline quantiles and presegmented sets are not real-time repetition detection. No HR in this dataset.

| Mode | Features | Forced correct | Correct/accepted | Wrong accepted | Forced rep AE sum/sets | Exact rep sets |
|---|---:|---:|---:|---:|---:|---:|
| acc | 18 | 12/16 | 8/8 | 0 | 21/16 | 8/16 |
| imu | 36 | 12/16 | 8/9 | 1 | 21/16 | 8/16 |
| inv | 60 | 12/16 | 9/12 | 3 | 24/16 | 7/16 |
| ordered | 80 | 12/16 | 8/10 | 2 | 24/16 | 7/16 |

Full aggregate outcomes:
```json
{
  "acc": {
    "width": 18,
    "sets": 16,
    "forcedCorrect": 12,
    "accepted": 8,
    "correctAccepted": 8,
    "wrongAccepted": 0,
    "forcedRepAE": 21,
    "acceptedRepAE": 7,
    "forcedRepExact": 8,
    "perClass": {
      "Chest Press (rack)": {
        "n": 2,
        "forced": 2,
        "accepted": 0,
        "correctAccepted": 0,
        "repAE": 0
      },
      "Squat Rack Shoulder Press": {
        "n": 6,
        "forced": 2,
        "accepted": 2,
        "correctAccepted": 2,
        "repAE": 19
      },
      "Lateral Raise": {
        "n": 8,
        "forced": 8,
        "accepted": 6,
        "correctAccepted": 6,
        "repAE": 2
      }
    },
    "gates": {
      "Lateral Raise": {
        "d": 1.5014714386139536,
        "margin": 0.1824431482066982,
        "support": 6,
        "people": 5
      },
      "Squat Rack Shoulder Press": {
        "d": 0.5074765561896574,
        "margin": 0.06607572837623645,
        "support": 3,
        "people": 2
      }
    },
    "policies": {
      "Chest Press (rack)": {
        "axis": 0,
        "sign": 1,
        "threshold": 0.03,
        "mae": 1.85
      },
      "Lateral Raise": {
        "axis": 0,
        "sign": 1,
        "threshold": 0.03,
        "mae": 0.15789473684210525
      },
      "Squat Rack Shoulder Press": {
        "axis": 1,
        "sign": 1,
        "threshold": 0.03,
        "mae": 3.3684210526315788
      }
    },
    "calAccepted": 9
  },
  "imu": {
    "width": 36,
    "sets": 16,
    "forcedCorrect": 12,
    "accepted": 9,
    "correctAccepted": 8,
    "wrongAccepted": 1,
    "forcedRepAE": 21,
    "acceptedRepAE": 12,
    "forcedRepExact": 8,
    "perClass": {
      "Chest Press (rack)": {
        "n": 2,
        "forced": 2,
        "accepted": 0,
        "correctAccepted": 0,
        "repAE": 0
      },
      "Squat Rack Shoulder Press": {
        "n": 6,
        "forced": 2,
        "accepted": 3,
        "correctAccepted": 2,
        "repAE": 19
      },
      "Lateral Raise": {
        "n": 8,
        "forced": 8,
        "accepted": 6,
        "correctAccepted": 6,
        "repAE": 2
      }
    },
    "gates": {
      "Chest Press (rack)": {
        "d": 0.388041665699534,
        "margin": 0.45853351051081626,
        "support": 5,
        "people": 4
      },
      "Lateral Raise": {
        "d": 2.0480142941175847,
        "margin": 0.2836008837120236,
        "support": 6,
        "people": 5
      },
      "Squat Rack Shoulder Press": {
        "d": 0.5461375076604543,
        "margin": 0.07298607979890175,
        "support": 4,
        "people": 4
      }
    },
    "policies": {
      "Chest Press (rack)": {
        "axis": 0,
        "sign": 1,
        "threshold": 0.03,
        "mae": 1.85
      },
      "Lateral Raise": {
        "axis": 0,
        "sign": 1,
        "threshold": 0.03,
        "mae": 0.15789473684210525
      },
      "Squat Rack Shoulder Press": {
        "axis": 1,
        "sign": 1,
        "threshold": 0.03,
        "mae": 3.3684210526315788
      }
    },
    "calAccepted": 15
  },
  "inv": {
    "width": 60,
    "sets": 16,
    "forcedCorrect": 12,
    "accepted": 12,
    "correctAccepted": 9,
    "wrongAccepted": 3,
    "forcedRepAE": 24,
    "acceptedRepAE": 22,
    "forcedRepExact": 7,
    "perClass": {
      "Chest Press (rack)": {
        "n": 2,
        "forced": 2,
        "accepted": 0,
        "correctAccepted": 0,
        "repAE": 2
      },
      "Squat Rack Shoulder Press": {
        "n": 6,
        "forced": 2,
        "accepted": 5,
        "correctAccepted": 2,
        "repAE": 20
      },
      "Lateral Raise": {
        "n": 8,
        "forced": 8,
        "accepted": 7,
        "correctAccepted": 7,
        "repAE": 2
      }
    },
    "gates": {
      "Chest Press (rack)": {
        "d": 0.3774814700878812,
        "margin": 0.27078385940261823,
        "support": 4,
        "people": 3
      },
      "Lateral Raise": {
        "d": 2.270875845546842,
        "margin": 0.26685507292965494,
        "support": 6,
        "people": 5
      },
      "Squat Rack Shoulder Press": {
        "d": 0.48455480972741033,
        "margin": 0.14968612894562136,
        "support": 3,
        "people": 3
      }
    },
    "policies": {
      "Chest Press (rack)": {
        "axis": 6,
        "sign": 1,
        "threshold": 0.03,
        "mae": 1.35
      },
      "Lateral Raise": {
        "axis": 0,
        "sign": 1,
        "threshold": 0.03,
        "mae": 0.15789473684210525
      },
      "Squat Rack Shoulder Press": {
        "axis": 6,
        "sign": 1,
        "threshold": 0.03,
        "mae": 3
      }
    },
    "calAccepted": 13
  },
  "ordered": {
    "width": 80,
    "sets": 16,
    "forcedCorrect": 12,
    "accepted": 10,
    "correctAccepted": 8,
    "wrongAccepted": 2,
    "forcedRepAE": 24,
    "acceptedRepAE": 15,
    "forcedRepExact": 7,
    "perClass": {
      "Chest Press (rack)": {
        "n": 2,
        "forced": 2,
        "accepted": 1,
        "correctAccepted": 1,
        "repAE": 2
      },
      "Squat Rack Shoulder Press": {
        "n": 6,
        "forced": 2,
        "accepted": 3,
        "correctAccepted": 1,
        "repAE": 20
      },
      "Lateral Raise": {
        "n": 8,
        "forced": 8,
        "accepted": 6,
        "correctAccepted": 6,
        "repAE": 2
      }
    },
    "gates": {
      "Chest Press (rack)": {
        "d": 0.4201111026601493,
        "margin": 0.3192161013839261,
        "support": 5,
        "people": 4
      },
      "Lateral Raise": {
        "d": 3.317338026515234,
        "margin": 0.4488367233714911,
        "support": 6,
        "people": 5
      },
      "Squat Rack Shoulder Press": {
        "d": 0.39167069677011007,
        "margin": 0.12509898575470424,
        "support": 3,
        "people": 3
      }
    },
    "policies": {
      "Chest Press (rack)": {
        "axis": 6,
        "sign": 1,
        "threshold": 0.03,
        "mae": 1.35
      },
      "Lateral Raise": {
        "axis": 0,
        "sign": 1,
        "threshold": 0.03,
        "mae": 0.15789473684210525
      },
      "Squat Rack Shoulder Press": {
        "axis": 6,
        "sign": 1,
        "threshold": 0.03,
        "mae": 3
      }
    },
    "calAccepted": 14
  }
}
```

6 synthetic checks passed in isolated JS. Actual pinned public CSV rows replayed with the same function definitions serialized to `tools/benchmark_activity_recofit_sensor_ablation_v140.cjs`. Full Node CLI/native CI not yet run. No claims of physical MG, verified gravity, native automatic start/end, calorie accuracy, joint HR model or original WHOOP producer. No promotion or production changes. Next: actual MM-Fit right-wrist acquisition after network/terms resolved; participant-held-out calibration with explicit non-target negatives; physical native R21/R18 capture; preserve final split until model lock.
