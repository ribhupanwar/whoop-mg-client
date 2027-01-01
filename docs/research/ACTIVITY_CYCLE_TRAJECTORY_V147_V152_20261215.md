# V147–V152 — phase-aligned cycle trajectory and continuous validation

2026-12-15 IST. Research only; no production activation. Previous V146 hierarchy misclassified all six shoulder-press development sets as chest press. This batch tests a different representation; no claim of general or exercise-level WHOOP parity.

## V147–V149: movement-cycle separation
New standalone `tools/benchmark_activity_cycle_trajectory_v152.cjs`. Five-sample means at nominal 10 Hz; fixed multi-channel normalized autocorrelation peak search 0.8–7 s; earliest local peak within 90% of strongest positive peak, with minimum 0.25 correlation. Anchor on most periodic signed acceleration axis and its first-period maximum; segment at inferred period, eight phase bins with six signed axes plus acceleration/gyro magnitudes and three absolute gyro excursions. Average pseudo-cycle trajectory per annotated set. Not verified gravity, joint angle, individual repetition annotation, exact repetition counting, or causal detection. Fixed complete-set global features, trajectory-only, and combined arms. Participant-separated train-only scaling, average three closest distinct training people per class, calibration-only distance and margin gate with >=3 correct sets from >=2 people and no calibration false accept. Unavailable cycle abstains and is retained in denominator. Previous development people reused; no final participants evaluated, no unknown/rest in this set corpus. No fitted weights or raw data committed.

Pinned converted Microsoft RecoFit source https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data ; Morris et al. CHI 2014 DOI 10.1145/2556288.2557116. Connector-reported metadata/sample blob SHA bc7179fcec292eb46aadf4d3988e07eaaa6667f8 and 68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7, exact lengths checked before replay, no independent hash computation. Converted subset terms reported CDLA-Permissive-2.0.

Actual isolated JavaScript replay of pinned public source, using the exact serialized function definitions (not full Node CLI):

```json
{
  "checks": 12,
  "rows": 232046,
  "records": 99,
  "excluded": {
    "metadata": 5,
    "integrity": 0
  },
  "cohorts": {
    "train": {
      "sets": 58,
      "people": 27,
      "cycleSets": 58
    },
    "cal": {
      "sets": 20,
      "people": 8,
      "cycleSets": 20
    },
    "dev": {
      "sets": 16,
      "people": 8,
      "cycleSets": 15
    }
  },
  "results": {
    "global": {
      "cal": {
        "n": 20,
        "available": 20,
        "forcedCorrect": 17,
        "accepted": 15,
        "correctAccepted": 15,
        "wrongAccepted": 0,
        "perClass": {
          "Chest Press (rack)": {
            "n": 8,
            "available": 8,
            "forcedCorrect": 8,
            "accepted": 6,
            "correctAccepted": 6
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 3,
            "accepted": 3,
            "correctAccepted": 3
          },
          "Lateral Raise": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 6,
            "accepted": 6,
            "correctAccepted": 6
          }
        },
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
        }
      },
      "dev": {
        "n": 16,
        "available": 16,
        "forcedCorrect": 12,
        "accepted": 11,
        "correctAccepted": 8,
        "wrongAccepted": 3,
        "perClass": {
          "Chest Press (rack)": {
            "n": 2,
            "available": 2,
            "forcedCorrect": 2,
            "accepted": 0,
            "correctAccepted": 0
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 2,
            "accepted": 5,
            "correctAccepted": 2
          },
          "Lateral Raise": {
            "n": 8,
            "available": 8,
            "forcedCorrect": 8,
            "accepted": 6,
            "correctAccepted": 6
          }
        },
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 2
          },
          "Squat Rack Shoulder Press": {
            "Squat Rack Shoulder Press": 2,
            "Chest Press (rack)": 4
          },
          "Lateral Raise": {
            "Lateral Raise": 8
          }
        }
      },
      "gates": {
        "Chest Press (rack)": {
          "d": 0.1632239499426642,
          "margin": 0.1289501648199633,
          "support": 6,
          "people": 4
        },
        "Squat Rack Shoulder Press": {
          "d": 0.5469682406660636,
          "margin": 0.04704465247602685,
          "support": 3,
          "people": 3
        },
        "Lateral Raise": {
          "d": 3.7008331696633747,
          "margin": 0.2822679426280935,
          "support": 6,
          "people": 5
        }
      }
    },
    "cycle": {
      "cal": {
        "n": 20,
        "available": 20,
        "forcedCorrect": 16,
        "accepted": 16,
        "correctAccepted": 16,
        "wrongAccepted": 0,
        "perClass": {
          "Chest Press (rack)": {
            "n": 8,
            "available": 8,
            "forcedCorrect": 6,
            "accepted": 6,
            "correctAccepted": 6
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 4,
            "accepted": 4,
            "correctAccepted": 4
          },
          "Lateral Raise": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 6,
            "accepted": 6,
            "correctAccepted": 6
          }
        },
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 6,
            "Squat Rack Shoulder Press": 2
          },
          "Squat Rack Shoulder Press": {
            "Chest Press (rack)": 2,
            "Squat Rack Shoulder Press": 4
          },
          "Lateral Raise": {
            "Lateral Raise": 6
          }
        }
      },
      "dev": {
        "n": 16,
        "available": 15,
        "forcedCorrect": 12,
        "accepted": 10,
        "correctAccepted": 9,
        "wrongAccepted": 1,
        "perClass": {
          "Chest Press (rack)": {
            "n": 2,
            "available": 2,
            "forcedCorrect": 2,
            "accepted": 1,
            "correctAccepted": 1
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 3,
            "accepted": 3,
            "correctAccepted": 2
          },
          "Lateral Raise": {
            "n": 8,
            "available": 7,
            "forcedCorrect": 7,
            "accepted": 6,
            "correctAccepted": 6
          }
        },
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 2
          },
          "Squat Rack Shoulder Press": {
            "Squat Rack Shoulder Press": 3,
            "Chest Press (rack)": 3
          },
          "Lateral Raise": {
            "Lateral Raise": 7,
            "unavailable": 1
          }
        }
      },
      "gates": {
        "Chest Press (rack)": {
          "d": 0.5672419201105173,
          "margin": 0.2745520851006962,
          "support": 6,
          "people": 5
        },
        "Squat Rack Shoulder Press": {
          "d": 0.4065184699368068,
          "margin": 0.042416698585162116,
          "support": 4,
          "people": 3
        },
        "Lateral Raise": {
          "d": 3.3464572097377805,
          "margin": 0.17413855015515958,
          "support": 6,
          "people": 5
        }
      }
    },
    "combined": {
      "cal": {
        "n": 20,
        "available": 20,
        "forcedCorrect": 16,
        "accepted": 15,
        "correctAccepted": 15,
        "wrongAccepted": 0,
        "perClass": {
          "Chest Press (rack)": {
            "n": 8,
            "available": 8,
            "forcedCorrect": 6,
            "accepted": 6,
            "correctAccepted": 6
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 4,
            "accepted": 3,
            "correctAccepted": 3
          },
          "Lateral Raise": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 6,
            "accepted": 6,
            "correctAccepted": 6
          }
        },
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 6,
            "Squat Rack Shoulder Press": 2
          },
          "Squat Rack Shoulder Press": {
            "Squat Rack Shoulder Press": 4,
            "Chest Press (rack)": 2
          },
          "Lateral Raise": {
            "Lateral Raise": 6
          }
        }
      },
      "dev": {
        "n": 16,
        "available": 15,
        "forcedCorrect": 12,
        "accepted": 11,
        "correctAccepted": 10,
        "wrongAccepted": 1,
        "perClass": {
          "Chest Press (rack)": {
            "n": 2,
            "available": 2,
            "forcedCorrect": 2,
            "accepted": 1,
            "correctAccepted": 1
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 3,
            "accepted": 3,
            "correctAccepted": 2
          },
          "Lateral Raise": {
            "n": 8,
            "available": 7,
            "forcedCorrect": 7,
            "accepted": 7,
            "correctAccepted": 7
          }
        },
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 2
          },
          "Squat Rack Shoulder Press": {
            "Squat Rack Shoulder Press": 3,
            "Chest Press (rack)": 3
          },
          "Lateral Raise": {
            "Lateral Raise": 7,
            "unavailable": 1
          }
        }
      },
      "gates": {
        "Chest Press (rack)": {
          "d": 0.4887552283770808,
          "margin": 0.30041748013799363,
          "support": 6,
          "people": 5
        },
        "Squat Rack Shoulder Press": {
          "d": 0.42239448925338224,
          "margin": 0.043251841360028076,
          "support": 3,
          "people": 3
        },
        "Lateral Raise": {
          "d": 3.8603436539946223,
          "margin": 0.2402348337481479,
          "support": 6,
          "people": 5
        }
      }
    }
  }
}
```

## V150: continuous workout versus rest
Research-only exact 20 Hz 2-second wrist-window intake for independently labelled samples, 18 simple IMU features. Unknown, unqualified, mixed-label and gapped samples cannot become qualified rest or workout; no rest inference model fitted. RecGym official UCI source https://archive.ics.uci.edu/dataset/1128/recgym (CC BY 4.0, DOI 10.24432/C5PW4K) documents 10 participants/50 sessions, explicit Null (between workouts), 20 Hz wrist IMU. Raw CSV not acquired this batch; normalized source not native MG. Need verify source ordering/identity, label conversion, timebase and session boundaries before running this intake; label-homogeneous windows are training/evaluation input, not inference. Report actual continuous false events/hour and start/end latency separately when data available.

## V151: native MG fusion
V134 strict CRC-qualified source/clock and R21/R18 Q15 timestamp contract remains the native reference. PC bridge returned tunnel-client not seen for 300 seconds. No fresh physical captures, native scale validation or HR synchronization results. MM-Fit data archive/terms unresolved; no synthetic substitution for physical data.

## V152: original WHOOP producer
Public May 2026 WHOOP technical guide https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/ describes HR/motion and session history/context, with complete-session processing; https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection describes 45 recognized activity types and top-three predictions when uncertain. This corroborates separate detection/classification and uncertain-result UX only; not evidence of inference location, weights or sport-ID producer. Previous IPA DTO and firmware context pointer trace preserved; fresh binary trace blocked by disconnected PC tunnel. No claim recovered original classifier.

## Validation
12 synthetic assertions executed in isolated JavaScript using same function definitions; full Node CLI/iOS and algorithm-freeze CI pending. No changes to BLE, Sleep, Recovery, Strain, HRV, calories, production classifiers, thresholds or persistence. Keep draft. Next: labeled individual cycles (not estimated periods), independently annotated continuous rest and non-exercise motion, physical MG validation and held-person final evaluation; resolve WHOOP original producer with direct dataflow evidence.
