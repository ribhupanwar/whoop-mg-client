# V141–V146 — exercise hierarchy and continuous evidence contract

2026-12-15 IST. Research only. V140 50 Hz RecoFit diagnostic had 2/6 shoulder-press correct forced labels and no rest negatives; no production promotion.

## V141–V143 — hierarchical recognition
New standalone `tools/benchmark_activity_gym_hierarchy_v146.cjs`. Five-sample aggregation; 27 coarse features (magnitude, gyro magnitude, instantaneous acceleration-relative angular projection, sorted axis dispersion), 78 fine features (per-axis statistics and autocorrelation, invariant channels, axis correlations). No verified gravity or physical units transfer. Flat three-class baseline versus coarse press/raise then separately fitted chest/shoulder press model. Fixed average of three nearest distinct training people per label; stage-specific train-only scaling; per-stage calibration requires three correct accepted sets from two people and zero calibration false acceptance. Joint hierarchy accepts only when both relevant stages accept. Development participants are the same previously examined V140 split, not independent final evaluation. Complete annotated sets only; no oracle claim about automatic boundaries. No reps/calories changes.

Public converted RecoFit source: https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data. Pinned connector-reported blob SHAs bc7179fcec292eb46aadf4d3988e07eaaa6667f8 and 68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7; character counts checked if replay succeeds, not independent hash recomputation. RecoFit Morris et al. CHI 2014 DOI 10.1145/2556288.2557116; converted subset source states CDLA-Permissive-2.0. No raw data committed.

Actual replay aggregate from same function definitions serialized into script (isolated JS):\n```json\n{
  "checks": 17,
  "rows": 232046,
  "records": 99,
  "excluded": {
    "metadata": 5,
    "integrity": 0
  },
  "cohorts": {
    "train": {
      "sets": 58,
      "people": 27
    },
    "cal": {
      "sets": 20,
      "people": 8
    },
    "dev": {
      "sets": 16,
      "people": 8
    }
  },
  "results": {
    "flat": {
      "n": 16,
      "forcedCorrect": 10,
      "accepted": 8,
      "correctAccepted": 7,
      "wrongAccepted": 1,
      "confusion": {
        "Chest Press (rack)": {
          "Chest Press (rack)": 2
        },
        "Squat Rack Shoulder Press": {
          "Chest Press (rack)": 6
        },
        "Lateral Raise": {
          "Lateral Raise": 8
        }
      },
      "perClass": {
        "Chest Press (rack)": {
          "n": 2,
          "forced": 2,
          "accepted": 0,
          "correctAccepted": 0
        },
        "Squat Rack Shoulder Press": {
          "n": 6,
          "forced": 0,
          "accepted": 1,
          "correctAccepted": 0
        },
        "Lateral Raise": {
          "n": 8,
          "forced": 8,
          "accepted": 7,
          "correctAccepted": 7
        }
      }
    },
    "hierarchy": {
      "n": 16,
      "forcedCorrect": 9,
      "accepted": 9,
      "correctAccepted": 7,
      "wrongAccepted": 2,
      "confusion": {
        "Chest Press (rack)": {
          "Chest Press (rack)": 2
        },
        "Squat Rack Shoulder Press": {
          "Chest Press (rack)": 6
        },
        "Lateral Raise": {
          "Lateral Raise": 7,
          "Squat Rack Shoulder Press": 1
        }
      },
      "perClass": {
        "Chest Press (rack)": {
          "n": 2,
          "forced": 2,
          "accepted": 0,
          "correctAccepted": 0
        },
        "Squat Rack Shoulder Press": {
          "n": 6,
          "forced": 0,
          "accepted": 2,
          "correctAccepted": 0
        },
        "Lateral Raise": {
          "n": 8,
          "forced": 7,
          "accepted": 7,
          "correctAccepted": 7
        }
      }
    },
    "calibration": {
      "flat": {
        "n": 20,
        "forcedCorrect": 17,
        "accepted": 15,
        "correctAccepted": 15,
        "wrongAccepted": 0,
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 8
          },
          "Squat Rack Shoulder Press": {
            "Chest Press (rack)": 3,
            "Squat Rack Shoulder Press": 3
          },
          "Lateral Raise": {
            "Lateral Raise": 6
          }
        },
        "perClass": {
          "Chest Press (rack)": {
            "n": 8,
            "forced": 8,
            "accepted": 6,
            "correctAccepted": 6
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "forced": 3,
            "accepted": 3,
            "correctAccepted": 3
          },
          "Lateral Raise": {
            "n": 6,
            "forced": 6,
            "accepted": 6,
            "correctAccepted": 6
          }
        }
      },
      "hierarchy": {
        "n": 20,
        "forcedCorrect": 17,
        "accepted": 16,
        "correctAccepted": 16,
        "wrongAccepted": 0,
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 8
          },
          "Squat Rack Shoulder Press": {
            "Chest Press (rack)": 3,
            "Squat Rack Shoulder Press": 3
          },
          "Lateral Raise": {
            "Lateral Raise": 6
          }
        },
        "perClass": {
          "Chest Press (rack)": {
            "n": 8,
            "forced": 8,
            "accepted": 7,
            "correctAccepted": 7
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "forced": 3,
            "accepted": 3,
            "correctAccepted": 3
          },
          "Lateral Raise": {
            "n": 6,
            "forced": 6,
            "accepted": 6,
            "correctAccepted": 6
          }
        }
      },
      "gates": {
        "flat": {
          "Chest Press (rack)": {
            "d": 1.0559426356199644,
            "margin": 0.21716799343822674,
            "support": 6,
            "people": 5
          },
          "Squat Rack Shoulder Press": {
            "d": 0.769449588502249,
            "margin": 0.045763714987100114,
            "support": 3,
            "people": 3
          },
          "Lateral Raise": {
            "d": 3.1447065172971524,
            "margin": 0.14589594316803545,
            "support": 6,
            "people": 5
          }
        },
        "family": {
          "press": {
            "d": 0.5701190666364212,
            "margin": 0.5289166151273667,
            "support": 14,
            "people": 8
          },
          "raise": {
            "d": 3.2465477555122035,
            "margin": 0.2636471219711541,
            "support": 6,
            "people": 5
          }
        },
        "press": {
          "Chest Press (rack)": {
            "d": 1.681771614617606,
            "margin": 0.1992462605423567,
            "support": 7,
            "people": 5
          },
          "Squat Rack Shoulder Press": {
            "d": 1.091894603677993,
            "margin": 0.08255440244024026,
            "support": 3,
            "people": 3
          }
        }
      }
    },
    "coarseCorrect": 15,
    "pressOracleCorrect": 2,
    "pressOracleN": 8
  }
}\n```

## V144 — causal workout/rest evidence consumer
Separate research-only stream function consumes explicitly qualified nonoverlapping 2-second evidence windows from a single source/clock; confirms after 3 workout windows, ends after 3 explicit rest windows, reports backdated boundary separately from confirmation time, preserves short rest and rejects unknown/unqualified evidence and discontinuities. No rest classifier trained, no physical validation, no data fabricated. These thresholds are synthetic reference defaults not production recommendations. Unknown is not silently counted as rest. Incomplete episode stays open. 17 synthetic checks executed on same JS definitions (not native Node/iOS CI). No new production caller.

## V145 — continuous dataset and original producer
RecGym official UCI source https://archive.ics.uci.edu/dataset/1128/recgym DOI 10.24432/C5PW4K (Bian and Lukowicz, 2025), CC BY 4.0. 10 participants, 50 sessions, wrist IMU 20 Hz, eleven exercise classes and labeled Null intervals. No shoulder press, HR or 100 Hz MG equivalence. Use wrist-only features, participant-exclusive development/calibration/final split before fitting, continuous sessions and actual Null negatives; exclude other positions/capacitance. MM-Fit official https://mmfit.github.io/ supplies 100 Hz smartwatch accelerometer/gyro and 1 Hz HR; inertial dataset license remains unverified. Both UCI and MM-Fit archive HEAD attempts failed DNS, no raw archive access. WHOOP public documentation https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection describes HR, motion and strain based detection, 45 recognized types and top-three alternatives when uncertain; not original model weights or proof of inference location. PC Ghidra bridge tunnel unavailable; no new firmware/IPA or native MG evidence.

## V146 — qualification
Keep draft, no deployment; no new physiological/production algorithms or BLE changes. No independent final participants used, no live false-positive/rep error claim. Need physical MG same-clock R21/R18 and independently annotated boundaries, explicit negative activities, cross-participant evaluation, CI verification, and original producer investigation. Re-run `node tools/benchmark_activity_gym_hierarchy_v146.cjs --selftest` or `node tools/benchmark_activity_gym_hierarchy_v146.cjs DATA_ROOT` with the pinned converted RecoFit CSVs. Full Node CLI not yet verified.
