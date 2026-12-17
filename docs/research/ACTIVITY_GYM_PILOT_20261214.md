# V12 independent uLift temporal CNN pilot

Real public accelerometer data; one pinned whole session per first ten participants listed by GitHub, split by participant ordinal before training. Source manifests in script. No personal metadata or raw data committed. 250 ordered samples averaged in ten-sample blocks (not acquisition clock resampling), 25 x 3 input. One learned bank of 12 causal dilated filters (kernel 3, dilation 1/2/4), mean/max pooling and learned 16-class softmax. Train-only normalization; 40 epochs, deterministic balanced draws. Separate calibration margin and binary threshold; test not used for tuning. This is a small JS temporal CNN pilot, not the four-layer PyTorch TCN, field accuracy, or native model. Some public sessions previously inspected for structure; not a pristine future cohort. Set/rest pilot uses two consecutive positive/negative windows, resets at discontinuities, no retrospective confirmation, matches completed events one-to-one by sample-index IoU >=0.3. Timing uses BLE arrival clock, not acquisition clock. Censored events reported separately. No repetition estimates or physical MG claims.

Source: https://github.com/JeiKeiLim/uLift-dataset ; Lim, Oh, Choi (2024), DOI 10.1109/ACCESS.2024.3363437.

```json
{
  "stats": {
    "samples": 1234394,
    "duplicates": 446756,
    "breaks": 0,
    "markers": 318,
    "discarded": 1394,
    "zeroSpan": 0,
    "windows": 4932,
    "sets": 159
  },
  "result": {
    "split": {
      "train": {
        "subjects": [
          3,
          4,
          5,
          8,
          9,
          10
        ],
        "windows": 3065,
        "transition": 186
      },
      "cal": {
        "subjects": [
          2,
          7
        ],
        "windows": 932,
        "transition": 62
      },
      "test": {
        "subjects": [
          1,
          6
        ],
        "windows": 935,
        "transition": 69
      }
    },
    "steps": 10240,
    "meanTrainingLoss": 0.8478297860808732,
    "total": {
      "n": 866,
      "correct": 358,
      "accepted": 546,
      "acceptedCorrect": 243
    },
    "perClass": [
      {
        "n": 18,
        "correct": 11,
        "accepted": 7,
        "acceptedCorrect": 1
      },
      {
        "n": 12,
        "correct": 8,
        "accepted": 10,
        "acceptedCorrect": 7
      },
      {
        "n": 22,
        "correct": 8,
        "accepted": 17,
        "acceptedCorrect": 7
      },
      {
        "n": 8,
        "correct": 6,
        "accepted": 7,
        "acceptedCorrect": 6
      },
      {
        "n": 22,
        "correct": 0,
        "accepted": 10,
        "acceptedCorrect": 0
      },
      {
        "n": 21,
        "correct": 18,
        "accepted": 9,
        "acceptedCorrect": 9
      },
      {
        "n": 24,
        "correct": 20,
        "accepted": 24,
        "acceptedCorrect": 20
      },
      {
        "n": 24,
        "correct": 2,
        "accepted": 14,
        "acceptedCorrect": 2
      },
      {
        "n": 18,
        "correct": 15,
        "accepted": 18,
        "acceptedCorrect": 15
      },
      {
        "n": 20,
        "correct": 20,
        "accepted": 14,
        "acceptedCorrect": 14
      },
      {
        "n": 18,
        "correct": 8,
        "accepted": 7,
        "acceptedCorrect": 0
      },
      {
        "n": 16,
        "correct": 16,
        "accepted": 16,
        "acceptedCorrect": 16
      },
      {
        "n": 25,
        "correct": 24,
        "accepted": 25,
        "acceptedCorrect": 24
      },
      {
        "n": 14,
        "correct": 14,
        "accepted": 0,
        "acceptedCorrect": 0
      },
      {
        "n": 17,
        "correct": 16,
        "accepted": 15,
        "acceptedCorrect": 15
      },
      {
        "n": 587,
        "correct": 172,
        "accepted": 353,
        "acceptedCorrect": 107
      }
    ],
    "macro": 0.6648245778617059,
    "calibrated": 14,
    "transition": 69,
    "transitionRejected": 30,
    "threshold": 0.9,
    "calBinary": {
      "t": 0.9,
      "tp": 166,
      "tn": 417,
      "fp": 259,
      "fn": 28,
      "balanced": 0.7362670042091136
    },
    "testBinary": {
      "tp": 260,
      "tn": 373,
      "fp": 214,
      "fn": 19,
      "balanced": 0.7836670269214095
    },
    "setResults": {
      "truth": 35,
      "excludedTruth": 0,
      "predicted": 38,
      "matched": 24,
      "censored": 0,
      "startAbs": 219997,
      "endAbs": 97480,
      "delay": -80524,
      "early": 14,
      "iouSum": 16.427492491486944
    }
  }
}
```

Full 158-session dataset, RecGym download, four-layer PyTorch real-data replay/training, independent cohort, native Core ML and physical MG validation remain pending. No production code changed; keep draft.
