# V153–V158 — gravity geometry and DTW cycle research

2026-12-15 IST. Standalone research. No production integration or new model activation. V147–V152 and earlier work preserved. Existing V152 report measured cycle-only shoulder press 3/6 forced correct; combined arm 10/11 correct accepted on 16 development sets. This is an iteration on reused development participants, not a final test.

## V153–V155: gravity projection and temporal matching

`tools/benchmark_activity_geometry_dtw_v158.cjs`: 50 Hz converted RecoFit or 100 Hz research rows (g, degrees/s). Gravity initialization requires first 0.4 s quasi-stationary and consistent direction; gyro-integrated body gravity with gated accelerometer correction. Vertical signed and horizontal magnitude projections of linear acceleration and angular rate are estimates, not wrist displacement or joint angle. No magnetometer heading or externally verified orientation. No geometry features if prefix fails. Independent sensor-frame and gravity-projection arms; inferred period from normalized multi-channel autocorrelation, phase anchor from signed acceleration, at least 3 complete pseudo-cycles, 16 interpolated phase bins averaged per set. Band-limited multivariate DTW (band 3, cost divided by sum of sequence lengths, even phase shifts), trained using only train-set channel standardization and three nearest distinct training participants per label. Calibration-only per-class distance/margin gate requires >=3 correctly accepted sets from >=2 people, zero wrong calibration accepts. No final participant cohort, rest/other negatives or true rep-boundary annotations. Inferred cycle count is diagnostic, not a rep detector; full annotated set input is retrospective.

Pinned converted Microsoft RecoFit: https://github.com/erenalpckroglu/imu-repcognition/tree/e302cc2dd1907fde18c1999d966865b0a56c69dd/data ; Morris et al., DOI 10.1145/2556288.2557116. Connector SHA and character counts checked against previous report (not independent Git hash recomputation). Same split as V152; development data reused. No raw data, trained parameters or production changes committed.

Actual isolated JavaScript replay of the serialized functions:

```json
{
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
      "sensor": 58,
      "geometry": 0,
      "stationaryPrefix": 0
    },
    "cal": {
      "sets": 20,
      "people": 8,
      "sensor": 20,
      "geometry": 0,
      "stationaryPrefix": 0
    },
    "dev": {
      "sets": 16,
      "people": 8,
      "sensor": 15,
      "geometry": 0,
      "stationaryPrefix": 0
    }
  },
  "results": {
    "sensor": {
      "cal": {
        "n": 20,
        "available": 20,
        "forcedCorrect": 17,
        "accepted": 15,
        "correctAccepted": 15,
        "wrongAccepted": 0,
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 6,
            "Squat Rack Shoulder Press": 2
          },
          "Squat Rack Shoulder Press": {
            "Squat Rack Shoulder Press": 5,
            "Chest Press (rack)": 1
          },
          "Lateral Raise": {
            "Lateral Raise": 6
          }
        },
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
            "forcedCorrect": 5,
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
        }
      },
      "dev": {
        "n": 16,
        "available": 15,
        "forcedCorrect": 11,
        "accepted": 10,
        "correctAccepted": 9,
        "wrongAccepted": 1,
        "confusion": {
          "Chest Press (rack)": {
            "Chest Press (rack)": 2
          },
          "Squat Rack Shoulder Press": {
            "Squat Rack Shoulder Press": 2,
            "Chest Press (rack)": 4
          },
          "Lateral Raise": {
            "Lateral Raise": 7,
            "unavailable": 1
          }
        },
        "perClass": {
          "Chest Press (rack)": {
            "n": 2,
            "available": 2,
            "forcedCorrect": 2,
            "accepted": 2,
            "correctAccepted": 2
          },
          "Squat Rack Shoulder Press": {
            "n": 6,
            "available": 6,
            "forcedCorrect": 2,
            "accepted": 2,
            "correctAccepted": 1
          },
          "Lateral Raise": {
            "n": 8,
            "available": 7,
            "forcedCorrect": 7,
            "accepted": 6,
            "correctAccepted": 6
          }
        }
      },
      "gates": {
        "Chest Press (rack)": {
          "d": 0.09426039934315977,
          "margin": 0.32882666227325447,
          "support": 6,
          "people": 5
        },
        "Squat Rack Shoulder Press": {
          "d": 0.1411885946636364,
          "margin": 0.2500179059924686,
          "support": 3,
          "people": 3
        },
        "Lateral Raise": {
          "d": 0.6489856858797146,
          "margin": 0.3540537805041123,
          "support": 6,
          "people": 5
        }
      }
    },
    "geometry": {
      "blocked": "fewer than three training participants per class"
    }
  },
  "devPseudoCycles": {
    "available": 15,
    "absoluteErrorSum": 19,
    "exact": 4
  }
}
```

## V156: continuous workout/rest/other

Causal research-only scored-window accumulator accepts only contiguous qualified workout evidence (two full 2-second windows to confirm), closes on rest, other, unknown, unqualified, gap or source/session boundary; reports evidence start and real confirmation time separately. Requires independently scored windows; no trained workout/rest classifier and no real-session precision, false alarms/hour or latency measured. No truth label used to generate live predictions. Real RecGym continuous recordings still need qualification; explicit non-workout and unknown examples are necessary. Threshold is exploratory fixture policy only.

## V157: native MG 100 Hz

Reuse V134 strict R21/R18 provenance/clock intake, unchanged. V158 module supports a 100 Hz numerical path and one-to-one repetition event matching (max matches then minimum absolute timing error, strict ascending event timestamps). Synthetic tests only. No native packet intake added by this module, no physical repetition annotations or HR/motion fusion validation; source, CRC, continuity, scale and units still require native capture confirmation. PC tunnel unavailable (not seen for 300 seconds); no physical validation.

## V158: original WHOOP activity producer

V152 public documentation and earlier IPA/firmware provenance preserved. PC Ghidra and diagnostics calls returned tunnel-client not seen for 300 seconds. No fresh binary disassembly, classifier weights, executable inference location or sport-ID producer established. Next binary evidence must link a motion input through an actual classifier invocation to an automatically produced activity ID, distinguishing server result decoding, display mapping, manual selection and firmware events; independent traces required. No recovered original algorithm claim.

## Validation and release gates

23 synthetic assertions executed using the exact function definitions in isolated JavaScript; full Node CLI, native/iOS CI, algorithm-freeze CI, independent final cohort and physical MG validation not yet run/verified. No BLE, Sleep, Recovery, Strain, HRV, calories, live activity thresholds or persistence changed by this batch. Keep PR draft. Geometry/DTW arms must not be activated without independent validation and unknown/non-workout rejection.
